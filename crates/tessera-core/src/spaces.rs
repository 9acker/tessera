//! Spaces: the user's joined spaces, as filters for the chat list.

use std::collections::BTreeSet;
use std::ops::ControlFlow;

use anyhow::{Context, Result};
use eyeball_im::Vector;
use futures_util::StreamExt;
use matrix_sdk::RoomState;
use matrix_sdk::ruma::room::{JoinRuleSummary, RoomType};
use matrix_sdk::ruma::{OwnedServerName, RoomId};
use matrix_sdk_ui::spaces::room_list::SpaceRoomListPaginationState;
use matrix_sdk_ui::spaces::{SpaceFilter, SpaceRoomList, SpaceService};

use crate::Tessera;

/// One space the chat list can be narrowed to.
#[derive(Clone, Debug, PartialEq)]
pub struct SpaceSummary {
    pub id: String,
    pub name: String,
    pub avatar_url: Option<String>,
    /// 0 = a top-level space, 1 = a space inside it (deeper ones count as 1).
    pub level: u8,
    /// The rooms this space covers: for a top-level space everything below it,
    /// sub-spaces included; for a sub-space everything below that.
    pub room_ids: Vec<String>,
}

/// A room (or space) directly inside a space, whether the user is in it or not.
#[derive(Clone, Debug, PartialEq)]
pub struct SpaceChild {
    pub id: String,
    pub name: String,
    pub topic: Option<String>,
    pub avatar_url: Option<String>,
    pub members: u64,
    pub is_space: bool,
    /// Recommended by the space's admins.
    pub suggested: bool,
    pub joined: bool,
    /// Anyone in the space (or anyone at all) may join; otherwise it needs an
    /// invitation.
    pub can_join: bool,
    /// Servers to join through.
    pub via: Vec<String>,
}

/// How many pages of a space's children to load (a page is the server's
/// default size, usually 20 to 50 rooms).
const MAX_CHILD_PAGES: usize = 10;

impl Tessera {
    /// The rooms and spaces directly inside `space_id`, in the space's order,
    /// joined or not (from the server's `/hierarchy`).
    pub async fn space_children(&self, space_id: &str) -> Result<Vec<SpaceChild>> {
        let list = SpaceRoomList::new(self.client().clone(), <&RoomId>::try_from(space_id)?.to_owned()).await;
        for _ in 0..MAX_CHILD_PAGES {
            list.paginate().await.context("could not load the space's rooms")?;
            if matches!(list.pagination_state(), SpaceRoomListPaginationState::Idle { end_reached: true }) {
                break;
            }
        }
        Ok(list
            .rooms()
            .await
            .into_iter()
            .map(|r| SpaceChild {
                id: r.room_id.to_string(),
                name: r.display_name,
                topic: r.topic.filter(|t| !t.trim().is_empty()),
                avatar_url: r.avatar_url.map(|u| u.to_string()),
                members: r.num_joined_members,
                is_space: r.room_type == Some(RoomType::Space),
                suggested: r.suggested,
                joined: r.state == Some(RoomState::Joined),
                can_join: match r.join_rule {
                    None
                    | Some(JoinRuleSummary::Public)
                    | Some(JoinRuleSummary::Restricted(_))
                    | Some(JoinRuleSummary::KnockRestricted(_)) => true,
                    Some(_) => false,
                },
                via: r.via.iter().map(|s| s.to_string()).collect(),
            })
            .collect())
    }

    /// Joins a room found in a space, through the servers the space names.
    pub async fn join_space_child(&self, room_id: &str, via: &[String]) -> Result<String> {
        let id = <&RoomId>::try_from(room_id)?;
        let via: Vec<OwnedServerName> = via.iter().filter_map(|s| s.as_str().try_into().ok()).collect();
        let room = self
            .client()
            .join_room_by_id_or_alias(id.into(), &via)
            .await
            .context("could not join the room")?;
        Ok(room.room_id().to_string())
    }

    /// Watches the joined spaces (top-level ones in the user's order, each
    /// followed by its sub-spaces) and calls `on_update` with a full snapshot
    /// whenever they change. Runs until `on_update` returns [`ControlFlow::Break`].
    pub async fn watch_spaces(
        &self,
        mut on_update: impl FnMut(Vec<SpaceSummary>) -> ControlFlow<()>,
    ) -> Result<()> {
        let service = SpaceService::new(self.client().clone()).await;
        let (initial, stream) = service.subscribe_to_space_filters().await;
        let mut filters: Vector<SpaceFilter> = initial;
        if on_update(summarize(&filters)).is_break() {
            return Ok(());
        }
        let mut stream = std::pin::pin!(stream);
        while let Some(diffs) = stream.next().await {
            for diff in diffs {
                diff.apply(&mut filters);
            }
            if on_update(summarize(&filters)).is_break() {
                break;
            }
        }
        Ok(())
    }
}

/// The SDK's filters give a top-level space only its direct children; ours
/// also take in the rooms of its sub-spaces, which follow it in the list.
fn summarize(filters: &Vector<SpaceFilter>) -> Vec<SpaceSummary> {
    let mut out: Vec<SpaceSummary> = Vec::with_capacity(filters.len());
    let mut top: Option<(usize, BTreeSet<String>)> = None;
    let finish = |out: &mut Vec<SpaceSummary>, top: Option<(usize, BTreeSet<String>)>| {
        if let Some((i, rooms)) = top {
            out[i].room_ids = rooms.into_iter().collect();
        }
    };
    for f in filters {
        let room = &f.space_room;
        // A sub-space's subtree starts with the sub-space itself.
        let rooms = f.descendants.iter().filter(|id| **id != room.room_id).map(|id| id.to_string());
        let level = f.level.min(1);
        if level == 0 {
            finish(&mut out, top.take());
            top = Some((out.len(), rooms.clone().collect()));
        } else if let Some((_, all)) = top.as_mut() {
            all.extend(rooms.clone());
        }
        out.push(SpaceSummary {
            id: room.room_id.to_string(),
            name: room.display_name.clone(),
            avatar_url: room.avatar_url.as_ref().map(|u| u.to_string()),
            level,
            room_ids: rooms.collect(),
        });
    }
    finish(&mut out, top);
    out
}
