//! Consume the recent conversation snapshot sent by the primary device.

use super::recent::{CachedHistory, ContactName, GroupDelivery};
use super::{
    GroupInfo, GroupMember, Message, RecentChat, chat_contacts, chat_image, chat_location,
    chat_poll, chat_video, edit_payload, message_preview, quoted_text, supported_chat,
};
use std::collections::{BTreeMap, BTreeSet};
use whatsapp_rust::prelude::{Jid, wa};
use whatsapp_rust::wacore::types::events::LazyHistorySync;
use whatsapp_rust::wacore_binary::JidExt;

#[derive(Default)]
pub(super) struct RecentHistory {
    batch: CachedHistory,
    reached_end: BTreeSet<String>,
    phone_by_lid: BTreeMap<String, String>,
    statuses: Vec<super::shell::Status>,
    message_names: BTreeMap<String, (u64, String)>,
}

impl RecentHistory {
    fn read_chat(&mut self, conversation: wa::Conversation) {
        let Ok(jid) = conversation.id.parse::<Jid>() else {
            return;
        };
        if !supported_chat(&jid) || conversation.locked == Some(true) {
            return;
        }
        let chat = jid.to_non_ad_string();
        if jid.is_pn() {
            self.learn_address_pair(Some(&chat), conversation.lid_jid.as_deref());
        } else if jid.is_lid() {
            self.learn_address_pair(conversation.pn_jid.as_deref(), Some(&chat));
        }
        use wa::conversation::EndOfHistoryTransferType as End;
        if matches!(
            conversation.end_of_history_transfer_type,
            Some(
                End::COMPLETE_AND_NO_MORE_MESSAGE_REMAIN_ON_PRIMARY
                    | End::COMPLETE_ON_DEMAND_SYNC_WITH_MORE_MSG_ON_PRIMARY_BUT_NO_ACCESS
            )
        ) {
            self.reached_end.insert(chat.clone());
        }
        let mut timestamp = conversation
            .last_msg_timestamp
            .unwrap_or(0)
            .max(conversation.conversation_timestamp.unwrap_or(0));
        let title = conversation
            .display_name
            .filter(|name| !name.is_empty())
            .or(conversation.name)
            .unwrap_or_default();
        if jid.is_group() && !conversation.participant.is_empty() {
            let mut members = Vec::new();
            for participant in &conversation.participant {
                let Ok(id) = participant.user_jid.parse::<Jid>() else {
                    continue;
                };
                if !(id.is_pn() || id.is_lid()) {
                    continue;
                }
                let number = if id.is_pn() {
                    format!("+{}", id.user_base())
                } else {
                    String::new()
                };
                use wa::group_participant::Rank;
                members.push(GroupMember {
                    id: id.to_non_ad_string(),
                    name: number,
                    admin: matches!(participant.rank, Some(Rank::ADMIN | Rank::SUPERADMIN)),
                });
            }
            self.batch.groups.push(GroupInfo {
                id: chat.clone(),
                subject: title.clone(),
                description: conversation.description.unwrap_or_default(),
                total: members.len(),
                members,
                current: false,
                from_messages: false,
            });
        }
        for entry in &conversation.messages {
            let Some(info) = entry.message.as_option() else {
                continue;
            };
            let Some(key) = info.key.as_option() else {
                continue;
            };
            let Some(id) = key.id.as_ref().filter(|value| !value.is_empty()) else {
                continue;
            };
            let sent_at = info.message_timestamp.unwrap_or(0);
            timestamp = timestamp.max(sent_at);
            let author = if jid.is_group() {
                key.participant
                    .as_deref()
                    .or(info.participant.as_deref())
                    .and_then(|id| id.parse::<Jid>().ok())
                    .filter(|id| id.is_pn() || id.is_lid())
                    .map(|id| id.to_non_ad_string())
                    .unwrap_or_default()
            } else {
                chat.clone()
            };
            if !key.from_me.unwrap_or_default()
                && !author.is_empty()
                && let Some(name) = info
                    .push_name
                    .as_deref()
                    .map(str::trim)
                    .filter(|name| !name.is_empty())
            {
                let current = self.message_names.entry(author.clone()).or_default();
                if current.1.is_empty() || sent_at > current.0 {
                    *current = (sent_at, name.to_owned());
                }
            }
            // The preview does not yet implement expiration or view-once semantics.
            if info.ephemeral_duration.is_some_and(|duration| duration > 0)
                || conversation
                    .ephemeral_expiration
                    .is_some_and(|duration| duration > 0)
            {
                continue;
            }
            let Some(body) = info.message.as_option() else {
                continue;
            };
            if let Some(call) = super::shell::Call::from_chat_message(
                body,
                &chat,
                id,
                key.from_me.unwrap_or(false),
                i64::try_from(sent_at).unwrap_or(0),
            ) {
                self.batch.calls.push(call);
            }
            let edit = edit_payload(body);
            let (id, content) = match edit {
                Some((target, content)) => {
                    match target.id.as_ref().filter(|value| !value.is_empty()) {
                        Some(id) => (id, content),
                        None => continue,
                    }
                }
                None => (id, body),
            };
            let Some(text) = message_preview(content) else {
                continue;
            };
            let edited_at = if edit.is_some() || body.edited_message.is_set() {
                i64::try_from(sent_at).unwrap_or(0).saturating_mul(1000)
            } else {
                0
            };
            let mut delivery: i64 = match info.status {
                Some(wa::web_message_info::Status::READ | wa::web_message_info::Status::PLAYED) => {
                    3
                }
                Some(wa::web_message_info::Status::DELIVERY_ACK) => 2,
                Some(wa::web_message_info::Status::SERVER_ACK) => 1,
                None if key.from_me == Some(true) && sent_at > 0 => 1,
                _ => 0,
            };
            if !jid.is_group() && key.from_me == Some(true) {
                // Direct-chat receipt entries are scoped to this outgoing message.
                // The primary can identify the peer by its other address form.
                for receipt in &info.user_receipt {
                    if receipt.read_timestamp.unwrap_or(0) > 0
                        || receipt.played_timestamp.unwrap_or(0) > 0
                    {
                        delivery = delivery.max(3);
                    } else if receipt.receipt_timestamp.unwrap_or(0) > 0 {
                        delivery = delivery.max(2);
                    }
                }
            }
            if jid.is_group() && key.from_me == Some(true) {
                for receipt in &info.user_receipt {
                    let Ok(member) = receipt.user_jid.parse::<Jid>() else {
                        continue;
                    };
                    let stage = if receipt.read_timestamp.unwrap_or(0) > 0
                        || receipt.played_timestamp.unwrap_or(0) > 0
                    {
                        3
                    } else if receipt.receipt_timestamp.unwrap_or(0) > 0 {
                        2
                    } else {
                        continue;
                    };
                    self.batch.group_delivery.push(GroupDelivery {
                        chat: chat.clone(),
                        id: id.clone(),
                        member: member.to_non_ad_string(),
                        stage,
                    });
                }
            }
            self.batch.messages.push(Message {
                id: id.clone(),
                chat: chat.clone(),
                sender: info.push_name.clone().unwrap_or_default(),
                author,
                text,
                quote: quoted_text(content),
                image: chat_image(content),
                video: chat_video(content),
                location: chat_location(content),
                contacts: chat_contacts(content),
                poll: chat_poll(content),
                edited_at,
                outgoing: key.from_me.unwrap_or(false),
                delivery,
                timestamp: i64::try_from(sent_at).unwrap_or(0),
                ..Message::default()
            });
        }
        if let Some(count) = conversation
            .unread_count
            .or_else(|| conversation.marked_as_unread.map(u32::from))
        {
            self.batch.unread.push((
                chat.clone(),
                i64::from(count),
                i64::try_from(timestamp).unwrap_or(0),
            ));
        }
        self.batch.chats.push(RecentChat {
            id: chat,
            title,
            timestamp: i64::try_from(timestamp).unwrap_or(0),
            archived: conversation.archived,
            archive_changed_at: 0,
        });
    }

    pub(super) fn parse(
        payload: &LazyHistorySync,
    ) -> Result<Self, whatsapp_rust::wacore::history_sync::HistorySyncError> {
        let mut stream = payload.stream();
        let mut recent = Self::default();
        while let Some(conversation) = stream.next_conversation()? {
            recent.read_chat(conversation);
        }
        let remainder = stream.remainder()?;
        for mapping in remainder.phone_number_to_lid_mappings {
            recent.learn_address_pair(mapping.pn_jid.as_deref(), mapping.lid_jid.as_deref());
        }
        for info in remainder.status_v3_messages {
            let Some(key) = info.key.as_option() else {
                continue;
            };
            let Some(id) = key.id.as_ref() else {
                continue;
            };
            let Some(author) = key
                .participant
                .as_ref()
                .or(info.participant.as_ref())
                .and_then(|jid| jid.parse::<Jid>().ok())
                .filter(|jid| jid.is_pn() || jid.is_lid())
            else {
                continue;
            };
            let timestamp = info
                .message_timestamp
                .and_then(|value| i64::try_from(value).ok())
                .unwrap_or_default();
            if timestamp <= super::now() - 86_400 {
                continue;
            }
            if let Some(text) = info.message.as_option().and_then(message_preview) {
                recent.statuses.push(super::shell::Status {
                    id: id.clone(),
                    author: author.to_non_ad_string(),
                    sender: info.push_name.unwrap_or_default(),
                    text,
                    timestamp,
                });
            }
        }
        for item in remainder.pushnames {
            if let (Some(id), Some(name)) = (item.id, item.pushname)
                && let Ok(id) = id.parse::<Jid>()
                && (id.is_pn() || id.is_lid())
                && !name.trim().is_empty()
            {
                recent.batch.names.push(ContactName {
                    id: id.to_non_ad_string(),
                    name,
                    saved: false,
                });
            }
        }
        Ok(recent)
    }

    fn learn_address_pair(&mut self, phone: Option<&str>, lid: Option<&str>) {
        if let (Some(phone), Some(lid)) = (phone, lid)
            && let (Ok(phone), Ok(lid)) = (phone.parse::<Jid>(), lid.parse::<Jid>())
            && phone.is_pn()
            && lid.is_lid()
        {
            self.phone_by_lid
                .insert(lid.to_non_ad_string(), phone.to_non_ad_string());
        }
    }

    pub(super) fn reconcile_addresses(
        &mut self,
        known: &BTreeSet<String>,
        requested: Option<&str>,
    ) {
        // Keep ids already presented by the UI. Use the phone address for new conversations.
        let aliases: BTreeMap<String, String> = self
            .phone_by_lid
            .iter()
            .map(|(lid, phone)| {
                if requested == Some(lid)
                    || (requested != Some(phone) && known.contains(lid) && !known.contains(phone))
                {
                    (phone.clone(), lid.clone())
                } else {
                    (lid.clone(), phone.clone())
                }
            })
            .collect();
        for (id, _, _) in &mut self.batch.unread {
            if let Some(resolved) = aliases.get(id) {
                id.clone_from(resolved);
            }
        }
        for summary in &mut self.batch.chats {
            if let Some(id) = aliases.get(&summary.id) {
                summary.id.clone_from(id);
            }
        }
        for message in &mut self.batch.messages {
            if let Some(id) = aliases.get(&message.chat) {
                message.chat.clone_from(id);
            }
            if let Some(id) = aliases.get(&message.author) {
                message.author.clone_from(id);
            }
        }
        for receipt in &mut self.batch.group_delivery {
            if let Some(phone) = self.phone_by_lid.get(&receipt.member) {
                receipt.member.clone_from(phone);
            }
        }
        self.batch.addresses.extend(
            self.phone_by_lid
                .iter()
                .map(|(lid, phone)| (phone.clone(), lid.clone())),
        );
        self.reached_end = std::mem::take(&mut self.reached_end)
            .into_iter()
            .map(|entry| aliases.get(&entry).cloned().unwrap_or(entry))
            .collect();
    }

    pub(super) fn apply_address_alias(&mut self, alias: &str, requested: &str) {
        for (id, _, _) in &mut self.batch.unread {
            if id == alias {
                *id = requested.to_owned();
            }
        }
        for summary in &mut self.batch.chats {
            if summary.id == alias {
                summary.id = requested.to_owned();
            }
        }
        for message in &mut self.batch.messages {
            if message.chat == alias {
                message.chat = requested.to_owned();
                if message.author == alias {
                    message.author = requested.to_owned();
                }
            }
        }
        if self.reached_end.remove(alias) {
            self.reached_end.insert(requested.to_owned());
        }
    }

    pub(super) fn reply_status(&self, requested: &str) -> &'static str {
        if self.reached_end.contains(requested) {
            "unavailable"
        } else if self
            .batch
            .messages
            .iter()
            .any(|message| message.chat == requested)
        {
            "received"
        } else {
            "empty"
        }
    }

    pub(super) fn take_statuses(&mut self) -> Vec<super::shell::Status> {
        std::mem::take(&mut self.statuses)
    }

    pub(super) fn into_batch(mut self) -> CachedHistory {
        let names_in_sync: BTreeSet<_> = self
            .batch
            .names
            .iter()
            .map(|name| name.id.as_str())
            .collect();
        let message_names = self
            .message_names
            .into_iter()
            .filter_map(|(id, (_, name))| {
                (!names_in_sync.contains(id.as_str())).then_some(ContactName {
                    id,
                    name,
                    saved: false,
                })
            })
            .collect::<Vec<_>>();
        self.batch.names.extend(message_names);
        self.batch
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn history_keeps_conversations_without_text_and_skips_locked_chats() {
        let mut visible = wa::Conversation::default();
        visible.id = "123456789@s.whatsapp.net".to_owned();
        visible.display_name = Some("Fixture".to_owned());
        visible.conversation_timestamp = Some(42);
        let mut locked = visible.clone();
        locked.id = "123456780@s.whatsapp.net".to_owned();
        locked.locked = Some(true);
        let mut recent = RecentHistory::default();
        recent.read_chat(visible);
        recent.read_chat(locked);
        assert_eq!(recent.batch.chats.len(), 1);
        assert_eq!(recent.batch.chats[0].title, "Fixture");
        assert_eq!(recent.batch.chats[0].timestamp, 42);
        assert!(recent.batch.messages.is_empty());
    }
    #[test]
    fn imported_text_is_available_from_the_conversation_snapshot() {
        use whatsapp_rust::prelude::MessageField;

        let mut conversation = wa::Conversation::default();
        conversation.id = "123456789@s.whatsapp.net".to_owned();
        let mut key = wa::MessageKey::default();
        key.id = Some("fixture-message".to_owned());
        let mut body = wa::Message::default();
        body.conversation = Some("Fixture text".to_owned());
        let mut info = wa::WebMessageInfo::default();
        info.key = MessageField::some(key);
        info.message = MessageField::some(body);
        info.message_timestamp = Some(42);
        let mut entry = wa::HistorySyncMsg::default();
        entry.message = MessageField::some(info);
        conversation.messages.push(entry);

        let mut recent = RecentHistory::default();
        recent.read_chat(conversation);
        let snapshot = recent.into_batch();
        assert_eq!(snapshot.chats[0].timestamp, 42);
        assert_eq!(snapshot.messages[0].text, "Fixture text");
        assert_eq!(snapshot.messages[0].chat, snapshot.chats[0].id);
    }

    #[test]
    fn direct_history_keeps_positive_receipts_for_the_peers_other_address() {
        use whatsapp_rust::prelude::MessageField;

        let mut conversation = wa::Conversation::default();
        conversation.id = "12025550100@s.whatsapp.net".into();
        for (id, read_at) in [("read-fixture", 64), ("zero-fixture", 0)] {
            let mut key = wa::MessageKey::default();
            key.id = Some(id.into());
            key.from_me = Some(true);
            let mut body = wa::Message::default();
            body.conversation = Some("Fixture text".into());
            let mut receipt = wa::UserReceipt::default();
            receipt.user_jid = "100000001@lid".into();
            receipt.read_timestamp = Some(read_at);
            let mut info = wa::WebMessageInfo::default();
            info.key = MessageField::some(key);
            info.message = MessageField::some(body);
            info.message_timestamp = Some(42);
            info.user_receipt.push(receipt);
            let mut entry = wa::HistorySyncMsg::default();
            entry.message = MessageField::some(info);
            conversation.messages.push(entry);
        }
        let mut recent = RecentHistory::default();
        recent.read_chat(conversation);
        assert_eq!(recent.batch.messages[0].delivery, 3);
        assert_eq!(recent.batch.messages[1].delivery, 1);
    }
}
