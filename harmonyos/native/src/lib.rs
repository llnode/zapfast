//! In-process companion session for the HarmonyOS application.

mod history;
mod recent;

use diesel::{RunQueryDsl, SqliteConnection};
use recent::{ArchiveHandle, CachedHistory, ChatSummary, RecentArchive};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use std::ffi::{CStr, CString, c_char};
use std::fmt::Write;
use std::path::Path;
use std::sync::{Arc, Mutex, Once};
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use tokio::sync::mpsc;
use whatsapp_rust::pair_code::PairCodeOptions;
use whatsapp_rust::prelude::{Bot, Event, EventKind, Jid, MessageExt, wa};
use whatsapp_rust::wacore::store::DevicePropsOverride;
use whatsapp_rust::wacore_binary::JidExt;
use whatsapp_rust_sqlite_storage::{SqliteDatabase, SqliteDatabaseConfig};
use zeroize::Zeroizing;

const PAGE_SIZE: i64 = 1000;
const SHORT_CHAT_PREFETCH: usize = 15;
const PHONE_BATCH: i32 = 50;
const MAX_TEXT_BYTES: usize = 16_384;
static CORE: Mutex<Core> = Mutex::new(Core::new());
static INSTALL_PANIC_HOOK: Once = Once::new();

#[derive(Clone, Default, Deserialize, Serialize)]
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
    messages: Vec<Message>,
    chats: Vec<ChatSummary>,
    view: String,
    more_local: bool,
    history_status: &'static str,
}

struct Core {
    snapshot: Snapshot,
    sender: Option<mpsc::Sender<Command>>,
    page_size: i64,
    pending_history: BTreeMap<String, String>,
    prefetched_chats: BTreeSet<String>,
}

enum Command {
    Send { chat: String, text: String },
    Load { chat: String, older: bool },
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
                messages: Vec::new(),
                chats: Vec::new(),
                view: String::new(),
                more_local: false,
                history_status: "idle",
            },
            sender: None,
            page_size: PAGE_SIZE,
            pending_history: BTreeMap::new(),
            prefetched_chats: BTreeSet::new(),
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

fn message_preview(message: &wa::Message) -> Option<String> {
    if message.is_ephemeral() || message.is_view_once() {
        return None;
    }
    if let Some(value) = message.text_content().filter(|text| !text.is_empty()) {
        return Some(value.to_owned());
    }
    let body = message.get_base_message();
    let label = if body.image_message.is_set() {
        "图片"
    } else if body.video_message.is_set() {
        "视频"
    } else if body.audio_message.is_set() {
        "语音"
    } else if body.document_message.is_set() {
        "文件"
    } else if body.sticker_message.is_set() {
        "贴纸"
    } else if body.contact_message.is_set() || body.contacts_array_message.is_set() {
        "联系人"
    } else if body.location_message.is_set() || body.live_location_message.is_set() {
        "位置"
    } else if body.poll_creation_message.is_set() {
        "投票"
    } else {
        return None;
    };
    Some(
        match message.get_caption().filter(|value| !value.is_empty()) {
            Some(caption) => format!("[{label}] {caption}"),
            None => format!("[{label}]"),
        },
    )
}

fn quoted_text(message: &wa::Message) -> String {
    message
        .context_info()
        .and_then(|context| context.quoted_message.as_option())
        .and_then(message_preview)
        .map(|text| text.chars().take(160).collect())
        .unwrap_or_default()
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

fn read_view(archive: &mut RecentArchive) -> Result<(), recent::ArchiveError> {
    let (chat, limit) = {
        let core = CORE.lock().expect("session state");
        (core.snapshot.view.clone(), core.page_size)
    };
    let (items, more) = archive.page(&chat, limit)?;
    update(|snapshot| {
        if snapshot.view == chat && !matches!(snapshot.status, "unlinked" | "stopping") {
            snapshot.messages = items;
            snapshot.more_local = more;
        }
    });
    Ok(())
}

async fn record_history(
    archive: ArchiveHandle,
    batch: CachedHistory,
    request: Option<(String, &'static str)>,
) {
    let _ = tokio::task::spawn_blocking(move || {
        let mut archive = archive.lock().expect("recent archive");
        {
            let core = CORE.lock().expect("session state");
            if matches!(core.snapshot.status, "unlinked" | "stopping") {
                return;
            }
        }
        let result = archive.store(batch).and_then(|()| {
            let chats = archive.chats()?;
            update(|snapshot| {
                if !matches!(snapshot.status, "unlinked" | "stopping") {
                    snapshot.chats = chats;
                }
            });
            read_view(&mut archive)
        });
        if let Some((request, status)) = request {
            finish_history(&request, if result.is_ok() { status } else { "failed" });
        }
        update(|snapshot| snapshot.history_write_failed = result.is_err());
    })
    .await;
}

fn finish_history(request: &str, status: &'static str) {
    let mut core = CORE.lock().expect("session state");
    let Some((chat, _)) = core.pending_history.iter().find(|(_, id)| *id == request) else {
        return;
    };
    let chat = chat.clone();
    core.pending_history.remove(&chat);
    if core.snapshot.view == chat {
        core.snapshot.history_status = status;
        core.snapshot.revision = core.snapshot.revision.wrapping_add(1);
    }
}

struct HistoryAnchor {
    id: String,
    outgoing: bool,
    timestamp: i64,
}

async fn load_chat(archive: ArchiveHandle, chat: String, older: bool) -> Option<HistoryAnchor> {
    tokio::task::spawn_blocking(move || {
        let mut archive = archive.lock().expect("recent archive");
        let (limit, from_phone, prefetch) = {
            let mut core = CORE.lock().expect("session state");
            let changed = core.snapshot.view != chat;
            let from_phone = older && !changed && !core.snapshot.more_local;
            if changed {
                core.page_size = PAGE_SIZE;
                core.snapshot.view.clone_from(&chat);
                core.snapshot.messages.clear();
                core.snapshot.more_local = false;
            } else if older {
                core.page_size = core.page_size.saturating_add(PAGE_SIZE);
            }
            core.snapshot.history_status = if core.pending_history.contains_key(&chat) {
                "loading"
            } else {
                "idle"
            };
            let prefetch = !older && !core.prefetched_chats.contains(&chat);
            (core.page_size, from_phone, prefetch)
        };
        let Ok((items, more)) = archive.page(&chat, limit) else {
            update(|snapshot| snapshot.history_status = "failed");
            return None;
        };
        let need_request = !chat.is_empty()
            && !more
            && (from_phone || (prefetch && items.len() <= SHORT_CHAT_PREFETCH));
        let anchor = need_request.then(|| match items.first() {
            Some(oldest) => HistoryAnchor {
                id: oldest.id.clone(),
                outgoing: oldest.outgoing,
                timestamp: oldest.timestamp,
            },
            // ZapFast requests from the current time when no messages were transferred.
            None => HistoryAnchor {
                id: String::new(),
                outgoing: false,
                timestamp: now(),
            },
        });
        update(|snapshot| {
            snapshot.messages = items;
            snapshot.more_local = more;
        });
        anchor
    })
    .await
    .ok()
    .flatten()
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
    let (archive, chats) = tokio::task::spawn_blocking(move || {
        let mut archive = RecentArchive::open(&archive_path, &pragma).ok()?;
        let chats = if saved_link {
            archive.migrate().ok()?;
            archive.chats().ok()?
        } else {
            archive.clear().ok()?;
            Vec::new()
        };
        Some((Arc::new(Mutex::new(archive)), chats))
    })
    .await
    .map_err(|_| "storage_error")?
    .ok_or("storage_error")?;
    update(|snapshot| {
        snapshot.chats = chats;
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
                                snapshot.view.clear();
                                snapshot.more_local = false;
                                snapshot.history_status = "idle";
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
                        {
                            let mut core = CORE.lock().expect("session state");
                            core.pending_history.clear();
                            core.prefetched_chats.clear();
                        }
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
        .on_event_for(&[EventKind::HistorySync], move |event, client| {
            let archive = Arc::clone(&sync_archive);
            async move {
                let Ok(Some((parsed, request))) =
                    tokio::task::spawn_blocking(move || match &*event {
                        Event::HistorySync(payload) => Some((
                            history::RecentHistory::parse(payload),
                            payload.peer_data_request_session_id().map(str::to_owned),
                        )),
                        _ => None,
                    })
                    .await
                else {
                    return;
                };
                let Ok(mut recent) = parsed else {
                    if let Some(request) = request {
                        finish_history(&request, "failed");
                    }
                    return;
                };
                let mut result = None;
                if let Some(request) = request {
                    let requested = {
                        let core = CORE.lock().expect("session state");
                        core.pending_history
                            .iter()
                            .find(|(_, id)| **id == request)
                            .map(|(chat, _)| chat.clone())
                    };
                    if let Some(chat) = requested {
                        if let Ok(jid) = chat.parse::<Jid>()
                            && let Ok(Some(pair)) = client.get_lid_pn_entry(&jid).await
                        {
                            let alias = if jid.is_lid() {
                                format!("{}@s.whatsapp.net", pair.phone_number)
                            } else {
                                format!("{}@lid", pair.lid)
                            };
                            recent.apply_address_alias(&alias, &chat);
                        }
                        result = Some((request, recent.reply_status(&chat)));
                    }
                }
                record_history(archive, recent.into_batch(), result).await;
            }
        })
        .on_message(move |ctx| {
            let archive = Arc::clone(&inbound_archive);
            async move {
                let source = &ctx.info.source;
                if ctx.info.is_status_stanza || !supported_chat(&source.chat) {
                    return;
                }
                let Some(text) = message_preview(&ctx.message) else {
                    return;
                };
                let message = Message {
                    id: ctx.info.id.to_string(),
                    chat: source.chat.to_non_ad_string(),
                    sender: ctx.info.push_name.to_string(),
                    author: if source.chat.is_group() {
                        source.sender.to_string()
                    } else {
                        source.chat.to_non_ad_string()
                    },
                    text,
                    quote: quoted_text(&ctx.message),
                    outgoing: source.is_from_me,
                    timestamp: ctx.info.timestamp.timestamp(),
                };
                record_history(
                    archive,
                    CachedHistory {
                        messages: vec![message],
                        chats: Vec::new(),
                    },
                    None,
                )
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
                let (address, text) = match command {
                    Some(Command::Send { chat, text }) => (chat, text),
                    Some(Command::Load { chat, older }) => {
                        let Some(anchor) = load_chat(Arc::clone(&archive), chat.clone(), older).await else {
                            continue;
                        };
                        let Ok(jid) = chat.parse::<Jid>() else { continue; };
                        if !client.is_logged_in() {
                            if older {
                                update(|snapshot| snapshot.history_status = "offline");
                            }
                            continue;
                        }
                        let id = client.generate_message_id();
                        let request = id.to_string();
                        {
                            let mut core = CORE.lock().expect("session state");
                            if core.snapshot.status != "online" || core.pending_history.contains_key(&chat) {
                                continue;
                            }
                            core.prefetched_chats.insert(chat.clone());
                            core.pending_history.insert(chat, request.clone());
                            core.snapshot.history_status = "loading";
                            core.snapshot.revision = core.snapshot.revision.wrapping_add(1);
                        }
                        let client = Arc::clone(&client);
                        tokio::spawn(async move {
                            let result = tokio::time::timeout(Duration::from_secs(15),
                                client.fetch_message_history_with_id(
                                    &jid, &anchor.id, anchor.outgoing, anchor.timestamp, PHONE_BATCH, &id,
                                )
                            ).await;
                            if !matches!(result, Ok(Ok(()))) {
                                finish_history(&request, "failed");
                            } else {
                                tokio::time::sleep(Duration::from_secs(30)).await;
                                finish_history(&request, "timeout");
                            }
                        });
                        continue;
                    }
                    _ => {
                        let report = handle.shutdown().await;
                        if report.shutdown.device.is_err() {
                            return Err("storage_error");
                        }
                        break;
                    }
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
                    let message = Message {
                        id: sent.message_id.to_string(),
                        chat: address,
                        text,
                        outgoing: true,
                        timestamp: now(),
                        ..Message::default()
                    };
                    record_history(Arc::clone(&archive), CachedHistory {
                        messages: vec![message],
                        chats: Vec::new(),
                    }, None).await;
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
    let (sender, receiver) = mpsc::channel(8);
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
            core.pending_history.clear();
            core.prefetched_chats.clear();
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
        || !core.snapshot.chats.iter().any(|entry| entry.id == chat)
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

/// Load a local chat page and request missing history from the primary phone if needed.
///
/// # Safety
/// The chat must be a readable NUL-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn wa_load_chat(chat: *const c_char, older: bool) -> bool {
    if chat.is_null() {
        return false;
    }
    // SAFETY: The native caller keeps its buffer alive until this function returns.
    let Ok(chat) = unsafe { CStr::from_ptr(chat) }.to_str() else {
        return false;
    };
    let core = CORE.lock().expect("session state");
    if !chat.is_empty() && !core.snapshot.chats.iter().any(|entry| entry.id == chat) {
        return false;
    }
    core.sender.as_ref().is_some_and(|sender| {
        sender
            .try_send(Command::Load {
                chat: chat.to_owned(),
                older,
            })
            .is_ok()
    })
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
