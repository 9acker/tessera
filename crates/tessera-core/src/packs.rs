//! Loading image packs from the client's store.

use std::collections::HashSet;

use anyhow::Result;
use futures_util::future::join_all;
use matrix_sdk::deserialized_responses::RawAnySyncOrStrippedState;
use matrix_sdk::ruma::events::{GlobalAccountDataEventType, StateEventType};
use matrix_sdk::ruma::serde::Raw;
use matrix_sdk::ruma::{OwnedRoomId, RoomId};
use matrix_sdk::{Client, Room};
use serde::Deserialize;

use crate::Tessera;
use crate::image_pack::{
    ENABLED_ROOMS_EVENT, EnabledRoomPacks, ImagePack, ImagePackContent, LEGACY_ENABLED_ROOMS_EVENT,
    LEGACY_ROOM_PACK_EVENT, LEGACY_USER_PACK_EVENT, PackOrigin, PackSource, ROOM_PACK_EVENT, merge_packs,
};

/// How deep we follow canonical `m.space.parent` links (the spec asks for a limit).
const MAX_SPACE_DEPTH: usize = 5;

/// Where legacy packs come from (sliding sync doesn't deliver them; each is a
/// request to the server).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Fetch {
    /// The copy kept in the store, so a chat opens without waiting and offline;
    /// one older than [`LEGACY_PACK_REFRESH`] is refreshed in the background
    /// for next time. Unknown packs are fetched.
    Stored,
    /// Ask the server (e.g. when the picker opens); the stored copy if it can't
    /// be reached.
    Fresh,
}

/// Whether a room state event of this type defines a pack.
pub(crate) fn is_room_pack_event(event_type: &str) -> bool {
    event_type == ROOM_PACK_EVENT || event_type == LEGACY_ROOM_PACK_EVENT
}

/// Whether global account data of this type changes the packs offered everywhere.
pub(crate) fn is_account_pack_event(event_type: &str) -> bool {
    [ENABLED_ROOMS_EVENT, LEGACY_ENABLED_ROOMS_EVENT, LEGACY_USER_PACK_EVENT].contains(&event_type)
}

const LEGACY_PACK_REFRESH: std::time::Duration = std::time::Duration::from_secs(10 * 60);

impl Tessera {
    /// All packs to offer while the user is in `room_id`; see [`packs_for_room`].
    pub async fn packs_for_room(&self, room_id: &str, fetch: Fetch) -> Result<Vec<ImagePack>> {
        packs_for_room(self.client(), room_id, fetch).await
    }

    /// Packs available everywhere; see [`global_packs`].
    pub async fn global_packs(&self, fetch: Fetch) -> Result<Vec<ImagePack>> {
        global_packs(self.client(), fetch).await
    }
}

/// All packs to offer while the user is in `room_id`, ordered by the spec's source
/// priority: globally enabled packs, then the room's own, then its canonical spaces.
pub async fn packs_for_room(client: &Client, room_id: &str, fetch: Fetch) -> Result<Vec<ImagePack>> {
    let started = std::time::Instant::now();
    let room = client.get_room(<&RoomId>::try_from(room_id)?);
    // Legacy packs may need a request each, so everything loads at once.
    let local = async {
        let Some(room) = &room else { return Ok(Vec::new()) };
        let spaces = canonical_spaces(client, room).await?;
        let sources = std::iter::once((room.clone(), PackOrigin::CurrentRoom))
            .chain(spaces.into_iter().map(|s| (s, PackOrigin::Space)));
        let loaded =
            join_all(sources.map(|(r, origin)| async move { room_packs(&r, origin, fetch).await })).await;
        loaded.into_iter().collect::<Result<Vec<_>>>().map(|v| v.concat())
    };
    let (global, local) = tokio::join!(global_packs(client, fetch), local);
    let mut packs = global?;
    packs.extend(local?);
    let packs = merge_packs(packs);
    tracing::info!(
        target: "tessera::perf",
        packs = packs.len(),
        ms = started.elapsed().as_millis(),
        "packs loaded"
    );
    Ok(packs)
}

/// Packs available everywhere: the legacy personal pack and globally enabled room packs.
pub async fn global_packs(client: &Client, fetch: Fetch) -> Result<Vec<ImagePack>> {
    let mut packs = Vec::new();

    if let Some(content) = account_data::<ImagePackContent>(client, LEGACY_USER_PACK_EVENT).await? {
        packs.push(ImagePack::resolve(
            PackSource::LegacyUser,
            PackOrigin::Global,
            true,
            &content,
            None,
            None,
        ));
    }

    let mut wanted = Vec::new();
    for (event_type, legacy) in [(ENABLED_ROOMS_EVENT, false), (LEGACY_ENABLED_ROOMS_EVENT, true)] {
        let Some(enabled) = account_data::<EnabledRoomPacks>(client, event_type).await? else { continue };
        for (room_id, state_key) in enabled.references() {
            let Ok(room_id) = <&RoomId>::try_from(room_id) else { continue };
            // We can only see packs of rooms we are in; the UI can offer to join.
            let Some(room) = client.get_room(room_id) else { continue };
            wanted.push((room, state_key.to_owned(), legacy));
        }
    }
    // One lookup per enabled pack, all at once (legacy ones may hit the server).
    let found = join_all(wanted.into_iter().map(|(room, state_key, legacy)| async move {
        enabled_pack(&room, &state_key, legacy, fetch).await
    }))
    .await;
    for result in found {
        packs.extend(result?);
    }
    Ok(packs)
}

/// The packs a reference in an enabled-rooms list points at.
async fn enabled_pack(room: &Room, state_key: &str, legacy: bool, fetch: Fetch) -> Result<Vec<ImagePack>> {
    let mut packs = Vec::new();
    for (pack_type, pack_legacy) in [(ROOM_PACK_EVENT, false), (LEGACY_ROOM_PACK_EVENT, true)] {
        // Legacy references may point at either namespace; stable ones at stable packs.
        if !legacy && pack_legacy {
            continue;
        }
        let local = pack_events(room, pack_type).await?.into_iter().find(|(key, _)| key == state_key);
        let content = match local {
            Some((_, content)) => Some(content),
            // Legacy packs aren't synced (see `room_packs`); fetch the one referenced.
            None if pack_legacy => legacy_pack(room, state_key, fetch).await,
            None => None,
        };
        if let Some(content) = content {
            packs.push(resolve_in_room(
                room,
                state_key.to_owned(),
                PackOrigin::Global,
                pack_legacy,
                &content,
            ));
        }
    }
    Ok(packs)
}

async fn account_data<T: for<'de> Deserialize<'de>>(client: &Client, event_type: &str) -> Result<Option<T>> {
    let raw = client.account().account_data_raw(GlobalAccountDataEventType::from(event_type)).await?;
    Ok(match raw {
        Some(raw) => match serde_json::from_str(raw.json().get()) {
            Ok(content) => Some(content),
            Err(err) => {
                tracing::warn!("ignoring malformed {event_type}: {err}");
                None
            }
        },
        None => None,
    })
}

/// All packs defined in `room`, stable and legacy.
async fn room_packs(room: &Room, origin: PackOrigin, fetch: Fetch) -> Result<Vec<ImagePack>> {
    let mut packs = Vec::new();
    for (key, content) in pack_events(room, ROOM_PACK_EVENT).await? {
        packs.push(resolve_in_room(room, key, origin, false, &content));
    }
    let mut legacy = pack_events(room, LEGACY_ROOM_PACK_EVENT).await?;
    // Sliding sync doesn't deliver the legacy type, so ask the server for the pack
    // most clients create (state key ""). Packs under other keys are found when
    // enabled everywhere, where the key is known.
    if !legacy.iter().any(|(key, _)| key.is_empty())
        && let Some(content) = legacy_pack(room, "", fetch).await
    {
        legacy.push((String::new(), content));
    }
    for (key, content) in legacy {
        packs.push(resolve_in_room(room, key, origin, true, &content));
    }
    Ok(packs)
}

/// A legacy pack as the server last told us, kept in the state store (so it
/// survives restarts and updates, and goes with the account's data).
#[derive(serde::Serialize, Deserialize)]
struct StoredLegacyPack {
    /// `None`: the room has no such pack.
    content: Option<ImagePackContent>,
    /// When the server said so, in ms since the epoch.
    at: u64,
}

fn legacy_pack_store_key(room: &Room, state_key: &str) -> Vec<u8> {
    format!("tessera.legacy_pack|{}|{state_key}", room.room_id()).into_bytes()
}

fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or_default()
}

async fn stored_legacy_pack(room: &Room, state_key: &str) -> Option<StoredLegacyPack> {
    let key = legacy_pack_store_key(room, state_key);
    let bytes = room.client().state_store().get_custom_value(&key).await.ok()??;
    serde_json::from_slice(&bytes).ok()
}

/// One legacy pack, for state that sliding sync omits; see [`Fetch`]. Missing
/// or unreadable packs are `None`.
async fn legacy_pack(room: &Room, state_key: &str, fetch: Fetch) -> Option<ImagePackContent> {
    let stored = stored_legacy_pack(room, state_key).await;
    match (fetch, stored) {
        (Fetch::Stored, Some(stored)) => {
            let age = now_ms().saturating_sub(stored.at);
            if u128::from(age) > LEGACY_PACK_REFRESH.as_millis() {
                let (room, state_key) = (room.clone(), state_key.to_owned());
                tokio::spawn(async move { refresh_legacy_pack(&room, &state_key).await });
            }
            stored.content
        }
        (_, stored) => match refresh_legacy_pack(room, state_key).await {
            Ok(content) => content,
            // Unreachable: what we had.
            Err(()) => stored.and_then(|s| s.content),
        },
    }
}

/// Asks the server for a legacy pack and stores the answer. `Err` when the
/// server couldn't be asked (nothing stored then).
async fn refresh_legacy_pack(room: &Room, state_key: &str) -> Result<Option<ImagePackContent>, ()> {
    let content = legacy_pack_from_server(room, state_key).await?;
    let stored = StoredLegacyPack { content, at: now_ms() };
    if let Ok(bytes) = serde_json::to_vec(&stored) {
        let key = legacy_pack_store_key(room, state_key);
        if let Err(err) = room.client().state_store().set_custom_value_no_read(&key, bytes).await {
            tracing::warn!("could not store legacy pack: {err}");
        }
    }
    Ok(stored.content)
}

/// One legacy pack fetched from the server: `Ok(None)` if the room has none
/// (or it's unreadable), `Err` if the server couldn't be asked.
async fn legacy_pack_from_server(room: &Room, state_key: &str) -> Result<Option<ImagePackContent>, ()> {
    use matrix_sdk::ruma::api::client::state::get_state_event_for_key::v3::Request;
    let request = Request::new(
        room.room_id().to_owned(),
        StateEventType::from(LEGACY_ROOM_PACK_EVENT),
        state_key.to_owned(),
    );
    match room.client().send(request).await {
        Ok(response) => match serde_json::from_str::<ImagePackContent>(response.event_or_content.get()) {
            Ok(content) if !content.images.is_empty() => Ok(Some(content)),
            Ok(_) => Ok(None),
            Err(err) => {
                tracing::warn!(room = %room.room_id(), "ignoring malformed legacy pack: {err}");
                Ok(None)
            }
        },
        Err(err) => match err.client_api_error_kind() {
            // The server answered: not found, or forbidden (we left), ...
            Some(_) => Ok(None),
            None => {
                tracing::warn!(room = %room.room_id(), "could not fetch legacy pack: {err}");
                Err(())
            }
        },
    }
}

fn resolve_in_room(
    room: &Room,
    state_key: String,
    origin: PackOrigin,
    legacy: bool,
    content: &ImagePackContent,
) -> ImagePack {
    let room_name = room.cached_display_name().map(|n| n.to_string());
    let room_avatar = room.avatar_url().map(|u| u.to_string());
    ImagePack::resolve(
        PackSource::Room { room_id: room.room_id().to_string(), state_key },
        origin,
        legacy,
        content,
        room_name.as_deref(),
        room_avatar.as_deref(),
    )
}

#[derive(Deserialize)]
struct StateEventShape<C> {
    state_key: String,
    #[serde(default)]
    content: Option<C>,
}

/// `(state_key, content)` of every non-empty state event of `event_type` in `room`.
async fn pack_events(room: &Room, event_type: &str) -> Result<Vec<(String, ImagePackContent)>> {
    let events = room.get_state_events(StateEventType::from(event_type)).await?;
    Ok(events
        .iter()
        .filter_map(|raw| {
            let json = match raw {
                RawAnySyncOrStrippedState::Sync(raw) => raw.json().get(),
                RawAnySyncOrStrippedState::Stripped(raw) => raw.json().get(),
            };
            match serde_json::from_str::<StateEventShape<ImagePackContent>>(json) {
                // A redacted / cleared pack has no images: treat it as removed.
                Ok(StateEventShape { state_key, content: Some(content) }) if !content.images.is_empty() => {
                    Some((state_key, content))
                }
                Ok(_) => None,
                Err(err) => {
                    tracing::warn!(room = %room.room_id(), "ignoring malformed {event_type}: {err}");
                    None
                }
            }
        })
        .collect())
}

#[derive(Default, Deserialize)]
struct SpaceParentContent {
    #[serde(default)]
    canonical: bool,
    #[serde(default)]
    via: Vec<String>,
}

/// The canonical space chain above `room` that the user is a member of.
async fn canonical_spaces(client: &Client, room: &Room) -> Result<Vec<Room>> {
    let mut chain = Vec::new();
    let mut seen: HashSet<OwnedRoomId> = HashSet::from([room.room_id().to_owned()]);
    let mut current = room.clone();
    for _ in 0..MAX_SPACE_DEPTH {
        let parents = current.get_state_events(StateEventType::SpaceParent).await?;
        let canonical = parents.iter().find_map(|raw| {
            let RawAnySyncOrStrippedState::Sync(raw) = raw else { return None };
            let event: StateEventShape<SpaceParentContent> = serde_json::from_str(raw.json().get()).ok()?;
            let content = event.content?;
            // An empty `via` means the link was removed.
            (content.canonical && !content.via.is_empty()).then_some(event.state_key)
        });
        let Some(parent_id) = canonical.and_then(|id| OwnedRoomId::try_from(id).ok()) else { break };
        if !seen.insert(parent_id.clone()) {
            break; // cycle
        }
        let Some(parent) = client.get_room(&parent_id) else { break };
        if parent.state() != matrix_sdk::RoomState::Joined {
            break;
        }
        chain.push(parent.clone());
        current = parent;
    }
    Ok(chain)
}

impl Tessera {
    /// Makes a room's pack available in every chat (or stops that); see
    /// [`set_pack_everywhere`].
    pub async fn set_pack_everywhere(
        &self,
        room_id: &str,
        state_key: &str,
        legacy: bool,
        enabled: bool,
    ) -> Result<()> {
        set_pack_everywhere(self.client(), room_id, state_key, legacy, enabled).await
    }
}

/// Adds the pack to (or removes it from) the user's packs-for-every-chat list in
/// account data, so all their clients offer it everywhere.
///
/// Stable packs go in `m.image_pack.rooms`; legacy ones in `im.ponies.emote_rooms`,
/// which is what older clients read. Disabling removes the pack from both lists.
/// The list is fetched from the server first, so concurrent edits from other
/// clients and unknown fields are kept.
pub async fn set_pack_everywhere(
    client: &Client,
    room_id: &str,
    state_key: &str,
    legacy: bool,
    enabled: bool,
) -> Result<()> {
    let lists: &[&str] = match (enabled, legacy) {
        (true, false) => &[ENABLED_ROOMS_EVENT],
        (true, true) => &[LEGACY_ENABLED_ROOMS_EVENT],
        (false, _) => &[ENABLED_ROOMS_EVENT, LEGACY_ENABLED_ROOMS_EVENT],
    };
    for &event_type in lists {
        let kind = GlobalAccountDataEventType::from(event_type);
        let current = client.account().fetch_account_data(kind.clone()).await?;
        let mut list: EnabledRoomPacks = match &current {
            Some(raw) => serde_json::from_str(raw.json().get()).unwrap_or_default(),
            None => EnabledRoomPacks::default(),
        };
        let before = list.is_enabled(room_id, state_key);
        if before == enabled {
            continue;
        }
        if enabled {
            list.enable(room_id, state_key);
        } else {
            list.disable(room_id, state_key);
        }
        let raw = Raw::from_json(serde_json::value::to_raw_value(&list)?);
        client.account().set_account_data_raw(kind, raw).await?;
    }
    Ok(())
}
