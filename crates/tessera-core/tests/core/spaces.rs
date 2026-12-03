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
