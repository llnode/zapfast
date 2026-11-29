//! Build native WhatsApp attachments from the phone composer's confirmed input.

use serde::Deserialize;
use whatsapp_rust::client::Client;
use whatsapp_rust::media::{DocumentOptions, VideoOptions, document_message, video_message};
use whatsapp_rust::prelude::{Jid, MessageField, wa};
use whatsapp_rust::upload::UploadOptions;
use whatsapp_rust::wacore::download::MediaType;
use whatsapp_rust::{EventCreationParams, SendResult};

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub(super) enum Attachment {
    Document {
        name: String,
    },
    Video {
        caption: String,
        duration: u32,
        #[serde(default)]
        width: u32,
        #[serde(default)]
        height: u32,
        #[serde(default)]
        thumbnail: Vec<u8>,
        #[serde(default)]
        reply: Option<super::ReplyTarget>,
    },
    Location {
        latitude: f64,
        longitude: f64,
    },
    Contact {
        name: String,
        number: String,
    },
    Poll {
        title: String,
        options: Vec<String>,
        multiple: bool,
    },
    Event {
        title: String,
        start: i64,
    },
}

impl Attachment {
    pub fn take_reply(&mut self) -> Option<super::ReplyTarget> {
        match self {
            Self::Video { reply, .. } => reply.take(),
            _ => None,
        }
    }

    pub fn valid(&self, bytes: usize) -> bool {
        match self {
            Self::Document { name } => {
                (1..=25 * 1024 * 1024).contains(&bytes)
                    && !name.trim().is_empty()
                    && name.chars().count() <= 255
                    && !name.contains(['/', '\\', '\0', '\r', '\n'])
            }
            Self::Video {
                caption, thumbnail, ..
            } => {
                (1..=64 * 1024 * 1024).contains(&bytes)
                    && caption.len() <= super::MAX_TEXT_BYTES
                    && thumbnail.len() <= 16_384
            }
            Self::Location {
                latitude,
                longitude,
            } => {
                bytes == 0
                    && (-90.0..=90.0).contains(latitude)
                    && (-180.0..=180.0).contains(longitude)
            }
            Self::Contact { name, number } => {
                bytes == 0
                    && !name.trim().is_empty()
                    && (7..=15).contains(&number.len())
                    && number.bytes().all(|byte| byte.is_ascii_digit())
            }
            Self::Poll { title, options, .. } => {
                bytes == 0
                    && !title.trim().is_empty()
                    && (2..=12).contains(&options.len())
                    && options.iter().all(|item| !item.trim().is_empty())
            }
            Self::Event { title, start } => {
                bytes == 0 && !title.trim().is_empty() && *start > super::now()
            }
        }
    }

    pub async fn send(
        self,
        client: &Client,
        chat: Jid,
        data: Vec<u8>,
        quoted: Option<wa::ContextInfo>,
    ) -> Option<SendResult> {
        let mut message = wa::Message::default();
        match self {
            Self::Document { name } => {
                let upload = client
                    .upload(data, MediaType::Document, UploadOptions::default())
                    .await
                    .ok()?;
                message = document_message(upload, DocumentOptions::default().with_file_name(name));
            }
            Self::Video {
                caption,
                duration,
                width,
                height,
                thumbnail,
                ..
            } => {
                let upload = client
                    .upload(data, MediaType::Video, UploadOptions::default())
                    .await
                    .ok()?;
                let mut options = VideoOptions::default().with_caption(caption);
                if duration > 0 {
                    options = options.with_duration_seconds(duration);
                }
                if !thumbnail.is_empty() {
                    options = options.with_jpeg_thumbnail(thumbnail);
                }
                if let Some(context) = quoted {
                    options = options.with_context_info(Box::new(context));
                }
                message = video_message(upload, options);
                if let Some(video) = message.video_message.as_option_mut() {
                    video.width = (width > 0).then_some(width);
                    video.height = (height > 0).then_some(height);
                }
            }
            Self::Location {
                latitude,
                longitude,
            } => {
                let mut location = wa::message::LocationMessage::default();
                location.degrees_latitude = Some(latitude);
                location.degrees_longitude = Some(longitude);
                message.location_message = MessageField::some(location);
            }
            Self::Contact { name, number } => {
                let display = name.replace(['\r', '\n'], " ");
                let escaped = display
                    .replace('\\', "\\\\")
                    .replace(';', "\\;")
                    .replace(',', "\\,");
                let mut contact = wa::message::ContactMessage::default();
                contact.display_name = Some(display);
                contact.vcard = Some(format!(
                    "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:{escaped}\r\nTEL;TYPE=CELL;waid={number}:+{number}\r\nEND:VCARD"
                ));
                message.contact_message = MessageField::some(contact);
            }
            Self::Poll {
                title,
                options,
                multiple,
            } => {
                let selectable = if multiple { options.len() as u32 } else { 1 };
                let (result, _, _) = client
                    .polls()
                    .create(chat, &title, &options, selectable)
                    .await
                    .ok()?
                    .into_parts();
                return Some(result);
            }
            Self::Event { title, start } => {
                let params = EventCreationParams::builder()
                    .name(title)
                    .start_time(start)
                    .build();
                let (result, _, _) = client
                    .events()
                    .create(chat, params)
                    .await
                    .ok()?
                    .into_parts();
                return Some(result);
            }
        }
        client.send_message(chat, message).await.ok()
    }
}
