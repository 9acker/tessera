//! The chat list.

use std::ops::ControlFlow;

use anyhow::Result;
use eyeball_im::Vector;
use futures_util::StreamExt;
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
    /// accounts make this measurable.
    pub async fn watch_rooms(
        &self,
        mut on_update: impl FnMut(Vec<RoomSummary>) -> ControlFlow<()>,
    ) -> Result<()> {
        let room_list = self.sync_service().room_list_service().all_rooms().await?;
        let (stream, controller) = room_list.entries_with_dynamic_adapters(PAGE_SIZE);
        controller.set_filter(Box::new(new_filter_all(vec![
            Box::new(new_filter_non_left()),
            Box::new(new_filter_deduplicate_versions()),
        ])));

        let mut rooms: Vector<RoomListItem> = Vector::new();
        let mut stream = std::pin::pin!(stream);
        while let Some(diffs) = stream.next().await {
            for diff in diffs {
                diff.apply(&mut rooms);
            }
            let mut snapshot = Vec::with_capacity(rooms.len());
            for room in rooms.iter() {
                snapshot.push(summarize(room).await);
            }
            if on_update(snapshot).is_break() {
                break;
            }
        }
        Ok(())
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
