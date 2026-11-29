//! Data for the account's top-level phone tabs.

use super::{CORE, Client, Jid, supported_chat, update, wa};
use serde::{Deserialize, Serialize};
use std::sync::Arc;
use std::time::Duration;

#[derive(Clone, Deserialize, Serialize)]
pub(super) struct Call {
    pub id: String,
    pub chat: String,
    pub direction: String,
    pub timestamp: i64,
    pub video: bool,
    pub duration: i64,
}

#[derive(Clone, Deserialize, Serialize)]
pub(super) struct ChatList {
    pub name: String,
    pub chats: Vec<String>,
}

#[derive(Clone, Serialize)]
pub(super) struct DirectoryEntry {
    pub id: String,
    pub title: String,
    pub subtitle: String,
}

#[derive(Clone, Serialize)]
pub(super) struct Status {
    pub id: String,
    pub author: String,
    pub sender: String,
    pub text: String,
    pub timestamp: i64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct ShellSnapshot {
    pub calls: Vec<Call>,
    pub calls_state: &'static str,
    pub favorites: Vec<String>,
    pub lists: Vec<ChatList>,
    pub statuses: Vec<Status>,
    pub channels: Vec<DirectoryEntry>,
    pub communities: Vec<DirectoryEntry>,
    pub channels_state: &'static str,
    pub profile_save_state: &'static str,
    pub community_create_state: &'static str,
    pub communities_state: &'static str,
    pub message_action_state: &'static str,
    pub compose_state: &'static str,
    pub compose_chat: String,
    pub contacts: Vec<DirectoryEntry>,
}

impl ShellSnapshot {
    pub const fn new() -> Self {
        Self {
            calls: Vec::new(),
            calls_state: "idle",
            favorites: Vec::new(),
            lists: Vec::new(),
            statuses: Vec::new(),
            channels: Vec::new(),
            communities: Vec::new(),
            channels_state: "idle",
            communities_state: "idle",
            community_create_state: "idle",
            profile_save_state: "idle",
            message_action_state: "idle",
            compose_state: "idle",
            compose_chat: String::new(),
            contacts: Vec::new(),
        }
    }
}

pub(super) fn publish_statuses(entries: Vec<Status>) {
    let limit = super::now() - 86_400;
    let mut core = CORE.lock().expect("session state");
    if matches!(core.snapshot.status, "unlinked" | "stopping") {
        return;
    }
    let statuses = &mut core.snapshot.shell.statuses;
    let before = statuses.len();
    statuses.retain(|entry| entry.timestamp > limit);
    let mut changed = statuses.len() != before;
    for entry in entries.into_iter().filter(|entry| entry.timestamp > limit) {
        if !statuses
            .iter()
            .any(|known| known.id == entry.id && known.author == entry.author)
        {
            statuses.push(entry);
            changed = true;
        }
    }
    if changed {
        statuses.sort_by_key(|entry| std::cmp::Reverse(entry.timestamp));
        core.snapshot.revision = core.snapshot.revision.wrapping_add(1);
    }
}

impl Call {
    pub fn from_chat_message(
        message: &wa::Message,
        chat: &str,
        id: &str,
        outgoing: bool,
        timestamp: i64,
    ) -> Option<Self> {
        use wa::message::call_log_message::CallOutcome;
        use whatsapp_rust::prelude::MessageExt;
        let entry = message.get_base_message().call_log_messsage.as_option()?;
        let direction = match entry.call_outcome {
            Some(CallOutcome::ONGOING) => return None,
            _ if outgoing => "outgoing",
            Some(CallOutcome::CONNECTED | CallOutcome::ACCEPTED_ELSEWHERE) | None => "incoming",
            _ => "missed",
        };
        Some(Self {
            id: format!("chat:{chat}:{id}"),
            chat: chat.to_owned(),
            direction: direction.to_owned(),
            timestamp,
            video: entry.is_video.unwrap_or(false),
            duration: entry.duration_secs.unwrap_or(0).max(0),
        })
    }
}
impl Call {
    pub fn parse(
        id: &str,
        creator: Option<&Jid>,
        from_me: Option<bool>,
        record: &wa::CallLogRecord,
    ) -> Option<Self> {
        use wa::call_log_record::CallResult;
        let outgoing = from_me?;
        let direction = match record.call_result? {
            CallResult::UPCOMING | CallResult::ONGOING | CallResult::INVALID => return None,
            _ if outgoing => "outgoing",
            CallResult::CONNECTED | CallResult::ACCEPTEDELSEWHERE => "incoming",
            _ => "missed",
        };
        let chat = record
            .group_jid
            .as_deref()
            .and_then(|value| value.parse::<Jid>().ok())
            .or_else(|| {
                if outgoing {
                    record
                        .participants
                        .iter()
                        .filter_map(|member| member.user_jid.as_deref())
                        .filter_map(|value| value.parse::<Jid>().ok())
                        .find(|member| {
                            creator.is_none_or(|own| member.to_non_ad() != own.to_non_ad())
                        })
                } else {
                    creator.cloned()
                }
            })?;
        supported_chat(&chat).then(|| Self {
            id: id.to_owned(),
            chat: chat.to_non_ad_string(),
            direction: direction.to_owned(),
            timestamp: record.start_time.unwrap_or(0),
            video: record.is_video.unwrap_or(false),
            duration: record.duration.unwrap_or(0).max(0),
        })
    }
}

pub(super) fn refresh_directory(client: &Arc<Client>, channels: bool) {
    let field = |shell: &mut ShellSnapshot| {
        if channels {
            shell.channels_state
        } else {
            shell.communities_state
        }
    };
    {
        let mut core = CORE.lock().expect("session state");
        if core.snapshot.status != "online" || field(&mut core.snapshot.shell) == "loading" {
            return;
        }
        if channels {
            core.snapshot.shell.channels_state = "loading";
        } else {
            core.snapshot.shell.communities_state = "loading";
        }
        core.snapshot.revision = core.snapshot.revision.wrapping_add(1);
    }
    let client = Arc::clone(client);
    tokio::spawn(async move {
        let result = tokio::time::timeout(Duration::from_secs(15), async {
            if channels {
                let items = client.newsletter().list_subscribed().await.ok()?;
                Some(
                    items
                        .into_iter()
                        .map(|item| DirectoryEntry {
                            id: item.jid.to_non_ad_string(),
                            title: item.name,
                            subtitle: item.description.unwrap_or_default(),
                        })
                        .collect(),
                )
            } else {
                let items = client.community().list_participating().await.ok()?;
                Some(
                    items
                        .into_iter()
                        .map(|item| DirectoryEntry {
                            id: item.id.to_non_ad_string(),
                            title: item.subject.unwrap_or_else(|| "社群".into()),
                            subtitle: item
                                .participant_count
                                .map(|count| format!("{count} 位成员"))
                                .unwrap_or_default(),
                        })
                        .collect(),
                )
            }
        })
        .await
        .ok()
        .flatten();
        update(|snapshot| {
            if matches!(snapshot.status, "unlinked" | "stopping") {
                return;
            }
            let (state, entries) = if channels {
                (
                    &mut snapshot.shell.channels_state,
                    &mut snapshot.shell.channels,
                )
            } else {
                (
                    &mut snapshot.shell.communities_state,
                    &mut snapshot.shell.communities,
                )
            };
            if let Some(result) = result {
                *entries = result;
                *state = "ready";
            } else {
                *state = "failed";
            }
        });
    });
}
