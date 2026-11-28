//! Durable recent chats owned by the encrypted companion database.

use super::{Message, RecentChat, Snapshot, unlock_cipher};
use diesel::connection::SimpleConnection;
use diesel::prelude::*;
use diesel::sql_types::Binary;
use serde::{Deserialize, Serialize};
use std::collections::VecDeque;
use std::error::Error;
use std::sync::{Arc, Mutex};
use zeroize::Zeroizing;

type ArchiveError = Box<dyn Error + Send + Sync>;
pub(super) type ArchiveHandle = Arc<Mutex<RecentArchive>>;

#[derive(Clone, Default, Deserialize, Serialize)]
pub(super) struct CachedHistory {
    pub messages: VecDeque<Message>,
    pub chats: VecDeque<RecentChat>,
}

impl CachedHistory {
    pub(super) fn publish(self, snapshot: &mut Snapshot) {
        snapshot.messages = self.messages;
        snapshot.chats = self.chats;
    }
}

impl From<&Snapshot> for CachedHistory {
    fn from(snapshot: &Snapshot) -> Self {
        Self {
            messages: snapshot.messages.clone(),
            chats: snapshot.chats.clone(),
        }
    }
}

#[derive(diesel::QueryableByName)]
struct CacheRow {
    #[diesel(sql_type = Binary)]
    payload: Vec<u8>,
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
             );",
        )?;
        Ok(Self { connection })
    }

    pub(super) fn load(&mut self) -> Result<CachedHistory, ArchiveError> {
        let row: Option<CacheRow> =
            diesel::sql_query("SELECT payload FROM whatsaqq_recent WHERE slot = 1")
                .get_result(&mut self.connection)
                .optional()?;
        match row {
            Some(row) => Ok(serde_json::from_slice(&Zeroizing::new(row.payload))?),
            None => Ok(CachedHistory::default()),
        }
    }

    pub(super) fn store(&mut self, history: &CachedHistory) -> Result<(), ArchiveError> {
        let payload = Zeroizing::new(serde_json::to_vec(history)?);
        diesel::sql_query(
            "INSERT INTO whatsaqq_recent (slot, payload) VALUES (1, ?)
             ON CONFLICT (slot) DO UPDATE SET payload = excluded.payload",
        )
        .bind::<Binary, _>(payload.as_slice())
        .execute(&mut self.connection)?;
        Ok(())
    }

    pub(super) fn clear(&mut self) -> Result<(), ArchiveError> {
        diesel::sql_query("DELETE FROM whatsaqq_recent").execute(&mut self.connection)?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::key_pragma;

    #[test]
    fn recent_chats_survive_reopen_of_encrypted_session() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("session.db");
        let key = key_pragma(&[42; 32]);
        let mut cache = RecentArchive::open(path.to_str().unwrap(), &key).unwrap();
        let mut history = CachedHistory::default();
        history.chats.push_back(RecentChat {
            id: "fixture-chat".to_owned(),
            title: "Fixture conversation".to_owned(),
            timestamp: 42,
        });
        history.messages.push_back(Message {
            id: "fixture-message".to_owned(),
            chat: "fixture-chat".to_owned(),
            sender: String::new(),
            author: String::new(),
            text: "Fixture private text".to_owned(),
            quote: String::new(),
            outgoing: false,
            timestamp: 42,
        });
        cache.store(&history).unwrap();
        drop(cache);

        let file = std::fs::read(&path).unwrap();
        assert!(
            !file
                .windows(20)
                .any(|slice| slice == b"Fixture private text")
        );
        assert!(RecentArchive::open(path.to_str().unwrap(), &key_pragma(&[24; 32])).is_err());
        let mut reopened = RecentArchive::open(path.to_str().unwrap(), &key).unwrap();
        let contents = reopened.load().unwrap();
        assert_eq!(contents.chats[0].title, "Fixture conversation");
        assert_eq!(contents.messages[0].text, "Fixture private text");
        reopened.clear().unwrap();
        assert!(reopened.load().unwrap().messages.is_empty());
    }
}
