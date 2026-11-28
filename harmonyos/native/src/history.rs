//! Consume the recent conversation snapshot sent by the primary device.

use super::recent::CachedHistory;
use super::{
    MAX_TEXT_BYTES, Message, RecentChat, add_message, add_recent_chat, quoted_text, supported_chat,
};
use std::collections::VecDeque;
use whatsapp_rust::prelude::{Jid, MessageExt, wa};
use whatsapp_rust::wacore::types::events::LazyHistorySync;
use whatsapp_rust::wacore_binary::JidExt;

#[derive(Default)]
pub(super) struct RecentHistory {
    chats: VecDeque<RecentChat>,
    messages: VecDeque<Message>,
}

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
        let chat = jid.to_string();
        let mut timestamp = conversation
            .last_msg_timestamp
            .unwrap_or(0)
            .max(conversation.conversation_timestamp.unwrap_or(0));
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
            let Some(text) = body.text_content() else {
                continue;
            };
            if text.len() > MAX_TEXT_BYTES {
                continue;
            }
            add_message(
                &mut self.messages,
                Message {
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
                    text: text.to_owned(),
                    quote: quoted_text(body),
                    outgoing: key.from_me.unwrap_or(false),
                    timestamp: i64::try_from(sent_at).unwrap_or(0),
                },
            );
        }
        add_recent_chat(
            &mut self.chats,
            RecentChat {
                id: chat,
                title: conversation
                    .display_name
                    .filter(|name| !name.is_empty())
                    .or(conversation.name)
                    .unwrap_or_default(),
                timestamp: i64::try_from(timestamp).unwrap_or(0),
            },
        );
    }

    pub(super) fn parse(payload: &LazyHistorySync) -> Self {
        let mut stream = payload.stream();
        let mut recent = Self::default();
        while let Ok(Some(conversation)) = stream.next_conversation() {
            recent.read_chat(conversation);
        }
        recent
    }

    pub(super) fn apply(self, history: &mut CachedHistory) {
        for chat in self.chats {
            add_recent_chat(&mut history.chats, chat);
        }
        for message in self.messages {
            add_message(&mut history.messages, message);
        }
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
        assert_eq!(recent.chats.len(), 1);
        assert_eq!(recent.chats[0].title, "Fixture");
        assert_eq!(recent.chats[0].timestamp, 42);
        assert!(recent.messages.is_empty());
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
        let mut snapshot = super::super::Core::new().snapshot;
        let mut history = CachedHistory::default();
        recent.apply(&mut history);
        history.publish(&mut snapshot);
        assert_eq!(snapshot.chats[0].timestamp, 42);
        assert_eq!(snapshot.messages[0].text, "Fixture text");
        assert_eq!(snapshot.messages[0].chat, snapshot.chats[0].id);
    }
}
