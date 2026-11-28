//! Encrypted chat summaries and independently pageable messages.

use super::{Message, RecentChat, unlock_cipher};
use diesel::connection::SimpleConnection;
use diesel::prelude::*;
use diesel::sql_types::{BigInt, Binary, Text};
use serde::Deserialize;
use std::error::Error;
use std::sync::{Arc, Mutex};
use zeroize::Zeroizing;

pub(super) type ArchiveError = Box<dyn Error + Send + Sync>;
pub(super) type ArchiveHandle = Arc<Mutex<RecentArchive>>;

#[derive(Default, Deserialize)]
pub(super) struct CachedHistory {
    pub messages: Vec<Message>,
    pub chats: Vec<RecentChat>,
}

#[derive(diesel::QueryableByName)]
struct CacheRow {
    #[diesel(sql_type = Binary)]
    payload: Vec<u8>,
}

#[derive(Clone, serde::Serialize, diesel::QueryableByName)]
pub(super) struct ChatSummary {
    #[diesel(sql_type = Text)]
    pub id: String,
    #[diesel(sql_type = Text)]
    pub title: String,
    #[diesel(sql_type = BigInt)]
    pub timestamp: i64,
    #[diesel(sql_type = Text)]
    pub preview: String,
}

pub(super) struct RecentArchive {
    connection: SqliteConnection,
}

impl RecentArchive {
    pub(super) fn open(path: &str, pragma: &str) -> Result<Self, ArchiveError> {
        let mut connection = SqliteConnection::establish(path)?;
        unlock_cipher(&mut connection, pragma)?;
        connection.batch_execute(
            "PRAGMA busy_timeout = 5000;
             PRAGMA synchronous = FULL;
             CREATE TABLE IF NOT EXISTS whatsaqq_recent (
                 slot INTEGER PRIMARY KEY CHECK (slot = 1),
                 payload BLOB NOT NULL
             );
             CREATE TABLE IF NOT EXISTS whatsaqq_conversations (
                 id TEXT PRIMARY KEY NOT NULL,
                 title TEXT NOT NULL,
                 timestamp INTEGER NOT NULL
             );
             CREATE TABLE IF NOT EXISTS whatsaqq_messages (
                 chat TEXT NOT NULL,
                 id TEXT NOT NULL,
                 author TEXT NOT NULL,
                 outgoing INTEGER NOT NULL,
                 timestamp INTEGER NOT NULL,
                 preview TEXT NOT NULL,
                 payload BLOB NOT NULL,
                 PRIMARY KEY (chat, id, outgoing, author)
             );
             CREATE INDEX IF NOT EXISTS whatsaqq_message_time
                 ON whatsaqq_messages (chat, timestamp, id, outgoing, author);",
        )?;
        Ok(Self { connection })
    }

    pub(super) fn migrate(&mut self) -> Result<(), ArchiveError> {
        self.connection
            .transaction::<_, ArchiveError, _>(|connection| {
                let legacy: Option<CacheRow> =
                    diesel::sql_query("SELECT payload FROM whatsaqq_recent WHERE slot = 1")
                        .get_result(connection)
                        .optional()?;
                if let Some(row) = legacy {
                    let history = serde_json::from_slice(&Zeroizing::new(row.payload))?;
                    Self::write(connection, history)?;
                    diesel::sql_query("DELETE FROM whatsaqq_recent").execute(connection)?;
                }
                Ok(())
            })
    }

    pub(super) fn store(&mut self, history: CachedHistory) -> Result<(), ArchiveError> {
        self.connection
            .transaction(|connection| Self::write(connection, history))
    }

    fn write(
        connection: &mut SqliteConnection,
        history: CachedHistory,
    ) -> Result<(), ArchiveError> {
        for chat in history.chats {
            Self::upsert_chat(connection, &chat.id, &chat.title, chat.timestamp)?;
        }
        for message in history.messages {
            Self::upsert_chat(connection, &message.chat, "", message.timestamp)?;
            let payload = Zeroizing::new(serde_json::to_vec(&message)?);
            let author = if message.outgoing {
                ""
            } else {
                &message.author
            };
            let preview: String = message.text.chars().take(160).collect();
            diesel::sql_query(
                "INSERT INTO whatsaqq_messages (chat, id, author, outgoing, timestamp, preview, payload)
                 VALUES (?, ?, ?, ?, ?, ?, ?)
                 ON CONFLICT (chat, id, outgoing, author) DO NOTHING",
            )
            .bind::<Text, _>(&message.chat)
            .bind::<Text, _>(&message.id)
            .bind::<Text, _>(author)
            .bind::<BigInt, _>(i64::from(message.outgoing))
            .bind::<BigInt, _>(message.timestamp)
            .bind::<Text, _>(&preview)
            .bind::<Binary, _>(payload.as_slice())
            .execute(connection)?;
        }
        Ok(())
    }

    fn upsert_chat(
        connection: &mut SqliteConnection,
        id: &str,
        title: &str,
        timestamp: i64,
    ) -> QueryResult<usize> {
        diesel::sql_query(
            "INSERT INTO whatsaqq_conversations (id, title, timestamp) VALUES (?, ?, ?)
             ON CONFLICT (id) DO UPDATE SET
                 title = CASE WHEN excluded.title = '' THEN title ELSE excluded.title END,
                 timestamp = MAX(timestamp, excluded.timestamp)",
        )
        .bind::<Text, _>(id)
        .bind::<Text, _>(title)
        .bind::<BigInt, _>(timestamp)
        .execute(connection)
    }

    pub(super) fn chats(&mut self) -> Result<Vec<ChatSummary>, ArchiveError> {
        Ok(diesel::sql_query(
            "SELECT c.id, c.title, c.timestamp, COALESCE((
                 SELECT m.preview FROM whatsaqq_messages m WHERE m.chat = c.id
                 ORDER BY m.timestamp DESC, m.id DESC, m.outgoing DESC, m.author DESC LIMIT 1
             ), '') AS preview FROM whatsaqq_conversations c ORDER BY c.timestamp DESC, c.id",
        )
        .load(&mut self.connection)?)
    }

    pub(super) fn page(
        &mut self,
        chat: &str,
        limit: i64,
    ) -> Result<(Vec<Message>, bool), ArchiveError> {
        let rows: Vec<CacheRow> = diesel::sql_query(
            "SELECT payload FROM whatsaqq_messages WHERE chat = ?
             ORDER BY timestamp DESC, id DESC, outgoing DESC, author DESC LIMIT ?",
        )
        .bind::<Text, _>(chat)
        .bind::<BigInt, _>(limit.saturating_add(1))
        .load(&mut self.connection)?;
        let more = rows.len() as u64 > limit as u64;
        let items = rows
            .into_iter()
            .take(limit as usize)
            .rev()
            .map(|row| serde_json::from_slice(&Zeroizing::new(row.payload)))
            .collect::<Result<_, _>>()?;
        Ok((items, more))
    }

    pub(super) fn clear(&mut self) -> Result<(), ArchiveError> {
        self.connection
            .transaction::<_, ArchiveError, _>(|connection| {
                connection.batch_execute(
                    "DELETE FROM whatsaqq_recent;
                 DELETE FROM whatsaqq_conversations;
                 DELETE FROM whatsaqq_messages;",
                )?;
                Ok(())
            })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::key_pragma;

    fn message(chat: &str, index: i64) -> Message {
        Message {
            id: format!("fixture-{index}"),
            chat: chat.to_owned(),
            text: format!("Fixture private text {index}"),
            timestamp: index,
            ..Message::default()
        }
    }

    #[test]
    fn legacy_and_long_conversations_are_preserved_and_paginated() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("session.db");
        let path_str = path.to_str().unwrap();
        let key = key_pragma(&[42; 32]);
        let mut archive = RecentArchive::open(path_str, &key).unwrap();
        let legacy = serde_json::json!({
            "chats": [{"id": "legacy", "title": "Fixture conversation", "timestamp": 1}],
            "messages": [message("legacy", 1)],
        });
        diesel::sql_query("INSERT INTO whatsaqq_recent VALUES (1, ?)")
            .bind::<Binary, _>(serde_json::to_vec(&legacy).unwrap())
            .execute(&mut archive.connection)
            .unwrap();
        archive.migrate().unwrap();
        archive.migrate().unwrap();

        let mut batch = CachedHistory::default();
        for index in 2..=1_205 {
            batch.messages.push(message("long", index));
        }
        for index in 1..=105 {
            batch
                .messages
                .push(message(&format!("other-{index}"), index));
        }
        batch.messages.push(message("long", 1_205));
        archive.store(batch).unwrap();
        drop(archive);

        let encrypted = std::fs::read(&path).unwrap();
        assert!(
            !encrypted
                .windows(20)
                .any(|part| part == b"Fixture private text")
        );
        assert!(RecentArchive::open(path_str, &key_pragma(&[24; 32])).is_err());
        let mut archive = RecentArchive::open(path_str, &key).unwrap();
        assert_eq!(archive.chats().unwrap().len(), 107);
        assert_eq!(archive.page("legacy", 50).unwrap().0[0].timestamp, 1);
        let (recent, more) = archive.page("long", 1_000).unwrap();
        assert_eq!(recent.len(), 1_000);
        assert_eq!(recent[0].timestamp, 206);
        assert!(more);
        let (complete, more) = archive.page("long", 2_000).unwrap();
        assert_eq!(complete.len(), 1_204);
        assert_eq!(complete[0].timestamp, 2);
        assert_eq!(complete[1_203].timestamp, 1_205);
        assert!(!more);
        archive.clear().unwrap();
        assert!(archive.chats().unwrap().is_empty());
        assert!(archive.page("long", 50).unwrap().0.is_empty());
    }
}
