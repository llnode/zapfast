//! In-process companion session for the HarmonyOS application.

mod history;
mod recent;

use diesel::{RunQueryDsl, SqliteConnection};
use recent::{ArchiveHandle, CachedHistory, RecentArchive};
use serde::{Deserialize, Serialize};
use std::collections::VecDeque;
use std::ffi::{CStr, CString, c_char};
use std::fmt::Write;
use std::path::Path;
use std::sync::{Arc, Mutex, Once};
use std::time::{SystemTime, UNIX_EPOCH};
use tokio::sync::mpsc;
use whatsapp_rust::pair_code::PairCodeOptions;
use whatsapp_rust::prelude::{Bot, Event, EventKind, Jid, MessageExt, wa};
use whatsapp_rust::wacore::store::DevicePropsOverride;
use whatsapp_rust::wacore_binary::JidExt;
use whatsapp_rust_sqlite_storage::{SqliteDatabase, SqliteDatabaseConfig};
use zeroize::Zeroizing;

const MAX_CHATS: usize = 100;
const MAX_MESSAGES: usize = 250;
const MAX_TEXT_BYTES: usize = 16_384;
static CORE: Mutex<Core> = Mutex::new(Core::new());
static INSTALL_PANIC_HOOK: Once = Once::new();

#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Message {
    id: String,
    chat: String,
    sender: String,
    author: String,
    text: String,
    #[serde(default)]
    quote: String,
    outgoing: bool,
    timestamp: i64,
}

#[derive(Clone, Deserialize, Serialize)]
struct RecentChat {
    id: String,
    title: String,
    timestamp: i64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Snapshot {
    revision: u32,
    status: &'static str,
    qr: String,
    code: String,
    expires_at: i64,
    pairing_error: bool,
    sending: bool,
    send_failed: bool,
    local_ready: bool,
    history_write_failed: bool,
    messages: VecDeque<Message>,
    chats: VecDeque<RecentChat>,
}

struct Core {
    snapshot: Snapshot,
    sender: Option<mpsc::Sender<Command>>,
}

enum Command {
    Send { chat: String, text: String },
    Stop,
}

impl Core {
    const fn new() -> Self {
        Self {
            snapshot: Snapshot {
                revision: 1,
                status: "idle",
                qr: String::new(),
                code: String::new(),
                expires_at: 0,
                pairing_error: false,
                sending: false,
                send_failed: false,
                local_ready: false,
                history_write_failed: false,
                messages: VecDeque::new(),
                chats: VecDeque::new(),
            },
            sender: None,
        }
    }
}

impl Snapshot {
    fn set_status(&mut self, status: &'static str) {
        self.status = status;
        self.qr.clear();
        self.code.clear();
        self.expires_at = 0;
        self.pairing_error = false;
    }
}

fn quoted_text(message: &wa::Message) -> String {
    message
        .context_info()
        .and_then(|context| context.quoted_message.as_option())
        .and_then(MessageExt::text_content)
        .map(|text| text.chars().take(160).collect())
        .unwrap_or_default()
}

fn add_message(messages: &mut VecDeque<Message>, message: Message) {
    if messages.iter().any(|item| {
        item.id == message.id
            && item.chat == message.chat
            && item.outgoing == message.outgoing
            && (item.outgoing || item.author == message.author)
    }) {
        return;
    }
    let index = messages.partition_point(|item| item.timestamp <= message.timestamp);
    messages.insert(index, message);
    if messages.len() > MAX_MESSAGES {
        messages.pop_front();
    }
}

fn add_recent_chat(chats: &mut VecDeque<RecentChat>, mut chat: RecentChat) {
    if let Some(index) = chats.iter().position(|item| item.id == chat.id) {
        let previous = chats.remove(index).expect("recent chat still present");
        if chat.title.is_empty() {
            chat.title = previous.title;
        }
        chat.timestamp = chat.timestamp.max(previous.timestamp);
    }
    let index = chats.partition_point(|item| item.timestamp <= chat.timestamp);
    chats.insert(index, chat);
    if chats.len() > MAX_CHATS {
        chats.pop_front();
    }
}

fn update(change: impl FnOnce(&mut Snapshot)) {
    let mut core = CORE.lock().expect("session state");
    change(&mut core.snapshot);
    core.snapshot.revision = core.snapshot.revision.wrapping_add(1);
}

fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs() as i64
}

fn supported_chat(chat: &Jid) -> bool {
    chat.is_pn() || chat.is_lid() || chat.is_group()
}

#[derive(diesel::QueryableByName)]
struct CipherVersion {
    #[diesel(sql_type = diesel::sql_types::Text)]
    cipher_version: String,
}

fn key_pragma(key: &[u8; 32]) -> Zeroizing<String> {
    let mut pragma = Zeroizing::new(String::from("PRAGMA key = \"x'"));
    for byte in key {
        write!(&mut *pragma, "{byte:02x}").expect("writing to String is infallible");
    }
    pragma.push_str("'\"");
    pragma
}

fn unlock_cipher(
    connection: &mut SqliteConnection,
    pragma: &str,
) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
    diesel::sql_query(pragma).execute(connection)?;
    let version: CipherVersion =
        diesel::sql_query("PRAGMA cipher_version").get_result(connection)?;
    if version.cipher_version.is_empty() {
        return Err("SQLCipher is unavailable".into());
    }
    diesel::sql_query("SELECT count(*) FROM sqlite_master").execute(connection)?;
    Ok(())
}

fn encrypted_config(pragma: Zeroizing<String>) -> SqliteDatabaseConfig {
    SqliteDatabaseConfig::default()
        .with_connection_init(move |connection| unlock_cipher(connection, &pragma))
}

async fn record_history(
    archive: ArchiveHandle,
    change: impl FnOnce(&mut CachedHistory) + Send + 'static,
) {
    let _ = tokio::task::spawn_blocking(move || {
        let mut archive = archive.lock().expect("recent archive");
        let mut history = {
            let core = CORE.lock().expect("session state");
            if matches!(core.snapshot.status, "unlinked" | "stopping") {
                return;
            }
            CachedHistory::from(&core.snapshot)
        };
        change(&mut history);
        let failed = archive.store(&history).is_err();
        update(|snapshot| {
            if !matches!(snapshot.status, "unlinked" | "stopping") {
                history.publish(snapshot);
                snapshot.history_write_failed = failed;
            }
        });
    })
    .await;
}

async fn run(
    directory: &str,
    key: Zeroizing<[u8; 32]>,
    phone: String,
    mut commands: mpsc::Receiver<Command>,
) -> Result<(), &'static str> {
    let pragma = key_pragma(&key);
    let config = encrypted_config(pragma.clone());
    drop(key);
    let path = Path::new(directory).join("session.db");
    let database = SqliteDatabase::open(path.to_str().ok_or("storage_error")?, config)
        .await
        .map_err(|_| "storage_error")?;
    let saved_link = database
        .list_devices()
        .await
        .map_err(|_| "storage_error")?
        .iter()
        .any(|device| device.id == 1 && device.linked);
    let archive_path = path.to_str().ok_or("storage_error")?.to_owned();
    let (archive, cached) = tokio::task::spawn_blocking(move || {
        let mut archive = RecentArchive::open(&archive_path, &pragma).ok()?;
        let cached = if saved_link {
            archive.load().ok()?
        } else {
            archive.clear().ok()?;
            CachedHistory::default()
        };
        Some((Arc::new(Mutex::new(archive)), cached))
    })
    .await
    .map_err(|_| "storage_error")?
    .ok_or("storage_error")?;
    update(|snapshot| {
        cached.publish(snapshot);
        snapshot.local_ready = saved_link;
    });
    let lifecycle_archive = Arc::clone(&archive);
    let sync_archive = Arc::clone(&archive);
    let inbound_archive = Arc::clone(&archive);
    let mut builder = Bot::builder()
        .with_backend(database.store(1))
        .with_device_props(DevicePropsOverride::new().with_os("WhatsAqq (HarmonyOS)"))
        .on_event_for(
            &[
                EventKind::Connected,
                EventKind::Disconnected,
                EventKind::LoggedOut,
                EventKind::PairingQrCode,
                EventKind::PairingCode,
                EventKind::PairingCodeRefresh,
                EventKind::PairingCodeError,
                EventKind::PairingQrCodesExhausted,
            ],
            move |event, client| {
                let archive = Arc::clone(&lifecycle_archive);
                async move {
                    let logged_out = matches!(&*event, Event::LoggedOut(_));
                    update(|snapshot| {
                        if snapshot.status == "stopping" && !matches!(&*event, Event::LoggedOut(_))
                        {
                            return;
                        }
                        match &*event {
                            Event::Connected(_) if client.is_logged_in() => {
                                snapshot.set_status("online");
                                snapshot.local_ready = true;
                            }
                            Event::Disconnected(_)
                                if !client.is_logged_in() && snapshot.status != "unlinked" =>
                            {
                                snapshot.set_status("reconnecting");
                            }
                            Event::LoggedOut(_) => {
                                snapshot.set_status("unlinked");
                                snapshot.local_ready = false;
                                snapshot.messages.clear();
                                snapshot.chats.clear();
                            }
                            Event::PairingQrCode(qr) if !client.is_logged_in() => {
                                snapshot.status = "pairing";
                                snapshot.local_ready = false;
                                snapshot.qr.clone_from(&qr.code);
                            }
                            Event::PairingCode(code) if !client.is_logged_in() => {
                                snapshot.status = "pairing";
                                snapshot.code.clone_from(&code.code);
                                snapshot.expires_at = now() + code.timeout.as_secs() as i64;
                            }
                            Event::PairingCodeRefresh(_) if !client.is_logged_in() => {
                                snapshot.code.clear();
                                snapshot.expires_at = 0;
                            }
                            Event::PairingCodeError(_) if !client.is_logged_in() => {
                                snapshot.pairing_error = true
                            }
                            Event::PairingQrCodesExhausted(_) if !client.is_logged_in() => {
                                snapshot.qr.clear()
                            }
                            _ => {}
                        }
                    });
                    if logged_out {
                        let _ = tokio::task::spawn_blocking(move || {
                            let mut archive = archive.lock().expect("recent archive");
                            if archive.clear().is_err() {
                                update(|snapshot| snapshot.history_write_failed = true);
                            }
                        })
                        .await;
                    }
                }
            },
        )
        .on_event_for(&[EventKind::HistorySync], move |event, _| {
            let archive = Arc::clone(&sync_archive);
            async move {
                let Ok(Some(recent)) = tokio::task::spawn_blocking(move || match &*event {
                    Event::HistorySync(payload) => Some(history::RecentHistory::parse(payload)),
                    _ => None,
                })
                .await
                else {
                    return;
                };
                record_history(archive, move |history| recent.apply(history)).await;
            }
        })
        .on_message(move |ctx| {
            let archive = Arc::clone(&inbound_archive);
            async move {
                let source = &ctx.info.source;
                if ctx.info.is_status_stanza || !supported_chat(&source.chat) {
                    return;
                }
                let Some(text) = ctx.message.text_content() else {
                    return;
                };
                if text.len() > MAX_TEXT_BYTES {
                    return;
                }
                let message = Message {
                    id: ctx.info.id.to_string(),
                    chat: source.chat.to_string(),
                    sender: ctx.info.push_name.to_string(),
                    author: if source.chat.is_group() {
                        source.sender.to_string()
                    } else {
                        source.chat.to_string()
                    },
                    text: text.to_owned(),
                    quote: quoted_text(&ctx.message),
                    outgoing: source.is_from_me,
                    timestamp: ctx.info.timestamp.timestamp(),
                };
                record_history(archive, move |history| {
                    add_message(&mut history.messages, message)
                })
                .await;
            }
        });
    if !phone.is_empty() {
        builder = builder.with_pair_code(PairCodeOptions {
            phone_number: phone,
            show_push_notification: false,
            ..Default::default()
        });
    }

    let bot = builder.build().await.map_err(|_| "connection_error")?;
    let client = bot.client();
    let mut handle = bot.spawn();
    loop {
        tokio::select! {
            _ = &mut handle => break,
            command = commands.recv() => {
                let Some(Command::Send { chat: address, text }) = command else {
                    let report = handle.shutdown().await;
                    if report.shutdown.device.is_err() {
                        return Err("storage_error");
                    }
                    break;
                };
                let Ok(chat) = address.parse::<Jid>() else {
                    update(|snapshot| {
                        snapshot.sending = false;
                        snapshot.send_failed = true;
                    });
                    continue;
                };
                let result = client.send_text(chat, text.clone()).await;
                let failed = result.is_err();
                if let Ok(sent) = result {
                    record_history(Arc::clone(&archive), move |history| {
                        add_message(&mut history.messages, Message {
                            id: sent.message_id.to_string(),
                            chat: address,
                            sender: String::new(),
                            author: String::new(),
                            text,
                            quote: String::new(),
                            outgoing: true,
                            timestamp: now(),
                        });
                    }).await;
                }
                update(|snapshot| {
                    snapshot.sending = false;
                    snapshot.send_failed = failed;
                });
            }
        }
    }
    Ok(())
}

/// Start the session using strings and a 32-byte key owned by the synchronous native caller.
///
/// # Safety
/// Both strings must be readable NUL-terminated UTF-8. The key must point to 32 readable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn wa_start(
    directory: *const c_char,
    key: *const u8,
    phone: *const c_char,
) -> bool {
    if directory.is_null() || key.is_null() || phone.is_null() {
        return false;
    }
    // SAFETY: Node-API provides valid buffers for the duration of this call.
    let (Ok(directory), Ok(phone)) = (
        unsafe { CStr::from_ptr(directory) }.to_str(),
        unsafe { CStr::from_ptr(phone) }.to_str(),
    ) else {
        return false;
    };
    if !directory.starts_with('/')
        || (!phone.is_empty()
            && (!(7..=15).contains(&phone.len()) || !phone.bytes().all(|b| b.is_ascii_digit())))
    {
        return false;
    }
    let directory = directory.to_owned();
    let phone = phone.to_owned();
    // SAFETY: the caller has checked that the typed array has exactly 32 bytes.
    let key = Zeroizing::new(unsafe { *key.cast::<[u8; 32]>() });
    INSTALL_PANIC_HOOK.call_once(|| {
        fastframe_log::log_panics(
            Path::new(&directory).join("panic.log"),
            "WhatsAqq",
            env!("CARGO_PKG_VERSION"),
        );
    });
    let mut core = CORE.lock().expect("session state");
    if core.sender.is_some() {
        return false;
    }
    let (sender, receiver) = mpsc::channel(1);
    let worker = std::thread::Builder::new()
        .name("whatsaqq-session".into())
        .spawn(move || {
            let result = tokio::runtime::Builder::new_multi_thread()
                .worker_threads(2)
                .enable_all()
                .build()
                .map_err(|_| "connection_error")
                .and_then(|runtime| runtime.block_on(run(&directory, key, phone, receiver)));
            let mut core = CORE.lock().expect("session state");
            core.sender = None;
            if let Err(status) = result {
                core.snapshot.set_status(status);
            } else if core.snapshot.status != "unlinked" {
                core.snapshot.set_status("stopped");
            }
            core.snapshot.sending = false;
            core.snapshot.revision = core.snapshot.revision.wrapping_add(1);
        });
    if worker.is_err() {
        return false;
    }
    core.sender = Some(sender);
    core.snapshot.set_status("connecting");
    core.snapshot.send_failed = false;
    core.snapshot.revision = core.snapshot.revision.wrapping_add(1);
    true
}

/// Copy a user-initiated send into the session queue.
///
/// # Safety
/// Both strings must be readable NUL-terminated UTF-8.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn wa_send(chat: *const c_char, text: *const c_char) -> bool {
    if chat.is_null() || text.is_null() {
        return false;
    }
    // SAFETY: Node-API owns both buffers until this call returns.
    let (Ok(chat), Ok(text)) = (
        unsafe { CStr::from_ptr(chat) }.to_str(),
        unsafe { CStr::from_ptr(text) }.to_str(),
    ) else {
        return false;
    };
    let text = text.trim();
    if text.is_empty() || text.len() > MAX_TEXT_BYTES {
        return false;
    }
    let mut core = CORE.lock().expect("session state");
    if core.snapshot.status != "online"
        || core.snapshot.sending
        || !(core
            .snapshot
            .messages
            .iter()
            .any(|message| message.chat == chat)
            || core.snapshot.chats.iter().any(|entry| entry.id == chat))
    {
        return false;
    }
    let Some(sender) = &core.sender else {
        return false;
    };
    if sender
        .try_send(Command::Send {
            chat: chat.to_owned(),
            text: text.to_owned(),
        })
        .is_err()
    {
        return false;
    }
    core.snapshot.sending = true;
    core.snapshot.send_failed = false;
    core.snapshot.revision = core.snapshot.revision.wrapping_add(1);
    true
}

/// Cancel the current pairing attempt or close the connection.
#[unsafe(no_mangle)]
pub extern "C" fn wa_stop() -> bool {
    let mut core = CORE.lock().expect("session state");
    if core.snapshot.sending
        || !core
            .sender
            .as_ref()
            .is_some_and(|sender| sender.try_send(Command::Stop).is_ok())
    {
        return false;
    }
    core.snapshot.set_status("stopping");
    core.snapshot.revision = core.snapshot.revision.wrapping_add(1);
    true
}

/// Return a changed snapshot. The caller owns the string until `wa_free`.
#[unsafe(no_mangle)]
pub extern "C" fn wa_snapshot(revision: u32) -> *mut c_char {
    let state = CORE.lock().expect("session state");
    if state.snapshot.revision == revision {
        return std::ptr::null_mut();
    }
    serde_json::to_string(&state.snapshot)
        .ok()
        .and_then(|json| CString::new(json).ok())
        .map_or(std::ptr::null_mut(), CString::into_raw)
}

/// # Safety
/// `value` must be null or a live allocation returned by `wa_snapshot`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn wa_free(value: *mut c_char) {
    if !value.is_null() {
        // SAFETY: the native caller transfers back the allocation exactly once.
        drop(unsafe { CString::from_raw(value) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn snapshot_deduplicates_replayed_messages_by_author() {
        let mut state = Core::new().snapshot;
        for author in ["one", "one", "two"] {
            add_message(
                &mut state.messages,
                Message {
                    id: "same-stanza".to_owned(),
                    chat: "fixture-chat".to_owned(),
                    sender: "same name".to_owned(),
                    author: author.to_owned(),
                    text: "fixture".to_owned(),
                    quote: String::new(),
                    outgoing: false,
                    timestamp: 1,
                },
            );
        }
        assert_eq!(state.messages.len(), 2);
    }

    #[tokio::test]
    async fn session_database_reopens_with_its_key_and_has_an_encrypted_header() {
        let scratch = tempfile::tempdir().unwrap();
        let path = scratch.path().join("session.db");
        let key = [42; 32];
        let database =
            SqliteDatabase::open(path.to_str().unwrap(), encrypted_config(key_pragma(&key)))
                .await
                .unwrap();
        drop(database);
        let header = std::fs::read(&path).unwrap();
        assert!(header.len() >= 16);
        assert_ne!(&header[..16], b"SQLite format 3\0");
        SqliteDatabase::open(path.to_str().unwrap(), encrypted_config(key_pragma(&key)))
            .await
            .unwrap();
    }
}
