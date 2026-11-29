//! Encrypted chat summaries and independently pageable messages.

use whatsapp_rust::waproto::buffa::Message as _;

use super::shell::{Call, ChatList};
use super::{GroupInfo, Message, RecentChat, unlock_cipher};
use diesel::connection::SimpleConnection;
use diesel::prelude::*;
use diesel::sql_types::{BigInt, Binary, Text};
use serde::Deserialize;
use std::error::Error;
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};
use zeroize::Zeroizing;

pub(super) type ArchiveError = Box<dyn Error + Send + Sync>;
pub(super) type ArchiveHandle = Arc<Mutex<RecentArchive>>;

#[derive(Default, Deserialize)]
pub(super) struct CachedHistory {
    pub messages: Vec<Message>,
    #[serde(skip)]
    pub edits: Vec<MessageEdit>,
    pub chats: Vec<RecentChat>,
    #[serde(skip)]
    pub names: Vec<ContactName>,
    #[serde(skip)]
    pub fallback_names: Vec<ContactName>,
    #[serde(skip)]
    pub addresses: Vec<(String, String)>,
    #[serde(skip)]
    pub group_delivery: Vec<GroupDelivery>,
    #[serde(skip)]
    pub groups: Vec<GroupInfo>,
    #[serde(skip)]
    pub calls: Vec<Call>,
    #[serde(skip)]
    pub unread: Vec<(String, i64, i64)>,
    #[serde(skip)]
    pub count_new_incoming: bool,
}

pub(super) struct MessageEdit {
    pub chat: String,
    pub id: String,
    pub outgoing: bool,
    pub author: String,
    pub text: String,
    pub timestamp_ms: i64,
}

pub(super) struct GroupDelivery {
    pub chat: String,
    pub id: String,
    pub member: String,
    pub stage: i64,
}

pub(super) struct ContactName {
    pub id: String,
    pub name: String,
    pub saved: bool,
}

#[derive(diesel::QueryableByName)]
struct MessageRow {
    #[diesel(sql_type = Binary)]
    payload: Vec<u8>,
    #[diesel(sql_type = BigInt)]
    delivery: i64,
    #[diesel(sql_type = Text)]
    sender_name: String,
    #[diesel(sql_type = BigInt)]
    group_delivered: i64,
    #[diesel(sql_type = BigInt)]
    group_read: i64,
    #[diesel(sql_type = Text)]
    reaction: String,
    #[diesel(sql_type = Text)]
    edited_text: String,
    #[diesel(sql_type = BigInt)]
    edited_at: i64,
    #[diesel(sql_type = BigInt)]
    has_image: i64,
    #[diesel(sql_type = Text)]
    image_path: String,
    #[diesel(sql_type = BigInt)]
    has_video: i64,
    #[diesel(sql_type = Text)]
    video_path: String,
    #[diesel(sql_type = Text)]
    video_poster: String,
    #[diesel(sql_type = BigInt)]
    video_seconds: i64,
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
    #[diesel(sql_type = BigInt)]
    pub preview_outgoing: i64,
    #[diesel(sql_type = BigInt)]
    pub preview_delivery: i64,
    #[diesel(sql_type = BigInt)]
    pub archived: i64,
    #[diesel(sql_type = BigInt)]
    pub unread: i64,
}

pub(super) struct RecentArchive {
    connection: SqliteConnection,
    image_dir: std::path::PathBuf,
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
             CREATE TABLE IF NOT EXISTS whatsaqq_delivery (
                 chat TEXT NOT NULL,
                 id TEXT NOT NULL,
                 stage INTEGER NOT NULL,
                 PRIMARY KEY (chat, id)
             );
             CREATE TABLE IF NOT EXISTS whatsaqq_group_delivery (
                 chat TEXT NOT NULL,
                 id TEXT NOT NULL,
                 member TEXT NOT NULL,
                 stage INTEGER NOT NULL,
                 PRIMARY KEY (chat, id, member)
             );
             CREATE TABLE IF NOT EXISTS whatsaqq_removed_messages (
                 chat TEXT NOT NULL, id TEXT NOT NULL, outgoing INTEGER NOT NULL, author TEXT NOT NULL,
                 PRIMARY KEY (chat, id, outgoing, author)
             );
             CREATE TABLE IF NOT EXISTS whatsaqq_images (
                 chat TEXT NOT NULL, id TEXT NOT NULL, outgoing INTEGER NOT NULL, author TEXT NOT NULL,
                 payload BLOB NOT NULL, path TEXT NOT NULL DEFAULT '',
                 PRIMARY KEY (chat, id, outgoing, author)
             );
             CREATE TABLE IF NOT EXISTS whatsaqq_videos (
                 chat TEXT NOT NULL, id TEXT NOT NULL, outgoing INTEGER NOT NULL, author TEXT NOT NULL,
                 payload BLOB NOT NULL, path TEXT NOT NULL DEFAULT '', poster TEXT NOT NULL DEFAULT '',
                 seconds INTEGER NOT NULL DEFAULT 0,
                 PRIMARY KEY (chat, id, outgoing, author)
             );
             CREATE TABLE IF NOT EXISTS whatsaqq_message_edits (
                 chat TEXT NOT NULL, id TEXT NOT NULL, outgoing INTEGER NOT NULL, author TEXT NOT NULL,
                 body TEXT NOT NULL, edited_at INTEGER NOT NULL,
                 PRIMARY KEY (chat, id, outgoing, author)
             );
             CREATE TABLE IF NOT EXISTS whatsaqq_own_reactions (
                 chat TEXT NOT NULL, id TEXT NOT NULL, outgoing INTEGER NOT NULL, author TEXT NOT NULL,
                 emoji TEXT NOT NULL,
                 PRIMARY KEY (chat, id, outgoing, author)
             );
             CREATE TABLE IF NOT EXISTS whatsaqq_chat_archive (
                 chat TEXT PRIMARY KEY NOT NULL,
                 archived INTEGER NOT NULL,
                 changed_at INTEGER NOT NULL
             );
             CREATE TABLE IF NOT EXISTS whatsaqq_group_profiles (
                 chat TEXT PRIMARY KEY NOT NULL,
                 payload BLOB NOT NULL,
                 fresh INTEGER NOT NULL
             );
             CREATE TABLE IF NOT EXISTS whatsaqq_contact_addresses (
                 phone TEXT NOT NULL UNIQUE,
                 lid TEXT PRIMARY KEY NOT NULL
             );
             CREATE TABLE IF NOT EXISTS whatsaqq_contacts (
                 id TEXT PRIMARY KEY NOT NULL,
                 name TEXT NOT NULL,
                 saved INTEGER NOT NULL
             );
             CREATE TABLE IF NOT EXISTS whatsaqq_unread (
                 chat TEXT PRIMARY KEY NOT NULL,
                 count INTEGER NOT NULL,
                 changed_at INTEGER NOT NULL
             );
             CREATE TABLE IF NOT EXISTS whatsaqq_calls (
                 id TEXT PRIMARY KEY NOT NULL,
                 timestamp INTEGER NOT NULL,
                 payload BLOB NOT NULL
             );
             CREATE TABLE IF NOT EXISTS whatsaqq_shell (
                 key TEXT PRIMARY KEY NOT NULL,
                 payload BLOB NOT NULL
             );
             CREATE INDEX IF NOT EXISTS whatsaqq_message_time
                 ON whatsaqq_messages (chat, timestamp, id, outgoing, author);",
        )?;
        Ok(Self {
            connection,
            image_dir: Path::new(path).with_file_name("received-images"),
        })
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
                // Recover peer names already stored in incoming messages by older clients.
                diesel::sql_query(
                    "INSERT OR IGNORE INTO whatsaqq_contacts (id, name, saved)
                     SELECT id, sender, 0 FROM (
                         SELECT c.id, (
                             SELECT TRIM(json_extract(CAST(m.payload AS TEXT), '$.sender'))
                             FROM whatsaqq_messages m WHERE m.chat = c.id AND m.outgoing = 0
                                 AND TRIM(json_extract(CAST(m.payload AS TEXT), '$.sender')) <> ''
                             ORDER BY m.timestamp DESC, m.id DESC LIMIT 1
                         ) AS sender FROM whatsaqq_conversations c
                         LEFT JOIN whatsaqq_contacts n ON n.id = c.id
                         WHERE n.id IS NULL AND (c.id LIKE '%@s.whatsapp.net' OR c.id LIKE '%@lid')
                     ) WHERE sender IS NOT NULL",
                )
                .execute(connection)?;
                Ok(())
            })
    }

    pub(super) fn store(
        &mut self,
        history: CachedHistory,
    ) -> Result<Vec<(String, i64)>, ArchiveError> {
        self.connection
            .transaction(|connection| Self::write(connection, history))
    }

    fn write(
        connection: &mut SqliteConnection,
        history: CachedHistory,
    ) -> Result<Vec<(String, i64)>, ArchiveError> {
        let mut incoming = Vec::new();
        for group in history.groups {
            let payload = Zeroizing::new(serde_json::to_vec(&group)?);
            diesel::sql_query(
                "INSERT INTO whatsaqq_group_profiles VALUES (?, ?, ?)
                 ON CONFLICT (chat) DO UPDATE SET payload = excluded.payload, fresh = excluded.fresh
                 WHERE excluded.fresh >= fresh",
            )
            .bind::<Text, _>(&group.id)
            .bind::<Binary, _>(payload.as_slice())
            .bind::<BigInt, _>(i64::from(group.current))
            .execute(connection)?;
        }
        for call in history.calls {
            Self::write_call(connection, &call)?;
        }
        for receipt in history.group_delivery {
            diesel::sql_query(
                "INSERT INTO whatsaqq_group_delivery VALUES (?, ?, ?, ?)
                 ON CONFLICT (chat, id, member) DO UPDATE SET stage = MAX(stage, excluded.stage)",
            )
            .bind::<Text, _>(&receipt.chat)
            .bind::<Text, _>(&receipt.id)
            .bind::<Text, _>(&receipt.member)
            .bind::<BigInt, _>(receipt.stage)
            .execute(connection)?;
        }
        for (phone, lid) in history.addresses {
            diesel::sql_query(
                "INSERT OR REPLACE INTO whatsaqq_contact_addresses (phone, lid) VALUES (?, ?)",
            )
            .bind::<Text, _>(&phone)
            .bind::<Text, _>(&lid)
            .execute(connection)?;
        }
        let names = history
            .names
            .into_iter()
            .map(|name| (name, false))
            .chain(history.fallback_names.into_iter().map(|name| (name, true)));
        for (name, only_if_missing) in names {
            let label = name.name.trim().trim_start_matches(['~', '～']).trim();
            if label.is_empty() {
                continue;
            }
            diesel::sql_query(
                "INSERT INTO whatsaqq_contacts (id, name, saved) VALUES (?, ?, ?)
                 ON CONFLICT (id) DO UPDATE SET name = excluded.name, saved = excluded.saved
                 WHERE ? = 0 AND excluded.saved >= saved",
            )
            .bind::<Text, _>(&name.id)
            .bind::<Text, _>(label)
            .bind::<BigInt, _>(i64::from(name.saved))
            .bind::<BigInt, _>(i64::from(only_if_missing))
            .execute(connection)?;
        }
        for (chat, count, at) in history.unread {
            Self::set_unread(connection, &chat, count, at)?;
        }
        for chat in history.chats {
            Self::upsert_chat(connection, &chat.id, &chat.title, chat.timestamp)?;
            if let Some(archived) = chat.archived {
                diesel::sql_query(
                    "INSERT INTO whatsaqq_chat_archive VALUES (?, ?, ?)
                     ON CONFLICT (chat) DO UPDATE SET archived = excluded.archived, changed_at = excluded.changed_at
                     WHERE excluded.changed_at >= changed_at",
                )
                .bind::<Text, _>(&chat.id)
                .bind::<BigInt, _>(i64::from(archived))
                .bind::<BigInt, _>(chat.archive_changed_at)
                .execute(connection)?;
            }
        }
        for edit in history.edits {
            Self::write_edit(connection, &edit)?;
        }
        for message in history.messages {
            if message.edited_at > 0 {
                Self::write_edit(
                    connection,
                    &MessageEdit {
                        chat: message.chat.clone(),
                        id: message.id.clone(),
                        outgoing: message.outgoing,
                        author: message.author.clone(),
                        text: message.text.clone(),
                        timestamp_ms: message.edited_at,
                    },
                )?;
            }
            Self::upsert_chat(connection, &message.chat, "", message.timestamp)?;
            if message.outgoing && message.delivery > 0 {
                Self::upsert_delivery(connection, &message.chat, &message.id, message.delivery)?;
            }
            let payload = Zeroizing::new(serde_json::to_vec(&message)?);
            let author = if message.outgoing {
                ""
            } else {
                &message.author
            };
            let preview: String = message.text.chars().take(160).collect();
            let inserted = diesel::sql_query(
                "INSERT INTO whatsaqq_messages (chat, id, author, outgoing, timestamp, preview, payload)
                 SELECT ?, ?, ?, ?, ?, ?, ?
                 WHERE NOT EXISTS (
                     SELECT 1 FROM whatsaqq_removed_messages WHERE chat = ? AND id = ? AND outgoing = ? AND author = ?
                 )
                 ON CONFLICT (chat, id, outgoing, author) DO NOTHING",
            )
            .bind::<Text, _>(&message.chat)
            .bind::<Text, _>(&message.id)
            .bind::<Text, _>(author)
            .bind::<BigInt, _>(i64::from(message.outgoing))
            .bind::<BigInt, _>(message.timestamp)
            .bind::<Text, _>(&preview)
            .bind::<Binary, _>(payload.as_slice())
            .bind::<Text, _>(&message.chat)
            .bind::<Text, _>(&message.id)
            .bind::<BigInt, _>(i64::from(message.outgoing))
            .bind::<Text, _>(author)
            .execute(connection)?;
            if inserted == 0
                && let Some(location) = &message.location
            {
                // Re-import can restore coordinates that older clients saved as a text label.
                let encoded = Zeroizing::new(serde_json::to_string(location)?);
                diesel::sql_query(
                    "UPDATE whatsaqq_messages
                       SET payload = CAST(json_set(CAST(payload AS TEXT), '$.location', json(?)) AS BLOB)
                     WHERE chat = ? AND id = ? AND outgoing = ? AND author = ?
                       AND (json_type(CAST(payload AS TEXT), '$.location') IS NULL
                            OR json_type(CAST(payload AS TEXT), '$.location') = 'null'
                            OR (? = 1 AND COALESCE(json_extract(CAST(payload AS TEXT), '$.location.thumbnail'), '') = ''))",
                )
                .bind::<Text, _>(encoded.as_str())
                .bind::<Text, _>(&message.chat).bind::<Text, _>(&message.id)
                .bind::<BigInt, _>(i64::from(message.outgoing)).bind::<Text, _>(author)
                .bind::<BigInt, _>(i64::from(!location.thumbnail.is_empty()))
                .execute(connection)?;
            }
            if inserted == 0 && (!message.contacts.is_empty() || message.poll.is_some()) {
                let metadata = if let Some(poll) = &message.poll {
                    serde_json::json!({ "poll": poll })
                } else {
                    serde_json::json!({ "contacts": message.contacts })
                };
                let encoded = Zeroizing::new(metadata.to_string());
                diesel::sql_query(
                    "UPDATE whatsaqq_messages SET payload = CAST(json_patch(CAST(payload AS TEXT), ?) AS BLOB)
                     WHERE chat = ? AND id = ? AND outgoing = ? AND author = ?",
                )
                .bind::<Text, _>(encoded.as_str())
                .bind::<Text, _>(&message.chat).bind::<Text, _>(&message.id)
                .bind::<BigInt, _>(i64::from(message.outgoing)).bind::<Text, _>(author)
                .execute(connection)?;
            }
            if let Some(image) = &message.image {
                let encoded = Zeroizing::new(image.encode_to_vec());
                diesel::sql_query(
                    "INSERT INTO whatsaqq_images (chat, id, outgoing, author, payload, path)
                     SELECT ?, ?, ?, ?, ?, ? WHERE EXISTS (
                         SELECT 1 FROM whatsaqq_messages WHERE chat = ? AND id = ? AND outgoing = ? AND author = ?
                     )
                     ON CONFLICT(chat, id, outgoing, author) DO UPDATE SET
                       payload = excluded.payload, path = COALESCE(NULLIF(excluded.path, ''), whatsaqq_images.path)",
                )
                .bind::<Text, _>(&message.chat).bind::<Text, _>(&message.id)
                .bind::<BigInt, _>(i64::from(message.outgoing)).bind::<Text, _>(author)
                .bind::<Binary, _>(encoded.as_slice())
                .bind::<Text, _>(&message.image_path)
                .bind::<Text, _>(&message.chat).bind::<Text, _>(&message.id)
                .bind::<BigInt, _>(i64::from(message.outgoing)).bind::<Text, _>(author)
                .execute(connection)?;
            }
            if let Some(video) = &message.video {
                let encoded = Zeroizing::new(video.encode_to_vec());
                diesel::sql_query(
                    "INSERT INTO whatsaqq_videos (chat, id, outgoing, author, payload, seconds, path)
                     SELECT ?, ?, ?, ?, ?, ?, ? WHERE EXISTS (
                         SELECT 1 FROM whatsaqq_messages WHERE chat = ? AND id = ? AND outgoing = ? AND author = ?
                     )
                     ON CONFLICT(chat, id, outgoing, author) DO UPDATE SET
                       payload = excluded.payload, seconds = MAX(seconds, excluded.seconds),
                       path = COALESCE(NULLIF(excluded.path, ''), whatsaqq_videos.path)",
                )
                .bind::<Text, _>(&message.chat).bind::<Text, _>(&message.id)
                .bind::<BigInt, _>(i64::from(message.outgoing)).bind::<Text, _>(author)
                .bind::<Binary, _>(encoded.as_slice())
                .bind::<BigInt, _>(i64::from(video.seconds.unwrap_or_default()))
                .bind::<Text, _>(&message.video_path)
                .bind::<Text, _>(&message.chat).bind::<Text, _>(&message.id)
                .bind::<BigInt, _>(i64::from(message.outgoing)).bind::<Text, _>(author)
                .execute(connection)?;
            }
            if inserted > 0 && history.count_new_incoming && !message.outgoing {
                let updated = diesel::sql_query(
                    "INSERT INTO whatsaqq_unread VALUES (?, 1, ?)
                     ON CONFLICT (chat) DO UPDATE SET count = count + 1, changed_at = excluded.changed_at
                     WHERE excluded.changed_at >= changed_at",
                )
                .bind::<Text, _>(&message.chat)
                .bind::<BigInt, _>(message.timestamp)
                .execute(connection)?;
                if updated > 0 {
                    incoming.push((message.chat, message.timestamp));
                }
            }
        }
        Ok(incoming)
    }

    pub(super) fn delivery(
        &mut self,
        chats: &[String],
        ids: &[String],
        stage: i64,
    ) -> QueryResult<()> {
        self.connection.transaction(|connection| {
            for chat in chats {
                for id in ids {
                    Self::upsert_delivery(connection, chat, id, stage)?;
                }
            }
            Ok(())
        })
    }

    fn upsert_delivery(
        connection: &mut SqliteConnection,
        chat: &str,
        id: &str,
        stage: i64,
    ) -> QueryResult<usize> {
        diesel::sql_query(
            "INSERT INTO whatsaqq_delivery (chat, id, stage) VALUES (?, ?, ?)
             ON CONFLICT (chat, id) DO UPDATE SET stage = MAX(stage, excluded.stage)",
        )
        .bind::<Text, _>(chat)
        .bind::<Text, _>(id)
        .bind::<BigInt, _>(stage)
        .execute(connection)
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

    pub(super) fn group(&mut self, id: &str) -> Result<Option<GroupInfo>, ArchiveError> {
        let row: Option<CacheRow> =
            diesel::sql_query("SELECT payload FROM whatsaqq_group_profiles WHERE chat = ?")
                .bind::<Text, _>(id)
                .get_result(&mut self.connection)
                .optional()?;
        let Some(row) = row else {
            return Ok(None);
        };
        let mut group: GroupInfo = serde_json::from_slice(&Zeroizing::new(row.payload))?;
        for member in &mut group.members {
            if let Some(name) = self.contact_name(&member.id)? {
                member.name = name;
            }
        }
        Ok(Some(group))
    }

    pub(super) fn contact_name(&mut self, id: &str) -> QueryResult<Option<String>> {
        #[derive(diesel::QueryableByName)]
        struct Name {
            #[diesel(sql_type = Text)]
            name: String,
        }
        Ok(diesel::sql_query(
            "SELECT name FROM whatsaqq_contacts
                 WHERE name <> '' AND id IN (
                    SELECT ? UNION SELECT lid FROM whatsaqq_contact_addresses WHERE phone = ?
                    UNION SELECT phone FROM whatsaqq_contact_addresses WHERE lid = ?
                 ) ORDER BY saved DESC, id = ? DESC LIMIT 1",
        )
        .bind::<Text, _>(id)
        .bind::<Text, _>(id)
        .bind::<Text, _>(id)
        .bind::<Text, _>(id)
        .get_result::<Name>(&mut self.connection)
        .optional()?
        .map(|row| row.name))
    }

    pub(super) fn chats(&mut self) -> Result<Vec<ChatSummary>, ArchiveError> {
        Ok(diesel::sql_query(
            "SELECT c.id,
                COALESCE(
                  CASE WHEN n.saved = 1 THEN NULLIF(n.name, '') END,
                  CASE WHEN alt.saved = 1 THEN NULLIF(alt.name, '') END,
                  NULLIF(n.name, ''), NULLIF(alt.name, ''), c.title
                ) AS title, c.timestamp,
                COALESCE(SUBSTR(e.body, 1, 160), m.preview, '') AS preview, COALESCE(m.outgoing, 0) AS preview_outgoing,
                COALESCE(d.stage, 0) AS preview_delivery, COALESCE(a.archived, 0) AS archived,
                COALESCE(u.count, 0) AS unread FROM whatsaqq_conversations c
             LEFT JOIN whatsaqq_messages m ON m.rowid = (
                 SELECT last.rowid FROM whatsaqq_messages last WHERE last.chat = c.id
                 ORDER BY last.timestamp DESC, last.id DESC, last.outgoing DESC, last.author DESC LIMIT 1
             )
             LEFT JOIN whatsaqq_message_edits e ON e.chat = c.id AND e.id = m.id
                 AND e.outgoing = m.outgoing AND e.author = m.author
             LEFT JOIN whatsaqq_delivery d ON d.chat = c.id AND d.id = m.id AND m.outgoing = 1
             LEFT JOIN whatsaqq_unread u ON u.chat = c.id
             LEFT JOIN whatsaqq_chat_archive a ON a.chat = c.id
             LEFT JOIN whatsaqq_contacts n ON n.id = c.id
             LEFT JOIN whatsaqq_contact_addresses pn ON pn.phone = c.id
             LEFT JOIN whatsaqq_contact_addresses lid ON lid.lid = c.id
             LEFT JOIN whatsaqq_contacts alt ON alt.id = COALESCE(pn.lid, lid.phone)
             ORDER BY c.timestamp DESC, c.id",
        )
        .load(&mut self.connection)?)
    }

    fn set_unread(
        connection: &mut SqliteConnection,
        chat: &str,
        count: i64,
        at: i64,
    ) -> QueryResult<()> {
        diesel::sql_query(
            "INSERT INTO whatsaqq_unread VALUES (?, ?, ?)
             ON CONFLICT (chat) DO UPDATE SET count = excluded.count, changed_at = excluded.changed_at
             WHERE excluded.changed_at >= changed_at",
        )
        .bind::<Text, _>(chat)
        .bind::<BigInt, _>(count)
        .bind::<BigInt, _>(at)
        .execute(connection)?;
        Ok(())
    }

    pub(super) fn read_chat_locally(&mut self, chat: &str) -> QueryResult<()> {
        if !chat.is_empty() {
            Self::set_unread(&mut self.connection, chat, 0, super::now())?;
        }
        Ok(())
    }

    pub(super) fn read_through(&mut self, chats: &[String], ids: &[String]) -> QueryResult<()> {
        self.connection.transaction(|connection| {
            for chat in chats {
                for id in ids {
                    diesel::sql_query(
                        "UPDATE whatsaqq_unread AS unread
                         SET count = MIN(count, (
                             SELECT COUNT(*) FROM whatsaqq_messages newer
                             JOIN whatsaqq_messages anchor ON anchor.chat = unread.chat
                                 AND anchor.id = ? AND anchor.outgoing = 0
                             WHERE newer.chat = unread.chat AND newer.outgoing = 0
                                 AND (newer.timestamp, newer.id) > (anchor.timestamp, anchor.id)
                         ))
                         WHERE unread.chat = ? AND EXISTS (
                             SELECT 1 FROM whatsaqq_messages anchor
                             WHERE anchor.chat = unread.chat AND anchor.id = ? AND anchor.outgoing = 0
                         )",
                    )
                    .bind::<Text, _>(id)
                    .bind::<Text, _>(chat)
                    .bind::<Text, _>(id)
                    .execute(connection)?;
                }
            }
            Ok(())
        })
    }

    pub(super) fn file_call(&mut self, call: &Call) -> Result<(), ArchiveError> {
        Self::write_call(&mut self.connection, call)
    }

    fn write_call(connection: &mut SqliteConnection, call: &Call) -> Result<(), ArchiveError> {
        let payload = Zeroizing::new(serde_json::to_vec(call)?);
        diesel::sql_query(
            "INSERT INTO whatsaqq_calls VALUES (?, ?, ?) ON CONFLICT(id) DO UPDATE SET
             timestamp = excluded.timestamp, payload = excluded.payload",
        )
        .bind::<Text, _>(&call.id)
        .bind::<BigInt, _>(call.timestamp)
        .bind::<Binary, _>(payload.as_slice())
        .execute(connection)?;
        Ok(())
    }

    pub(super) fn calls(&mut self) -> Result<Vec<Call>, ArchiveError> {
        let rows: Vec<CacheRow> =
            diesel::sql_query("SELECT payload FROM whatsaqq_calls ORDER BY timestamp DESC, id")
                .load(&mut self.connection)?;
        let calls: Vec<Call> = rows
            .into_iter()
            .map(|row| serde_json::from_slice(&Zeroizing::new(row.payload)))
            .collect::<Result<_, _>>()?;
        let records: std::collections::BTreeSet<_> = calls
            .iter()
            .filter(|call| !call.id.starts_with("chat:"))
            .map(|call| (call.chat.clone(), call.timestamp, call.video))
            .collect();
        Ok(calls
            .into_iter()
            .filter(|call| {
                !call.id.starts_with("chat:")
                    || !records.contains(&(call.chat.clone(), call.timestamp, call.video))
            })
            .collect())
    }

    pub(super) fn first_message(&mut self, chat: &str) -> Result<Option<Message>, ArchiveError> {
        let row: Option<CacheRow> = diesel::sql_query(
            "SELECT payload FROM whatsaqq_messages WHERE chat = ?
             ORDER BY timestamp, id, outgoing, author LIMIT 1",
        )
        .bind::<Text, _>(chat)
        .get_result(&mut self.connection)
        .optional()?;
        row.map(|row| serde_json::from_slice(&Zeroizing::new(row.payload)))
            .transpose()
            .map_err(Into::into)
    }

    fn write_edit(connection: &mut SqliteConnection, edit: &MessageEdit) -> QueryResult<()> {
        diesel::sql_query(
            "INSERT INTO whatsaqq_message_edits VALUES (?, ?, ?, ?, ?, ?)
             ON CONFLICT (chat, id, outgoing, author) DO UPDATE
             SET body = excluded.body, edited_at = excluded.edited_at
             WHERE excluded.edited_at >= edited_at",
        )
        .bind::<Text, _>(&edit.chat)
        .bind::<Text, _>(&edit.id)
        .bind::<BigInt, _>(i64::from(edit.outgoing))
        .bind::<Text, _>(if edit.outgoing { "" } else { &edit.author })
        .bind::<Text, _>(&edit.text)
        .bind::<BigInt, _>(edit.timestamp_ms)
        .execute(connection)?;
        Ok(())
    }

    pub(super) fn remove_message(&mut self, message: &Message) -> QueryResult<()> {
        let author = if message.outgoing {
            ""
        } else {
            &message.author
        };
        self.connection.transaction(|connection| {
            diesel::sql_query("INSERT OR IGNORE INTO whatsaqq_removed_messages VALUES (?, ?, ?, ?)")
                .bind::<Text, _>(&message.chat)
                .bind::<Text, _>(&message.id)
                .bind::<BigInt, _>(i64::from(message.outgoing))
                .bind::<Text, _>(author)
                .execute(connection)?;
            diesel::sql_query("DELETE FROM whatsaqq_messages WHERE chat = ? AND id = ? AND outgoing = ? AND author = ?")
                .bind::<Text, _>(&message.chat)
                .bind::<Text, _>(&message.id)
                .bind::<BigInt, _>(i64::from(message.outgoing))
                .bind::<Text, _>(author)
                .execute(connection)?;
            diesel::sql_query("DELETE FROM whatsaqq_images WHERE chat = ? AND id = ? AND outgoing = ? AND author = ?")
                .bind::<Text, _>(&message.chat)
                .bind::<Text, _>(&message.id)
                .bind::<BigInt, _>(i64::from(message.outgoing))
                .bind::<Text, _>(author)
                .execute(connection)?;
            diesel::sql_query("DELETE FROM whatsaqq_videos WHERE chat = ? AND id = ? AND outgoing = ? AND author = ?")
                .bind::<Text, _>(&message.chat)
                .bind::<Text, _>(&message.id)
                .bind::<BigInt, _>(i64::from(message.outgoing))
                .bind::<Text, _>(author)
                .execute(connection)?;
            Ok(())
        })
    }

    pub(super) fn save_reaction(&mut self, message: &Message, emoji: &str) -> QueryResult<()> {
        diesel::sql_query(
            "INSERT INTO whatsaqq_own_reactions VALUES (?, ?, ?, ?, ?)
             ON CONFLICT (chat, id, outgoing, author) DO UPDATE SET emoji = excluded.emoji",
        )
        .bind::<Text, _>(&message.chat)
        .bind::<Text, _>(&message.id)
        .bind::<BigInt, _>(i64::from(message.outgoing))
        .bind::<Text, _>(if message.outgoing {
            ""
        } else {
            &message.author
        })
        .bind::<Text, _>(emoji)
        .execute(&mut self.connection)?;
        Ok(())
    }

    pub(super) fn message_for_reply(
        &mut self,
        chat: &str,
        id: &str,
        author: &str,
        outgoing: bool,
    ) -> Result<Option<Message>, ArchiveError> {
        #[derive(diesel::QueryableByName)]
        struct OriginalRow {
            #[diesel(sql_type = Binary)]
            payload: Vec<u8>,
            #[diesel(sql_type = Text)]
            edited_text: String,
            #[diesel(sql_type = BigInt)]
            edited_at: i64,
        }
        let row: Option<OriginalRow> = diesel::sql_query(
            "SELECT m.payload, COALESCE(e.body, '') AS edited_text, COALESCE(e.edited_at, 0) AS edited_at
             FROM whatsaqq_messages m LEFT JOIN whatsaqq_message_edits e
               ON e.chat = m.chat AND e.id = m.id AND e.outgoing = m.outgoing AND e.author = m.author
             WHERE m.chat = ? AND m.id = ? AND m.outgoing = ? AND m.author = ?",
        )
        .bind::<Text, _>(chat).bind::<Text, _>(id).bind::<BigInt, _>(i64::from(outgoing))
        .bind::<Text, _>(if outgoing { "" } else { author })
        .get_result(&mut self.connection).optional()?;
        row.map(|row| {
            let mut message: Message = serde_json::from_slice(&Zeroizing::new(row.payload))?;
            if row.edited_at > 0 {
                message.text = row.edited_text;
                message.edited_at = row.edited_at;
            }
            Ok::<_, serde_json::Error>(message)
        })
        .transpose()
        .map_err(Into::into)
    }

    fn shell_value<T: serde::de::DeserializeOwned + Default>(
        &mut self,
        key: &str,
    ) -> Result<T, ArchiveError> {
        let row: Option<CacheRow> =
            diesel::sql_query("SELECT payload FROM whatsaqq_shell WHERE key = ?")
                .bind::<Text, _>(key)
                .get_result(&mut self.connection)
                .optional()?;
        match row {
            Some(row) => Ok(serde_json::from_slice(&Zeroizing::new(row.payload))?),
            None => Ok(T::default()),
        }
    }

    pub(super) fn set_shell_value(
        &mut self,
        key: &str,
        value: &impl serde::Serialize,
    ) -> Result<(), ArchiveError> {
        let payload = Zeroizing::new(serde_json::to_vec(value)?);
        diesel::sql_query("INSERT INTO whatsaqq_shell VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET payload = excluded.payload")
            .bind::<Text,_>(key).bind::<Binary,_>(payload.as_slice()).execute(&mut self.connection)?;
        Ok(())
    }

    pub(super) fn favorites(&mut self) -> Result<Vec<String>, ArchiveError> {
        self.shell_value("favorites")
    }

    pub(super) fn chat_lists(&mut self) -> Result<Vec<ChatList>, ArchiveError> {
        self.shell_value("lists")
    }

    pub(super) fn recover_message_names(&mut self) -> Result<usize, ArchiveError> {
        if self.shell_value::<bool>("message-names-v1")? {
            return Ok(0);
        }
        let added = diesel::sql_query(
            "WITH known_names AS (
               SELECT
                 CASE WHEN instr(author, ':') > 0 THEN
                   substr(author, 1, instr(author, ':') - 1) || substr(author, instr(author, '@'))
                   ELSE author END AS id,
                 TRIM(json_extract(CAST(payload AS TEXT), '$.sender'), ' ~～') AS name,
                 timestamp, m.id AS message_id
               FROM whatsaqq_messages m
               WHERE outgoing = 0 AND (author LIKE '%@s.whatsapp.net' OR author LIKE '%@lid')
             ), latest_names AS (
               SELECT k.id, k.name, ROW_NUMBER() OVER (
                 PARTITION BY k.id ORDER BY k.timestamp DESC, k.message_id DESC) AS recent
               FROM known_names k
               WHERE k.name <> '' AND NOT EXISTS (SELECT 1 FROM whatsaqq_contacts c WHERE c.id = k.id)
             )
             INSERT OR IGNORE INTO whatsaqq_contacts (id, name, saved)
             SELECT id, name, 0 FROM latest_names WHERE recent = 1",
        )
        .execute(&mut self.connection)?;
        self.set_shell_value("message-names-v1", &true)?;
        Ok(added)
    }

    pub(super) fn contact_names_recovered(&mut self) -> Result<bool, ArchiveError> {
        self.shell_value("contact-names-v1")
    }

    pub(super) fn contact_addresses(&mut self) -> QueryResult<Vec<String>> {
        #[derive(diesel::QueryableByName)]
        struct Address {
            #[diesel(sql_type = Text)]
            id: String,
        }
        let addresses: Vec<Address> = diesel::sql_query(
            "SELECT id FROM whatsaqq_conversations UNION SELECT id FROM whatsaqq_contacts",
        )
        .load(&mut self.connection)?;
        Ok(addresses.into_iter().map(|item| item.id).collect())
    }

    pub(super) fn saved_contacts(&mut self) -> QueryResult<Vec<super::shell::DirectoryEntry>> {
        #[derive(diesel::QueryableByName)]
        struct Contact {
            #[diesel(sql_type = Text)]
            id: String,
            #[diesel(sql_type = Text)]
            name: String,
        }
        let contacts: Vec<Contact> = diesel::sql_query(
            "SELECT id, name FROM whatsaqq_contacts WHERE saved = 1 ORDER BY name, id",
        )
        .load(&mut self.connection)?;
        Ok(contacts
            .into_iter()
            .filter(|item| item.id.ends_with("@s.whatsapp.net"))
            .map(|item| super::shell::DirectoryEntry {
                id: item.id,
                title: item.name,
                subtitle: String::new(),
            })
            .collect())
    }

    pub(super) fn image_for(
        &mut self,
        chat: &str,
        id: &str,
        outgoing: bool,
        author: &str,
    ) -> Option<(super::wa::message::ImageMessage, std::path::PathBuf)> {
        let row: CacheRow = diesel::sql_query(
            "SELECT i.payload FROM whatsaqq_images i
             JOIN whatsaqq_messages m ON m.chat = i.chat AND m.id = i.id
               AND m.outgoing = i.outgoing AND m.author = i.author
             WHERE i.chat = ? AND i.id = ? AND i.outgoing = ? AND i.author = ?",
        )
        .bind::<Text, _>(chat)
        .bind::<Text, _>(id)
        .bind::<BigInt, _>(i64::from(outgoing))
        .bind::<Text, _>(if outgoing { "" } else { author })
        .get_result(&mut self.connection)
        .ok()?;
        let data = Zeroizing::new(row.payload);
        let image = super::wa::message::ImageMessage::decode(&mut data.as_slice()).ok()?;
        let path = self.image_cache_path(&image, data.as_slice());
        Some((image, path))
    }

    pub(super) fn image_cache_path(
        &self,
        image: &super::wa::message::ImageMessage,
        fallback: &[u8],
    ) -> std::path::PathBuf {
        self.media_cache_path(image.file_sha256.as_deref().unwrap_or(fallback), "img")
    }

    fn media_cache_path(&self, material: &[u8], extension: &str) -> std::path::PathBuf {
        use sha2::{Digest, Sha256};
        let digest = Sha256::digest(material);
        let name: String = digest.iter().map(|byte| format!("{byte:02x}")).collect();
        self.image_dir.join(format!("{name}.{extension}"))
    }

    pub(super) fn set_image_path(
        &mut self,
        chat: &str,
        id: &str,
        outgoing: bool,
        author: &str,
        path: &str,
    ) -> QueryResult<usize> {
        diesel::sql_query("UPDATE whatsaqq_images SET path = ? WHERE chat = ? AND id = ? AND outgoing = ? AND author = ?")
            .bind::<Text, _>(path).bind::<Text, _>(chat).bind::<Text, _>(id)
            .bind::<BigInt, _>(i64::from(outgoing)).bind::<Text, _>(if outgoing { "" } else { author })
            .execute(&mut self.connection)
    }

    pub(super) fn video_for(
        &mut self,
        chat: &str,
        id: &str,
        outgoing: bool,
        author: &str,
    ) -> Option<(super::wa::message::VideoMessage, std::path::PathBuf)> {
        let row: CacheRow = diesel::sql_query(
            "SELECT v.payload FROM whatsaqq_videos v
             JOIN whatsaqq_messages m ON m.chat = v.chat AND m.id = v.id
               AND m.outgoing = v.outgoing AND m.author = v.author
             WHERE v.chat = ? AND v.id = ? AND v.outgoing = ? AND v.author = ?",
        )
        .bind::<Text, _>(chat)
        .bind::<Text, _>(id)
        .bind::<BigInt, _>(i64::from(outgoing))
        .bind::<Text, _>(if outgoing { "" } else { author })
        .get_result(&mut self.connection)
        .ok()?;
        let bytes = Zeroizing::new(row.payload);
        let video = super::wa::message::VideoMessage::decode(&mut bytes.as_slice()).ok()?;
        let path = self.video_cache_path(&video);
        Some((video, path))
    }

    pub(super) fn media_directory(&self) -> &Path {
        &self.image_dir
    }

    pub(super) fn video_cache_path(
        &self,
        video: &super::wa::message::VideoMessage,
    ) -> std::path::PathBuf {
        if let Some(hash) = video.file_sha256.as_deref() {
            return self.media_cache_path(hash, "mp4");
        }
        let raw = Zeroizing::new(video.encode_to_vec());
        self.media_cache_path(raw.as_slice(), "mp4")
    }

    pub(super) fn set_video_asset(
        &mut self,
        chat: &str,
        id: &str,
        outgoing: bool,
        author: &str,
        path: &str,
        poster: bool,
    ) -> QueryResult<usize> {
        let sql = if poster {
            "UPDATE whatsaqq_videos SET poster = ? WHERE chat = ? AND id = ? AND outgoing = ? AND author = ?"
        } else {
            "UPDATE whatsaqq_videos SET path = ? WHERE chat = ? AND id = ? AND outgoing = ? AND author = ?"
        };
        diesel::sql_query(sql)
            .bind::<Text, _>(path)
            .bind::<Text, _>(chat)
            .bind::<Text, _>(id)
            .bind::<BigInt, _>(i64::from(outgoing))
            .bind::<Text, _>(if outgoing { "" } else { author })
            .execute(&mut self.connection)
    }

    pub(super) fn page(
        &mut self,
        chat: &str,
        limit: i64,
    ) -> Result<(Vec<Message>, bool), ArchiveError> {
        let rows: Vec<MessageRow> = diesel::sql_query(
            "SELECT m.payload, COALESCE(d.stage, 0) AS delivery,
               COALESCE(CASE WHEN n.saved = 1 THEN NULLIF(n.name, '') END,
                 CASE WHEN alt.saved = 1 THEN NULLIF(alt.name, '') END,
                 NULLIF(n.name, ''), NULLIF(alt.name, ''), '') AS sender_name,
               (SELECT COUNT(*) FROM whatsaqq_group_delivery g
                WHERE g.chat = m.chat AND g.id = m.id AND g.stage >= 2 AND m.outgoing = 1) AS group_delivered,
               (SELECT COUNT(*) FROM whatsaqq_group_delivery g
                WHERE g.chat = m.chat AND g.id = m.id AND g.stage >= 3 AND m.outgoing = 1) AS group_read,
               COALESCE(r.emoji, '') AS reaction,
               COALESCE(e.body, '') AS edited_text, COALESCE(e.edited_at, 0) AS edited_at,
               CASE WHEN i.id IS NOT NULL THEN 1 ELSE 0 END AS has_image, COALESCE(i.path, '') AS image_path,
               CASE WHEN v.id IS NOT NULL THEN 1 ELSE 0 END AS has_video, COALESCE(v.path, '') AS video_path,
               COALESCE(v.poster, '') AS video_poster, COALESCE(v.seconds, 0) AS video_seconds
             FROM whatsaqq_messages m
             LEFT JOIN whatsaqq_delivery d ON d.chat = m.chat AND d.id = m.id AND m.outgoing = 1
             LEFT JOIN whatsaqq_contacts n ON n.id = m.author
             LEFT JOIN whatsaqq_contact_addresses pn ON pn.phone = m.author
             LEFT JOIN whatsaqq_contact_addresses lid ON lid.lid = m.author
             LEFT JOIN whatsaqq_contacts alt ON alt.id = COALESCE(pn.lid, lid.phone)
             LEFT JOIN whatsaqq_own_reactions r ON r.chat = m.chat AND r.id = m.id
                 AND r.outgoing = m.outgoing AND r.author = m.author
             LEFT JOIN whatsaqq_message_edits e ON e.chat = m.chat AND e.id = m.id
                 AND e.outgoing = m.outgoing AND e.author = m.author
             LEFT JOIN whatsaqq_images i ON i.chat = m.chat AND i.id = m.id
                 AND i.outgoing = m.outgoing AND i.author = m.author
             LEFT JOIN whatsaqq_videos v ON v.chat = m.chat AND v.id = m.id
                 AND v.outgoing = m.outgoing AND v.author = m.author
             WHERE m.chat = ?
             ORDER BY m.timestamp DESC, m.id DESC, m.outgoing DESC, m.author DESC LIMIT ?",
        )
        .bind::<Text, _>(chat)
        .bind::<BigInt, _>(limit.saturating_add(1))
        .load(&mut self.connection)?;
        let more = rows.len() as u64 > limit as u64;
        let items = rows
            .into_iter()
            .take(limit as usize)
            .rev()
            .map(|row| {
                let mut message: Message = serde_json::from_slice(&Zeroizing::new(row.payload))?;
                message.delivery = message.delivery.max(row.delivery);
                message.has_image = row.has_image != 0;
                message.image_path = row.image_path;
                message.has_video = row.has_video != 0;
                message.video_path = row.video_path;
                message.video_poster = row.video_poster;
                message.video_seconds = row.video_seconds;
                message.group_delivered = row.group_delivered;
                message.group_read = row.group_read;
                message.reaction = row.reaction;
                if row.edited_at > 0 {
                    message.text = row.edited_text;
                    message.edited_at = row.edited_at;
                }
                if !row.sender_name.is_empty() {
                    message.sender = row.sender_name;
                }
                Ok::<_, serde_json::Error>(message)
            })
            .collect::<Result<_, _>>()?;
        Ok((items, more))
    }

    pub(super) fn retain_before_pairing(
        &mut self,
        directory: &Path,
        pragma: &str,
    ) -> Result<(), ArchiveError> {
        let original = self.counts()?;
        if original == (0, 0) {
            return Ok(());
        }

        let nonce = SystemTime::now().duration_since(UNIX_EPOCH)?.as_nanos();
        let pending = directory.join(format!("retained-history-{nonce}.pending"));
        let retained = directory.join(format!("retained-history-{nonce}.db"));
        let key = pragma
            .strip_prefix("PRAGMA key = \"")
            .and_then(|value| value.strip_suffix('"'))
            .ok_or("missing archive encryption key")?;
        let pending_path = pending.to_str().ok_or("invalid archive backup path")?;
        std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&pending)?;
        let result = (|| -> Result<(), ArchiveError> {
            diesel::sql_query("ATTACH DATABASE ? AS retained KEY ?")
                .bind::<Text, _>(pending_path)
                .bind::<Text, _>(key)
                .execute(&mut self.connection)?;
            let export = diesel::sql_query("SELECT sqlcipher_export('retained')")
                .execute(&mut self.connection);
            let detach = self.connection.batch_execute("DETACH DATABASE retained");
            export?;
            detach?;
            let mut backup = Self::open(pending_path, pragma)?;
            if backup.counts()? != original {
                return Err("retained history verification failed".into());
            }
            drop(backup);
            std::fs::File::open(&pending)?.sync_all()?;
            std::fs::rename(&pending, &retained)?;
            std::fs::File::open(directory)?.sync_all()?;
            Ok(())
        })();
        result?;
        self.clear()
    }

    fn counts(&mut self) -> QueryResult<(i64, i64)> {
        #[derive(diesel::QueryableByName)]
        struct Counts {
            #[diesel(sql_type = BigInt)]
            chats: i64,
            #[diesel(sql_type = BigInt)]
            messages: i64,
        }
        let counts: Counts = diesel::sql_query(
            "SELECT (SELECT COUNT(*) FROM whatsaqq_conversations) AS chats,
                    (SELECT COUNT(*) FROM whatsaqq_messages) +
                    (SELECT COUNT(*) FROM whatsaqq_calls) + (SELECT COUNT(*) FROM whatsaqq_shell) AS messages",
        )
        .get_result(&mut self.connection)?;
        Ok((counts.chats, counts.messages))
    }

    pub(super) fn clear(&mut self) -> Result<(), ArchiveError> {
        self.connection
            .transaction::<_, ArchiveError, _>(|connection| {
                connection.batch_execute(
                    "DELETE FROM whatsaqq_recent;
                 DELETE FROM whatsaqq_conversations;
                 DELETE FROM whatsaqq_messages;
                 DELETE FROM whatsaqq_delivery;
                 DELETE FROM whatsaqq_chat_archive;
                 DELETE FROM whatsaqq_group_delivery;
                 DELETE FROM whatsaqq_group_profiles;
                 DELETE FROM whatsaqq_unread;
                 DELETE FROM whatsaqq_calls;
                 DELETE FROM whatsaqq_shell;
                 DELETE FROM whatsaqq_contact_addresses;
                 DELETE FROM whatsaqq_contacts;
                 DELETE FROM whatsaqq_videos;
                 DELETE FROM whatsaqq_images;",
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
    fn structured_content_restores_old_labels_and_survives_reopening() {
        use crate::{chat_contacts, chat_location, chat_poll, wa};
        use whatsapp_rust::prelude::MessageField;

        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("session.db");
        let key = key_pragma(&[21; 32]);
        let mut archive = RecentArchive::open(path.to_str().unwrap(), &key).unwrap();
        let chat = "12025550100@s.whatsapp.net";
        let mut location = message(chat, 10);
        location.text = "[位置]".to_owned();
        let mut contact = message(chat, 11);
        contact.text = "[联系人]".to_owned();
        let mut poll = message(chat, 12);
        poll.text = "[投票]".to_owned();
        archive
            .store(CachedHistory {
                messages: vec![location.clone(), contact.clone(), poll.clone()],
                ..CachedHistory::default()
            })
            .unwrap();

        let mut payload = wa::Message::default();
        let mut point = wa::message::LocationMessage::default();
        point.degrees_latitude = Some(0.0);
        point.degrees_longitude = Some(-74.0);
        point.name = Some("Fixture".into());
        point.jpeg_thumbnail = Some(vec![0xff, 0xd8, 0xff, 0xd9]);
        payload.location_message = MessageField::some(point);
        location.location = chat_location(&payload);
        assert!(location.location.is_some());

        let mut payload = wa::Message::default();
        let mut card = wa::message::ContactMessage::default();
        card.vcard = Some("BEGIN:VCARD\r\nFN:Fixture Contact\r\nitem1.TEL;TYPE=CELL;waid=12025550177:+1 202 555 0177\r\nEND:VCARD".into());
        payload.contact_message = MessageField::some(card);
        contact.contacts = chat_contacts(&payload);

        let mut payload = wa::Message::default();
        let mut creation = wa::message::PollCreationMessage::default();
        creation.name = Some("Fixture question".into());
        creation.selectable_options_count = Some(1);
        let mut option = wa::message::poll_creation_message::Option::default();
        option.option_name = Some("Fixture choice".into());
        creation.options.push(option);
        payload.poll_creation_message_v5 = MessageField::some(creation);
        poll.poll = chat_poll(&payload);

        archive
            .store(CachedHistory {
                messages: vec![location, contact, poll],
                ..CachedHistory::default()
            })
            .unwrap();
        drop(archive);

        let mut archive = RecentArchive::open(path.to_str().unwrap(), &key).unwrap();
        let rows = archive.page(chat, 20).unwrap().0;
        assert_eq!(rows.len(), 3);
        let point = rows.iter().find_map(|row| row.location.as_ref()).unwrap();
        assert_eq!((point.latitude, point.longitude), (0.0, -74.0));
        assert_eq!(point.name, "Fixture");
        assert!(!point.thumbnail.is_empty());
        let contact = rows.iter().find_map(|row| row.contacts.first()).unwrap();
        assert_eq!(contact.name, "Fixture Contact");
        assert_eq!(contact.number, "12025550177");
        let poll = rows.iter().find_map(|row| row.poll.as_ref()).unwrap();
        assert_eq!(poll.title, "Fixture question");
        assert_eq!(poll.options, vec!["Fixture choice"]);
        assert!(!poll.multiple);
    }

    #[test]
    fn reimport_restores_image_descriptor_without_exporting_media_keys() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("session.db");
        let mut archive =
            RecentArchive::open(path.to_str().unwrap(), &key_pragma(&[42; 32])).unwrap();
        let chat = "12025550100@s.whatsapp.net";
        let mut original = message(chat, 1);
        original.author = chat.into();
        original.text = "[图片]".into();
        archive
            .store(CachedHistory {
                messages: vec![original.clone()],
                ..CachedHistory::default()
            })
            .unwrap();
        assert!(!archive.page(chat, 10).unwrap().0[0].has_image);
        original.image = Some(super::super::wa::message::ImageMessage::default());
        assert!(
            !serde_json::to_value(&original)
                .unwrap()
                .as_object()
                .unwrap()
                .contains_key("image")
        );
        archive
            .store(CachedHistory {
                messages: vec![original.clone()],
                ..CachedHistory::default()
            })
            .unwrap();
        assert!(archive.page(chat, 10).unwrap().0[0].has_image);
        assert!(archive.image_for(chat, &original.id, false, chat).is_some());
        assert!(archive.image_for(chat, &original.id, true, chat).is_none());

        let mut outgoing = message(chat, 2);
        outgoing.outgoing = true;
        outgoing.image = original.image;
        outgoing.image_path = "/fixture/attached-image.jpg".into();
        archive
            .store(CachedHistory {
                messages: vec![outgoing.clone()],
                ..CachedHistory::default()
            })
            .unwrap();
        let saved_path = outgoing.image_path.clone();
        outgoing.image_path.clear();
        archive
            .store(CachedHistory {
                messages: vec![outgoing.clone()],
                ..CachedHistory::default()
            })
            .unwrap();
        let messages = archive.page(chat, 10).unwrap().0;
        let cached = messages
            .iter()
            .find(|message| message.id == outgoing.id)
            .unwrap();
        assert_eq!(cached.image_path, saved_path);
        archive.remove_message(&outgoing).unwrap();
        assert!(archive.image_for(chat, &outgoing.id, true, chat).is_none());
    }

    #[test]
    fn video_reimport_keeps_media_private_and_preserves_the_cached_poster() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("session.db");
        let mut archive =
            RecentArchive::open(path.to_str().unwrap(), &key_pragma(&[26; 32])).unwrap();
        let chat = "12025550101@s.whatsapp.net";
        let mut original = message(chat, 1);
        original.author = chat.into();
        original.text = "[视频]".into();
        archive
            .store(CachedHistory {
                messages: vec![original.clone()],
                ..CachedHistory::default()
            })
            .unwrap();
        assert!(!archive.page(chat, 20).unwrap().0[0].has_video);
        let mut video = super::super::wa::message::VideoMessage::default();
        video.seconds = Some(17);
        video.media_key = Some(vec![9; 32]);
        original.video = Some(video);
        archive
            .store(CachedHistory {
                messages: vec![original.clone()],
                ..CachedHistory::default()
            })
            .unwrap();
        let (asset, path) = archive.video_for(chat, &original.id, false, chat).unwrap();
        assert_eq!(asset.media_key.unwrap(), vec![9; 32]);
        assert_eq!(path.extension().and_then(|ext| ext.to_str()), Some("mp4"));
        archive
            .set_video_asset(chat, &original.id, false, chat, "/fixture/poster.jpg", true)
            .unwrap();
        archive
            .store(CachedHistory {
                messages: vec![original.clone()],
                ..CachedHistory::default()
            })
            .unwrap();
        let page = archive.page(chat, 20).unwrap().0;
        assert!(page[0].has_video);
        assert_eq!(page[0].video_seconds, 17);
        assert_eq!(page[0].video_poster, "/fixture/poster.jpg");
        assert!(
            !serde_json::to_value(&original)
                .unwrap()
                .as_object()
                .unwrap()
                .contains_key("video")
        );
        archive.remove_message(&original).unwrap();
        assert!(archive.video_for(chat, &original.id, false, chat).is_none());
    }

    #[test]
    fn recovers_an_existing_group_senders_name_for_their_direct_chat() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("session.db");
        let mut archive =
            RecentArchive::open(path.to_str().unwrap(), &key_pragma(&[27; 32])).unwrap();
        let phone = "12025550101@s.whatsapp.net";
        let lid = "100000000001235@lid";
        let mut group_message = message("12345@g.us", 1);
        group_message.author = "100000000001235:8@lid".into();
        group_message.sender = "～Group sender".into();
        archive
            .store(CachedHistory {
                messages: vec![group_message, message(phone, 2)],
                addresses: vec![(phone.into(), lid.into())],
                ..CachedHistory::default()
            })
            .unwrap();
        assert_eq!(archive.recover_message_names().unwrap(), 1);
        assert_eq!(archive.recover_message_names().unwrap(), 0);
        assert_eq!(
            archive.contact_name(phone).unwrap().as_deref(),
            Some("Group sender")
        );
        assert_eq!(
            archive
                .chats()
                .unwrap()
                .into_iter()
                .find(|chat| chat.id == phone)
                .unwrap()
                .title,
            "Group sender"
        );
    }

    #[test]
    fn saved_name_resolves_across_a_later_phone_and_lid_mapping() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("session.db");
        let mut archive =
            RecentArchive::open(path.to_str().unwrap(), &key_pragma(&[27; 32])).unwrap();
        let phone = "12025550100@s.whatsapp.net";
        let lid = "100000000001234@lid";
        archive
            .store(CachedHistory {
                messages: vec![message(lid, 1)],
                names: vec![
                    ContactName {
                        id: lid.into(),
                        name: "～Fallback".into(),
                        saved: false,
                    },
                    ContactName {
                        id: phone.into(),
                        name: "Saved display name".into(),
                        saved: true,
                    },
                ],
                ..CachedHistory::default()
            })
            .unwrap();
        assert_eq!(archive.chats().unwrap()[0].title, "Fallback");
        archive
            .store(CachedHistory {
                addresses: vec![(phone.into(), lid.into())],
                ..CachedHistory::default()
            })
            .unwrap();
        assert_eq!(archive.chats().unwrap()[0].title, "Saved display name");
        assert_eq!(
            archive.contact_name(lid).unwrap().as_deref(),
            Some("Saved display name")
        );
    }

    #[test]
    fn restores_peer_name_and_keeps_message_actions_across_reopen() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("session.db");
        let path = path.to_str().unwrap();
        let key = key_pragma(&[42; 32]);
        let chat = "12025550100@s.whatsapp.net";
        let mut source = message(chat, 1);
        source.sender = "Fixture contact".into();
        source.author = chat.into();
        let mut archive = RecentArchive::open(path, &key).unwrap();
        archive
            .store(CachedHistory {
                messages: vec![source.clone()],
                ..CachedHistory::default()
            })
            .unwrap();
        archive.migrate().unwrap();
        assert_eq!(archive.chats().unwrap()[0].title, "Fixture contact");
        for (timestamp_ms, text) in [(3000, "Edited message"), (2000, "Older edit")] {
            archive
                .store(CachedHistory {
                    edits: vec![MessageEdit {
                        chat: chat.into(),
                        id: source.id.clone(),
                        outgoing: false,
                        author: chat.into(),
                        text: text.into(),
                        timestamp_ms,
                    }],
                    ..CachedHistory::default()
                })
                .unwrap();
        }
        archive.save_reaction(&source, "👍").unwrap();
        drop(archive);
        let mut archive = RecentArchive::open(path, &key).unwrap();
        let page = archive.page(chat, 10).unwrap().0;
        assert_eq!(page[0].reaction, "👍");
        assert_eq!(page[0].text, "Edited message");
        assert_eq!(page[0].edited_at, 3000);
        assert_eq!(archive.chats().unwrap()[0].preview, "Edited message");
        archive.remove_message(&source).unwrap();
        archive
            .store(CachedHistory {
                messages: vec![source],
                ..CachedHistory::default()
            })
            .unwrap();
        assert!(archive.page(chat, 10).unwrap().0.is_empty());
    }

    #[test]
    fn retains_names_archive_state_and_monotonic_receipts() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("session.db");
        let mut archive =
            RecentArchive::open(path.to_str().unwrap(), &key_pragma(&[42; 32])).unwrap();
        let group = "fixture-group@g.us";
        let member = "fixture-member@lid";
        let mut incoming = message(group, 1);
        incoming.author = member.to_owned();
        let mut outgoing = message(group, 2);
        outgoing.outgoing = true;
        outgoing.delivery = 1;
        let id = outgoing.id.clone();
        archive
            .delivery(&[group.to_owned()], std::slice::from_ref(&id), 3)
            .unwrap();
        archive
            .store(CachedHistory {
                messages: vec![incoming, outgoing],
                chats: vec![RecentChat {
                    id: group.to_owned(),
                    title: "Fixture group".to_owned(),
                    timestamp: 2,
                    archived: Some(true),
                    archive_changed_at: 10,
                }],
                names: vec![ContactName {
                    id: member.to_owned(),
                    name: "Saved name".to_owned(),
                    saved: true,
                }],
                groups: Vec::new(),
                calls: Vec::new(),
                edits: Vec::new(),
                unread: Vec::new(),
                count_new_incoming: false,
                addresses: Vec::new(),
                fallback_names: Vec::new(),
                group_delivery: vec![
                    GroupDelivery {
                        chat: group.to_owned(),
                        id: id.clone(),
                        member: member.to_owned(),
                        stage: 3,
                    },
                    GroupDelivery {
                        chat: group.to_owned(),
                        id: id.clone(),
                        member: member.to_owned(),
                        stage: 2,
                    },
                ],
            })
            .unwrap();
        archive.delivery(&[group.to_owned()], &[id], 1).unwrap();
        archive
            .store(CachedHistory {
                chats: vec![RecentChat {
                    id: group.to_owned(),
                    title: String::new(),
                    timestamp: 2,
                    archived: Some(false),
                    archive_changed_at: 0,
                }],
                names: vec![ContactName {
                    id: member.to_owned(),
                    name: "Push name".to_owned(),
                    saved: false,
                }],
                ..CachedHistory::default()
            })
            .unwrap();
        let summaries = archive.chats().unwrap();
        assert_eq!(summaries[0].archived, 1);
        assert_eq!(summaries[0].preview_outgoing, 1);
        assert_eq!(summaries[0].preview_delivery, 3);
        let (page, _) = archive.page(group, 10).unwrap();
        assert_eq!(page[0].sender, "Saved name");
        assert_eq!(page[0].delivery, 0);
        assert_eq!(page[1].delivery, 3);
        assert_eq!(page[1].group_read, 1);
        assert_eq!(page[1].group_delivered, 1);
    }

    #[test]
    fn unread_duplicates_and_shell_lists_survive_reopen() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("session.db");
        let key = key_pragma(&[42; 32]);
        let mut archive = RecentArchive::open(path.to_str().unwrap(), &key).unwrap();
        for (index, fresh) in [(1, true), (2, true), (2, false)] {
            let incoming = archive
                .store(CachedHistory {
                    messages: vec![message("fixture", index)],
                    count_new_incoming: true,
                    ..CachedHistory::default()
                })
                .unwrap();
            if fresh {
                assert_eq!(incoming, vec![("fixture".into(), index)]);
            } else {
                assert!(incoming.is_empty());
            }
        }
        let not_realtime = archive
            .store(CachedHistory {
                messages: vec![message("history", 1)],
                ..CachedHistory::default()
            })
            .unwrap();
        assert!(not_realtime.is_empty());
        assert_eq!(archive.chats().unwrap()[0].unread, 2);
        archive
            .read_through(&["fixture".into()], &["unknown".into()])
            .unwrap();
        assert_eq!(archive.chats().unwrap()[0].unread, 2);
        archive
            .read_through(&["fixture".into()], &["fixture-1".into()])
            .unwrap();
        assert_eq!(archive.chats().unwrap()[0].unread, 1);
        archive.read_chat_locally("fixture").unwrap();
        archive
            .store(CachedHistory {
                unread: vec![("fixture".to_owned(), 8, 1)],
                ..CachedHistory::default()
            })
            .unwrap();
        assert_eq!(archive.chats().unwrap()[0].unread, 0);
        archive
            .set_shell_value(
                "lists",
                &vec![ChatList {
                    name: "Fixture list".to_owned(),
                    chats: vec!["fixture".to_owned()],
                }],
            )
            .unwrap();
        let call = Call {
            id: "fixture-call".to_owned(),
            chat: "fixture".to_owned(),
            direction: "incoming".to_owned(),
            timestamp: 1,
            video: false,
            duration: 30,
        };
        archive.file_call(&call).unwrap();
        archive.file_call(&call).unwrap();
        drop(archive);
        let mut archive = RecentArchive::open(path.to_str().unwrap(), &key).unwrap();
        assert_eq!(archive.chat_lists().unwrap()[0].chats, ["fixture"]);
        assert_eq!(archive.calls().unwrap().len(), 1);
    }

    #[test]
    fn pairing_after_unlink_keeps_a_verified_encrypted_backup() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("session.db");
        let key = key_pragma(&[42; 32]);
        let mut archive = RecentArchive::open(path.to_str().unwrap(), &key).unwrap();
        archive
            .store(CachedHistory {
                messages: vec![message("retained-chat", 1)],
                ..CachedHistory::default()
            })
            .unwrap();
        archive.retain_before_pairing(dir.path(), &key).unwrap();
        assert!(archive.chats().unwrap().is_empty());
        let paths: Vec<_> = std::fs::read_dir(dir.path())
            .unwrap()
            .map(|item| item.unwrap().path())
            .filter(|item| {
                item.file_name()
                    .unwrap()
                    .to_string_lossy()
                    .starts_with("retained-history-")
            })
            .collect();
        assert_eq!(paths.len(), 1);
        assert!(RecentArchive::open(paths[0].to_str().unwrap(), &key_pragma(&[43; 32])).is_err());
        let mut backup = RecentArchive::open(paths[0].to_str().unwrap(), &key).unwrap();
        let (saved, _) = backup.page("retained-chat", 1).unwrap();
        assert_eq!(saved[0].text, "Fixture private text 1");
        archive.retain_before_pairing(dir.path(), &key).unwrap();
        assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 2);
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
