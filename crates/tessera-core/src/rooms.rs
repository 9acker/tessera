//! The chat list.

use std::ops::ControlFlow;

use std::time::Instant;

use anyhow::{Context, Result};
use eyeball_im::{Vector, VectorDiff};
use futures_util::StreamExt;
use futures_util::future::join_all;
use matrix_sdk::ruma::RoomId;
use matrix_sdk::ruma::api::client::receipt::create_receipt::v3::ReceiptType;
use matrix_sdk::ruma::events::receipt::ReceiptThread;
use matrix_sdk_ui::room_list_service::RoomListItem;
use matrix_sdk_ui::room_list_service::filters::{
    new_filter_all, new_filter_any, new_filter_deduplicate_versions, new_filter_invite, new_filter_non_left,
    new_filter_not, new_filter_space,
};

use crate::Tessera;
use crate::timeline::{MessagePreview, preview};

/// One row in the chat list.
#[derive(Clone, Debug, PartialEq)]
pub struct RoomSummary {
    pub id: String,
    pub name: String,
    pub avatar_url: Option<String>,
    pub is_direct: bool,
    pub is_invite: bool,
    /// A space (only invitations to spaces are listed).
    pub is_space: bool,
    pub unread_messages: u64,
    pub unread_mentions: u64,
    /// Marked as unread by the user (`m.marked_unread`), whatever the counts say.
    pub marked_unread: bool,
    /// Pinned to the top (`m.favourite` tag).
    pub is_favourite: bool,
    /// Kept out of the main list (`m.lowpriority` tag).
    pub is_low_priority: bool,
    /// Milliseconds since the Unix epoch.
    pub last_activity: Option<u64>,
    pub last_message: Option<MessagePreview>,
    /// People in the chat's call right now (0 = no call).
    pub call_participants: u32,
}

const PAGE_SIZE: usize = 200;

impl Tessera {
    /// Watches the chat list (sorted by recency) and calls `on_update` with a full
    /// snapshot whenever it changes. Runs until the room list stream ends or
    /// `on_update` returns [`ControlFlow::Break`] (the UI stopped listening).
    ///
    /// Snapshots keep the Dart side trivial; switch to forwarding diffs if large
    /// accounts make sending them measurable.
    pub async fn watch_rooms(
        &self,
        mut on_update: impl FnMut(Vec<RoomSummary>) -> ControlFlow<()>,
    ) -> Result<()> {
        let started = Instant::now();
        let room_list = self.sync_service().room_list_service().all_rooms().await?;
        let (stream, controller) = room_list.entries_with_dynamic_adapters(PAGE_SIZE);
        controller.set_filter(Box::new(new_filter_all(vec![
            Box::new(new_filter_non_left()),
            Box::new(new_filter_deduplicate_versions()),
            // Spaces aren't chats: they filter the list instead (`watch_spaces`).
            // Invitations to them still show, so they can be answered.
            Box::new(new_filter_any(vec![
                Box::new(new_filter_invite()),
                Box::new(new_filter_not(Box::new(new_filter_space()))),
            ])),
        ])));

        // Summaries are kept in step with the room list, so an update only
        // summarizes the rooms it touches (each summary reads from the store).
        let mut summaries: Vector<RoomSummary> = Vector::new();
        let mut first = true;
        let mut stream = std::pin::pin!(stream);
        while let Some(diffs) = stream.next().await {
            let t = Instant::now();
            let mut touched = 0;
            for diff in diffs {
                touched += apply_summarized(&mut summaries, diff).await;
            }
            let took = t.elapsed();
            if first {
                first = false;
                tracing::info!(
                    target: "tessera::perf",
                    rooms = summaries.len(),
                    since_start_ms = started.elapsed().as_millis(),
                    summarize_ms = took.as_millis(),
                    "first chat list"
                );
            } else if took.as_millis() > 50 {
                tracing::info!(target: "tessera::perf", touched, ms = took.as_millis(), "slow chat list update");
            }
            if on_update(summaries.iter().cloned().collect()).is_break() {
                break;
            }
        }
        Ok(())
    }
}

impl Tessera {
    fn joined_room(&self, room_id: &str) -> Result<matrix_sdk::Room> {
        self.client().get_room(<&RoomId>::try_from(room_id)?).context("unknown chat")
    }

    /// Marks a chat as read from the chat list: a read receipt on its newest
    /// event, and the user's unread mark removed.
    pub async fn mark_room_read(&self, room_id: &str) -> Result<()> {
        let room = self.joined_room(room_id)?;
        let cache = self.client().event_cache().context("event cache is off")?;
        let (events, _drop) = cache.room(room.room_id()).await?;
        let newest = events.rfind_map_event_in_memory_by(|e| e.event_id().map(ToOwned::to_owned)).await?;
        match newest {
            // Also clears the unread mark.
            Some(event_id) => {
                room.send_single_receipt(ReceiptType::Read, ReceiptThread::Unthreaded, event_id).await?
            }
            None => room.set_unread_flag(false).await?,
        }
        Ok(())
    }

    /// Marks a chat as unread (`m.marked_unread`), so it stands out until opened.
    pub async fn mark_room_unread(&self, room_id: &str) -> Result<()> {
        Ok(self.joined_room(room_id)?.set_unread_flag(true).await?)
    }

    /// Pins a chat to the top of the list (`m.favourite`); takes it out of low
    /// priority.
    pub async fn set_room_favourite(&self, room_id: &str, favourite: bool) -> Result<()> {
        Ok(self.joined_room(room_id)?.set_is_favourite(favourite, None).await?)
    }

    /// Moves a chat out of the main list (`m.lowpriority`), or back; unpins it.
    pub async fn set_room_low_priority(&self, room_id: &str, low_priority: bool) -> Result<()> {
        Ok(self.joined_room(room_id)?.set_is_low_priority(low_priority, None).await?)
    }
}

/// Applies one room-list diff to `summaries`, summarizing only the rooms it adds or
/// replaces. Returns how many rooms were summarized.
async fn apply_summarized(summaries: &mut Vector<RoomSummary>, diff: VectorDiff<RoomListItem>) -> usize {
    async fn all(rooms: &Vector<RoomListItem>) -> Vector<RoomSummary> {
        join_all(rooms.iter().map(summarize)).await.into_iter().collect()
    }
    match diff {
        VectorDiff::Append { values } => {
            let n = values.len();
            summaries.append(all(&values).await);
            n
        }
        VectorDiff::Clear => {
            summaries.clear();
            0
        }
        VectorDiff::PushFront { value } => {
            summaries.push_front(summarize(&value).await);
            1
        }
        VectorDiff::PushBack { value } => {
            summaries.push_back(summarize(&value).await);
            1
        }
        VectorDiff::PopFront => {
            summaries.pop_front();
            0
        }
        VectorDiff::PopBack => {
            summaries.pop_back();
            0
        }
        VectorDiff::Insert { index, value } => {
            summaries.insert(index, summarize(&value).await);
            1
        }
        VectorDiff::Set { index, value } => {
            summaries.set(index, summarize(&value).await);
            1
        }
        VectorDiff::Remove { index } => {
            summaries.remove(index);
            0
        }
        VectorDiff::Truncate { length } => {
            summaries.truncate(length);
            0
        }
        VectorDiff::Reset { values } => {
            let n = values.len();
            *summaries = all(&values).await;
            n
        }
    }
}

async fn summarize(room: &RoomListItem) -> RoomSummary {
    let name = match room.cached_display_name() {
        Some(name) => name.to_string(),
        None => room.display_name().await.map(|n| n.to_string()).unwrap_or_default(),
    };
    let counts = room.unread_notification_counts();
    RoomSummary {
        id: room.room_id().to_string(),
        name,
        avatar_url: room.avatar_url().map(|u| u.to_string()),
        is_direct: room.is_direct().await.unwrap_or(false),
        is_invite: room.state() == matrix_sdk::RoomState::Invited,
        is_space: room.is_space(),
        unread_messages: room.num_unread_messages(),
        unread_mentions: counts.highlight_count,
        marked_unread: room.is_marked_unread(),
        is_favourite: room.is_favourite(),
        is_low_priority: room.is_low_priority(),
        last_activity: room.latest_event_timestamp().map(|ts| u64::from(ts.0)),
        last_message: preview(room).await,
        call_participants: room
            .active_room_call_participants()
            .iter()
            .collect::<std::collections::HashSet<_>>()
            .len() as u32,
    }
}
