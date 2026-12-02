//! Loading image packs from synced state and account data.

use crate::common;

use common::server_with_sliding_sync;
use matrix_sdk::ruma::RoomId;
use matrix_sdk::ruma::events::AnySyncStateEvent;
use matrix_sdk::ruma::serde::Raw;
use matrix_sdk::test_utils::mocks::MatrixMockServer;
use matrix_sdk_test::JoinedRoomBuilder;
use serde_json::{Value, json};
use tessera_core::Tessera;
use tessera_core::image_pack::{ImagePack, PackOrigin, PackSource};
use tessera_core::packs::Fetch;

const ROOM: &str = "!room:localhost";
const SPACE: &str = "!space:localhost";
const GRANDSPACE: &str = "!grandspace:localhost";
const STICKERS: &str = "!stickers:localhost";

async fn logged_in() -> (MatrixMockServer, Tessera, tempfile::TempDir) {
    let server = server_with_sliding_sync().await;
    server.mock_login().ok().mount().await;
    let dir = tempfile::tempdir().unwrap();
    let tessera = Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();
    (server, tessera, dir)
}

fn joined(room_id: &str) -> JoinedRoomBuilder {
    JoinedRoomBuilder::new(<&RoomId>::try_from(room_id).unwrap())
}

fn state(event_type: &str, state_key: &str, content: Value) -> Raw<AnySyncStateEvent> {
    static COUNTER: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
    let n = COUNTER.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    serde_json::from_value(json!({
        "type": event_type,
        "state_key": state_key,
        "content": content,
        "sender": "@example:localhost",
        "event_id": format!("$ev{n}"),
        "origin_server_ts": 1_700_000_000_000u64 + u64::from(n),
    }))
    .unwrap()
}

fn pack(name: &str, shortcodes: &[&str]) -> Value {
    let images: serde_json::Map<String, Value> = shortcodes
        .iter()
        .map(|s| ((*s).to_owned(), json!({ "url": format!("mxc://localhost/{s}") })))
        .collect();
    json!({ "pack": { "display_name": name }, "images": images })
}

fn names(packs: &[ImagePack]) -> Vec<(&str, PackOrigin)> {
    packs.iter().map(|p| (p.display_name.as_str(), p.origin)).collect()
}

fn canonical_parent(parent: &str) -> Raw<AnySyncStateEvent> {
    state("m.space.parent", parent, json!({ "canonical": true, "via": ["localhost"] }))
}

#[tokio::test]
async fn room_packs_stable_and_legacy() {
    let (server, tessera, _dir) = logged_in().await;
    server
        .sync_room(
            tessera.client(),
            joined(ROOM)
                .add_state_event(state("m.room.image_pack", "cats", pack("Cats", &["cat"])))
                .add_state_event(state("im.ponies.room_emotes", "", pack("Old", &["pony"])))
                // A cleared pack (no images) counts as removed.
                .add_state_event(state("m.room.image_pack", "gone", json!({}))),
        )
        .await;

    let packs = tessera.packs_for_room(ROOM, Fetch::Stored).await.unwrap();
    let mut got = names(&packs);
    got.sort();
    assert_eq!(got, [("Cats", PackOrigin::CurrentRoom), ("Old", PackOrigin::CurrentRoom)]);
    let old = packs.iter().find(|p| p.display_name == "Old").unwrap();
    assert!(old.legacy);
    assert_eq!(old.images[0].url, "mxc://localhost/pony");
}

#[tokio::test]
async fn unknown_room_has_no_room_packs() {
    let (_server, tessera, _dir) = logged_in().await;
    assert!(tessera.packs_for_room("!nowhere:localhost", Fetch::Stored).await.unwrap().is_empty());
    assert!(tessera.packs_for_room("not a room id", Fetch::Stored).await.is_err());
}

#[tokio::test]
async fn globally_enabled_packs_come_first_and_are_not_duplicated() {
    let (server, tessera, _dir) = logged_in().await;
    server
        .sync_room(
            tessera.client(),
            joined(STICKERS)
                .add_state_event(state("m.room.image_pack", "mine", pack("My stickers", &["wave"])))
                .add_state_event(state("m.room.image_pack", "other", pack("Not enabled", &["x"]))),
        )
        .await;
    server
        .mock_sync()
        .ok_and_run(tessera.client(), |b| {
            b.add_custom_global_account_data(json!({
                "type": "m.image_pack.rooms",
                "content": { "rooms": {
                    STICKERS: { "mine": {} },
                    // Not joined: silently skipped.
                    "!unjoined:localhost": { "": {} },
                }},
            }));
        })
        .await;

    let global = tessera.global_packs(Fetch::Stored).await.unwrap();
    assert_eq!(names(&global), [("My stickers", PackOrigin::Global)]);
    assert_eq!(global[0].source, PackSource::Room { room_id: STICKERS.into(), state_key: "mine".into() });

    // Inside the sticker room itself, the enabled pack shows once, with Global priority.
    let packs = tessera.packs_for_room(STICKERS, Fetch::Stored).await.unwrap();
    assert_eq!(
        names(&packs),
        [("My stickers", PackOrigin::Global), ("Not enabled", PackOrigin::CurrentRoom)]
    );
}

#[tokio::test]
async fn legacy_user_pack_and_legacy_enabled_rooms() {
    let (server, tessera, _dir) = logged_in().await;
    server
        .sync_room(
            tessera.client(),
            joined(STICKERS).add_state_event(state(
                "im.ponies.room_emotes",
                "blobs",
                pack("Blobs", &["blob"]),
            )),
        )
        .await;
    server
        .mock_sync()
        .ok_and_run(tessera.client(), |b| {
            b.add_custom_global_account_data(json!({
                "type": "im.ponies.user_emotes",
                "content": pack("Personal", &["me"]),
            }))
            .add_custom_global_account_data(json!({
                "type": "im.ponies.emote_rooms",
                "content": { "rooms": { STICKERS: { "blobs": {} } } },
            }));
        })
        .await;

    let global = tessera.global_packs(Fetch::Stored).await.unwrap();
    assert_eq!(names(&global), [("Personal", PackOrigin::Global), ("Blobs", PackOrigin::Global)]);
    assert_eq!(global[0].source, PackSource::LegacyUser);
    assert!(global.iter().all(|p| p.legacy));
}

#[tokio::test]
async fn malformed_account_data_is_ignored() {
    let (server, tessera, _dir) = logged_in().await;
    server
        .mock_sync()
        .ok_and_run(tessera.client(), |b| {
            b.add_custom_global_account_data(json!({
                "type": "m.image_pack.rooms",
                "content": { "rooms": "definitely not a map" },
            }));
        })
        .await;
    assert!(tessera.global_packs(Fetch::Stored).await.unwrap().is_empty());
}

#[tokio::test]
async fn packs_from_the_canonical_space_chain() {
    let (server, tessera, _dir) = logged_in().await;
    for builder in [
        joined(GRANDSPACE).add_state_event(state("m.room.image_pack", "", pack("Grand", &["g"]))),
        joined(SPACE).add_state_event(canonical_parent(GRANDSPACE)).add_state_event(state(
            "m.room.image_pack",
            "",
            pack("Space", &["s"]),
        )),
        joined(ROOM).add_state_event(canonical_parent(SPACE)).add_state_event(state(
            "m.room.image_pack",
            "",
            pack("Room", &["r"]),
        )),
    ] {
        server.sync_room(tessera.client(), builder).await;
    }

    let packs = tessera.packs_for_room(ROOM, Fetch::Stored).await.unwrap();
    assert_eq!(
        names(&packs),
        [("Room", PackOrigin::CurrentRoom), ("Space", PackOrigin::Space), ("Grand", PackOrigin::Space)]
    );
}

#[tokio::test]
async fn space_cycles_terminate() {
    let (server, tessera, _dir) = logged_in().await;
    for builder in [
        joined(SPACE).add_state_event(canonical_parent(ROOM)).add_state_event(state(
            "m.room.image_pack",
            "",
            pack("Space", &["s"]),
        )),
        joined(ROOM).add_state_event(canonical_parent(SPACE)),
    ] {
        server.sync_room(tessera.client(), builder).await;
    }

    let packs = tessera.packs_for_room(ROOM, Fetch::Stored).await.unwrap();
    assert_eq!(names(&packs), [("Space", PackOrigin::Space)]);
}

#[tokio::test]
async fn removed_or_non_canonical_parents_are_not_followed() {
    let (server, tessera, _dir) = logged_in().await;
    for builder in [
        joined(SPACE).add_state_event(state("m.room.image_pack", "", pack("Space", &["s"]))),
        joined(GRANDSPACE).add_state_event(state("m.room.image_pack", "", pack("G", &["g"]))),
        joined(ROOM)
            .add_state_event(state("m.space.parent", SPACE, json!({ "canonical": true, "via": [] })))
            .add_state_event(state("m.space.parent", GRANDSPACE, json!({ "via": ["localhost"] }))),
    ] {
        server.sync_room(tessera.client(), builder).await;
    }

    assert!(tessera.packs_for_room(ROOM, Fetch::Stored).await.unwrap().is_empty());
}

#[tokio::test]
async fn enabling_a_room_pack_everywhere_merges_with_the_server_list() {
    let (server, tessera, _dir) = logged_in().await;
    let data = common::stateful_account_data(&server).await;
    // Another client already enabled a pack and stored a field we don't know.
    data.lock().unwrap().insert(
        "m.image_pack.rooms".into(),
        json!({ "rooms": { "!other:localhost": { "": { "x": 1 } } }, "org.example.flag": true }),
    );

    tessera.set_pack_everywhere(STICKERS, "mine", false, true).await.unwrap();
    let list = data.lock().unwrap()["m.image_pack.rooms"].clone();
    assert_eq!(
        list,
        json!({
            "rooms": { "!other:localhost": { "": { "x": 1 } }, STICKERS: { "mine": {} } },
            "org.example.flag": true,
        })
    );
    assert!(!data.lock().unwrap().contains_key("im.ponies.emote_rooms"));

    tessera.set_pack_everywhere(STICKERS, "mine", false, false).await.unwrap();
    let list = data.lock().unwrap()["m.image_pack.rooms"].clone();
    assert_eq!(list["rooms"], json!({ "!other:localhost": { "": { "x": 1 } } }), "empty rooms are dropped");
}

#[tokio::test]
async fn legacy_packs_use_the_legacy_list_and_disabling_clears_both() {
    let (server, tessera, _dir) = logged_in().await;
    let data = common::stateful_account_data(&server).await;

    tessera.set_pack_everywhere(STICKERS, "blobs", true, true).await.unwrap();
    assert_eq!(data.lock().unwrap()["im.ponies.emote_rooms"]["rooms"], json!({ STICKERS: { "blobs": {} } }));
    assert!(!data.lock().unwrap().contains_key("m.image_pack.rooms"));

    // Some other client also listed it in the stable list.
    data.lock()
        .unwrap()
        .insert("m.image_pack.rooms".into(), json!({ "rooms": { STICKERS: { "blobs": {} } } }));
    tessera.set_pack_everywhere(STICKERS, "blobs", true, false).await.unwrap();
    for list in ["im.ponies.emote_rooms", "m.image_pack.rooms"] {
        assert_eq!(data.lock().unwrap()[list]["rooms"], json!({}), "{list}");
    }
}

#[tokio::test]
async fn unchanged_lists_are_not_written() {
    let (server, tessera, _dir) = logged_in().await;
    let data = common::stateful_account_data(&server).await;
    tessera.set_pack_everywhere(STICKERS, "mine", false, false).await.unwrap();
    assert!(data.lock().unwrap().is_empty(), "disabling an unlisted pack writes nothing");
}

fn legacy_pack_on_server(server: &MatrixMockServer, room: &str, key: &str, content: Value) -> wiremock::Mock {
    // The room ID may or may not be percent-encoded in the path.
    let localpart = room.trim_start_matches('!').split(':').next().unwrap();
    let path = format!(r"/rooms/(!|%21){localpart}(:|%3A)[^/]+/state/im\.ponies\.room_emotes/{key}$");
    let _ = server;
    wiremock::Mock::given(wiremock::matchers::method("GET"))
        .and(wiremock::matchers::path_regex(path))
        .respond_with(wiremock::ResponseTemplate::new(200).set_body_json(content))
}

#[tokio::test]
async fn legacy_room_packs_missing_from_sliding_sync_are_fetched() {
    let (server, tessera, _dir) = logged_in().await;
    // The room is known, but its legacy pack never came down the sync.
    server.sync_room(tessera.client(), joined(ROOM)).await;
    legacy_pack_on_server(&server, ROOM, "", pack("Stickers", &["parrot"]))
        .expect(1)
        .mount(server.server())
        .await;

    let packs = tessera.packs_for_room(ROOM, Fetch::Stored).await.unwrap();
    assert_eq!(names(&packs), [("Stickers", PackOrigin::CurrentRoom)]);
    assert!(packs[0].legacy);
}

#[tokio::test]
async fn legacy_packs_enabled_everywhere_are_fetched_by_key() {
    let (server, tessera, _dir) = logged_in().await;
    server.sync_room(tessera.client(), joined(STICKERS)).await;
    server
        .mock_sync()
        .ok_and_run(tessera.client(), |b| {
            b.add_custom_global_account_data(json!({
                "type": "im.ponies.emote_rooms",
                "content": { "rooms": { STICKERS: { "blobs": {} } } },
            }));
        })
        .await;
    legacy_pack_on_server(&server, STICKERS, "blobs", pack("Blobs", &["blob"])).mount(server.server()).await;

    let global = tessera.global_packs(Fetch::Stored).await.unwrap();
    assert_eq!(names(&global), [("Blobs", PackOrigin::Global)]);
}

#[tokio::test]
async fn rooms_without_legacy_packs_are_fine() {
    let (server, tessera, _dir) = logged_in().await;
    server.sync_room(tessera.client(), joined(ROOM)).await;
    // Nothing mounted: the server answers 404.
    assert!(tessera.packs_for_room(ROOM, Fetch::Stored).await.unwrap().is_empty());
}

#[tokio::test]
async fn legacy_packs_are_kept_and_asked_for_again_only_when_fresh_is_wanted() {
    let (server, tessera, _dir) = logged_in().await;
    server.sync_room(tessera.client(), joined(ROOM)).await;
    legacy_pack_on_server(&server, ROOM, "", pack("Stickers", &["parrot"]))
        .up_to_n_times(1)
        .expect(1)
        .mount(server.server())
        .await;
    // What the server says from then on.
    legacy_pack_on_server(&server, ROOM, "", pack("Renamed", &["parrot"]))
        .expect(1)
        .mount(server.server())
        .await;

    let first = tessera.packs_for_room(ROOM, Fetch::Stored).await.unwrap();
    assert_eq!(names(&first), [("Stickers", PackOrigin::CurrentRoom)]);
    let again = tessera.packs_for_room(ROOM, Fetch::Stored).await.unwrap();
    assert_eq!(names(&again), [("Stickers", PackOrigin::CurrentRoom)], "from the store, no request");
    let fresh = tessera.packs_for_room(ROOM, Fetch::Fresh).await.unwrap();
    assert_eq!(names(&fresh), [("Renamed", PackOrigin::CurrentRoom)]);
    let stored = tessera.packs_for_room(ROOM, Fetch::Stored).await.unwrap();
    assert_eq!(names(&stored), [("Renamed", PackOrigin::CurrentRoom)], "the fresh answer was stored");
}

#[tokio::test]
async fn rooms_without_legacy_packs_are_asked_once() {
    let (server, tessera, _dir) = logged_in().await;
    server.sync_room(tessera.client(), joined(ROOM)).await;
    wiremock::Mock::given(wiremock::matchers::method("GET"))
        .and(wiremock::matchers::path_regex(r"/state/im\.ponies\.room_emotes/$"))
        .respond_with(wiremock::ResponseTemplate::new(404).set_body_json(json!({
            "errcode": "M_NOT_FOUND", "error": "Event not found."
        })))
        .expect(1)
        .mount(server.server())
        .await;
    assert!(tessera.packs_for_room(ROOM, Fetch::Stored).await.unwrap().is_empty());
    assert!(tessera.packs_for_room(ROOM, Fetch::Stored).await.unwrap().is_empty());
}

#[tokio::test]
async fn packs_reload_when_one_changes_while_the_chat_is_open() {
    let (server, tessera, _dir) = logged_in().await;
    server.mock_room_state_encryption().plain().mount().await;
    server
        .sync_room(
            tessera.client(),
            joined(ROOM).add_state_event(state("m.room.image_pack", "cats", pack("Cats", &["cat"]))),
        )
        .await;
    let timeline = std::sync::Arc::new(tessera.timeline(ROOM).await.unwrap());
    assert_eq!(timeline.packs().await.unwrap().len(), 1);

    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
    let watching = tokio::spawn({
        let timeline = timeline.clone();
        async move {
            timeline
                .watch_packs(|packs| {
                    let mut names: Vec<_> = packs.into_iter().map(|p| p.display_name).collect();
                    names.sort();
                    let _ = tx.send(names);
                    std::ops::ControlFlow::Continue(())
                })
                .await;
        }
    });
    // Let the handlers register.
    tokio::time::sleep(std::time::Duration::from_millis(50)).await;

    // A pack in a room that has nothing to do with this chat: no reload.
    server
        .sync_room(
            tessera.client(),
            joined(STICKERS).add_state_event(state("m.room.image_pack", "x", pack("Elsewhere", &["x"]))),
        )
        .await;
    // A pack added to this chat (e.g. by a sticker bot).
    server
        .sync_room(
            tessera.client(),
            joined(ROOM).add_state_event(state("m.room.image_pack", "dogs", pack("Dogs", &["dog"]))),
        )
        .await;
    let got = tokio::time::timeout(std::time::Duration::from_secs(5), rx.recv()).await.unwrap().unwrap();
    assert_eq!(got, ["Cats", "Dogs"]);

    timeline.close();
    tokio::time::timeout(std::time::Duration::from_secs(5), watching).await.unwrap().unwrap();
}
