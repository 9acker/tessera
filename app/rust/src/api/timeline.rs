//! A room's timeline for Dart: flat structs and plain enums, so no codegen beyond frb.

use std::ops::ControlFlow;
use std::sync::Arc;

use anyhow::Result;
use flutter_rust_bridge::frb;
use tessera_core::timeline::{
    EntryKind, EventContent, EventEntry, FileKind, RoomTimeline, SendState, TextStyle, TimelineDiff,
    TimelineEntry,
};

use super::client::{on_runtime, TesseraClient};
use crate::frb_generated::StreamSink;

/// An open room timeline. Opaque on the Dart side.
#[frb(opaque)]
pub struct ChatTimeline {
    inner: Arc<RoomTimeline>,
}

impl TesseraClient {
    pub async fn open_timeline(&self, room_id: String) -> Result<ChatTimeline> {
        let tessera = self.inner.clone();
        let inner = on_runtime(async move { tessera.timeline(&room_id).await }).await?;
        Ok(ChatTimeline { inner: Arc::new(inner) })
    }
}

impl ChatTimeline {
    /// First emits a `reset` with the current items, then every change. Stops when
    /// the Dart stream is cancelled.
    pub async fn watch(&self, sink: StreamSink<Vec<TimelineChange>>) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move {
            inner
                .watch(move |diffs| match sink.add(diffs.into_iter().map(TimelineChange::from).collect()) {
                    Ok(()) => ControlFlow::Continue(()),
                    Err(_) => ControlFlow::Break(()),
                })
                .await;
            Ok(())
        })
        .await
    }

    /// Loads older messages; returns `true` once the start of the chat is reached.
    pub async fn load_older(&self, count: u16) -> Result<bool> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.load_older(count).await }).await
    }

    /// Sends Markdown text, optionally as a reply (`reply_to` is a message `key`).
    pub async fn send_text(&self, body: String, reply_to: Option<String>) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.send_text(&body, reply_to.as_deref()).await }).await
    }

    pub async fn edit_text(&self, key: String, body: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.edit_text(&key, &body).await }).await
    }

    pub async fn toggle_reaction(&self, key: String, reaction: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.toggle_reaction(&key, &reaction).await }).await
    }

    pub async fn delete(&self, key: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.delete(&key).await }).await
    }

    pub async fn mark_read(&self) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.mark_read().await }).await
    }

    pub async fn load_reply_details(&self, key: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.load_reply_details(&key).await }).await
    }
}

pub enum ChangeOp {
    Reset,
    Append,
    Clear,
    PushFront,
    PushBack,
    PopFront,
    PopBack,
    Insert,
    Replace,
    Remove,
    Truncate,
}

/// One list operation. `index` is used by insert/set/remove and is the new length
/// for truncate; `items` holds the inserted items, if any.
pub struct TimelineChange {
    pub op: ChangeOp,
    pub index: u32,
    pub items: Vec<TimelineRow>,
}

impl From<TimelineDiff> for TimelineChange {
    fn from(diff: TimelineDiff) -> Self {
        let (op, index, items) = match diff {
            TimelineDiff::Reset(v) => (ChangeOp::Reset, 0, v),
            TimelineDiff::Append(v) => (ChangeOp::Append, 0, v),
            TimelineDiff::Clear => (ChangeOp::Clear, 0, vec![]),
            TimelineDiff::PushFront(e) => (ChangeOp::PushFront, 0, vec![e]),
            TimelineDiff::PushBack(e) => (ChangeOp::PushBack, 0, vec![e]),
            TimelineDiff::PopFront => (ChangeOp::PopFront, 0, vec![]),
            TimelineDiff::PopBack => (ChangeOp::PopBack, 0, vec![]),
            TimelineDiff::Insert(i, e) => (ChangeOp::Insert, i, vec![e]),
            TimelineDiff::Set(i, e) => (ChangeOp::Replace, i, vec![e]),
            TimelineDiff::Remove(i) => (ChangeOp::Remove, i, vec![]),
            TimelineDiff::Truncate(n) => (ChangeOp::Truncate, n, vec![]),
        };
        Self {
            op,
            index: index.try_into().unwrap_or(u32::MAX),
            items: items.into_iter().map(TimelineRow::from).collect(),
        }
    }
}

pub enum RowKind {
    DayDivider,
    ReadMarker,
    TimelineStart,
    Message,
}

/// A row in the chat view: a divider, the read marker, or a message.
pub struct TimelineRow {
    /// Stable list key.
    pub id: String,
    pub kind: RowKind,
    /// Milliseconds since the Unix epoch (day dividers and messages).
    pub timestamp: i64,
    pub message: Option<ChatMessage>,
}

impl From<TimelineEntry> for TimelineRow {
    fn from(e: TimelineEntry) -> Self {
        let (kind, timestamp, message) = match e.kind {
            EntryKind::DayDivider(ts) => (RowKind::DayDivider, ts, None),
            EntryKind::ReadMarker => (RowKind::ReadMarker, 0, None),
            EntryKind::TimelineStart => (RowKind::TimelineStart, 0, None),
            EntryKind::Event(ev) => (RowKind::Message, ev.timestamp, Some(ChatMessage::from(*ev))),
        };
        Self { id: e.id, kind, timestamp: timestamp.try_into().unwrap_or(i64::MAX), message }
    }
}

pub enum MessageKind {
    Text,
    Emote,
    Notice,
    Image,
    Sticker,
    File,
    Video,
    Audio,
    Location,
    Deleted,
    Undecryptable,
    /// Joins, renames, settings: shown centred and small.
    RoomEvent,
    Unsupported,
}

pub enum DeliveryState {
    Sent,
    Sending,
    Failed,
}

pub struct ChatMessage {
    /// Pass to actions (reply, edit, react, delete).
    pub key: String,
    pub sender_id: String,
    pub sender_name: String,
    pub sender_avatar: Option<String>,
    pub is_own: bool,
    pub kind: MessageKind,
    /// Plain text, caption, file name, or the room-event sentence.
    pub text: String,
    pub html: Option<String>,
    /// Media handle of the image or sticker; load it with `TesseraClient::media`.
    pub media: Option<String>,
    /// A smaller version the sender attached, if any (also a media handle).
    pub thumbnail: Option<String>,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub reply: Option<ReplyQuote>,
    pub reactions: Vec<ReactionCount>,
    pub delivery: DeliveryState,
    pub edited: bool,
    pub can_reply: bool,
    pub can_edit: bool,
}

pub struct ReplyQuote {
    pub key: String,
    /// `None` until the quoted message is loaded (see `load_reply_details`).
    pub sender_name: Option<String>,
    pub text: Option<String>,
}

pub struct ReactionCount {
    pub key: String,
    pub count: u32,
    pub own: bool,
}

impl From<EventEntry> for ChatMessage {
    fn from(e: EventEntry) -> Self {
        let thumbnail = match &e.content {
            EventContent::Image { thumbnail, .. } => thumbnail.clone(),
            _ => None,
        };
        let (kind, text, html, media, width, height) = match e.content {
            EventContent::Text { body, html, style } => {
                let kind = match style {
                    TextStyle::Normal => MessageKind::Text,
                    TextStyle::Emote => MessageKind::Emote,
                    TextStyle::Notice => MessageKind::Notice,
                };
                (kind, body, html, None, None, None)
            }
            EventContent::Image { body, media, width, height, .. } => {
                (MessageKind::Image, body, None, Some(media), width, height)
            }
            EventContent::Sticker { body, media, width, height } => {
                (MessageKind::Sticker, body, None, media, width, height)
            }
            EventContent::File { body, kind } => {
                let kind = match kind {
                    FileKind::File => MessageKind::File,
                    FileKind::Video => MessageKind::Video,
                    FileKind::Audio => MessageKind::Audio,
                    FileKind::Location => MessageKind::Location,
                };
                (kind, body, None, None, None, None)
            }
            EventContent::Redacted => (MessageKind::Deleted, String::new(), None, None, None, None),
            EventContent::Undecryptable => {
                (MessageKind::Undecryptable, String::new(), None, None, None, None)
            }
            EventContent::Notice(text) => (MessageKind::RoomEvent, text, None, None, None, None),
            EventContent::Unsupported(t) => (MessageKind::Unsupported, t, None, None, None, None),
        };
        Self {
            key: e.key,
            sender_id: e.sender.user_id,
            sender_name: e.sender.name,
            sender_avatar: e.sender.avatar_url,
            is_own: e.is_own,
            kind,
            text,
            html,
            media,
            thumbnail,
            width,
            height,
            reply: e.reply_to.map(|r| ReplyQuote {
                key: r.event_id,
                sender_name: r.sender_name,
                text: r.text,
            }),
            reactions: e
                .reactions
                .into_iter()
                .map(|r| ReactionCount { key: r.key, count: r.count, own: r.own })
                .collect(),
            delivery: match e.send_state {
                SendState::Sent => DeliveryState::Sent,
                SendState::Sending => DeliveryState::Sending,
                SendState::Failed => DeliveryState::Failed,
            },
            edited: e.edited,
            can_reply: e.can_reply,
            can_edit: e.can_edit,
        }
    }
}
