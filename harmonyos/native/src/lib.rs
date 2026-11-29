//! In-process companion session for the HarmonyOS application.

mod attachment;
mod history;
mod recent;
mod shell;

use diesel::{RunQueryDsl, SqliteConnection};
use recent::{
    ArchiveHandle, CachedHistory, ChatSummary, ContactName, GroupDelivery, MessageEdit,
    RecentArchive,
};
use serde::{Deserialize, Serialize};
use shell::{Call, ChatList, ShellSnapshot};
use std::collections::{BTreeMap, BTreeSet, VecDeque};
use std::ffi::{CStr, CString, c_char};
use std::fmt::Write;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, Once};
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use tokio::sync::mpsc;
use whatsapp_rust::client::Client;
use whatsapp_rust::pair_code::PairCodeOptions;
use whatsapp_rust::prelude::{Bot, Event, EventKind, Jid, MessageBuilderExt, MessageExt, wa};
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
    #[serde(default)]
    reaction: String,
    #[serde(default)]
    edited_at: i64,
    #[serde(skip)]
    image: Option<wa::message::ImageMessage>,
    #[serde(default)]
    has_image: bool,
    #[serde(default)]
    image_path: String,
    #[serde(skip)]
    video: Option<wa::message::VideoMessage>,
    #[serde(default)]
    has_video: bool,
    #[serde(default)]
    video_path: String,
    #[serde(default)]
    video_poster: String,
    #[serde(default)]
    video_seconds: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    location: Option<SharedLocation>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    contacts: Vec<SharedContact>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    poll: Option<SharedPoll>,
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct SharedLocation {
    latitude: f64,
    longitude: f64,
    #[serde(default)]
    name: String,
    #[serde(default)]
    address: String,
    #[serde(default)]
    thumbnail: String,
}

#[derive(Clone, Deserialize, Serialize)]
struct SharedContact {
    name: String,
    phone: String,
    number: String,
}

#[derive(Clone, Deserialize, Serialize)]
struct SharedPoll {
    title: String,
    options: Vec<String>,
    multiple: bool,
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
    video_load: Option<VideoLoad>,
    avatars: Vec<Avatar>,
    account_name: String,
    account_phone: String,
    account_lid: String,
    group_info: Option<GroupInfo>,
    group_info_failed: bool,
    shell: ShellSnapshot,
}

#[derive(Serialize)]
struct VideoLoad {
    chat: String,
    id: String,
    state: &'static str,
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

#[derive(Serialize)]
struct ChatNotification {
    chat: String,
    account: String,
    timestamp: i64,
}

struct Core {
    reading_chat: String,
    notifications: VecDeque<ChatNotification>,
    snapshot: Snapshot,
    sender: Option<mpsc::Sender<Command>>,
    page_size: i64,
    pending_history: BTreeMap<String, String>,
    prefetched_chats: BTreeSet<String>,
    background_history: BTreeSet<String>,
    avatar_pending: BTreeSet<String>,
    group_requests: BTreeMap<String, GroupHistoryProgress>,
    group_turn: u64,
}

enum Command {
    Send {
        chat: String,
        text: String,
        image: Option<Vec<u8>>,
        reply: Option<ReplyTarget>,
        attachment: Option<attachment::Attachment>,
    },
    Load {
        chat: String,
        older: bool,
    },
    Avatar {
        target: String,
    },
    GroupInfo {
        chat: String,
    },
    Shell {
        kind: String,
        value: String,
    },
    Stop,
}

#[derive(Deserialize)]
struct ReplyTarget {
    id: String,
    author: String,
    outgoing: bool,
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
                video_load: None,
                avatars: Vec::new(),
                account_name: String::new(),
                account_phone: String::new(),
                account_lid: String::new(),
                group_info: None,
                group_info_failed: false,
                shell: ShellSnapshot::new(),
            },
            reading_chat: String::new(),
            notifications: VecDeque::new(),
            sender: None,
            page_size: PAGE_SIZE,
            pending_history: BTreeMap::new(),
            prefetched_chats: BTreeSet::new(),
            background_history: BTreeSet::new(),
            avatar_pending: BTreeSet::new(),
            group_requests: BTreeMap::new(),
            group_turn: 0,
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
    } else if body.call_log_messsage.is_set() {
        "通话"
    } else if body.location_message.is_set() || body.live_location_message.is_set() {
        "位置"
    } else if poll_creation(body).is_some() {
        "投票"
    } else if body.event_message.is_set() {
        "活动"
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

fn chat_location(message: &wa::Message) -> Option<SharedLocation> {
    use base64::{Engine as _, engine::general_purpose::STANDARD};
    if message.is_ephemeral() || message.is_view_once() {
        return None;
    }
    let body = message.get_base_message();
    let (latitude, longitude, name, address, thumbnail) =
        if let Some(location) = body.location_message.as_option() {
            (
                location.degrees_latitude?,
                location.degrees_longitude?,
                location.name.as_deref().unwrap_or_default(),
                location.address.as_deref().unwrap_or_default(),
                location.jpeg_thumbnail.as_deref(),
            )
        } else {
            let location = body.live_location_message.as_option()?;
            (
                location.degrees_latitude?,
                location.degrees_longitude?,
                "",
                "",
                location.jpeg_thumbnail.as_deref(),
            )
        };
    if !(-90.0..=90.0).contains(&latitude) || !(-180.0..=180.0).contains(&longitude) {
        return None;
    }
    Some(SharedLocation {
        latitude,
        longitude,
        name: name.trim().chars().take(120).collect(),
        address: address.trim().chars().take(180).collect(),
        thumbnail: thumbnail
            .filter(|bytes| bytes.len() <= 128 * 1024 && bytes.starts_with(&[0xff, 0xd8, 0xff]))
            .map(|bytes| STANDARD.encode(bytes))
            .unwrap_or_default(),
    })
}

fn contact_card(contact: &wa::message::ContactMessage) -> Option<SharedContact> {
    let vcard = contact
        .vcard
        .as_deref()
        .unwrap_or_default()
        .replace("\r\n ", "")
        .replace("\r\n\t", "")
        .replace("\n ", "")
        .replace("\n\t", "");
    let mut name = contact
        .display_name
        .as_deref()
        .unwrap_or_default()
        .trim()
        .to_owned();
    let mut phone = String::new();
    let mut number = String::new();
    for line in vcard.lines() {
        let Some((header, value)) = line.split_once(':') else {
            continue;
        };
        let mut fields = header.split(';');
        let key = fields
            .next()
            .unwrap_or_default()
            .rsplit('.')
            .next()
            .unwrap_or_default();
        if key.eq_ignore_ascii_case("FN") && name.is_empty() {
            name = value
                .replace("\\,", ",")
                .replace("\\;", ";")
                .replace("\\\\", "\\");
        } else if key.eq_ignore_ascii_case("TEL") {
            let value = value.trim();
            let value = value.strip_prefix("tel:").unwrap_or(value);
            let wa_number = fields
                .filter_map(|field| field.split_once('='))
                .find(|(key, _)| key.eq_ignore_ascii_case("waid"))
                .map(|(_, value)| value.trim_matches('"'));
            let international = wa_number
                .or_else(|| value.strip_prefix('+'))
                .unwrap_or_default();
            let digits: String = international.chars().filter(char::is_ascii_digit).collect();
            if number.is_empty() && (7..=15).contains(&digits.len()) {
                number = digits;
                phone = value.chars().take(45).collect();
            } else if phone.is_empty() {
                phone = value.chars().take(45).collect();
            }
        }
    }
    if name.is_empty() && phone.is_empty() {
        return None;
    }
    Some(SharedContact {
        name: name.chars().take(120).collect(),
        phone,
        number,
    })
}

fn chat_contacts(message: &wa::Message) -> Vec<SharedContact> {
    if message.is_ephemeral() || message.is_view_once() {
        return Vec::new();
    }
    let body = message.get_base_message();
    if let Some(contact) = body.contact_message.as_option() {
        contact_card(contact).into_iter().collect()
    } else if let Some(list) = body.contacts_array_message.as_option() {
        list.contacts.iter().filter_map(contact_card).collect()
    } else {
        Vec::new()
    }
}

fn poll_creation(body: &wa::Message) -> Option<&wa::message::PollCreationMessage> {
    body.poll_creation_message
        .as_option()
        .or(body.poll_creation_message_v2.as_option())
        .or(body.poll_creation_message_v3.as_option())
        .or(body.poll_creation_message_v5.as_option())
        .or(body.poll_creation_message_v6.as_option())
        .or_else(|| {
            poll_creation(
                body.poll_creation_message_v4
                    .as_option()?
                    .message
                    .as_option()?,
            )
        })
}

fn chat_poll(message: &wa::Message) -> Option<SharedPoll> {
    if message.is_ephemeral() || message.is_view_once() {
        return None;
    }
    let poll = poll_creation(message.get_base_message())?;
    let title = poll.name.as_deref()?.trim();
    let options = poll
        .options
        .iter()
        .filter_map(|option| option.option_name.clone())
        .filter(|name| !name.is_empty())
        .collect::<Vec<_>>();
    if title.is_empty() || options.is_empty() {
        return None;
    }
    Some(SharedPoll {
        title: title.to_owned(),
        options,
        multiple: poll.selectable_options_count != Some(1),
    })
}

fn chat_image(message: &wa::Message) -> Option<wa::message::ImageMessage> {
    if message.is_view_once() || message.is_ephemeral() {
        return None;
    }
    message
        .get_base_message()
        .image_message
        .as_option()
        .cloned()
}

fn chat_video(message: &wa::Message) -> Option<wa::message::VideoMessage> {
    if message.is_view_once() || message.is_ephemeral() {
        return None;
    }
    message
        .get_base_message()
        .video_message
        .as_option()
        .cloned()
}

fn edit_payload(message: &wa::Message) -> Option<(&wa::MessageKey, &wa::Message)> {
    let protocol = message.get_base_message().protocol_message.as_option()?;
    if protocol.r#type != Some(wa::message::protocol_message::Type::MESSAGE_EDIT) {
        return None;
    }
    Some((
        protocol.key.as_option()?,
        protocol.edited_message.as_option()?,
    ))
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
        let includes_calls = !batch.calls.is_empty();
        let result = archive.store(batch).and_then(|incoming| {
            let chats = archive.chats()?;
            if !incoming.is_empty() {
                let mut core = CORE.lock().expect("session state");
                let account = if core.snapshot.account_phone.is_empty() {
                    core.snapshot.account_lid.clone()
                } else {
                    core.snapshot.account_phone.clone()
                };
                let cutoff = now() - 60;
                if core.snapshot.status == "online" && !account.is_empty() {
                    for (chat, timestamp) in incoming {
                        if timestamp >= cutoff
                            && chat != core.reading_chat
                            && chats.iter().any(|entry| {
                                entry.id == chat && entry.archived == 0 && entry.unread > 0
                            })
                        {
                            core.notifications.retain(|event| event.chat != chat);
                            if core.notifications.len() >= 64 {
                                core.notifications.pop_front();
                            }
                            core.notifications.push_back(ChatNotification {
                                chat,
                                account: account.clone(),
                                timestamp,
                            });
                        }
                    }
                }
            }
            let calls = if includes_calls {
                Some(archive.calls()?)
            } else {
                None
            };
            update(|snapshot| {
                if !matches!(snapshot.status, "unlinked" | "stopping") {
                    snapshot.chats = chats;
                    if let Some(calls) = calls {
                        snapshot.shell.calls = calls;
                    }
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
    let from_background = core.background_history.remove(&chat);
    if from_background
        && status != "received"
        && let Some(progress) = core.group_requests.get_mut(&chat)
    {
        progress.finished = true;
    }
    core.snapshot.history_backfill = core.background_history.len();
    core.snapshot.revision = core.snapshot.revision.wrapping_add(1);
    if core.snapshot.view == chat {
        core.snapshot.history_status = status;
        core.snapshot.revision = core.snapshot.revision.wrapping_add(1);
    }
}

#[derive(Default)]
struct GroupHistoryProgress {
    anchor_id: Option<String>,
    turn: u64,
    finished: bool,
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
                core.snapshot.video_load = None;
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
        if !older
            && !chat.is_empty()
            && archive.read_chat_locally(&chat).is_ok()
            && let Ok(chats) = archive.chats()
        {
            update(|snapshot| snapshot.chats = chats);
        }
        let Ok((items, more)) = archive.page(&chat, limit) else {
            update(|snapshot| snapshot.history_status = "failed");
            return None;
        };
        let need_request = !chat.is_empty()
            && !more
            && (from_phone || (prefetch && items.len() <= SHORT_CHAT_PREFETCH));
        let refresh_receipts = prefetch
            && !need_request
            && (chat.ends_with("@s.whatsapp.net") || chat.ends_with("@lid"))
            && items
                .iter()
                .rev()
                .take(PHONE_BATCH as usize)
                .any(|message| {
                    (message.outgoing && message.delivery < 3)
                        || (message.text.starts_with("[图片]") && !message.has_image)
                        || (message.text.starts_with("[视频]") && !message.has_video)
                });
        let anchor = if refresh_receipts {
            Some(HistoryAnchor {
                id: String::new(),
                outgoing: false,
                timestamp: now(),
            })
        } else {
            need_request.then(|| match items.first() {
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
            })
        };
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
            if jid.is_group() {
                core.group_turn += 1;
                let turn = core.group_turn;
                let progress = core.group_requests.entry(chat.clone()).or_default();
                if progress.anchor_id.as_deref() == Some(anchor.id.as_str()) {
                    progress.finished = true;
                    return;
                }
                progress.anchor_id = Some(anchor.id.clone());
                progress.turn = turn;
            }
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

async fn prefetch_missing_history(client: &Arc<Client>, archive: ArchiveHandle) {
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
            .filter(|chat| !core.pending_history.contains_key(&chat.id))
            .filter(|chat| {
                if chat.id.ends_with("@g.us") {
                    !core
                        .group_requests
                        .get(&chat.id)
                        .is_some_and(|progress| progress.finished)
                } else {
                    chat.preview.is_empty() && !core.prefetched_chats.contains(&chat.id)
                }
            })
            .min_by_key(|chat| {
                let turn = core
                    .group_requests
                    .get(&chat.id)
                    .map(|progress| progress.turn)
                    .unwrap_or(0);
                (turn, !chat.id.ends_with("@g.us"), !chat.preview.is_empty())
            })
            .map(|chat| (chat.id.clone(), chat.preview.is_empty()))
    };
    let Some((chat, empty)) = next else {
        return;
    };
    let anchor = if empty {
        Some(HistoryAnchor {
            id: String::new(),
            outgoing: false,
            timestamp: now(),
        })
    } else {
        let key = chat.clone();
        tokio::task::spawn_blocking(move || {
            let mut archive = archive.lock().expect("recent archive");
            let message = archive.first_message(&key).ok().flatten()?;
            Some(HistoryAnchor {
                id: message.id,
                outgoing: message.outgoing,
                timestamp: message.timestamp,
            })
        })
        .await
        .ok()
        .flatten()
    };
    if let Some(anchor) = anchor {
        request_history(client, chat, anchor, true);
    }
}

fn contact_address_pair(a: &Jid, b: &Jid) -> Option<(String, String)> {
    let (phone, lid) = if a.is_pn() && b.is_lid() {
        (a, b)
    } else if b.is_pn() && a.is_lid() {
        (b, a)
    } else {
        return None;
    };
    Some((phone.to_non_ad_string(), lid.to_non_ad_string()))
}

async fn cached_contact_pair(client: &Client, jid: &Jid) -> Option<(String, String)> {
    let pair = client.get_lid_pn_entry(jid).await.ok().flatten()?;
    Some((
        format!("{}@s.whatsapp.net", pair.phone_number),
        format!("{}@lid", pair.lid),
    ))
}

async fn recover_contact_names(client: Arc<Client>, archive: ArchiveHandle) {
    let query_archive = Arc::clone(&archive);
    let Some((ids, refreshed)) = tokio::task::spawn_blocking(move || {
        let mut archive = query_archive.lock().ok()?;
        if archive.recover_message_names().ok()? > 0 {
            if let Ok(chats) = archive.chats() {
                update(|snapshot| {
                    if snapshot.status == "online" {
                        snapshot.chats = chats;
                    }
                });
            }
            let _ = read_view(&mut archive);
        }
        Some((
            archive.contact_addresses().ok()?,
            archive.contact_names_recovered().ok()?,
        ))
    })
    .await
    .ok()
    .flatten() else {
        return;
    };
    let mut pairs = BTreeSet::new();
    for id in ids {
        if let Ok(jid) = id.parse::<Jid>()
            && let Some(pair) = cached_contact_pair(&client, &jid).await
        {
            pairs.insert(pair);
        }
    }
    if !pairs.is_empty() {
        record_history(
            Arc::clone(&archive),
            CachedHistory {
                addresses: pairs.into_iter().collect(),
                ..CachedHistory::default()
            },
            None,
        )
        .await;
    }
    if !refreshed && client.is_logged_in() {
        let result = tokio::time::timeout(
            Duration::from_secs(40),
            client.resync_app_state(
                [whatsapp_rust::WAPatchName::CriticalUnblockLow],
                whatsapp_rust::AppStateResyncMode::Snapshot,
            ),
        )
        .await;
        if matches!(result, Ok(Ok(report)) if report.all_synced()) {
            let marker_archive = Arc::clone(&archive);
            let _ = tokio::task::spawn_blocking(move || {
                if let Ok(mut archive) = marker_archive.lock() {
                    let _ = archive.set_shell_value("contact-names-v1", &true);
                }
            })
            .await;
        }
    }
    fill_public_contact_names(&client, archive).await;
}

async fn fill_public_contact_names(client: &Client, archive: ArchiveHandle) {
    let candidate_archive = Arc::clone(&archive);
    let Ok(Ok(candidates)) = tokio::task::spawn_blocking(move || {
        candidate_archive.lock().expect("recent archive").chats()
    })
    .await
    else {
        return;
    };
    let missing: Vec<Jid> = candidates
        .into_iter()
        .filter_map(|chat| {
            let title = chat.title.trim();
            if chat.preview.is_empty()
                || (!title.is_empty()
                    && !title
                        .bytes()
                        .all(|byte| byte.is_ascii_digit() || b" +()-.".contains(&byte)))
            {
                return None;
            }
            let jid = chat.id.parse::<Jid>().ok()?;
            ((jid.is_pn() || jid.is_lid()) && !jid.is_psa()).then_some(jid)
        })
        .collect();
    for batch in missing.chunks(25) {
        if !client.is_logged_in() {
            return;
        }
        let Ok(Ok(profiles)) = tokio::time::timeout(
            Duration::from_secs(8),
            client.contacts().get_user_info(batch),
        )
        .await
        else {
            return;
        };
        let mut patch = CachedHistory::default();
        for (jid, profile) in profiles {
            if let Some(pair) = profile
                .pn_jid
                .as_ref()
                .zip(profile.lid.as_ref())
                .and_then(|(phone, lid)| contact_address_pair(phone, lid))
                .or_else(|| {
                    profile
                        .pn_jid
                        .as_ref()
                        .or(profile.lid.as_ref())
                        .and_then(|id| contact_address_pair(&jid, id))
                })
            {
                patch.addresses.push(pair);
            }
            let name = profile
                .verified_name
                .and_then(|record| record.name)
                .filter(|name| !name.trim().is_empty())
                .or_else(|| profile.username.map(|username| format!("@{username}")));
            if let Some(name) = name {
                patch.fallback_names.push(ContactName {
                    id: jid.to_non_ad_string(),
                    name,
                    saved: false,
                });
            }
        }
        if !patch.fallback_names.is_empty() || !patch.addresses.is_empty() {
            record_history(Arc::clone(&archive), patch, None).await;
        }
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

#[derive(Deserialize)]
struct MessageAction {
    chat: String,
    id: String,
    author: String,
    outgoing: bool,
    #[serde(default)]
    value: String,
}

fn is_forwardable_text(text: &str) -> bool {
    !text.trim().is_empty()
        && ![
            "图片",
            "视频",
            "语音",
            "文件",
            "贴纸",
            "联系人",
            "通话",
            "位置",
            "投票",
            "活动",
        ]
        .iter()
        .any(|label| text.starts_with(&format!("[{label}]")))
}

async fn apply_message_action(
    client: &Client,
    archive: ArchiveHandle,
    kind: &str,
    action: MessageAction,
) -> Option<()> {
    let source_archive = Arc::clone(&archive);
    let MessageAction {
        chat,
        id,
        author,
        outgoing,
        value,
    } = action;
    let message = tokio::task::spawn_blocking(move || {
        source_archive
            .lock()
            .ok()?
            .message_for_reply(&chat, &id, &author, outgoing)
            .ok()?
    })
    .await
    .ok()??;
    let jid = message.chat.parse::<Jid>().ok()?;
    let id = whatsapp_rust::MessageId::new(&message.id).ok()?;
    let author = if jid.is_group() && !message.outgoing {
        message.author.parse::<Jid>().ok()
    } else {
        None
    };
    let target =
        whatsapp_rust::MessageRef::new(&jid, id, author.as_ref(), message.outgoing).ok()?;
    match kind {
        "message-react" => {
            if value.len() > 32 {
                return None;
            }
            client.send_reaction(&target, &value).await.ok()?;
            tokio::task::spawn_blocking(move || {
                let mut archive = archive.lock().ok()?;
                archive.save_reaction(&message, &value).ok()?;
                read_view(&mut archive).ok()
            })
            .await
            .ok()?
        }
        "message-delete" => {
            client
                .chat_actions()
                .delete_message_for_me(&target, false, Some(message.timestamp))
                .await
                .ok()?;
            tokio::task::spawn_blocking(move || {
                let mut archive = archive.lock().ok()?;
                archive.remove_message(&message).ok()?;
                let chats = archive.chats().ok()?;
                update(|snapshot| snapshot.chats = chats);
                read_view(&mut archive).ok()
            })
            .await
            .ok()?
        }
        "message-edit" => {
            let text = value.trim();
            if !message.outgoing
                || !is_forwardable_text(&message.text)
                || text.is_empty()
                || text.len() > MAX_TEXT_BYTES
                || now().saturating_sub(message.timestamp) > 15 * 60
            {
                return None;
            }
            client
                .edit_message(whatsapp_rust::EditRequest::new(
                    target,
                    wa::Message::text(text),
                ))
                .await
                .ok()?;
            record_history(
                archive,
                CachedHistory {
                    edits: vec![MessageEdit {
                        chat: message.chat,
                        id: message.id,
                        outgoing: true,
                        author: String::new(),
                        text: text.to_owned(),
                        timestamp_ms: now() * 1000,
                    }],
                    ..CachedHistory::default()
                },
                None,
            )
            .await;
            Some(())
        }
        "message-forward" => {
            let recipient = value.parse::<Jid>().ok()?;
            if !supported_chat(&recipient) || !is_forwardable_text(&message.text) {
                return None;
            }
            let mut context = wa::ContextInfo::default();
            context.is_forwarded = Some(true);
            context.forwarding_score = Some(1);
            let mut text = wa::message::ExtendedTextMessage::default();
            text.text = Some(message.text.clone());
            text.context_info = whatsapp_rust::prelude::MessageField::some(context);
            let mut payload = wa::Message::default();
            payload.extended_text_message = whatsapp_rust::prelude::MessageField::some(text);
            let result = client.send_message(recipient.clone(), payload).await.ok()?;
            let message = Message {
                id: result.message_id.to_string(),
                chat: recipient.to_non_ad_string(),
                text: message.text,
                outgoing: true,
                timestamp: now(),
                delivery: 1,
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
            Some(())
        }
        _ => None,
    }
}

fn cache_image(path: std::path::PathBuf, bytes: &[u8]) -> Option<std::path::PathBuf> {
    std::fs::create_dir_all(path.parent()?).ok()?;
    let staged = path.with_extension(format!(
        "{}-{}.partial",
        std::process::id(),
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .ok()?
            .as_nanos()
    ));
    let result = std::fs::write(&staged, bytes).and_then(|()| std::fs::rename(&staged, &path));
    if result.is_err() {
        let _ = std::fs::remove_file(staged);
    }
    result.ok().map(|()| path)
}

async fn fetch_chat_image(client: &Arc<Client>, archive: ArchiveHandle, action: MessageAction) {
    if CORE.lock().expect("session state").snapshot.view != action.chat {
        return;
    }
    let original = Arc::clone(&archive);
    let chat = action.chat.clone();
    let id = action.id.clone();
    let author = action.author.clone();
    let outgoing = action.outgoing;
    let data = tokio::task::spawn_blocking(move || {
        original
            .lock()
            .ok()?
            .image_for(&chat, &id, outgoing, &author)
    })
    .await
    .ok()
    .flatten();
    let Some((image, path)) = data else {
        return;
    };
    let asset = if path.is_file() {
        Some(path)
    } else {
        const MAX_IMAGE: u64 = 24 * 1024 * 1024;
        let limits = whatsapp_rust::download::DownloadLimits::new(MAX_IMAGE + 4096, MAX_IMAGE);
        let bytes = tokio::time::timeout(Duration::from_secs(12), client.download(&image, limits))
            .await
            .ok()
            .and_then(Result::ok)
            .filter(|bytes| !bytes.is_empty())
            .or_else(|| {
                image
                    .jpeg_thumbnail
                    .as_ref()
                    .filter(|thumb| !thumb.is_empty())
                    .map(|thumb| thumb.to_vec())
            });
        let Some(bytes) = bytes else {
            return;
        };
        tokio::task::spawn_blocking(move || cache_image(path, &bytes))
            .await
            .ok()
            .flatten()
    };
    if let Some(path) = asset {
        let _ = tokio::task::spawn_blocking(move || {
            let mut archive = archive.lock().expect("recent archive");
            let Some(path) = path.to_str() else {
                return;
            };
            if archive
                .set_image_path(
                    &action.chat,
                    &action.id,
                    action.outgoing,
                    &action.author,
                    path,
                )
                .is_ok()
            {
                let _ = read_view(&mut archive);
            }
        })
        .await;
    }
}

fn stage_local_video(directory: &Path, bytes: &[u8]) -> Option<tempfile::NamedTempFile> {
    use std::io::Write as _;
    std::fs::create_dir_all(directory).ok()?;
    let mut stage = tempfile::NamedTempFile::new_in(directory).ok()?;
    stage.write_all(bytes).ok()?;
    Some(stage)
}

async fn download_video(
    client: &Client,
    video: &wa::message::VideoMessage,
    target: &Path,
) -> Option<()> {
    const MAX_VIDEO: u64 = 512 * 1024 * 1024;
    let dir = target.parent()?;
    std::fs::create_dir_all(dir).ok()?;
    let stage = tempfile::NamedTempFile::new_in(dir).ok()?;
    let download = stage.reopen().ok()?;
    let limits = whatsapp_rust::download::DownloadLimits::new(MAX_VIDEO + 4096, MAX_VIDEO);
    tokio::time::timeout(
        Duration::from_secs(120),
        client.download_to_writer(video, download, limits),
    )
    .await
    .ok()?
    .ok()?;
    stage.persist(target).ok().map(|_| ())
}

async fn fetch_video_asset(
    client: &Arc<Client>,
    archive: ArchiveHandle,
    action: MessageAction,
    poster: bool,
) -> Option<()> {
    let lookup = Arc::clone(&archive);
    let chat = action.chat.clone();
    let id = action.id.clone();
    let author = action.author.clone();
    let outgoing = action.outgoing;
    let (video, path) = tokio::task::spawn_blocking(move || {
        lookup.lock().ok()?.video_for(&chat, &id, outgoing, &author)
    })
    .await
    .ok()
    .flatten()?;
    let asset = if poster {
        let poster_path = path.with_extension("jpg");
        if poster_path.is_file() {
            poster_path
        } else {
            let bytes = video.jpeg_thumbnail?;
            if !bytes.starts_with(&[0xff, 0xd8, 0xff]) {
                return None;
            }
            tokio::task::spawn_blocking(move || cache_image(poster_path, &bytes))
                .await
                .ok()
                .flatten()?
        }
    } else {
        if !path.is_file() {
            download_video(client, &video, &path).await?;
        }
        path
    };
    tokio::task::spawn_blocking(move || {
        let mut archive = archive.lock().ok()?;
        let updated = archive
            .set_video_asset(
                &action.chat,
                &action.id,
                action.outgoing,
                &action.author,
                asset.to_str()?,
                poster,
            )
            .ok()?;
        (updated > 0).then_some(())?;
        read_view(&mut archive).ok()
    })
    .await
    .ok()
    .flatten()
}

fn start_video_load(
    client: Arc<Client>,
    archive: ArchiveHandle,
    action: MessageAction,
    poster: bool,
) {
    {
        let mut core = CORE.lock().expect("session state");
        if core.snapshot.view != action.chat {
            return;
        }
        if !poster {
            if core.snapshot.video_load.as_ref().is_some_and(|load| {
                load.chat == action.chat && load.id == action.id && load.state == "loading"
            }) {
                return;
            }
            core.snapshot.video_load = Some(VideoLoad {
                chat: action.chat.clone(),
                id: action.id.clone(),
                state: "loading",
            });
            core.snapshot.revision = core.snapshot.revision.wrapping_add(1);
        }
    }
    tokio::spawn(async move {
        let chat = action.chat.clone();
        let id = action.id.clone();
        let result = fetch_video_asset(&client, archive, action, poster).await;
        if !poster {
            update(|snapshot| {
                if let Some(load) = snapshot.video_load.as_mut()
                    && load.chat == chat
                    && load.id == id
                {
                    load.state = if result.is_some() { "ready" } else { "failed" };
                }
            });
        }
    });
}

async fn shell_action(client: &Arc<Client>, archive: ArchiveHandle, kind: String, value: String) {
    match kind.as_str() {
        "fetch-video" | "video-poster" => {
            if let Ok(action) = serde_json::from_str::<MessageAction>(&value) {
                start_video_load(Arc::clone(client), archive, action, kind == "video-poster");
            }
        }
        "fetch-image" | "image-history" => {
            let Ok(action) = serde_json::from_str::<MessageAction>(&value) else {
                return;
            };
            let client = Arc::clone(client);
            tokio::spawn(async move {
                if kind == "fetch-image" {
                    fetch_chat_image(&client, archive, action).await;
                } else {
                    let original = tokio::task::spawn_blocking(move || {
                        archive
                            .lock()
                            .ok()?
                            .message_for_reply(
                                &action.chat,
                                &action.id,
                                &action.author,
                                action.outgoing,
                            )
                            .ok()?
                    })
                    .await
                    .ok()
                    .flatten();
                    if let Some(message) = original {
                        request_history(
                            &client,
                            message.chat,
                            HistoryAnchor {
                                id: String::new(),
                                outgoing: false,
                                timestamp: message.timestamp.saturating_add(1),
                            },
                            false,
                        );
                    }
                }
            });
        }
        "channels" | "communities" => shell::refresh_directory(client, kind == "channels"),
        "contacts" => {
            let _ = tokio::task::spawn_blocking(move || {
                let mut archive = archive.lock().expect("recent archive");
                if let Ok(contacts) = archive.saved_contacts() {
                    update(|snapshot| snapshot.shell.contacts = contacts);
                }
            })
            .await;
        }
        "favorites" | "calls" => {
            let calls = kind == "calls";
            if !client.is_logged_in() {
                if calls {
                    update(|snapshot| snapshot.shell.calls_state = "failed");
                }
                return;
            }
            let collection = if calls {
                whatsapp_rust::WAPatchName::Regular
            } else {
                whatsapp_rust::WAPatchName::RegularHigh
            };
            let client = Arc::clone(client);
            tokio::spawn(async move {
                let result = tokio::time::timeout(
                    Duration::from_secs(35),
                    client.resync_app_state(
                        [collection],
                        whatsapp_rust::AppStateResyncMode::Snapshot,
                    ),
                )
                .await;
                if calls {
                    let synced = matches!(result, Ok(Ok(report)) if report.all_synced());
                    update(|snapshot| {
                        if snapshot.status == "online" {
                            snapshot.shell.calls_state = if synced { "ready" } else { "failed" };
                        }
                    });
                }
            });
        }
        "profile-name" => {
            let name = value.trim().to_owned();
            if !client.is_logged_in() || name.is_empty() || name.chars().count() > 25 {
                update(|snapshot| snapshot.shell.profile_save_state = "failed");
                return;
            }
            let client = Arc::clone(client);
            tokio::spawn(async move {
                let result = client.profile().set_push_name(&name).await;
                update(|snapshot| {
                    if snapshot.status != "online" {
                        return;
                    }
                    snapshot.shell.profile_save_state = match result {
                        Ok(whatsapp_rust::PushNameOutcome::Synced) => "ready",
                        Ok(_) => "pending",
                        Err(_) => "failed",
                    };
                    if snapshot.shell.profile_save_state != "failed" {
                        snapshot.account_name = name;
                    }
                });
            });
        }
        "community-create" => {
            let Ok(options) = whatsapp_rust::CreateCommunityOptions::new(value) else {
                update(|snapshot| snapshot.shell.community_create_state = "failed");
                return;
            };
            if !client.is_logged_in() {
                update(|snapshot| snapshot.shell.community_create_state = "failed");
                return;
            }
            let client = Arc::clone(client);
            tokio::spawn(async move {
                let result = client.community().create(options).await;
                update(|snapshot| {
                    if snapshot.status != "online" {
                        return;
                    }
                    snapshot.shell.community_create_state =
                        if result.is_ok() { "ready" } else { "failed" };
                });
                shell::refresh_directory(&client, false);
            });
        }
        "list-save" | "list-remove" => {
            let _ = tokio::task::spawn_blocking(move || {
                let mut archive = archive.lock().expect("recent archive");
                let Ok(mut lists) = archive.chat_lists() else {
                    return;
                };
                if kind == "list-remove" {
                    lists.retain(|list| list.name != value);
                } else {
                    let Ok(mut list) = serde_json::from_str::<ChatList>(&value) else {
                        return;
                    };
                    list.name = list.name.trim().to_owned();
                    if list.name.is_empty() || list.name.chars().count() > 32 {
                        return;
                    }
                    list.chats
                        .retain(|id| id.parse::<Jid>().is_ok_and(|jid| supported_chat(&jid)));
                    list.chats.sort_unstable();
                    list.chats.dedup();
                    lists.retain(|previous| previous.name != list.name);
                    lists.push(list);
                }
                if archive.set_shell_value("lists", &lists).is_ok() {
                    update(|snapshot| snapshot.shell.lists = lists);
                }
            })
            .await;
        }
        "message-react" | "message-forward" | "message-delete" | "message-edit" => {
            let client = Arc::clone(client);
            tokio::spawn(async move {
                let result = match serde_json::from_str::<MessageAction>(&value) {
                    Ok(action) if client.is_logged_in() => {
                        apply_message_action(&client, archive, &kind, action).await
                    }
                    _ => None,
                };
                update(|snapshot| {
                    if snapshot.status != "unlinked" {
                        snapshot.shell.message_action_state =
                            if result.is_some() { "ready" } else { "failed" };
                    }
                });
            });
        }
        "compose-group" | "compose-contact" => {
            let client = Arc::clone(client);
            tokio::spawn(async move {
                let Some((chat, title, contact)) =
                    create_conversation(&client, &kind, &value).await
                else {
                    update(|snapshot| snapshot.shell.compose_state = "failed");
                    return;
                };
                record_history(
                    Arc::clone(&archive),
                    CachedHistory {
                        chats: vec![RecentChat {
                            id: chat.clone(),
                            title,
                            timestamp: now(),
                            archived: None,
                            archive_changed_at: 0,
                        }],
                        names: contact.into_iter().collect(),
                        ..CachedHistory::default()
                    },
                    None,
                )
                .await;
                let _ = tokio::task::spawn_blocking(move || {
                    let contacts = archive.lock().expect("recent archive").saved_contacts();
                    update(|snapshot| {
                        if snapshot.status == "online" {
                            if let Ok(contacts) = contacts {
                                snapshot.shell.contacts = contacts;
                            }
                            snapshot.shell.compose_chat = chat;
                            snapshot.shell.compose_state = "ready";
                        }
                    });
                })
                .await;
            });
        }
        "compose" => {
            let number = value.trim();
            if !client.is_logged_in()
                || !(7..=15).contains(&number.len())
                || !number.bytes().all(|byte| byte.is_ascii_digit())
            {
                update(|snapshot| snapshot.shell.compose_state = "failed");
                return;
            }
            let client = Arc::clone(client);
            let jid = Jid::pn(number);
            update(|snapshot| {
                snapshot.shell.compose_chat.clear();
                snapshot.shell.compose_state = "loading";
            });
            tokio::spawn(async move {
                let contact = tokio::time::timeout(
                    Duration::from_secs(12),
                    client.contacts().is_on_whatsapp(std::slice::from_ref(&jid)),
                )
                .await;
                let chat = match contact {
                    Ok(Ok(contacts)) if contacts.iter().any(|contact| contact.is_registered) => {
                        let forms = address_forms(&client, &jid).await;
                        let core = CORE.lock().expect("session state");
                        forms
                            .iter()
                            .find(|id| core.snapshot.chats.iter().any(|chat| chat.id == **id))
                            .cloned()
                            .or_else(|| forms.first().cloned())
                    }
                    Ok(Ok(_)) => {
                        update(|snapshot| snapshot.shell.compose_state = "not_found");
                        return;
                    }
                    _ => {
                        update(|snapshot| snapshot.shell.compose_state = "failed");
                        return;
                    }
                };
                let Some(chat) = chat else { return };
                record_history(
                    archive,
                    CachedHistory {
                        chats: vec![RecentChat {
                            id: chat.clone(),
                            title: String::new(),
                            timestamp: 0,
                            archived: None,
                            archive_changed_at: 0,
                        }],
                        ..CachedHistory::default()
                    },
                    None,
                )
                .await;
                update(|snapshot| {
                    if snapshot.status == "online" {
                        snapshot.shell.compose_chat = chat;
                        snapshot.shell.compose_state = "ready";
                    }
                });
            });
        }
        _ => {}
    }
}

#[derive(Deserialize)]
struct ComposeContact {
    name: String,
    number: String,
}

#[derive(Deserialize)]
struct ComposeGroup {
    name: String,
    members: Vec<String>,
}

async fn create_conversation(
    client: &Client,
    kind: &str,
    value: &str,
) -> Option<(String, String, Option<ContactName>)> {
    if !client.is_logged_in() {
        return None;
    }
    if kind == "compose-contact" {
        let contact: ComposeContact = serde_json::from_str(value).ok()?;
        let name = contact.name.trim();
        let number = contact.number.trim();
        if name.is_empty()
            || name.chars().count() > 100
            || !(7..=15).contains(&number.len())
            || !number.bytes().all(|byte| byte.is_ascii_digit())
        {
            return None;
        }
        let jid = Jid::pn(number);
        let registered = client
            .contacts()
            .is_on_whatsapp(std::slice::from_ref(&jid))
            .await
            .ok()?;
        if !registered.iter().any(|item| item.is_registered) {
            return None;
        }
        client
            .chat_actions()
            .save_contact(&jid, Some(name.to_owned()), None, false)
            .await
            .ok()?;
        let id = jid.to_non_ad_string();
        return Some((
            id.clone(),
            name.to_owned(),
            Some(ContactName {
                id,
                name: name.to_owned(),
                saved: true,
            }),
        ));
    }
    let group: ComposeGroup = serde_json::from_str(value).ok()?;
    let name = group.name.trim();
    if name.is_empty() || name.chars().count() > 100 || group.members.is_empty() {
        return None;
    }
    let members: Vec<_> = group
        .members
        .iter()
        .map(|value| value.parse::<Jid>())
        .collect::<Result<_, _>>()
        .ok()?;
    if members
        .iter()
        .any(|member| !(member.is_pn() || member.is_lid()))
    {
        return None;
    }
    let options = whatsapp_rust::GroupCreateOptions::new(name).with_participants(
        members
            .into_iter()
            .map(whatsapp_rust::GroupParticipantOptions::new)
            .collect(),
    );
    let created = client.groups().create_group(options).await.ok()?;
    Some((
        created.metadata.id.to_non_ad_string(),
        name.to_owned(),
        None,
    ))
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
    let saved_device = database
        .list_devices()
        .await
        .map_err(|_| "storage_error")?
        .into_iter()
        .find(|device| device.id == 1 && device.linked);
    let saved_link = saved_device.is_some();
    let archive_path = path.to_str().ok_or("storage_error")?.to_owned();
    let (archive, chats, calls, favorites, lists) = tokio::task::spawn_blocking(move || {
        let mut archive = RecentArchive::open(&archive_path, &pragma).ok()?;
        archive.migrate().ok()?;
        let chats = if saved_link {
            archive.chats().ok()?
        } else {
            let directory = Path::new(&archive_path).parent()?;
            archive.retain_before_pairing(directory, &pragma).ok()?;
            Vec::new()
        };
        let calls = archive.calls().ok()?;
        let favorites = archive.favorites().ok()?;
        let lists = archive.chat_lists().ok()?;
        Some((
            Arc::new(Mutex::new(archive)),
            chats,
            calls,
            favorites,
            lists,
        ))
    })
    .await
    .map_err(|_| "storage_error")?
    .ok_or("storage_error")?;
    update(|snapshot| {
        if let Some(device) = saved_device {
            snapshot.account_name = device.push_name;
            snapshot.account_phone = device
                .pn
                .map(|id| id.to_non_ad_string())
                .unwrap_or_default();
            snapshot.account_lid = device
                .lid
                .map(|id| id.to_non_ad_string())
                .unwrap_or_default();
        }
        snapshot.chats = chats;
        snapshot.local_ready = saved_link;
        snapshot.shell.calls = calls;
        snapshot.shell.favorites = favorites;
        snapshot.shell.lists = lists;
    });
    let sync_archive = Arc::clone(&archive);
    let inbound_archive = Arc::clone(&archive);
    let metadata_archive = Arc::clone(&archive);
    let shell_archive = Arc::clone(&archive);
    let contact_archive = Arc::clone(&archive);
    let contacts_recovered = Arc::new(AtomicBool::new(false));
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
                let contact_archive = Arc::clone(&contact_archive);
                let contacts_recovered = Arc::clone(&contacts_recovered);
                async move {
                    let logged_out = matches!(&*event, Event::LoggedOut(_));
                    let connected = matches!(&*event, Event::Connected(_)) && client.is_logged_in();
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
                                snapshot.video_load = None;
                                snapshot.avatars.clear();
                                snapshot.account_name.clear();
                                snapshot.account_phone.clear();
                                snapshot.account_lid.clear();
                                snapshot.shell = ShellSnapshot::new();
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
                    if connected && !contacts_recovered.swap(true, Ordering::AcqRel) {
                        tokio::spawn(recover_contact_names(Arc::clone(&client), contact_archive));
                    }
                    if logged_out {
                        {
                            let mut core = CORE.lock().expect("session state");
                            core.pending_history.clear();
                            core.prefetched_chats.clear();
                            core.background_history.clear();
                            core.group_requests.clear();
                            core.avatar_pending.clear();
                        }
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
                shell::publish_statuses(recent.take_statuses());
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
                            let action = &update.action;
                            let phone = action
                                .pn_jid
                                .as_deref()
                                .and_then(|value| value.parse::<Jid>().ok());
                            let lid = action
                                .lid_jid
                                .as_deref()
                                .and_then(|value| value.parse::<Jid>().ok());
                            let pair = contact_address_pair(
                                phone.as_ref().unwrap_or(&update.jid),
                                lid.as_ref().unwrap_or(&update.jid),
                            );
                            let pair = match pair {
                                Some(pair) => Some(pair),
                                None => cached_contact_pair(&client, &update.jid).await,
                            };
                            let name = [action.full_name.as_deref(), action.first_name.as_deref()]
                                .into_iter()
                                .flatten()
                                .map(str::trim)
                                .find(|name| !name.is_empty())
                                .map(str::to_owned);
                            let names = name
                                .map(|name| ContactName {
                                    id: update.jid.to_non_ad_string(),
                                    name,
                                    saved: true,
                                })
                                .into_iter()
                                .collect();
                            record_history(
                                archive,
                                CachedHistory {
                                    names,
                                    addresses: pair.into_iter().collect(),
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
                            if !supported_chat(&source.chat) {
                                return;
                            }
                            let ids: Vec<String> = receipt
                                .message_ids
                                .iter()
                                .map(ToString::to_string)
                                .collect();
                            if matches!(
                                receipt.r#type,
                                ReceiptType::ReadSelf | ReceiptType::PlayedSelf
                            ) {
                                let forms = address_forms(&client, &source.chat).await;
                                let _ = tokio::task::spawn_blocking(move || {
                                    let mut archive = archive.lock().expect("recent archive");
                                    if archive.read_through(&forms, &ids).is_ok()
                                        && let Ok(chats) = archive.chats()
                                    {
                                        update(|snapshot| {
                                            if !matches!(snapshot.status, "unlinked" | "stopping") {
                                                snapshot.chats = chats;
                                            }
                                        });
                                    }
                                })
                                .await;
                                return;
                            }
                            let own_chat = client.pn().is_some_and(|jid| {
                                jid.to_non_ad_string() == source.chat.to_non_ad_string()
                            }) || client.lid().is_some_and(|jid| {
                                jid.to_non_ad_string() == source.chat.to_non_ad_string()
                            });
                            if source.is_from_me
                                && !(own_chat && receipt.r#type == ReceiptType::Sender)
                            {
                                return;
                            }
                            let stage = match receipt.r#type {
                                ReceiptType::Delivered | ReceiptType::Inactive => 2,
                                ReceiptType::Read | ReceiptType::Played => 3,
                                ReceiptType::Sender if own_chat => 3,
                                ReceiptType::Sent => 1,
                                _ => return,
                            };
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
                                    if let Ok(chats) = archive.chats() {
                                        update(|snapshot| snapshot.chats = chats);
                                    }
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
        .on_event_for(
            &[
                EventKind::CallLogHistory,
                EventKind::CallLogSync,
                EventKind::FavoritesUpdate,
                EventKind::MarkChatAsReadUpdate,
            ],
            move |event, client| {
                let archive = Arc::clone(&shell_archive);
                async move {
                    if let Event::MarkChatAsReadUpdate(evt) = &*event {
                        if let Some(read) = evt.action.read {
                            let ids = address_forms(&client, &evt.jid).await;
                            let unread = ids
                                .into_iter()
                                .map(|id| (id, i64::from(!read), evt.timestamp.timestamp()))
                                .collect();
                            record_history(
                                archive,
                                CachedHistory {
                                    unread,
                                    ..CachedHistory::default()
                                },
                                None,
                            )
                            .await;
                        }
                        return;
                    }
                    if let Event::FavoritesUpdate(evt) = &*event {
                        let mut ids = Vec::new();
                        for entry in &evt.action.favorites {
                            if let Some(jid) =
                                entry.id.as_deref().and_then(|id| id.parse::<Jid>().ok())
                            {
                                ids.extend(address_forms(&client, &jid).await);
                            }
                        }
                        ids.sort_unstable();
                        ids.dedup();
                        let _ = tokio::task::spawn_blocking(move || {
                            let mut archive = archive.lock().expect("recent archive");
                            if matches!(
                                CORE.lock().expect("session state").snapshot.status,
                                "unlinked" | "stopping"
                            ) {
                                return;
                            }
                            if archive.set_shell_value("favorites", &ids).is_ok() {
                                update(|snapshot| snapshot.shell.favorites = ids);
                            }
                        })
                        .await;
                        return;
                    }
                    let call = match &*event {
                        Event::CallLogHistory(evt) => {
                            evt.record.call_id.as_deref().and_then(|id| {
                                Call::parse(
                                    id,
                                    evt.call_creator_jid.as_ref(),
                                    evt.from_me,
                                    &evt.record,
                                )
                            })
                        }
                        Event::CallLogSync(evt) => Call::parse(
                            &evt.call_id,
                            Some(&evt.call_creator_jid),
                            Some(evt.from_me),
                            &evt.record,
                        ),
                        _ => None,
                    };
                    if let Some(call) = call {
                        let _ = tokio::task::spawn_blocking(move || {
                            let mut archive = archive.lock().expect("recent archive");
                            if matches!(
                                CORE.lock().expect("session state").snapshot.status,
                                "unlinked" | "stopping"
                            ) {
                                return;
                            }
                            if archive.file_call(&call).is_ok()
                                && let Ok(calls) = archive.calls()
                            {
                                update(|snapshot| snapshot.shell.calls = calls);
                            }
                        })
                        .await;
                    }
                }
            },
        )
        .on_message(move |ctx| {
            let archive = Arc::clone(&inbound_archive);
            async move {
                let source = &ctx.info.source;
                if ctx.info.is_status_stanza {
                    if !source.chat.is_status_broadcast() {
                        return;
                    }
                    let timestamp = ctx.info.timestamp.timestamp();
                    if timestamp > now() - 86_400
                        && let Some(text) = message_preview(&ctx.message)
                    {
                        let status = shell::Status {
                            id: ctx.info.id.to_string(),
                            author: source.sender.to_non_ad_string(),
                            sender: ctx.info.push_name.to_string(),
                            text,
                            timestamp,
                        };
                        shell::publish_statuses(vec![status]);
                    }
                    return;
                }
                if !supported_chat(&source.chat) {
                    return;
                }
                if let Some((key, edited)) = edit_payload(&ctx.message) {
                    let Some(id) = key.id.as_ref().filter(|id| !id.is_empty()) else {
                        return;
                    };
                    let Some(text) = message_preview(edited) else {
                        return;
                    };
                    let chat = source.chat.to_non_ad_string();
                    let author = if source.chat.is_group() {
                        source.sender.to_string()
                    } else {
                        chat.clone()
                    };
                    record_history(
                        archive,
                        CachedHistory {
                            edits: vec![MessageEdit {
                                chat,
                                id: id.clone(),
                                outgoing: source.is_from_me,
                                author,
                                text,
                                timestamp_ms: ctx.info.timestamp.timestamp_millis(),
                            }],
                            ..CachedHistory::default()
                        },
                        None,
                    )
                    .await;
                    return;
                }
                let alternate = if source.is_from_me {
                    source.recipient_alt.as_ref()
                } else {
                    source.sender_alt.as_ref()
                };
                let peer = if source.is_group {
                    &source.sender
                } else {
                    &source.chat
                };
                let addresses = alternate
                    .and_then(|alternate| contact_address_pair(peer, alternate))
                    .into_iter()
                    .collect();
                let names = (!source.is_from_me && !ctx.info.push_name.trim().is_empty())
                    .then(|| ContactName {
                        id: peer.to_non_ad_string(),
                        name: ctx.info.push_name.trim().to_owned(),
                        saved: false,
                    })
                    .into_iter()
                    .collect();
                let Some(text) = message_preview(&ctx.message) else {
                    return;
                };
                let calls = Call::from_chat_message(
                    &ctx.message,
                    &source.chat.to_non_ad_string(),
                    ctx.info.id.as_str(),
                    source.is_from_me,
                    ctx.info.timestamp.timestamp(),
                )
                .into_iter()
                .collect();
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
                    image: chat_image(&ctx.message),
                    video: chat_video(&ctx.message),
                    location: chat_location(&ctx.message),
                    contacts: chat_contacts(&ctx.message),
                    poll: chat_poll(&ctx.message),
                    outgoing: source.is_from_me,
                    delivery: i64::from(source.is_from_me),
                    timestamp: ctx.info.timestamp.timestamp(),
                    ..Message::default()
                };
                let count_new_incoming =
                    CORE.lock().expect("session state").reading_chat != message.chat;
                record_history(
                    archive,
                    CachedHistory {
                        count_new_incoming,
                        names,
                        addresses,
                        calls,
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
    let started = std::time::Instant::now();
    let mut connection_tick = tokio::time::interval(Duration::from_secs(1));
    connection_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let mut history_tick = tokio::time::interval(Duration::from_secs(4));
    history_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    loop {
        tokio::select! {
            _ = &mut handle => break,
            _ = connection_tick.tick() => {
                let mut core = CORE.lock().expect("session state");
                let snapshot = &mut core.snapshot;
                if matches!(snapshot.status, "connecting" | "reconnecting" | "syncing" | "connection_retry") {
                    let status = if client.is_session_ready() && client.is_logged_in() {
                        "online"
                    } else if client.is_logged_in() {
                        "syncing"
                    } else if snapshot.local_ready && started.elapsed() >= Duration::from_secs(15) {
                        "connection_retry"
                    } else {
                        "connecting"
                    };
                    if status != snapshot.status {
                        snapshot.set_status(status);
                        if status == "online" {
                            snapshot.local_ready = true;
                            publish_account(snapshot, &client);
                        }
                        snapshot.revision = snapshot.revision.wrapping_add(1);
                    }
                }
            }
            _ = history_tick.tick() => {
                prefetch_missing_history(&client, Arc::clone(&archive)).await;
                shell::publish_statuses(Vec::new());
            },
            command = commands.recv() => {
                let (address, text, image, reply, attachment) = match command {
                    Some(Command::Send { chat, text, image, reply, attachment }) => (chat, text, image, reply, attachment),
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
                    Some(Command::Shell { kind, value }) => {
                        shell_action(&client, Arc::clone(&archive), kind, value).await;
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
                let quoted = if let Some(reply) = reply {
                    let archive = Arc::clone(&archive);
                    let target = address.clone();
                    let original = tokio::task::spawn_blocking(move || {
                        archive.lock().expect("recent archive")
                            .message_for_reply(&target, &reply.id, &reply.author, reply.outgoing).ok().flatten()
                    }).await.ok().flatten();
                    let Some(original) = original else {
                        update(|snapshot| { snapshot.sending = false; snapshot.send_failed = true; });
                        continue;
                    };
                    let participant = if original.outgoing {
                        if chat.is_lid() { client.lid().or_else(|| client.pn()) }
                        else { client.pn().or_else(|| client.lid()) }.map(|jid| jid.to_non_ad_string())
                    } else {
                        Some(original.author.clone())
                    };
                    let Some(participant) = participant.filter(|id| id.parse::<Jid>().is_ok()) else {
                        update(|snapshot| { snapshot.sending = false; snapshot.send_failed = true; });
                        continue;
                    };
                    use whatsapp_rust::wacore::proto_helpers::MessageBuilderExt;
                    let mut context = wa::ContextInfo::default();
                    context.stanza_id = Some(original.id);
                    context.participant = Some(participant);
                    context.quoted_message = whatsapp_rust::prelude::MessageField::some(wa::Message::text(original.text));
                    Some(context)
                } else { None };
                let mut sent_image_bytes = None;
                let mut sent_video_file = None;
                let sent = if let Some(attachment) = attachment {
                    let data = image.unwrap_or_default();
                    let data = if matches!(attachment, attachment::Attachment::Video { .. }) {
                        let directory = archive.lock().expect("recent archive").media_directory().to_path_buf();
                        let Ok((data, stage)) = tokio::task::spawn_blocking(move || {
                            let stage = stage_local_video(&directory, &data);
                            (data, stage)
                        }).await else {
                            update(|snapshot| { snapshot.sending = false; snapshot.send_failed = true; });
                            continue;
                        };
                        sent_video_file = stage;
                        data
                    } else {
                        data
                    };
                    attachment.send(&client, chat, data, quoted).await
                } else if let Some(bytes) = image {
                    use whatsapp_rust::media::{ImageOptions, image_message};
                    use whatsapp_rust::upload::UploadOptions;
                    use whatsapp_rust::wacore::download::MediaType;
                    let upload = client.upload(bytes.clone(), MediaType::Image, UploadOptions::default()).await;
                    match upload {
                        Ok(upload) => {
                            sent_image_bytes = Some(bytes);
                            let mut options = if text.is_empty() { ImageOptions::default() }
                                else { ImageOptions::default().with_caption(text.clone()) };
                            if let Some(context) = quoted {
                                options = options.with_context_info(Box::new(context));
                            }
                            client.send_message(chat, image_message(upload, options)).await.ok()
                        }
                        Err(_) => None,
                    }
                } else if let Some(context) = quoted {
                    use whatsapp_rust::wacore::proto_helpers::MessageBuilderExt;
                    let mut message = wa::Message::text(text.clone());
                    message.set_context_info(context);
                    client.send_message(chat, message).await.ok()
                } else {
                    client.send_text(chat, text.clone()).await.ok()
                };
                let failed = sent.is_none();
                if let Some(sent) = sent {
                    let descriptor = chat_image(&sent.message);
                    let image_path = if let (Some(image), Some(bytes)) = (&descriptor, sent_image_bytes) {
                        let archive = Arc::clone(&archive);
                        let image = image.clone();
                        tokio::task::spawn_blocking(move || {
                            let path = archive.lock().ok()?.image_cache_path(&image, &bytes);
                            cache_image(path, &bytes)?.into_os_string().into_string().ok()
                        }).await.ok().flatten().unwrap_or_default()
                    } else {
                        String::new()
                    };
                    let video = chat_video(&sent.message);
                    let video_path = if let (Some(video), Some(file)) = (&video, sent_video_file) {
                        let target = archive.lock().expect("recent archive").video_cache_path(video);
                        tokio::task::spawn_blocking(move || {
                            file.persist(&target).ok()?;
                            target.into_os_string().into_string().ok()
                        }).await.ok().flatten().unwrap_or_default()
                    } else {
                        String::new()
                    };
                    let message = Message {
                        id: sent.message_id.to_string(),
                        chat: address,
                        text: message_preview(&sent.message).unwrap_or(text),
                        quote: quoted_text(&sent.message),
                        image: descriptor,
                        video,
                        location: chat_location(&sent.message),
                        contacts: chat_contacts(&sent.message),
                        poll: chat_poll(&sent.message),
                        video_path,
                        image_path,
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
            core.notifications.clear();
            core.pending_history.clear();
            core.prefetched_chats.clear();
            core.background_history.clear();
            core.group_requests.clear();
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
    enqueue_send(chat, text, None, None, None)
}

/// Send text as a reply to an archived message.
///
/// # Safety
/// All three pointers must remain readable and NUL-terminated during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn wa_send_reply(
    chat: *const c_char,
    text: *const c_char,
    reply: *const c_char,
) -> bool {
    if chat.is_null() || text.is_null() || reply.is_null() {
        return false;
    }
    // SAFETY: The synchronous Node-API caller owns these strings.
    let (Ok(chat), Ok(text), Ok(reply)) = (
        unsafe { CStr::from_ptr(chat) }.to_str(),
        unsafe { CStr::from_ptr(text) }.to_str(),
        unsafe { CStr::from_ptr(reply) }.to_str(),
    ) else {
        return false;
    };
    let Ok(reply) = serde_json::from_str::<ReplyTarget>(reply) else {
        return false;
    };
    enqueue_send(chat, text, None, Some(reply), None)
}

/// Copy a camera JPEG owned by the synchronous Node-API caller into the send queue.
///
/// # Safety
/// The two strings must be NUL-terminated. JPEG bytes must be readable for the given length.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn wa_send_photo(
    chat: *const c_char,
    text: *const c_char,
    image: *const u8,
    length: usize,
    reply: *const c_char,
) -> bool {
    if chat.is_null()
        || text.is_null()
        || image.is_null()
        || !(4..=12 * 1024 * 1024).contains(&length)
    {
        return false;
    }
    // SAFETY: Buffers are validated and owned by the caller until this call returns.
    let (Ok(chat), Ok(text)) = (
        unsafe { CStr::from_ptr(chat) }.to_str(),
        unsafe { CStr::from_ptr(text) }.to_str(),
    ) else {
        return false;
    };
    // SAFETY: Node-API provided a readable Uint8Array of this length.
    let jpeg = unsafe { std::slice::from_raw_parts(image, length) };
    if !jpeg.starts_with(&[0xff, 0xd8, 0xff]) {
        return false;
    }
    // SAFETY: Node-API provides a readable NUL-terminated reply selector.
    let reply = if reply.is_null() {
        None
    } else {
        let Ok(value) = unsafe { CStr::from_ptr(reply) }.to_str() else {
            return false;
        };
        if value.is_empty() {
            None
        } else {
            let Ok(target) = serde_json::from_str::<ReplyTarget>(value) else {
                return false;
            };
            Some(target)
        }
    };
    enqueue_send(chat, text, Some(jpeg.to_vec()), reply, None)
}

/// Queue a confirmed document or structured attachment.
///
/// # Safety
/// The chat and attachment JSON must be NUL-terminated. Data must be readable for length bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn wa_send_attachment(
    chat: *const c_char,
    payload: *const c_char,
    data: *const u8,
    length: usize,
) -> bool {
    if chat.is_null() || payload.is_null() || (length > 0 && data.is_null()) {
        return false;
    }
    // SAFETY: Node-API owns all the argument buffers until this call returns.
    let (Ok(chat), Ok(payload)) = (
        unsafe { CStr::from_ptr(chat) }.to_str(),
        unsafe { CStr::from_ptr(payload) }.to_str(),
    ) else {
        return false;
    };
    let Ok(mut attachment) = serde_json::from_str::<attachment::Attachment>(payload) else {
        return false;
    };
    if !attachment.valid(length) {
        return false;
    }
    // SAFETY: Non-empty input was validated and is readable for the stated length.
    let data = (length > 0).then(|| unsafe { std::slice::from_raw_parts(data, length) }.to_vec());
    let reply = attachment.take_reply();
    enqueue_send(chat, "", data, reply, Some(attachment))
}

fn enqueue_send(
    chat: &str,
    text: &str,
    image: Option<Vec<u8>>,
    reply: Option<ReplyTarget>,
    attachment: Option<attachment::Attachment>,
) -> bool {
    let text = text.trim();
    if (text.is_empty() && image.is_none() && attachment.is_none()) || text.len() > MAX_TEXT_BYTES {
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
            image,
            reply,
            attachment,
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

/// Request a data operation from a top-level phone page.
///
/// # Safety
/// Both strings must remain readable and NUL-terminated during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn wa_shell_action(kind: *const c_char, value: *const c_char) -> bool {
    if kind.is_null() || value.is_null() {
        return false;
    }
    // SAFETY: Node-API owns both synchronous string buffers.
    let (Ok(kind), Ok(value)) = (
        unsafe { CStr::from_ptr(kind) }.to_str(),
        unsafe { CStr::from_ptr(value) }.to_str(),
    ) else {
        return false;
    };
    let mut core = CORE.lock().expect("session state");
    let Some(sender) = &core.sender else {
        return false;
    };
    if kind == "calls" && core.snapshot.shell.calls_state == "loading" {
        return true;
    }
    let message_action = matches!(
        kind,
        "message-react" | "message-forward" | "message-delete" | "message-edit"
    );
    if message_action
        && (core.snapshot.status != "online"
            || core.snapshot.shell.message_action_state == "loading")
    {
        return false;
    }
    let composing = matches!(kind, "compose" | "compose-group" | "compose-contact");
    if composing && core.snapshot.shell.compose_state == "loading" {
        return false;
    }
    if sender
        .try_send(Command::Shell {
            kind: kind.to_owned(),
            value: value.to_owned(),
        })
        .is_err()
    {
        return false;
    }
    if kind == "calls" {
        core.snapshot.shell.calls_state = "loading";
        core.snapshot.revision = core.snapshot.revision.wrapping_add(1);
    }
    if kind == "profile-name" {
        core.snapshot.shell.profile_save_state = "loading";
        core.snapshot.revision = core.snapshot.revision.wrapping_add(1);
    }
    if kind == "community-create" {
        core.snapshot.shell.community_create_state = "loading";
        core.snapshot.revision = core.snapshot.revision.wrapping_add(1);
    }
    if message_action {
        core.snapshot.shell.message_action_state = "loading";
        core.snapshot.revision = core.snapshot.revision.wrapping_add(1);
    }
    if composing {
        core.snapshot.shell.compose_chat.clear();
        core.snapshot.shell.compose_state = "loading";
        core.snapshot.revision = core.snapshot.revision.wrapping_add(1);
    }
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

/// Update the actively viewed chat and return queued notifications as an owned JSON string.
///
/// # Safety
/// `reading` must be null or point to a live NUL-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn wa_notifications(reading: *const c_char) -> *mut c_char {
    if reading.is_null() {
        return std::ptr::null_mut();
    }
    // SAFETY: the bridge keeps this buffer alive for the synchronous call.
    let Ok(reading) = unsafe { CStr::from_ptr(reading) }.to_str() else {
        return std::ptr::null_mut();
    };
    let mut core = CORE.lock().expect("session state");
    if core.reading_chat != reading {
        reading.clone_into(&mut core.reading_chat);
    }
    if core.notifications.is_empty() {
        return std::ptr::null_mut();
    }
    let queued = std::mem::take(&mut core.notifications);
    serde_json::to_string(&queued)
        .ok()
        .and_then(|json| CString::new(json).ok())
        .map_or(std::ptr::null_mut(), CString::into_raw)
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
