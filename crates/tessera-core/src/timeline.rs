//! A room's message timeline as plain data, plus the actions on it.
//!
//! Built on matrix-sdk-ui's [`Timeline`], which already folds edits, reactions,
//! redactions and local echoes into items. This module only maps those items to types
//! the UI can render without knowing Matrix.

use std::ops::ControlFlow;
use std::sync::Arc;

use anyhow::{Context, Result};
use eyeball_im::VectorDiff;
use futures_util::StreamExt;
use matrix_sdk::room::edit::EditedContent;
use matrix_sdk::ruma::api::client::receipt::create_receipt::v3::ReceiptType;
use matrix_sdk::ruma::events::room::message::{
    MessageFormat, MessageType, RoomMessageEventContent, RoomMessageEventContentWithoutRelation,
};
use matrix_sdk::ruma::events::room::{ImageInfo, MediaSource};
use matrix_sdk::ruma::events::sticker::StickerEventContent;
use matrix_sdk::ruma::events::sticker::StickerMediaSource;
use matrix_sdk::ruma::{EventId, OwnedEventId, OwnedMxcUri, OwnedTransactionId, OwnedUserId, RoomId};
use matrix_sdk_ui::timeline::{
    EventSendState, EventTimelineItem, MembershipChange, MsgLikeKind, Profile, RoomExt, Timeline,
    TimelineDetails, TimelineEventItemId, TimelineItem, TimelineItemContent, TimelineItemKind,
    VirtualTimelineItem,
};

use crate::image_pack::{ImagePack, PackImageView};
use crate::{Tessera, compose, media, packs};

/// One row of a room's timeline.
#[derive(Clone, Debug, PartialEq)]
pub struct TimelineEntry {
    /// Stable across updates of the same item; use it as the list key.
    pub id: String,
    pub kind: EntryKind,
}

#[derive(Clone, Debug, PartialEq)]
pub enum EntryKind {
    /// Start of a new day. Milliseconds since the Unix epoch.
    DayDivider(u64),
    /// Where the user stopped reading.
    ReadMarker,
    /// Nothing older exists.
    TimelineStart,
    Event(Box<EventEntry>),
}

#[derive(Clone, Debug, PartialEq)]
pub struct EventEntry {
    /// Handle for [`RoomTimeline`] actions (reply, edit, react, delete).
    pub key: String,
    pub sender: Sender,
    pub is_own: bool,
    /// Milliseconds since the Unix epoch.
    pub timestamp: u64,
    pub content: EventContent,
    pub reply_to: Option<ReplyPreview>,
    pub reactions: Vec<Reaction>,
    pub send_state: SendState,
    pub edited: bool,
    pub can_reply: bool,
    pub can_edit: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Sender {
    pub user_id: String,
    /// Falls back to the user ID when no profile is known.
    pub name: String,
    pub avatar_url: Option<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub enum EventContent {
    Text {
        body: String,
        html: Option<String>,
        style: TextStyle,
    },
    /// `media` and `thumbnail` are media handles, see [`crate::media`].
    Image {
        body: String,
        media: String,
        thumbnail: Option<String>,
        width: Option<u32>,
        height: Option<u32>,
    },
    Sticker {
        body: String,
        media: Option<String>,
        width: Option<u32>,
        height: Option<u32>,
    },
    File {
        body: String,
        kind: FileKind,
    },
    Redacted,
    /// We don't have the key (yet).
    Undecryptable,
    /// Joins, leaves, renames and other room changes, already worded for display.
    Notice(String),
    Unsupported(String),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TextStyle {
    Normal,
    /// `/me` messages.
    Emote,
    /// Usually sent by bots.
    Notice,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FileKind {
    File,
    Video,
    Audio,
    Location,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ReplyPreview {
    pub event_id: String,
    /// `None` until the replied-to event has been loaded.
    pub sender_name: Option<String>,
    pub text: Option<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Reaction {
    pub key: String,
    pub count: u32,
    /// Whether the current user is among the reactors.
    pub own: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SendState {
    Sent,
    Sending,
    Failed,
}

/// A change to the timeline list, applied in order.
#[derive(Clone, Debug, PartialEq)]
pub enum TimelineDiff {
    Reset(Vec<TimelineEntry>),
    Append(Vec<TimelineEntry>),
    Clear,
    PushFront(TimelineEntry),
    PushBack(TimelineEntry),
    PopFront,
    PopBack,
    Insert(usize, TimelineEntry),
    Set(usize, TimelineEntry),
    Remove(usize),
    Truncate(usize),
}

/// A short, one-line description of a message, as used in chat-list previews.
#[derive(Clone, Debug, PartialEq)]
pub struct MessagePreview {
    pub sender_name: String,
    pub is_own: bool,
    pub text: String,
}

/// The open timeline of one room.
pub struct RoomTimeline {
    timeline: Arc<Timeline>,
    own_user: OwnedUserId,
    client: matrix_sdk::Client,
    room_id: String,
    /// Loading packs can hit the server (legacy packs aren't synced), so keep them
    /// for the life of the open chat; [`RoomTimeline::refresh_packs`] reloads.
    packs: tokio::sync::Mutex<Option<Vec<ImagePack>>>,
}

impl Tessera {
    /// Opens the timeline of a joined room.
    pub async fn timeline(&self, room_id: &str) -> Result<RoomTimeline> {
        let room_id = <&RoomId>::try_from(room_id)?;
        let room = self.client().get_room(room_id).context("unknown room")?;
        let started = std::time::Instant::now();
        let timeline = room.timeline().await.context("could not open the timeline")?;
        tracing::info!(target: "tessera::perf", ms = started.elapsed().as_millis(), "timeline opened");
        let own_user = self.client().user_id().context("not logged in")?.to_owned();
        Ok(RoomTimeline {
            timeline: Arc::new(timeline),
            own_user,
            client: self.client().clone(),
            room_id: room_id.to_string(),
            packs: Default::default(),
        })
    }
}

impl RoomTimeline {
    /// Calls `on_diffs` with a [`TimelineDiff::Reset`] of the current items, then with
    /// every change, until it returns [`ControlFlow::Break`] (e.g. the UI went away).
    pub async fn watch(&self, mut on_diffs: impl FnMut(Vec<TimelineDiff>) -> ControlFlow<()>) {
        let started = std::time::Instant::now();
        let (items, stream) = self.timeline.subscribe().await;
        let own = self.own_user.clone();
        let initial: Vec<_> = items.iter().map(|i| entry(i, &own)).collect();
        tracing::info!(
            target: "tessera::perf",
            items = initial.len(),
            ms = started.elapsed().as_millis(),
            "timeline first items"
        );
        if on_diffs(vec![TimelineDiff::Reset(initial)]).is_break() {
            return;
        }
        let mut stream = std::pin::pin!(stream);
        while let Some(diffs) = stream.next().await {
            if on_diffs(diffs.into_iter().map(|d| map_diff(d, &own)).collect()).is_break() {
                return;
            }
        }
    }

    /// Loads up to `count` older events. Returns `true` once the start is reached.
    pub async fn load_older(&self, count: u16) -> Result<bool> {
        let started = std::time::Instant::now();
        let done = self.timeline.paginate_backwards(count).await?;
        tracing::info!(target: "tessera::perf", ms = started.elapsed().as_millis(), "loaded older messages");
        Ok(done)
    }

    /// Sends a Markdown message, optionally as a reply to the event with `reply_to` key.
    /// `:shortcode:`s of the user's custom emoji become inline emoji.
    pub async fn send_text(&self, body: &str, reply_to: Option<&str>) -> Result<()> {
        let message = self.compose(body).await;
        match reply_to.map(event_id_of).transpose()? {
            Some(event_id) => {
                let content = RoomMessageEventContentWithoutRelation::new(message);
                self.timeline.send_reply(content, event_id).await?;
            }
            None => {
                self.timeline.send(RoomMessageEventContent::new(message).into()).await?;
            }
        }
        Ok(())
    }

    /// The image packs usable in this room, in priority order (cached).
    pub async fn packs(&self) -> Result<Vec<ImagePack>> {
        let mut cached = self.packs.lock().await;
        if let Some(packs) = &*cached {
            return Ok(packs.clone());
        }
        let packs = packs::packs_for_room(&self.client, &self.room_id).await?;
        *cached = Some(packs.clone());
        Ok(packs)
    }

    /// Reloads the packs, e.g. when the picker opens or packs changed.
    pub async fn refresh_packs(&self) -> Result<Vec<ImagePack>> {
        *self.packs.lock().await = None;
        self.packs().await
    }

    /// Sends a sticker from a pack.
    pub async fn send_sticker(&self, sticker: &PackImageView) -> Result<()> {
        let info: ImageInfo =
            sticker.info.clone().and_then(|v| serde_json::from_value(v).ok()).unwrap_or_default();
        let url = OwnedMxcUri::from(sticker.url.as_str());
        let content = StickerEventContent::new(sticker.description.clone(), info, url);
        self.timeline.send(content.into()).await?;
        Ok(())
    }

    async fn compose(&self, body: &str) -> MessageType {
        // Without packs (or if loading fails) the message just has no custom emoji.
        let packs = self.packs().await.unwrap_or_default();
        compose::compose_text(body, &compose::emote_table(&packs))
    }

    /// Replaces the text of an own message.
    pub async fn edit_text(&self, key: &str, body: &str) -> Result<()> {
        let content = RoomMessageEventContentWithoutRelation::new(self.compose(body).await);
        self.timeline.edit(&item_id(key), EditedContent::RoomMessage(content)).await?;
        Ok(())
    }

    /// Adds the reaction, or removes it if the user already reacted with it.
    pub async fn toggle_reaction(&self, key: &str, reaction: &str) -> Result<()> {
        self.timeline.toggle_reaction(&item_id(key), reaction).await?;
        Ok(())
    }

    /// Deletes (redacts) a message.
    pub async fn delete(&self, key: &str) -> Result<()> {
        self.timeline.redact(&item_id(key), None).await?;
        Ok(())
    }

    /// Moves the read receipt to the newest message.
    pub async fn mark_read(&self) -> Result<()> {
        self.timeline.mark_as_read(ReceiptType::Read).await?;
        Ok(())
    }

    /// Loads the details of a replied-to event that is not in the timeline.
    pub async fn load_reply_details(&self, key: &str) -> Result<()> {
        self.timeline.fetch_details_for_event(&event_id_of(key)?).await?;
        Ok(())
    }
}

/// Event IDs start with `$`; anything else is a local transaction ID.
fn item_id(key: &str) -> TimelineEventItemId {
    match EventId::parse(key) {
        Ok(id) => TimelineEventItemId::EventId(id),
        Err(_) => TimelineEventItemId::TransactionId(OwnedTransactionId::from(key)),
    }
}

fn event_id_of(key: &str) -> Result<OwnedEventId> {
    EventId::parse(key).context("this message has not been sent yet")
}

fn map_diff(diff: VectorDiff<Arc<TimelineItem>>, own: &OwnedUserId) -> TimelineDiff {
    match diff {
        VectorDiff::Append { values } => TimelineDiff::Append(values.iter().map(|i| entry(i, own)).collect()),
        VectorDiff::Clear => TimelineDiff::Clear,
        VectorDiff::PushFront { value } => TimelineDiff::PushFront(entry(&value, own)),
        VectorDiff::PushBack { value } => TimelineDiff::PushBack(entry(&value, own)),
        VectorDiff::PopFront => TimelineDiff::PopFront,
        VectorDiff::PopBack => TimelineDiff::PopBack,
        VectorDiff::Insert { index, value } => TimelineDiff::Insert(index, entry(&value, own)),
        VectorDiff::Set { index, value } => TimelineDiff::Set(index, entry(&value, own)),
        VectorDiff::Remove { index } => TimelineDiff::Remove(index),
        VectorDiff::Truncate { length } => TimelineDiff::Truncate(length),
        VectorDiff::Reset { values } => TimelineDiff::Reset(values.iter().map(|i| entry(i, own)).collect()),
    }
}

fn entry(item: &TimelineItem, own: &OwnedUserId) -> TimelineEntry {
    let kind = match item.kind() {
        TimelineItemKind::Virtual(VirtualTimelineItem::DateDivider(ts)) => EntryKind::DayDivider(ts.0.into()),
        TimelineItemKind::Virtual(VirtualTimelineItem::ReadMarker) => EntryKind::ReadMarker,
        TimelineItemKind::Virtual(VirtualTimelineItem::TimelineStart) => EntryKind::TimelineStart,
        TimelineItemKind::Event(event) => EntryKind::Event(Box::new(event_entry(event, own))),
    };
    TimelineEntry { id: item.unique_id().0.clone(), kind }
}

fn event_entry(event: &EventTimelineItem, own: &OwnedUserId) -> EventEntry {
    let msg = event.content().as_msglike();
    let reactions = event
        .reactions()
        .iter()
        .map(|(key, senders)| Reaction {
            key: key.clone(),
            count: senders.len().try_into().unwrap_or(u32::MAX),
            own: senders.contains_key(own),
        })
        .collect();
    EventEntry {
        key: match event.identifier() {
            TimelineEventItemId::EventId(id) => id.to_string(),
            TimelineEventItemId::TransactionId(id) => id.to_string(),
        },
        sender: sender(event.sender().as_str(), event.sender_profile()),
        is_own: event.is_own(),
        timestamp: event.timestamp().0.into(),
        content: content(event.content()),
        reply_to: msg.and_then(|m| m.in_reply_to.as_ref()).map(|reply| match &reply.event {
            TimelineDetails::Ready(embedded) => ReplyPreview {
                event_id: reply.event_id.to_string(),
                sender_name: Some(sender(embedded.sender.as_str(), &embedded.sender_profile).name),
                text: Some(describe(&embedded.content)),
            },
            _ => ReplyPreview { event_id: reply.event_id.to_string(), sender_name: None, text: None },
        }),
        reactions,
        send_state: match event.send_state() {
            None | Some(EventSendState::Sent { .. }) => SendState::Sent,
            Some(EventSendState::NotSentYet { .. }) => SendState::Sending,
            Some(EventSendState::SendingFailed { .. }) => SendState::Failed,
        },
        edited: event.content().as_message().is_some_and(|m| m.is_edited()),
        can_reply: event.can_be_replied_to(),
        can_edit: event.is_editable(),
    }
}

fn sender(user_id: &str, profile: &TimelineDetails<Profile>) -> Sender {
    let profile = match profile {
        TimelineDetails::Ready(p) => Some(p),
        _ => None,
    };
    Sender {
        user_id: user_id.to_owned(),
        name: profile.and_then(|p| p.display_name.clone()).unwrap_or_else(|| user_id.to_owned()),
        avatar_url: profile.and_then(|p| p.avatar_url.as_ref()).map(|u| u.to_string()),
    }
}

fn content(content: &TimelineItemContent) -> EventContent {
    match content {
        TimelineItemContent::MsgLike(msg) => match &msg.kind {
            MsgLikeKind::Message(message) => match message.msgtype() {
                MessageType::Text(t) => text(&t.body, t.formatted.as_ref(), TextStyle::Normal),
                MessageType::Emote(t) => text(&t.body, t.formatted.as_ref(), TextStyle::Emote),
                MessageType::Notice(t) => text(&t.body, t.formatted.as_ref(), TextStyle::Notice),
                MessageType::Image(img) => {
                    let info = img.info.as_deref();
                    EventContent::Image {
                        body: img.body.clone(),
                        media: media::handle(&img.source),
                        thumbnail: info.and_then(|i| i.thumbnail_source.as_ref()).map(media::handle),
                        width: info.and_then(|i| i.width).and_then(|w| w.try_into().ok()),
                        height: info.and_then(|i| i.height).and_then(|h| h.try_into().ok()),
                    }
                }
                MessageType::File(f) => EventContent::File { body: f.body.clone(), kind: FileKind::File },
                MessageType::Video(v) => EventContent::File { body: v.body.clone(), kind: FileKind::Video },
                MessageType::Audio(a) => EventContent::File { body: a.body.clone(), kind: FileKind::Audio },
                MessageType::Location(l) => {
                    EventContent::File { body: l.body.clone(), kind: FileKind::Location }
                }
                other => {
                    EventContent::Text { body: other.body().to_owned(), html: None, style: TextStyle::Notice }
                }
            },
            MsgLikeKind::Sticker(sticker) => {
                let s = sticker.content();
                EventContent::Sticker {
                    body: s.body.clone(),
                    media: match &s.source {
                        StickerMediaSource::Plain(uri) => Some(uri.to_string()),
                        StickerMediaSource::Encrypted(f) => {
                            Some(media::handle(&MediaSource::Encrypted(f.clone())))
                        }
                        _ => None,
                    },
                    width: s.info.width.and_then(|w| w.try_into().ok()),
                    height: s.info.height.and_then(|h| h.try_into().ok()),
                }
            }
            MsgLikeKind::Redacted => EventContent::Redacted,
            MsgLikeKind::UnableToDecrypt(_) => EventContent::Undecryptable,
            MsgLikeKind::Poll(_) => EventContent::Unsupported("Poll".into()),
            MsgLikeKind::Other(other) => EventContent::Unsupported(other.event_type().to_string()),
            MsgLikeKind::LiveLocation(_) => {
                EventContent::File { body: "Live location".into(), kind: FileKind::Location }
            }
        },
        TimelineItemContent::MembershipChange(change) => {
            let who = change.display_name().unwrap_or_else(|| change.user_id().to_string());
            let verb = match change.change() {
                Some(MembershipChange::Joined | MembershipChange::InvitationAccepted) => "joined",
                Some(MembershipChange::Left) => "left",
                Some(MembershipChange::Invited) => "was invited",
                Some(MembershipChange::Kicked) => "was removed",
                Some(MembershipChange::Banned | MembershipChange::KickedAndBanned) => "was banned",
                Some(MembershipChange::Unbanned) => "was unbanned",
                Some(MembershipChange::InvitationRejected) => "declined the invitation",
                Some(MembershipChange::InvitationRevoked) => "is no longer invited",
                Some(MembershipChange::Knocked) => "asked to join",
                _ => "changed membership",
            };
            EventContent::Notice(format!("{who} {verb}"))
        }
        TimelineItemContent::ProfileChange(change) => {
            let user = change.user_id().to_string();
            match change.displayname_change() {
                Some(c) => match (&c.old, &c.new) {
                    (Some(old), Some(new)) => EventContent::Notice(format!("{old} is now {new}")),
                    (_, Some(new)) => EventContent::Notice(format!("{user} is now {new}")),
                    (Some(old), None) => EventContent::Notice(format!("{old} removed their name")),
                    (None, None) => EventContent::Notice(format!("{user} changed their profile")),
                },
                None => EventContent::Notice(format!("{user} changed their avatar")),
            }
        }
        TimelineItemContent::OtherState(state) => {
            let text = match state.content().event_type().to_string().as_str() {
                "m.room.create" => "Chat created",
                "m.room.name" => "Chat name changed",
                "m.room.topic" => "Topic changed",
                "m.room.avatar" => "Chat picture changed",
                "m.room.encryption" => "Messages are now end-to-end encrypted",
                "m.room.pinned_events" => "Pinned messages changed",
                "m.room.image_pack" | "im.ponies.room_emotes" => "Emoji & stickers updated",
                _ => "Chat settings changed",
            };
            EventContent::Notice(text.into())
        }
        TimelineItemContent::FailedToParseMessageLike { event_type, .. } => {
            EventContent::Unsupported(event_type.to_string())
        }
        TimelineItemContent::FailedToParseState { event_type, .. } => {
            EventContent::Unsupported(event_type.to_string())
        }
        _ => EventContent::Unsupported("unknown".into()),
    }
}

fn text(
    body: &str,
    formatted: Option<&matrix_sdk::ruma::events::room::message::FormattedBody>,
    style: TextStyle,
) -> EventContent {
    let html = formatted.filter(|f| f.format == MessageFormat::Html).map(|f| f.body.clone());
    EventContent::Text { body: body.to_owned(), html, style }
}

/// One line of text for `content`, for previews and reply quotes.
pub fn describe(content: &TimelineItemContent) -> String {
    match self::content(content) {
        EventContent::Text { body, style: TextStyle::Emote, .. } => format!("* {body}"),
        EventContent::Text { body, .. } => body.lines().next().unwrap_or_default().to_owned(),
        EventContent::Image { .. } => "Photo".into(),
        EventContent::Sticker { body, .. } => format!("Sticker: {body}"),
        EventContent::File { body, kind: FileKind::File } => format!("File: {body}"),
        EventContent::File { kind: FileKind::Video, .. } => "Video".into(),
        EventContent::File { kind: FileKind::Audio, .. } => "Voice message".into(),
        EventContent::File { kind: FileKind::Location, .. } => "Location".into(),
        EventContent::Redacted => "Message deleted".into(),
        EventContent::Undecryptable => "Encrypted message".into(),
        EventContent::Notice(text) => text,
        EventContent::Unsupported(_) => "Unsupported message".into(),
    }
}

/// The chat-list preview for a room, if it has a latest event.
pub(crate) async fn preview(room: &matrix_sdk::Room) -> Option<MessagePreview> {
    use matrix_sdk_ui::timeline::LatestEventValue;
    match room.latest_event().await {
        LatestEventValue::Remote { sender, is_own, profile, content, .. } => Some(MessagePreview {
            sender_name: self::sender(sender.as_str(), &profile).name,
            is_own,
            text: describe(&content),
        }),
        LatestEventValue::Local { content, .. } => {
            Some(MessagePreview { sender_name: String::new(), is_own: true, text: describe(&content) })
        }
        _ => None,
    }
}
