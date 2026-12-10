//! A room's timeline for Dart: flat structs and plain enums, so no codegen beyond frb.

use std::ops::ControlFlow;
use std::sync::Arc;

use anyhow::Result;
use flutter_rust_bridge::frb;
use tessera_core::image_pack::{ImagePack as CorePack, PackImageView, PackOrigin, PackSource};
use tessera_core::rich_text::{self, BlockKind};
use tessera_core::timeline::{
    EntryKind, EventContent, EventEntry, FileKind, RoomTimeline, SendState, TextStyle, TimelineDiff,
    TimelineEntry,
};

use tessera_core::attachments::Quality;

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

    /// Sends the file at `path`. Photos lose location and camera metadata and get a
    /// thumbnail. Appears in the timeline at once; the upload continues in the
    /// background (watch its delivery state).
    /// `preview`: for videos and audio, what the app's player found out.
    /// Photos are made smaller (at most 2048 px, JPEG) unless `original_quality`.
    pub async fn send_file(
        &self,
        path: String,
        caption: Option<String>,
        reply_to: Option<String>,
        preview: Option<MediaPreview>,
        original_quality: bool,
    ) -> Result<()> {
        let inner = self.inner.clone();
        let quality = quality(original_quality);
        let preview = preview.map(|p| tessera_core::attachments::MediaPreview {
            thumbnail: p.thumbnail,
            width: p.width,
            height: p.height,
            duration_ms: p.duration_ms.map(u64::from),
        });
        on_runtime(async move {
            inner
                .send_file(
                    std::path::Path::new(&path),
                    caption.as_deref(),
                    reply_to.as_deref(),
                    preview,
                    quality,
                )
                .await
        })
        .await
    }

    /// [`Self::send_file`] for data without a file (pasted images).
    pub async fn send_file_bytes(
        &self,
        bytes: Vec<u8>,
        filename: String,
        caption: Option<String>,
        reply_to: Option<String>,
    ) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move {
            inner
                .send_file_bytes(bytes, &filename, caption.as_deref(), reply_to.as_deref(), Quality::Standard)
                .await
        })
        .await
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

    /// `reaction` is an emoji, or a custom emoji's `mxc://` URL with its `shortcode`.
    pub async fn toggle_reaction(
        &self,
        key: String,
        reaction: String,
        shortcode: Option<String>,
    ) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.toggle_reaction(&key, &reaction, shortcode.as_deref()).await }).await
    }

    pub async fn delete(&self, key: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.delete(&key).await }).await
    }

    pub async fn mark_read(&self) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.mark_read().await }).await
    }

    /// Custom emoji and sticker packs usable in this chat, in priority order.
    pub async fn packs(&self) -> Result<Vec<ImagePack>> {
        let inner = self.inner.clone();
        let packs = on_runtime(async move { inner.packs().await }).await?;
        Ok(packs.into_iter().map(ImagePack::from).collect())
    }

    /// Reloads the packs (they're cached while the chat is open).
    pub async fn refresh_packs(&self) -> Result<Vec<ImagePack>> {
        let inner = self.inner.clone();
        let packs = on_runtime(async move { inner.refresh_packs().await }).await?;
        Ok(packs.into_iter().map(ImagePack::from).collect())
    }

    /// Emits the reloaded packs whenever they may have changed (a pack added
    /// or edited while the chat is open). Ends with [`ChatTimeline::close`].
    pub async fn watch_packs(&self, sink: StreamSink<Vec<ImagePack>>) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move {
            inner
                .watch_packs(move |packs| match sink.add(packs.into_iter().map(ImagePack::from).collect()) {
                    Ok(()) => ControlFlow::Continue(()),
                    Err(_) => ControlFlow::Break(()),
                })
                .await;
            Ok(())
        })
        .await
    }

    /// The chat was closed: ends [`ChatTimeline::watch_packs`].
    #[frb(sync)]
    pub fn close(&self) {
        self.inner.close();
    }

    pub async fn send_sticker(&self, sticker: PackItem) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.send_sticker(&sticker.into()).await }).await
    }

    /// Emits the names of people typing in this chat (not the user).
    pub async fn watch_typing(&self, sink: StreamSink<Vec<String>>) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move {
            inner
                .watch_typing(move |names| match sink.add(names) {
                    Ok(()) => ControlFlow::Continue(()),
                    Err(_) => ControlFlow::Break(()),
                })
                .await;
            Ok(())
        })
        .await
    }

    /// The user is (or stopped) typing.
    pub async fn set_typing(&self, typing: bool) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.set_typing(typing).await }).await
    }

    /// Sends copies of the messages `keys` to the chat `room_id` (forwarding);
    /// returns how many could be forwarded.
    pub async fn forward(&self, keys: Vec<String>, room_id: String) -> Result<u32> {
        let inner = self.inner.clone();
        let sent = on_runtime(async move { inner.forward(&keys, &room_id).await }).await?;
        Ok(sent.try_into().unwrap_or(u32::MAX))
    }

    pub async fn load_reply_details(&self, key: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.load_reply_details(&key).await }).await
    }

    /// Messages of this chat stored on this device that contain every word of
    /// `query` (case ignored), newest first. Only what this device has loaded
    /// and could decrypt.
    pub async fn search(&self, query: String) -> Result<Vec<SearchHit>> {
        let inner = self.inner.clone();
        let hits = on_runtime(async move { inner.search(&query).await }).await?;
        Ok(hits.into_iter().map(SearchHit::from).collect())
    }
}

/// A message found by [`ChatTimeline::search`].
pub struct SearchHit {
    /// The message's key in the timeline (its event ID).
    pub key: String,
    pub sender_id: String,
    pub sender_name: String,
    /// Milliseconds since the Unix epoch.
    pub timestamp: u64,
    /// The text around the first match, on one line.
    pub snippet: String,
}

impl From<tessera_core::search::SearchHit> for SearchHit {
    fn from(h: tessera_core::search::SearchHit) -> Self {
        Self {
            key: h.key,
            sender_id: h.sender_id,
            sender_name: h.sender_name,
            timestamp: h.timestamp,
            snippet: h.snippet,
        }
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
    /// Videos and audio, in milliseconds (u32: Dart gets an int; 49 days max).
    pub duration_ms: Option<u32>,
    /// Text sent along with a photo or file (`text` is then the file name).
    pub caption: Option<String>,
    /// Of files, when the sender said.
    pub mimetype: Option<String>,
    /// Of files, in bytes, when the sender said.
    pub size: Option<u64>,
    /// The text as blocks of styled spans, with custom emoji and mentions.
    pub rich: Vec<RichBlock>,
    /// Only a few emoji: show them large.
    pub jumbo: bool,
    pub reply: Option<ReplyQuote>,
    pub reactions: Vec<ReactionCount>,
    pub delivery: DeliveryState,
    pub edited: bool,
    pub can_reply: bool,
    pub can_edit: bool,
    /// Other people whose latest read receipt is on this message.
    pub read_by: Vec<Reader>,
}

fn quality(original: bool) -> Quality {
    if original {
        Quality::Original
    } else {
        Quality::Standard
    }
}

/// Turns and crops the photo at `path` (as chosen in the editor) into a new file
/// in `dir`; returns its path. `quarter_turns` clockwise first, then the kept
/// area as fractions of the turned photo.
pub async fn edit_image(
    path: String,
    dir: String,
    quarter_turns: u8,
    left: f64,
    top: f64,
    width: f64,
    height: f64,
) -> Result<String> {
    let edit = tessera_core::attachments::ImageEdit { quarter_turns, left, top, width, height };
    on_runtime(async move {
        let out = tokio::task::spawn_blocking(move || {
            tessera_core::attachments::edit_image_file(
                std::path::Path::new(&path),
                std::path::Path::new(&dir),
                edit,
            )
        })
        .await??;
        Ok(out.to_string_lossy().into_owned())
    })
    .await
}

/// What the app's player found out about a video or audio file to send.
pub struct MediaPreview {
    /// A frame of the video (JPEG).
    pub thumbnail: Option<Vec<u8>>,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub duration_ms: Option<u32>,
}

pub struct Reader {
    pub user_id: String,
    pub name: String,
    pub avatar_url: Option<String>,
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
        let rich = match &e.content {
            EventContent::Text { body, html, .. } => rich_text::parse(body, html.as_deref()),
            _ => Vec::new(),
        };
        let jumbo = rich_text::is_jumbo(&rich);
        let (thumbnail, duration_ms) = match &e.content {
            EventContent::Image { thumbnail, .. } => (thumbnail.clone(), None),
            EventContent::File { thumbnail, duration_ms, .. } => {
                (thumbnail.clone(), duration_ms.and_then(|d| u32::try_from(d).ok()))
            }
            _ => (None, None),
        };
        let (caption, mimetype, size) = match &e.content {
            EventContent::Image { caption, .. } => (caption.clone(), None, None),
            EventContent::File { caption, mimetype, size, .. } => (caption.clone(), mimetype.clone(), *size),
            _ => (None, None, None),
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
            EventContent::File { body, kind, media, width, height, .. } => {
                let kind = match kind {
                    FileKind::File => MessageKind::File,
                    FileKind::Video => MessageKind::Video,
                    FileKind::Audio => MessageKind::Audio,
                    FileKind::Location => MessageKind::Location,
                };
                (kind, body, None, media, width, height)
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
            duration_ms,
            caption,
            mimetype,
            size,
            jumbo,
            rich: rich.into_iter().map(RichBlock::from).collect(),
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
            read_by: e
                .read_by
                .into_iter()
                .map(|r| Reader { user_id: r.user_id, name: r.name, avatar_url: r.avatar_url })
                .collect(),
        }
    }
}

pub enum RichBlockKind {
    Paragraph,
    Heading,
    Code,
    ListItem,
    Rule,
}

/// A paragraph, heading, code block, list item or rule.
pub struct RichBlock {
    pub kind: RichBlockKind,
    /// Heading level (1–6) or list nesting level (0 = top).
    pub level: u8,
    /// Set for items of numbered lists.
    pub number: Option<u32>,
    /// Code block language, e.g. "rust".
    pub language: Option<String>,
    pub quote_depth: u8,
    pub spans: Vec<RichSpan>,
}

pub struct RichSpan {
    pub text: String,
    pub bold: bool,
    pub italic: bool,
    pub underline: bool,
    pub strike: bool,
    pub code: bool,
    pub spoiler: bool,
    pub link: Option<String>,
    /// User ID of a mention pill.
    pub mention: Option<String>,
    /// Custom emoji: its `mxc://` image and shortcode.
    pub emote_url: Option<String>,
    pub emote_shortcode: Option<String>,
}

impl From<rich_text::RichBlock> for RichBlock {
    fn from(b: rich_text::RichBlock) -> Self {
        let (kind, level, number, language) = match b.kind {
            BlockKind::Paragraph => (RichBlockKind::Paragraph, 0, None, None),
            BlockKind::Heading(l) => (RichBlockKind::Heading, l, None, None),
            BlockKind::Code(lang) => (RichBlockKind::Code, 0, None, lang),
            BlockKind::ListItem { level, number } => (RichBlockKind::ListItem, level, number, None),
            BlockKind::Rule => (RichBlockKind::Rule, 0, None, None),
        };
        Self {
            kind,
            level,
            number,
            language,
            quote_depth: b.quote_depth,
            spans: b
                .spans
                .into_iter()
                .map(|s| RichSpan {
                    text: s.text,
                    bold: s.bold,
                    italic: s.italic,
                    underline: s.underline,
                    strike: s.strike,
                    code: s.code,
                    spoiler: s.spoiler,
                    link: s.link,
                    mention: s.mention,
                    emote_shortcode: s.emote.as_ref().map(|e| e.shortcode.clone()),
                    emote_url: s.emote.map(|e| e.url),
                })
                .collect(),
        }
    }
}

/// A pack of custom emoji and/or stickers.
pub struct ImagePack {
    pub name: String,
    /// The room defining the pack; `None` for the old-style personal pack.
    pub room_id: Option<String>,
    pub state_key: Option<String>,
    /// From the older `im.ponies` format.
    pub legacy: bool,
    /// Offered in every chat (enabled in the user's account).
    pub everywhere: bool,
    pub avatar_url: Option<String>,
    pub attribution: Option<String>,
    pub items: Vec<PackItem>,
}

pub struct PackItem {
    pub shortcode: String,
    /// `mxc://` image.
    pub url: String,
    pub description: String,
    /// Image metadata (size, type) as JSON, passed back when sending a sticker.
    pub info_json: Option<String>,
    pub emoticon: bool,
    pub sticker: bool,
}

impl From<CorePack> for ImagePack {
    fn from(p: CorePack) -> Self {
        let (room_id, state_key) = match &p.source {
            PackSource::Room { room_id, state_key } => (Some(room_id.clone()), Some(state_key.clone())),
            PackSource::LegacyUser => (None, None),
        };
        Self {
            everywhere: p.origin == PackOrigin::Global,
            legacy: p.legacy,
            room_id,
            state_key,
            name: p.display_name,
            avatar_url: p.avatar_url,
            attribution: p.attribution,
            items: p
                .images
                .into_iter()
                .filter(|i| i.valid_shortcode)
                .map(|i| PackItem {
                    info_json: i.info.map(|v| v.to_string()),
                    shortcode: i.shortcode,
                    url: i.url,
                    description: i.description,
                    emoticon: i.emoticon,
                    sticker: i.sticker,
                })
                .collect(),
        }
    }
}

impl From<PackItem> for PackImageView {
    fn from(i: PackItem) -> Self {
        Self {
            shortcode: i.shortcode,
            url: i.url,
            description: i.description,
            info: i.info_json.and_then(|j| serde_json::from_str(&j).ok()),
            emoticon: i.emoticon,
            sticker: i.sticker,
            valid_shortcode: true,
        }
    }
}
