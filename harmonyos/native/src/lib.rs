//! In-process companion session for the HarmonyOS application.

mod history;
mod recent;

use diesel::{RunQueryDsl, SqliteConnection};
use recent::{
    ArchiveHandle, CachedHistory, ChatSummary, ContactName, GroupDelivery, RecentArchive,
};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use std::ffi::{CStr, CString, c_char};
use std::fmt::Write;
use std::path::Path;
use std::sync::{Arc, Mutex, Once};
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use tokio::sync::mpsc;
use whatsapp_rust::client::Client;
use whatsapp_rust::pair_code::PairCodeOptions;
use whatsapp_rust::prelude::{Bot, Event, EventKind, Jid, MessageExt, wa};
use whatsapp_rust::wacore::store::DevicePropsOverride;
use whatsapp_rust::wacore::store::device::default_history_sync_config;
use whatsapp_rust::wacore::types::presence::ReceiptType;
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
    #[serde(default)]
    delivery: i64,
    #[serde(default)]
    group_delivered: i64,
    #[serde(default)]
    group_read: i64,
}

#[derive(Clone, Deserialize, Serialize)]
struct RecentChat {
    id: String,
    title: String,
    timestamp: i64,
    #[serde(default)]
    archived: Option<bool>,
    #[serde(default)]
    archive_changed_at: i64,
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
    history_backfill: usize,
    avatars: Vec<Avatar>,
    account_name: String,
    account_phone: String,
    account_lid: String,
    group_info: Option<GroupInfo>,
    group_info_failed: bool,
}

#[derive(Serialize)]
struct Avatar {
    id: String,
    url: String,
}

#[derive(Clone, Deserialize, Serialize)]
struct GroupInfo {
    id: String,
    subject: String,
    description: String,
    total: usize,
    members: Vec<GroupMember>,
    current: bool,
    #[serde(default)]
    from_messages: bool,
}

#[derive(Clone, Deserialize, Serialize)]
struct GroupMember {
    id: String,
    name: String,
    admin: bool,
}

struct Core {
    snapshot: Snapshot,
    sender: Option<mpsc::Sender<Command>>,
    page_size: i64,
    pending_history: BTreeMap<String, String>,
    prefetched_chats: BTreeSet<String>,
    background_history: BTreeSet<String>,
    avatar_pending: BTreeSet<String>,
}

enum Command {
    Send { chat: String, text: String },
    Load { chat: String, older: bool },
    Avatar { target: String },
    GroupInfo { chat: String },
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
                history_backfill: 0,
                avatars: Vec::new(),
                account_name: String::new(),
                account_phone: String::new(),
                account_lid: String::new(),
                group_info: None,
                group_info_failed: false,
            },
            sender: None,
            page_size: PAGE_SIZE,
            pending_history: BTreeMap::new(),
            prefetched_chats: BTreeSet::new(),
            background_history: BTreeSet::new(),
            avatar_pending: BTreeSet::new(),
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
    core.background_history.remove(&chat);
    core.snapshot.history_backfill = core.background_history.len();
    core.snapshot.revision = core.snapshot.revision.wrapping_add(1);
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
                core.snapshot.group_info = None;
                core.snapshot.group_info_failed = false;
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

fn publish_account(snapshot: &mut Snapshot, client: &Client) {
    snapshot.account_name = client.push_name();
    snapshot.account_phone = client
        .pn()
        .map(|jid| jid.to_non_ad_string())
        .unwrap_or_default();
    snapshot.account_lid = client
        .lid()
        .map(|jid| jid.to_non_ad_string())
        .unwrap_or_default();
}

fn full_history_device_props() -> DevicePropsOverride {
    let mut history = default_history_sync_config();
    // Use the SDK's documented full-history registration profile as a whole.
    history.full_sync_days_limit = Some(365);
    history.on_demand_ready = Some(true);
    history.complete_on_demand_ready = Some(true);
    DevicePropsOverride::new()
        .with_os("WhatsAqq (HarmonyOS)")
        .with_platform_type(wa::device_props::PlatformType::UWP)
        .with_require_full_sync(true)
        .with_history_sync_config(history)
}

fn request_history(client: &Arc<Client>, chat: String, anchor: HistoryAnchor, background: bool) {
    let Ok(jid) = chat.parse::<Jid>() else {
        return;
    };
    if !client.is_logged_in() {
        return;
    }
    let id = client.generate_message_id();
    let request = id.to_string();
    {
        let mut core = CORE.lock().expect("session state");
        if core.snapshot.status != "online" || core.pending_history.contains_key(&chat) {
            return;
        }
        if background {
            core.background_history.insert(chat.clone());
            core.snapshot.history_backfill = core.background_history.len();
        }
        core.prefetched_chats.insert(chat.clone());
        core.pending_history.insert(chat.clone(), request.clone());
        if core.snapshot.view == chat {
            core.snapshot.history_status = "loading";
        }
        core.snapshot.revision = core.snapshot.revision.wrapping_add(1);
    }
    let client = Arc::clone(client);
    tokio::spawn(async move {
        let result = tokio::time::timeout(
            Duration::from_secs(15),
            client.fetch_message_history_with_id(
                &jid,
                &anchor.id,
                anchor.outgoing,
                anchor.timestamp,
                PHONE_BATCH,
                &id,
            ),
        )
        .await;
        if !matches!(result, Ok(Ok(()))) {
            finish_history(&request, "failed");
        } else {
            tokio::time::sleep(Duration::from_secs(30)).await;
            finish_history(&request, "timeout");
        }
    });
}

fn prefetch_missing_history(client: &Arc<Client>) {
    let next = {
        let core = CORE.lock().expect("session state");
        if core.snapshot.status != "online"
            || core.background_history.len() >= 2
            || core.snapshot.sending
        {
            return;
        }
        core.snapshot
            .chats
            .iter()
            .find(|chat| chat.preview.is_empty() && !core.prefetched_chats.contains(&chat.id))
            .map(|chat| chat.id.clone())
    };
    if let Some(chat) = next {
        request_history(
            client,
            chat,
            HistoryAnchor {
                id: String::new(),
                outgoing: false,
                timestamp: now(),
            },
            true,
        );
    }
}

async fn address_forms(client: &Client, jid: &Jid) -> Vec<String> {
    let mut ids = vec![jid.to_non_ad_string()];
    if let Ok(Some(pair)) = client.get_lid_pn_entry(jid).await {
        ids.push(if jid.is_lid() {
            format!("{}@s.whatsapp.net", pair.phone_number)
        } else {
            format!("{}@lid", pair.lid)
        });
    }
    ids
}

fn fetch_avatar(client: &Arc<Client>, id: String) {
    if !client.is_logged_in() {
        return;
    }
    {
        let mut core = CORE.lock().expect("session state");
        if core.snapshot.avatars.iter().any(|avatar| avatar.id == id)
            || core.avatar_pending.len() >= 4
            || !core.avatar_pending.insert(id.clone())
        {
            return;
        }
    }
    let client = Arc::clone(client);
    tokio::spawn(async move {
        let url = tokio::time::timeout(Duration::from_secs(12), async {
            use whatsapp_rust::{ProfilePictureRequest, ProfilePictureTarget, ProfilePictureType};
            let jid = id.parse::<Jid>().ok()?;
            let target = if jid.is_group() {
                ProfilePictureTarget::Group(&jid)
            } else {
                ProfilePictureTarget::Contact(&jid)
            };
            client
                .pictures()
                .lookup(ProfilePictureRequest::new(
                    target,
                    ProfilePictureType::Preview,
                ))
                .await
                .ok()?
                .into_found()
                .map(|picture| picture.url)
                .filter(|url| url.starts_with("https://"))
        })
        .await;
        let mut core = CORE.lock().expect("session state");
        core.avatar_pending.remove(&id);
        if !matches!(core.snapshot.status, "unlinked" | "stopping") {
            core.snapshot.avatars.push(Avatar {
                id,
                url: url.ok().flatten().unwrap_or_default(),
            });
            core.snapshot.revision = core.snapshot.revision.wrapping_add(1);
        }
    });
}

fn fetch_group_info(client: &Arc<Client>, archive: ArchiveHandle, id: String) {
    let Ok(jid) = id.parse::<Jid>() else {
        return;
    };
    if !jid.is_group() {
        return;
    }
    update(|snapshot| {
        snapshot.group_info_failed = false;
    });
    let client = Arc::clone(client);
    tokio::spawn(async move {
        let cache = Arc::clone(&archive);
        let key = id.clone();
        let cached = tokio::task::spawn_blocking(move || {
            let mut archive = cache.lock().expect("recent archive");
            archive.group(&key).ok().flatten()
        })
        .await
        .ok()
        .flatten();
        let cached = cached.or_else(|| {
            let core = CORE.lock().expect("session state");
            if core.snapshot.view != id {
                return None;
            }
            let mut speakers = BTreeMap::<String, String>::new();
            for message in &core.snapshot.messages {
                if !message.outgoing && !message.author.is_empty() {
                    let name = speakers.entry(message.author.clone()).or_default();
                    if !message.sender.trim().is_empty() {
                        name.clone_from(&message.sender);
                    }
                }
            }
            if speakers.is_empty() {
                return None;
            }
            let members = speakers
                .into_iter()
                .map(|(id, name)| GroupMember {
                    id,
                    name,
                    admin: false,
                })
                .collect::<Vec<_>>();
            Some(GroupInfo {
                id: id.clone(),
                subject: String::new(),
                description: String::new(),
                total: members.len(),
                members,
                current: false,
                from_messages: true,
            })
        });
        if let Some(mut cached) = cached {
            cached.current = false;
            update(|snapshot| {
                if snapshot.view == id {
                    snapshot.group_info = Some(cached);
                }
            });
        }
        if !client.is_logged_in() {
            update(|snapshot| {
                if snapshot.view == id {
                    snapshot.group_info_failed = true;
                }
            });
            return;
        }
        let result = tokio::time::timeout(
            Duration::from_secs(12),
            client.groups().fetch_metadata(&jid),
        )
        .await;
        let group = if let Ok(Ok(metadata)) = result {
            let id = id.clone();
            tokio::task::spawn_blocking(move || {
                let mut archive = archive.lock().expect("recent archive");
                let total = metadata
                    .participant_count
                    .map(|value| value as usize)
                    .unwrap_or(metadata.participants.len())
                    .max(metadata.participants.len());
                let mut members = Vec::with_capacity(metadata.participants.len());
                for member in metadata.participants {
                    let address = member.jid.to_non_ad_string();
                    let phone = member
                        .phone_number
                        .as_ref()
                        .map(|jid| jid.to_non_ad_string());
                    let name = archive
                        .contact_name(&address)
                        .ok()
                        .flatten()
                        .or_else(|| archive.contact_name(phone.as_deref()?).ok().flatten())
                        .or_else(|| member.username.as_ref().map(ToString::to_string))
                        .or_else(|| {
                            phone
                                .as_ref()
                                .or_else(|| member.jid.is_pn().then_some(&address))
                                .and_then(|jid| jid.split_once('@'))
                                .map(|(number, _)| format!("+{number}"))
                        })
                        .unwrap_or_default();
                    let admin = member.is_admin();
                    members.push(GroupMember {
                        id: address,
                        name,
                        admin,
                    });
                }
                members.sort_by(|a, b| b.admin.cmp(&a.admin).then_with(|| a.name.cmp(&b.name)));
                let group = GroupInfo {
                    id,
                    subject: metadata.subject.unwrap_or_default(),
                    description: metadata.description.unwrap_or_default(),
                    total,
                    members,
                    current: true,
                    from_messages: false,
                };
                let _ = archive.store(CachedHistory {
                    groups: vec![group.clone()],
                    ..CachedHistory::default()
                });
                group
            })
            .await
            .ok()
        } else {
            None
        };
        update(|snapshot| {
            if snapshot.view == id && !matches!(snapshot.status, "unlinked" | "stopping") {
                snapshot.group_info_failed = group.is_none();
                if group.is_some() {
                    snapshot.group_info = group;
                }
            }
        });
    });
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
    let metadata_archive = Arc::clone(&archive);
    let mut builder = Bot::builder()
        .with_backend(database.store(1))
        .with_device_props(full_history_device_props())
        .on_event_for(
            &[
                EventKind::Connected,
                EventKind::SelfPushNameUpdated,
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
                                publish_account(snapshot, &client);
                            }
                            Event::SelfPushNameUpdated(event) => {
                                snapshot.account_name.clone_from(&event.new_name);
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
                                snapshot.history_backfill = 0;
                                snapshot.avatars.clear();
                                snapshot.account_name.clear();
                                snapshot.account_phone.clear();
                                snapshot.account_lid.clear();
                                snapshot.group_info = None;
                                snapshot.group_info_failed = false;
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
                            core.background_history.clear();
                            core.avatar_pending.clear();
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
                let (known, requested) = {
                    let core = CORE.lock().expect("session state");
                    let known: BTreeSet<String> = core
                        .snapshot
                        .chats
                        .iter()
                        .map(|chat| chat.id.clone())
                        .collect();
                    let requested = request.as_ref().and_then(|request| {
                        core.pending_history
                            .iter()
                            .find(|(_, id)| *id == request)
                            .map(|(chat, _)| chat.clone())
                    });
                    (known, requested)
                };
                recent.reconcile_addresses(&known, requested.as_deref());
                let mut result = None;
                if let (Some(request), Some(chat)) = (request, requested) {
                    if let Ok(jid) = chat.parse::<Jid>() {
                        for alias in address_forms(&client, &jid).await.into_iter().skip(1) {
                            recent.apply_address_alias(&alias, &chat);
                        }
                    }
                    result = Some((request, recent.reply_status(&chat)));
                }
                record_history(archive, recent.into_batch(), result).await;
            }
        })
        .on_event_for(
            &[
                EventKind::ContactUpdate,
                EventKind::ArchiveUpdate,
                EventKind::Receipt,
            ],
            move |event, client| {
                let archive = Arc::clone(&metadata_archive);
                async move {
                    match &*event {
                        Event::ContactUpdate(update) => {
                            let Some(name) = update
                                .action
                                .full_name
                                .as_ref()
                                .filter(|name| !name.trim().is_empty())
                                .or(update
                                    .action
                                    .first_name
                                    .as_ref()
                                    .filter(|name| !name.trim().is_empty()))
                            else {
                                return;
                            };
                            let forms = address_forms(&client, &update.jid).await;
                            let names = forms
                                .into_iter()
                                .map(|id| ContactName {
                                    id,
                                    name: name.clone(),
                                    saved: true,
                                })
                                .collect();
                            record_history(
                                archive,
                                CachedHistory {
                                    names,
                                    ..CachedHistory::default()
                                },
                                None,
                            )
                            .await;
                        }
                        Event::ArchiveUpdate(update) => {
                            if !supported_chat(&update.jid) {
                                return;
                            }
                            let Some(archived) = update.action.archived else {
                                return;
                            };
                            let forms = address_forms(&client, &update.jid).await;
                            let known = {
                                let core = CORE.lock().expect("session state");
                                forms
                                    .iter()
                                    .filter(|id| {
                                        core.snapshot.chats.iter().any(|chat| chat.id == **id)
                                    })
                                    .cloned()
                                    .collect::<Vec<_>>()
                            };
                            let ids = if known.is_empty() {
                                &forms[..1]
                            } else {
                                &known
                            };
                            let chats = ids
                                .iter()
                                .map(|id| RecentChat {
                                    id: id.clone(),
                                    title: String::new(),
                                    timestamp: 0,
                                    archived: Some(archived),
                                    archive_changed_at: update.timestamp.timestamp(),
                                })
                                .collect();
                            record_history(
                                archive,
                                CachedHistory {
                                    chats,
                                    ..CachedHistory::default()
                                },
                                None,
                            )
                            .await;
                        }
                        Event::Receipt(receipt) => {
                            let source = &receipt.source;
                            if source.is_from_me || !supported_chat(&source.chat) {
                                return;
                            }
                            let stage = match receipt.r#type {
                                ReceiptType::Delivered | ReceiptType::Inactive => 2,
                                ReceiptType::Read | ReceiptType::Played => 3,
                                _ => return,
                            };
                            let ids: Vec<String> = receipt
                                .message_ids
                                .iter()
                                .map(ToString::to_string)
                                .collect();
                            if source.chat.is_group() {
                                if !(source.sender.is_pn() || source.sender.is_lid()) {
                                    return;
                                }
                                let members = address_forms(&client, &source.sender).await;
                                let member = members
                                    .iter()
                                    .find(|id| id.ends_with("@s.whatsapp.net"))
                                    .unwrap_or(&members[0]);
                                let group_delivery = ids
                                    .into_iter()
                                    .map(|id| GroupDelivery {
                                        chat: source.chat.to_non_ad_string(),
                                        id,
                                        member: member.clone(),
                                        stage,
                                    })
                                    .collect();
                                record_history(
                                    archive,
                                    CachedHistory {
                                        group_delivery,
                                        ..CachedHistory::default()
                                    },
                                    None,
                                )
                                .await;
                                return;
                            }
                            let forms = address_forms(&client, &source.chat).await;
                            let _ = tokio::task::spawn_blocking(move || {
                                let mut archive = archive.lock().expect("recent archive");
                                if matches!(
                                    CORE.lock().expect("session state").snapshot.status,
                                    "unlinked" | "stopping"
                                ) {
                                    return;
                                }
                                if archive.delivery(&forms, &ids, stage).is_ok() {
                                    let _ = read_view(&mut archive);
                                }
                            })
                            .await;
                        }
                        _ => {}
                    }
                }
            },
        )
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
                    delivery: i64::from(source.is_from_me),
                    timestamp: ctx.info.timestamp.timestamp(),
                    ..Message::default()
                };
                record_history(
                    archive,
                    CachedHistory {
                        messages: vec![message],
                        ..CachedHistory::default()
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
    if saved_link {
        update(|snapshot| publish_account(snapshot, &client));
    }
    let mut handle = bot.spawn();
    let mut history_tick = tokio::time::interval(Duration::from_secs(4));
    history_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    loop {
        tokio::select! {
            _ = &mut handle => break,
            _ = history_tick.tick() => prefetch_missing_history(&client),
            command = commands.recv() => {
                let (address, text) = match command {
                    Some(Command::Send { chat, text }) => (chat, text),
                    Some(Command::Load { chat, older }) => {
                        let Some(anchor) = load_chat(Arc::clone(&archive), chat.clone(), older).await else {
                            continue;
                        };
                        if older && !client.is_logged_in() {
                            update(|snapshot| snapshot.history_status = "offline");
                        }
                        request_history(&client, chat, anchor, false);
                        continue;
                    }
                    Some(Command::Avatar { target }) => {
                        fetch_avatar(&client, target);
                        continue;
                    }
                    Some(Command::GroupInfo { chat }) => {
                        fetch_group_info(&client, Arc::clone(&archive), chat);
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
                        delivery: 1,
                        timestamp: now(),
                        ..Message::default()
                    };
                    record_history(Arc::clone(&archive), CachedHistory {
                        messages: vec![message],
                        ..CachedHistory::default()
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
            core.background_history.clear();
            core.avatar_pending.clear();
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

/// Request the avatar for a displayed conversation or group member.
///
/// # Safety
/// The target must be a readable NUL-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn wa_load_avatar(target: *const c_char) -> bool {
    if target.is_null() {
        return false;
    }
    // SAFETY: The native caller keeps its buffer alive until this function returns.
    let Ok(target) = unsafe { CStr::from_ptr(target) }.to_str() else {
        return false;
    };
    if !target.parse::<Jid>().is_ok_and(|jid| supported_chat(&jid)) {
        return false;
    }
    let core = CORE.lock().expect("session state");
    core.sender.as_ref().is_some_and(|sender| {
        sender
            .try_send(Command::Avatar {
                target: target.to_owned(),
            })
            .is_ok()
    })
}

/// Fetch current metadata for the group shown on screen.
///
/// # Safety
/// The chat must be a readable NUL-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn wa_group_info(chat: *const c_char) -> bool {
    if chat.is_null() {
        return false;
    }
    // SAFETY: The native caller keeps its buffer alive until this function returns.
    let Ok(chat) = unsafe { CStr::from_ptr(chat) }.to_str() else {
        return false;
    };
    let core = CORE.lock().expect("session state");
    core.snapshot.view == chat
        && chat.parse::<Jid>().is_ok_and(|jid| jid.is_group())
        && core.sender.as_ref().is_some_and(|sender| {
            sender
                .try_send(Command::GroupInfo {
                    chat: chat.to_owned(),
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
