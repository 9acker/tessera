//! Spaces as chat-list filters.

use std::ops::ControlFlow;
use std::time::Duration;

use matrix_sdk::ruma::{RoomId, RoomVersionId, UserId};
use matrix_sdk_test::{JoinedRoomBuilder, event_factory::EventFactory};
use tessera_core::Tessera;

use crate::common;

async fn logged_in() -> (matrix_sdk::test_utils::mocks::MatrixMockServer, Tessera, tempfile::TempDir) {
    let server = common::server_with_sliding_sync().await;
    server.mock_login().ok().mount().await;
    server.mock_room_state_encryption().plain().mount().await;
    let dir = tempfile::tempdir().unwrap();
    let tessera = Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();
    (server, tessera, dir)
}

fn id(s: &str) -> &RoomId {
    <&RoomId>::try_from(s).unwrap()
}

/// A space `!s` with the chat `!a` and the sub-space `!sub`, which holds `!b`.
async fn sync_spaces(server: &matrix_sdk::test_utils::mocks::MatrixMockServer, tessera: &Tessera) {
    let me = <&UserId>::try_from("@example:localhost").unwrap();
    let f = EventFactory::new().sender(me);
    let space = |room: &str, children: &[&str]| {
        let mut b = JoinedRoomBuilder::new(id(room))
            .add_state_event(f.create(me, RoomVersionId::V1).with_space_type());
        for child in children {
            b = b.add_state_event(f.space_child(id(room).to_owned(), id(child).to_owned()));
        }
        b
    };
    server.sync_room(tessera.client(), space("!s:localhost", &["!a:localhost", "!sub:localhost"])).await;
    server.sync_room(tessera.client(), space("!sub:localhost", &["!b:localhost"])).await;
    server.sync_room(tessera.client(), JoinedRoomBuilder::new(id("!a:localhost"))).await;
}

#[tokio::test]
async fn spaces_cover_the_rooms_of_their_sub_spaces() {
    let (server, tessera, _dir) = logged_in().await;
    sync_spaces(&server, &tessera).await;

    let mut seen = None;
    tokio::time::timeout(
        Duration::from_secs(5),
        tessera.watch_spaces(|spaces| {
            seen = Some(spaces);
            ControlFlow::Break(())
        }),
    )
    .await
    .unwrap()
    .unwrap();
    let spaces = seen.unwrap();

    let summary: Vec<_> = spaces.iter().map(|s| (s.id.as_str(), s.level)).collect();
    assert_eq!(summary, [("!s:localhost", 0), ("!sub:localhost", 1)]);
    assert_eq!(spaces[0].room_ids, ["!a:localhost", "!b:localhost", "!sub:localhost"]);
    assert_eq!(spaces[1].room_ids, ["!b:localhost"]);
}

#[tokio::test]
async fn spaces_are_not_listed_as_chats() {
    let (server, tessera, _dir) = logged_in().await;
    sync_spaces(&server, &tessera).await;

    let mut listed = Vec::new();
    // The list may arrive in steps; stop once the chat is in it.
    let _ = tokio::time::timeout(
        Duration::from_secs(5),
        tessera.watch_rooms(|rooms| {
            listed = rooms.iter().map(|r| r.id.clone()).collect();
            if listed.iter().any(|r| r == "!a:localhost") {
                ControlFlow::Break(())
            } else {
                ControlFlow::Continue(())
            }
        }),
    )
    .await;
    assert_eq!(listed, ["!a:localhost"]);
}

#[tokio::test]
async fn space_children_include_rooms_not_joined_yet() {
    let (server, tessera, _dir) = logged_in().await;
    sync_spaces(&server, &tessera).await;
    let child = |id: &str, via: &str| {
        serde_json::json!({
            "type": "m.space.child", "state_key": id, "sender": "@example:localhost",
            "origin_server_ts": 1, "content": { "via": [via], "suggested": id == "!b:localhost" }
        })
    };
    server
        .mock_get_hierarchy()
        .ok_json(serde_json::json!({ "rooms": [
            { "room_id": "!s:localhost", "room_type": "m.space", "name": "Club",
              "num_joined_members": 5, "world_readable": false, "guest_can_join": false,
              "children_state": [child("!a:localhost", "localhost"), child("!b:localhost", "other.org"),
                                 child("!c:localhost", "localhost")] },
            { "room_id": "!a:localhost", "name": "Lobby", "num_joined_members": 4,
              "world_readable": false, "guest_can_join": false, "join_rule": "public", "children_state": [] },
            { "room_id": "!b:localhost", "name": "Dev", "topic": "code talk", "num_joined_members": 2,
              "world_readable": false, "guest_can_join": false,
              "join_rule": "restricted", "allowed_room_ids": ["!s:localhost"], "children_state": [] },
            { "room_id": "!c:localhost", "name": "Admins", "num_joined_members": 1,
              "world_readable": false, "guest_can_join": false, "join_rule": "invite", "children_state": [] },
        ]}))
        .mount()
        .await;

    let children = tessera.space_children("!s:localhost").await.unwrap();
    let by_id = |id: &str| children.iter().find(|c| c.id == id).unwrap();
    assert_eq!(children.len(), 3);
    assert!(by_id("!a:localhost").joined);
    let dev = by_id("!b:localhost");
    assert!(!dev.joined && dev.can_join && dev.suggested);
    assert_eq!(dev.topic.as_deref(), Some("code talk"));
    assert_eq!(dev.via, ["other.org"]);
    assert!(!by_id("!c:localhost").can_join);

    server.mock_room_join_by_id_or_alias(id("!b:localhost")).ok(id("!b:localhost")).expect(1).mount().await;
    let joined = tessera.join_space_child("!b:localhost", &dev.via).await.unwrap();
    assert_eq!(joined, "!b:localhost");
}
