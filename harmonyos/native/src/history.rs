//! Consume the recent conversation snapshot sent by the primary device.

use super::recent::CachedHistory;
use super::{Message, RecentChat, message_preview, quoted_text, supported_chat};
use std::collections::BTreeSet;
use whatsapp_rust::prelude::{Jid, wa};
use whatsapp_rust::wacore::types::events::LazyHistorySync;
use whatsapp_rust::wacore_binary::JidExt;

#[derive(Default)]
pub(super) struct RecentHistory(CachedHistory, BTreeSet<String>);

impl RecentHistory {
    fn read_chat(&mut self, conversation: wa::Conversation) {
        let Ok(jid) = conversation.id.parse::<Jid>() else {
            return;
        };
        if !supported_chat(&jid)
            || conversation.locked == Some(true)
            || conversation.archived == Some(true)
        {
            return;
        }
        let chat = jid.to_non_ad_string();
        use wa::conversation::EndOfHistoryTransferType as End;
        if matches!(
            conversation.end_of_history_transfer_type,
            Some(
                End::COMPLETE_AND_NO_MORE_MESSAGE_REMAIN_ON_PRIMARY
                    | End::COMPLETE_ON_DEMAND_SYNC_WITH_MORE_MSG_ON_PRIMARY_BUT_NO_ACCESS
            )
        ) {
            self.1.insert(chat.clone());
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
            let Some(text) = message_preview(body) else {
                continue;
            };
            self.0.messages.push(Message {
                id: id.clone(),
                chat: chat.clone(),
                sender: info.push_name.clone().unwrap_or_default(),
                author: if jid.is_group() {
                    key.participant
                        .as_ref()
                        .or(info.participant.as_ref())
                        .cloned()
                        .unwrap_or_default()
                } else {
                    chat.clone()
                },
                text,
                quote: quoted_text(body),
                outgoing: key.from_me.unwrap_or(false),
                timestamp: i64::try_from(sent_at).unwrap_or(0),
            });
        }
        self.0.chats.push(RecentChat {
            id: chat,
            title,
            timestamp: i64::try_from(timestamp).unwrap_or(0),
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
        Ok(recent)
    }

    pub(super) fn apply_address_alias(&mut self, alias: &str, requested: &str) {
        for summary in &mut self.0.chats {
            if summary.id == alias {
                summary.id = requested.to_owned();
            }
        }
        for message in &mut self.0.messages {
            if message.chat == alias {
                message.chat = requested.to_owned();
                if message.author == alias {
                    message.author = requested.to_owned();
                }
            }
        }
        if self.1.remove(alias) {
            self.1.insert(requested.to_owned());
        }
    }

    pub(super) fn reply_status(&self, requested: &str) -> &'static str {
        if self.1.contains(requested) {
            "unavailable"
        } else if self
            .0
            .messages
            .iter()
            .any(|message| message.chat == requested)
        {
            "received"
        } else {
            "empty"
        }
    }

    pub(super) fn into_batch(self) -> CachedHistory {
        self.0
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
        assert_eq!(recent.0.chats.len(), 1);
        assert_eq!(recent.0.chats[0].title, "Fixture");
        assert_eq!(recent.0.chats[0].timestamp, 42);
        assert!(recent.0.messages.is_empty());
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
}
