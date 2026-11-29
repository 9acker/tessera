//! The chat list.

use std::ops::ControlFlow;

use std::time::Instant;

use anyhow::Result;
use eyeball_im::{Vector, VectorDiff};
use futures_util::StreamExt;
use futures_util::future::join_all;
use matrix_sdk_ui::room_list_service::RoomListItem;
use matrix_sdk_ui::room_list_service::filters::{
    new_filter_all, new_filter_deduplicate_versions, new_filter_non_left,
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
    pub unread_messages: u64,
    pub unread_mentions: u64,
    /// Milliseconds since the Unix epoch.
    pub last_activity: Option<u64>,
    pub last_message: Option<MessagePreview>,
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
        unread_messages: room.num_unread_messages(),
        unread_mentions: counts.highlight_count,
        last_activity: room.latest_event_timestamp().map(|ts| u64::from(ts.0)),
        last_message: preview(room).await,
    }
}
