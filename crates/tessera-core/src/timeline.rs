//! A room's message timeline as plain data, plus the actions on it.
//!
//! Built on matrix-sdk-ui's [`Timeline`], which already folds edits, reactions,
//! redactions and local echoes into items. This module only maps those items to types
//! the UI can render without knowing Matrix.

use std::collections::HashMap;
use std::ops::ControlFlow;
use std::path::Path;
use std::sync::Arc;

use anyhow::{Context, Result};
use eyeball_im::VectorDiff;
use futures_util::StreamExt;
use matrix_sdk::RoomMemberships;
use matrix_sdk::room::edit::EditedContent;
use matrix_sdk::ruma::api::client::receipt::create_receipt::v3::ReceiptType;
use matrix_sdk::ruma::events::Mentions;
use matrix_sdk::ruma::events::room::message::{
    MessageFormat, MessageType, RoomMessageEventContent, RoomMessageEventContentWithoutRelation,
    TextMessageEventContent,
};
use matrix_sdk::ruma::events::room::{ImageInfo, MediaSource};
use matrix_sdk::ruma::events::rtc::notification::CallIntent;
use matrix_sdk::ruma::events::sticker::StickerEventContent;
use matrix_sdk::ruma::events::sticker::StickerMediaSource;
use matrix_sdk::ruma::events::{AnyMessageLikeEventContent, AnySyncTimelineEvent};
use matrix_sdk::ruma::{EventId, OwnedEventId, OwnedMxcUri, OwnedTransactionId, OwnedUserId, RoomId};
use matrix_sdk_ui::timeline::{
    AttachmentConfig, AttachmentSource, EventSendState, EventTimelineItem, MembershipChange, MsgLikeKind,
    PollState, Profile, RoomExt, Timeline, TimelineDetails, TimelineEventItemId, TimelineItem,
    TimelineItemContent, TimelineItemKind, VirtualTimelineItem, default_event_filter,
};

use crate::image_pack::{ImagePack, PackImageView};
use crate::{Tessera, attachments, compose, media, packs};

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
    /// Other people whose latest read receipt is on this message.
    pub read_by: Vec<Sender>,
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
        /// The file name, or a description when there's no caption.
        body: String,
        caption: Option<String>,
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
        /// The file name.
        body: String,
        caption: Option<String>,
        /// `None` for locations.
        media: Option<String>,
        mimetype: Option<String>,
        /// In bytes.
        size: Option<u64>,
        kind: FileKind,
        /// Videos: a preview picture (media handle) and the picture size.
        thumbnail: Option<String>,
        width: Option<u32>,
        height: Option<u32>,
        /// Videos and audio, in milliseconds.
        duration_ms: Option<u64>,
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
    pub(crate) client: matrix_sdk::Client,
    pub(crate) room_id: String,
    /// Loading packs can hit the server (legacy packs aren't synced), so keep them
    /// for the life of the open chat; [`RoomTimeline::refresh_packs`] reloads.
    /// Read without waiting: sending must never wait for the server.
    packs: std::sync::Mutex<Option<Vec<ImagePack>>>,
    /// Held while packs load, so callers at the same time share one load.
    packs_loading: tokio::sync::Mutex<()>,
    /// Set by [`RoomTimeline::close`]; ends [`RoomTimeline::watch_packs`].
    closed: tokio::sync::watch::Sender<bool>,
}

/// How long pack changes are collected before the packs reload once (a sync
/// can bring several, and the store is written before handlers run anyway).
const PACKS_CHANGED_SETTLE: std::time::Duration = std::time::Duration::from_millis(300);

/// How long a message with a `:shortcode:` waits for packs that aren't loaded
/// yet; after that it goes out without custom emoji.
const PACKS_WAIT: std::time::Duration = std::time::Duration::from_secs(2);

/// Opening a timeline normally takes well under a second, even from the server.
/// It once hung forever (a chat stayed empty with a spinner); give up instead,
/// so the chat can say so and try again.
const OPEN_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(20);

/// After opening hung: finds out which of the SDK's steps waits, for the log.
async fn log_stuck_open(room: &matrix_sdk::Room) {
    const PROBE: std::time::Duration = std::time::Duration::from_secs(2);
    async fn probe<T>(step: &str, f: impl std::future::Future<Output = T>) {
        let waits = tokio::time::timeout(PROBE, f).await.is_err();
        tracing::warn!(step, waits, "opening the timeline hung, probing");
    }
    let room_id = room.room_id();
    tracing::warn!(%room_id, "opening the timeline took longer than {OPEN_TIMEOUT:?}");
    if let Some(cache) = room.client().event_cache() {
        probe("event cache: room", cache.room(room_id)).await;
        probe("event cache: room events", async {
            if let Ok((room_cache, _)) = cache.room(room_id).await {
                let _ = room_cache.events().await;
            }
        })
        .await;
    }
    probe("encryption state", room.latest_encryption_state()).await;
    probe("send queue", room.send_queue().subscribe()).await;
}

impl Tessera {
    /// Opens the timeline of a joined room.
    pub async fn timeline(&self, room_id: &str) -> Result<RoomTimeline> {
        let room_id = <&RoomId>::try_from(room_id)?;
        let room = self.client().get_room(room_id).context("unknown room")?;
        let started = std::time::Instant::now();
        let build = room
            .timeline_builder()
            .event_filter(|event, rules| default_event_filter(event, rules) && !is_call_membership(event))
            .build();
        let timeline = match tokio::time::timeout(OPEN_TIMEOUT, build).await {
            Ok(built) => built.context("could not open the timeline")?,
            Err(_) => {
                log_stuck_open(&room).await;
                anyhow::bail!("opening the chat took too long");
            }
        };
        tracing::info!(target: "tessera::perf", ms = started.elapsed().as_millis(), "timeline opened");
        let own_user = self.client().user_id().context("not logged in")?.to_owned();
        Ok(RoomTimeline {
            timeline: Arc::new(timeline),
            own_user,
            client: self.client().clone(),
            room_id: room_id.to_string(),
            packs: Default::default(),
            packs_loading: Default::default(),
            closed: tokio::sync::watch::Sender::new(false),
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
        let mut profiles = HashMap::new();
        let mut members_fetched = false;
        self.fetch_members_if_needed(items.iter().map(|i| &**i), &mut members_fetched);
        let unknown = unknown_readers(items.iter().map(|i| &**i), &profiles);
        self.learn_profiles(&mut profiles, unknown).await;
        let ctx = Ctx { own: &own, profiles: &profiles };
        let initial: Vec<_> = items.iter().map(|i| entry(i, &ctx)).collect();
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
            self.fetch_members_if_needed(
                diffs.iter().flat_map(diff_items).map(|i| &**i),
                &mut members_fetched,
            );
            let new_items = diffs.iter().flat_map(diff_items);
            let unknown = unknown_readers(new_items.map(|i| &**i), &profiles);
            self.learn_profiles(&mut profiles, unknown).await;
            let ctx = Ctx { own: &own, profiles: &profiles };
            if on_diffs(diffs.into_iter().map(|d| map_diff(d, &ctx)).collect()).is_break() {
                return;
            }
        }
    }

    /// Sliding sync loads room members lazily, so a sender's member event can be
    /// missing (common in bridged rooms with many ghost users); the timeline then has no profile and we'd show the raw
    /// user ID. Loads the full member list once, in the background; the SDK then
    /// fills in the missing profiles and sends the changed items.
    fn fetch_members_if_needed<'a>(
        &self,
        items: impl IntoIterator<Item = &'a TimelineItem>,
        fetched: &mut bool,
    ) {
        if *fetched {
            return;
        }
        let missing = items
            .into_iter()
            .filter_map(|i| i.as_event())
            .any(|e| matches!(e.sender_profile(), TimelineDetails::Unavailable | TimelineDetails::Error(_)));
        if !missing {
            return;
        }
        *fetched = true;
        let timeline = Arc::clone(&self.timeline);
        tokio::spawn(async move {
            let started = std::time::Instant::now();
            timeline.fetch_members().await;
            tracing::info!(target: "tessera::perf", ms = started.elapsed().as_millis(), "room members fetched");
        });
    }

    /// Looks up names and avatars of [users] (local store only) for read receipts.
    async fn learn_profiles(&self, profiles: &mut HashMap<OwnedUserId, Sender>, users: Vec<OwnedUserId>) {
        let room = self.timeline.room();
        for user in users {
            let member = room.get_member_no_sync(&user).await.ok().flatten();
            let profile = Sender {
                user_id: user.to_string(),
                name: member
                    .as_ref()
                    .and_then(|m| m.display_name().map(str::to_owned))
                    .unwrap_or_else(|| user.localpart().to_owned()),
                avatar_url: member.as_ref().and_then(|m| m.avatar_url()).map(|u| u.to_string()),
            };
            profiles.insert(user, profile);
        }
    }

    /// Calls `on_change` with the names of people typing (not the user), until it
    /// returns [`ControlFlow::Break`].
    pub async fn watch_typing(&self, mut on_change: impl FnMut(Vec<String>) -> ControlFlow<()>) {
        let room = self.timeline.room();
        let (_guard, mut rx) = room.subscribe_to_typing_notifications();
        let mut names: HashMap<OwnedUserId, String> = HashMap::new();
        loop {
            let users = match rx.recv().await {
                Ok(users) => users,
                Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
                Err(_) => return,
            };
            let mut typing = Vec::with_capacity(users.len());
            for user in users {
                if !names.contains_key(&user) {
                    let member = room.get_member_no_sync(&user).await.ok().flatten();
                    let name = member
                        .and_then(|m| m.display_name().map(str::to_owned))
                        .unwrap_or_else(|| user.localpart().to_owned());
                    names.insert(user.clone(), name);
                }
                typing.push(names[&user].clone());
            }
            if on_change(typing).is_break() {
                return;
            }
        }
    }

    /// Tells the room the user is (or stopped) typing. Repeats are throttled by
    /// the SDK.
    pub async fn set_typing(&self, typing: bool) -> Result<()> {
        Ok(self.timeline.room().typing_notice(typing).await?)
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
    /// `@Name`s of members and user IDs become mentions.
    pub async fn send_text(&self, body: &str, reply_to: Option<&str>) -> Result<()> {
        let (message, mentions) = self.compose(body).await;
        match reply_to.map(event_id_of).transpose()? {
            Some(event_id) => {
                // The SDK adds the replied-to sender to the mentions.
                let content = RoomMessageEventContentWithoutRelation::new(message).add_mentions(mentions);
                self.timeline.send_reply(content, event_id).await?;
            }
            None => {
                let content = RoomMessageEventContent::new(message).add_mentions(mentions);
                self.timeline.send(content.into()).await?;
            }
        }
        Ok(())
    }

    /// Sends the file at `path`: photos as images (metadata removed, smaller
    /// unless `quality` says original, with a thumbnail), videos and audio as such, anything else as a file. Shows up in
    /// the timeline right away and uploads in the background.
    pub async fn send_file(
        &self,
        path: &Path,
        caption: Option<&str>,
        reply_to: Option<&str>,
        preview: Option<attachments::MediaPreview>,
        quality: attachments::Quality,
    ) -> Result<()> {
        let bytes =
            tokio::fs::read(path).await.with_context(|| format!("could not read {}", path.display()))?;
        let filename =
            path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| "file".into());
        self.send_prepared(bytes, &filename, caption, reply_to, preview, quality).await
    }

    /// [`Self::send_file`] for data that isn't in a file (pasted, or from a picker
    /// that only gives bytes).
    pub async fn send_file_bytes(
        &self,
        bytes: Vec<u8>,
        filename: &str,
        caption: Option<&str>,
        reply_to: Option<&str>,
        quality: attachments::Quality,
    ) -> Result<()> {
        self.send_prepared(bytes, filename, caption, reply_to, None, quality).await
    }

    async fn send_prepared(
        &self,
        bytes: Vec<u8>,
        filename: &str,
        caption: Option<&str>,
        reply_to: Option<&str>,
        preview: Option<attachments::MediaPreview>,
        quality: attachments::Quality,
    ) -> Result<()> {
        let in_reply_to = reply_to.map(event_id_of).transpose()?;
        let started = std::time::Instant::now();
        let filename = filename.to_owned();
        let p = tokio::task::spawn_blocking(move || {
            let p = attachments::prepare(bytes, &filename, quality)?;
            anyhow::Ok(match preview {
                Some(preview) => p.with_preview(preview),
                None => p,
            })
        })
        .await??;
        tracing::info!(target: "tessera::perf", ms = started.elapsed().as_millis(), image = p.is_image(), "prepared attachment");
        let config = AttachmentConfig {
            info: Some(p.info),
            thumbnail: p.thumbnail,
            caption: caption.map(str::trim).filter(|c| !c.is_empty()).map(TextMessageEventContent::markdown),
            in_reply_to,
            ..Default::default()
        };
        self.timeline
            .send_attachment(AttachmentSource::Data { bytes: p.bytes, filename: p.filename }, p.mime, config)
            .use_send_queue()
            .await
            .context("could not send the file")?;
        Ok(())
    }

    /// The image packs usable in this room, in priority order (cached).
    pub async fn packs(&self) -> Result<Vec<ImagePack>> {
        if let Some(packs) = self.cached_packs() {
            return Ok(packs);
        }
        let _loading = self.packs_loading.lock().await;
        match self.cached_packs() {
            Some(packs) => Ok(packs),
            None => self.load_packs(packs::Fetch::Stored).await,
        }
    }

    /// Reloads the packs, e.g. when the picker opens or packs changed. The
    /// previous packs stay usable meanwhile.
    pub async fn refresh_packs(&self) -> Result<Vec<ImagePack>> {
        let _loading = self.packs_loading.lock().await;
        self.load_packs(packs::Fetch::Fresh).await
    }

    /// Calls `on_change` with the reloaded packs whenever they may have changed
    /// while the chat is open: a pack event in this chat, in a space, or in a
    /// room whose pack is offered here, or a change of the user's packs enabled
    /// everywhere. Runs until `on_change` returns [`ControlFlow::Break`] or
    /// [`RoomTimeline::close`] is called.
    pub async fn watch_packs(&self, mut on_change: impl FnMut(Vec<ImagePack>) -> ControlFlow<()>) {
        use matrix_sdk::ruma::events::{AnyGlobalAccountDataEvent, AnySyncStateEvent};
        use matrix_sdk::ruma::serde::Raw;

        /// Where a change happened; `None` = the user's account data.
        type Changed = Option<(String, bool)>;
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel::<Changed>();
        let state_tx = tx.clone();
        let state =
            self.client.add_event_handler(move |ev: Raw<AnySyncStateEvent>, room: matrix_sdk::Room| {
                let tx = state_tx.clone();
                async move {
                    let kind = ev.get_field::<String>("type").ok().flatten();
                    if kind.as_deref().is_some_and(packs::is_room_pack_event) {
                        let _ = tx.send(Some((room.room_id().to_string(), room.is_space())));
                    }
                }
            });
        let account = self.client.add_event_handler(move |ev: Raw<AnyGlobalAccountDataEvent>| {
            let tx = tx.clone();
            async move {
                let kind = ev.get_field::<String>("type").ok().flatten();
                if kind.as_deref().is_some_and(packs::is_account_pack_event) {
                    let _ = tx.send(None);
                }
            }
        });
        let _guards =
            (self.client.event_handler_drop_guard(state), self.client.event_handler_drop_guard(account));

        let mut closed = self.closed.subscribe();
        loop {
            let changed = tokio::select! {
                changed = rx.recv() => changed,
                _ = closed.wait_for(|c| *c) => return,
            };
            let Some(changed) = changed else { return };
            if !self.packs_concern(changed.as_ref()) {
                continue;
            }
            tokio::select! {
                () = tokio::time::sleep(PACKS_CHANGED_SETTLE) => {}
                _ = closed.wait_for(|c| *c) => return,
            }
            while rx.try_recv().is_ok() {}
            match self.refresh_packs().await {
                Ok(packs) => {
                    if on_change(packs).is_break() {
                        return;
                    }
                }
                Err(err) => tracing::warn!("reloading packs failed: {err:#}"),
            }
        }
    }

    /// Whether a pack change in `changed` (room, is a space; `None` = account
    /// data) can change the packs offered here.
    fn packs_concern(&self, changed: Option<&(String, bool)>) -> bool {
        let Some((room_id, is_space)) = changed else { return true };
        if *room_id == self.room_id || *is_space {
            return true;
        }
        self.cached_packs().is_some_and(|packs| {
            packs.iter().any(|p| {
                matches!(&p.source, crate::image_pack::PackSource::Room { room_id: r, .. } if r == room_id)
            })
        })
    }

    /// Ends [`RoomTimeline::watch_packs`]; the chat was closed.
    pub fn close(&self) {
        self.closed.send_replace(true);
    }

    fn cached_packs(&self) -> Option<Vec<ImagePack>> {
        self.packs.lock().unwrap().clone()
    }

    async fn load_packs(&self, fetch: packs::Fetch) -> Result<Vec<ImagePack>> {
        let packs = packs::packs_for_room(&self.client, &self.room_id, fetch).await?;
        *self.packs.lock().unwrap() = Some(packs.clone());
        Ok(packs)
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

    async fn compose(&self, body: &str) -> (MessageType, Mentions) {
        // Without packs (or if loading fails) the message just has no custom emoji.
        // Loading may hang on a slow network; the message mustn't (its local echo
        // shows only once it's handed to the send queue).
        let packs = match self.cached_packs() {
            Some(packs) => packs,
            None if body.contains(':') => tokio::time::timeout(PACKS_WAIT, self.packs())
                .await
                .ok()
                .and_then(Result::ok)
                .unwrap_or_default(),
            None => Vec::new(),
        };
        let people = if body.contains('@') { self.people().await } else { compose::People::default() };
        compose::compose_text(body, &compose::emote_table(&packs), &people)
    }

    /// Who can be mentioned: the members known on this device (the composer's
    /// suggestions load them all), else, briefly, from the server.
    async fn people(&self) -> compose::People {
        let room = self.timeline.room();
        let memberships = RoomMemberships::JOIN | RoomMemberships::INVITE;
        let mut members = room.members_no_sync(memberships).await.unwrap_or_default();
        if members.is_empty()
            && let Ok(Ok(loaded)) = tokio::time::timeout(PACKS_WAIT, room.members(memberships)).await
        {
            members = loaded;
        }
        let may_mention_room = room
            .get_member_no_sync(room.own_user_id())
            .await
            .ok()
            .flatten()
            .is_some_and(|me| me.can_trigger_room_notification());
        compose::People {
            members: members
                .iter()
                .map(|m| (m.user_id().to_string(), m.display_name().map(str::to_owned)))
                .collect(),
            may_mention_room,
        }
    }

    /// Replaces the text of an own message.
    pub async fn edit_text(&self, key: &str, body: &str) -> Result<()> {
        let (message, mentions) = self.compose(body).await;
        let content = RoomMessageEventContentWithoutRelation::new(message).add_mentions(mentions);
        self.timeline.edit(&item_id(key), EditedContent::RoomMessage(content)).await?;
        Ok(())
    }

    /// Adds the reaction, or removes it if the user already reacted with it.
    ///
    /// A custom emoji reacts with its `mxc://` URL as the reaction, and its
    /// `:shortcode:` alongside for clients that show names (MSC4027).
    pub async fn toggle_reaction(&self, key: &str, reaction: &str, shortcode: Option<&str>) -> Result<()> {
        let extra = shortcode.filter(|_| reaction.starts_with("mxc://")).map(|code| {
            let code = format!(":{}:", code.trim_matches(':'));
            let mut extra = serde_json::Map::new();
            extra.insert("shortcode".into(), code.clone().into());
            extra.insert("com.beeper.reaction.shortcode".into(), code.into());
            extra
        });
        self.timeline.toggle_reaction_with_extra_content(&item_id(key), reaction, extra).await?;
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
        // Opening a chat the user marked unread clears the mark, even when there
        // was no new message to send a receipt for (a no-op when unmarked).
        self.timeline.room().set_unread_flag(false).await?;
        Ok(())
    }

    /// Sends copies of the messages `keys` (in this order) to the room
    /// `room_id`: forwarding. Text, media and stickers go as they are (media
    /// by the same file, and key if encrypted: nothing is uploaded again), as
    /// edited last, without the reply, thread or mentions. Messages that can't
    /// be forwarded (deleted, undecryptable, polls, not sent yet) are skipped;
    /// returns how many were sent.
    pub async fn forward(&self, keys: &[String], room_id: &str) -> Result<usize> {
        let target = <&RoomId>::try_from(room_id)?;
        let target = self.client.get_room(target).context("unknown room")?;
        let mut contents = Vec::new();
        for key in keys {
            let Ok(event_id) = EventId::parse(key) else { continue };
            let Some(item) = self.timeline.item_by_event_id(&event_id).await else { continue };
            if let Some(content) = forwardable(item.content()) {
                contents.push(content);
            }
        }
        let queue = target.send_queue();
        for content in &contents {
            queue.send(content.clone()).await?;
        }
        Ok(contents.len())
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

/// The items a diff adds or replaces.
fn diff_items(diff: &VectorDiff<Arc<TimelineItem>>) -> Vec<&Arc<TimelineItem>> {
    match diff {
        VectorDiff::Append { values } | VectorDiff::Reset { values } => values.iter().collect(),
        VectorDiff::PushFront { value }
        | VectorDiff::PushBack { value }
        | VectorDiff::Insert { value, .. }
        | VectorDiff::Set { value, .. } => vec![value],
        _ => Vec::new(),
    }
}

/// What mapping items needs besides the items: who "me" is, and known profiles
/// (read receipts carry only user IDs).
struct Ctx<'a> {
    own: &'a OwnedUserId,
    profiles: &'a HashMap<OwnedUserId, Sender>,
}

fn map_diff(diff: VectorDiff<Arc<TimelineItem>>, own: &Ctx<'_>) -> TimelineDiff {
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

fn entry(item: &TimelineItem, own: &Ctx<'_>) -> TimelineEntry {
    let kind = match item.kind() {
        TimelineItemKind::Virtual(VirtualTimelineItem::DateDivider(ts)) => EntryKind::DayDivider(ts.0.into()),
        TimelineItemKind::Virtual(VirtualTimelineItem::ReadMarker) => EntryKind::ReadMarker,
        TimelineItemKind::Virtual(VirtualTimelineItem::TimelineStart) => EntryKind::TimelineStart,
        TimelineItemKind::Event(event) => EntryKind::Event(Box::new(event_entry(event, own))),
    };
    TimelineEntry { id: item.unique_id().0.clone(), kind }
}

fn event_entry(event: &EventTimelineItem, ctx: &Ctx<'_>) -> EventEntry {
    let own = ctx.own;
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
    let who = sender(event.sender().as_str(), event.sender_profile());
    EventEntry {
        key: match event.identifier() {
            TimelineEventItemId::EventId(id) => id.to_string(),
            TimelineEventItemId::TransactionId(id) => id.to_string(),
        },
        content: call_notice(event.content(), &who.name).unwrap_or_else(|| content(event.content())),
        sender: who,
        is_own: event.is_own(),
        timestamp: event.timestamp().0.into(),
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
        read_by: event
            .read_receipts()
            .keys()
            .filter(|user| *user != own && *user != event.sender())
            .map(|user| {
                ctx.profiles.get(user).cloned().unwrap_or_else(|| Sender {
                    user_id: user.to_string(),
                    name: user.localpart().to_owned(),
                    avatar_url: None,
                })
            })
            .collect(),
    }
}

/// Users with read receipts on [items] whose profile isn't in [known].
fn unknown_readers<'a>(
    items: impl IntoIterator<Item = &'a TimelineItem>,
    known: &HashMap<OwnedUserId, Sender>,
) -> Vec<OwnedUserId> {
    let mut out = Vec::new();
    for item in items {
        if let Some(event) = item.as_event() {
            for user in event.read_receipts().keys() {
                if !known.contains_key(user) && !out.contains(user) {
                    out.push(user.clone());
                }
            }
        }
    }
    out
}

fn location(body: &str) -> EventContent {
    EventContent::File {
        body: body.to_owned(),
        caption: None,
        media: None,
        mimetype: None,
        size: None,
        kind: FileKind::Location,
        thumbnail: None,
        width: None,
        height: None,
        duration_ms: None,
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
                        body: img.filename().to_owned(),
                        caption: img.caption().map(str::to_owned),
                        media: media::handle(&img.source),
                        thumbnail: info.and_then(|i| i.thumbnail_source.as_ref()).map(media::handle),
                        width: info.and_then(|i| i.width).and_then(|w| w.try_into().ok()),
                        height: info.and_then(|i| i.height).and_then(|h| h.try_into().ok()),
                    }
                }
                MessageType::File(f) => {
                    let info = f.info.as_deref();
                    EventContent::File {
                        body: f.filename().to_owned(),
                        caption: f.caption().map(str::to_owned),
                        media: Some(media::handle(&f.source)),
                        mimetype: info.and_then(|i| i.mimetype.clone()),
                        size: info.and_then(|i| i.size).map(u64::from),
                        kind: FileKind::File,
                        thumbnail: None,
                        width: None,
                        height: None,
                        duration_ms: None,
                    }
                }
                MessageType::Video(v) => {
                    let info = v.info.as_deref();
                    EventContent::File {
                        body: v.filename().to_owned(),
                        caption: v.caption().map(str::to_owned),
                        media: Some(media::handle(&v.source)),
                        mimetype: info.and_then(|i| i.mimetype.clone()),
                        size: info.and_then(|i| i.size).map(u64::from),
                        kind: FileKind::Video,
                        thumbnail: info.and_then(|i| i.thumbnail_source.as_ref()).map(media::handle),
                        width: info.and_then(|i| i.width).and_then(|w| w.try_into().ok()),
                        height: info.and_then(|i| i.height).and_then(|h| h.try_into().ok()),
                        duration_ms: info.and_then(|i| i.duration).map(|d| d.as_millis() as u64),
                    }
                }
                MessageType::Audio(a) => {
                    let info = a.info.as_deref();
                    EventContent::File {
                        body: a.filename().to_owned(),
                        caption: a.caption().map(str::to_owned),
                        media: Some(media::handle(&a.source)),
                        mimetype: info.and_then(|i| i.mimetype.clone()),
                        size: info.and_then(|i| i.size).map(u64::from),
                        kind: FileKind::Audio,
                        thumbnail: None,
                        width: None,
                        height: None,
                        duration_ms: info.and_then(|i| i.duration).map(|d| d.as_millis() as u64),
                    }
                }
                MessageType::Location(l) => location(&l.body),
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
            MsgLikeKind::Poll(poll) => self::poll(poll),
            MsgLikeKind::Other(other) => EventContent::Unsupported(other.event_type().to_string()),
            MsgLikeKind::LiveLocation(_) => location("Live location"),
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
        TimelineItemContent::CallInvite => EventContent::Notice("Call".into()),
        TimelineItemContent::RtcNotification { call_intent, .. } => {
            EventContent::Notice(if is_video(call_intent.as_ref()) { "Video call" } else { "Call" }.into())
        }
    }
}

/// Calls in the timeline, worded with the caller's name; `None` for anything else.
fn call_notice(content: &TimelineItemContent, caller: &str) -> Option<EventContent> {
    let text = match content {
        TimelineItemContent::CallInvite => format!("{caller} started a call"),
        TimelineItemContent::RtcNotification { call_intent, declined_by, .. } => {
            let kind = if is_video(call_intent.as_ref()) { "a video call" } else { "a call" };
            let declined = if declined_by.is_empty() { "" } else { " · declined" };
            format!("{caller} started {kind}{declined}")
        }
        _ => return None,
    };
    Some(EventContent::Notice(text))
}

fn is_video(intent: Option<&CallIntent>) -> bool {
    matches!(intent, Some(CallIntent::Video))
}

/// MatrixRTC membership state (one per device joining or leaving a call): the call
/// itself already has its own line, so these would only repeat "Chat settings changed".
fn is_call_membership(event: &AnySyncTimelineEvent) -> bool {
    matches!(
        event,
        AnySyncTimelineEvent::State(state)
            if matches!(state.event_type().to_string().as_str(),
                "org.matrix.msc3401.call.member" | "m.call.member" | "m.rtc.member")
    )
}

/// A poll as readable text: question, then the answers with their votes. Voting
/// isn't supported yet.
fn poll(poll: &PollState) -> EventContent {
    let results = poll.results();
    let mut body = format!("Poll: {}", results.question);
    for answer in &results.answers {
        let votes = results.votes.get(&answer.id).map_or(0, Vec::len);
        body.push_str(&format!("\n• {} ({votes})", answer.text));
    }
    if results.end_time.is_some() {
        body.push_str("\nPoll ended");
    }
    EventContent::Text { body, html: None, style: TextStyle::Normal }
}

fn text(
    body: &str,
    formatted: Option<&matrix_sdk::ruma::events::room::message::FormattedBody>,
    style: TextStyle,
) -> EventContent {
    let html = formatted.filter(|f| f.format == MessageFormat::Html).map(|f| f.body.clone());
    EventContent::Text { body: body.to_owned(), html, style }
}

/// The content to send when forwarding `content`, if it can be forwarded.
fn forwardable(content: &TimelineItemContent) -> Option<AnyMessageLikeEventContent> {
    let msg = content.as_msglike()?;
    match &msg.kind {
        MsgLikeKind::Message(message) => Some(RoomMessageEventContent::new(message.msgtype().clone()).into()),
        MsgLikeKind::Sticker(sticker) => Some(sticker.content().clone().into()),
        _ => None,
    }
}

/// One line of text for `content`, for previews and reply quotes.
pub fn describe(content: &TimelineItemContent) -> String {
    match self::content(content) {
        EventContent::Text { body, style: TextStyle::Emote, .. } => format!("* {body}"),
        EventContent::Text { body, .. } => body.lines().next().unwrap_or_default().to_owned(),
        EventContent::Image { .. } => "Photo".into(),
        EventContent::Sticker { body, .. } => format!("Sticker: {body}"),
        EventContent::File { body, kind: FileKind::File, .. } => format!("File: {body}"),
        EventContent::File { kind: FileKind::Video, .. } => "Video".into(),
        EventContent::File { kind: FileKind::Audio, .. } => "Audio".into(),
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
