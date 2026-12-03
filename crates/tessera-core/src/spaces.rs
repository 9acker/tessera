//! Spaces: the user's joined spaces, as filters for the chat list.

use std::collections::BTreeSet;
use std::ops::ControlFlow;

use anyhow::Result;
use eyeball_im::Vector;
use futures_util::StreamExt;
use matrix_sdk_ui::spaces::{SpaceFilter, SpaceService};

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

impl Tessera {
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
