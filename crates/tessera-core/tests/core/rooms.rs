//! Chat list actions: read/unread, pinned, low priority.

use crate::common;

use matrix_sdk::ruma::RoomId;
use matrix_sdk::ruma::events::tag::TagName;
use matrix_sdk_test::{JoinedRoomBuilder, event_factory::EventFactory};
use serde_json::json;
use tessera_core::Tessera;
use wiremock::matchers::{method, path_regex};
use wiremock::{Mock, ResponseTemplate};

async fn logged_in() -> (matrix_sdk::test_utils::mocks::MatrixMockServer, Tessera, tempfile::TempDir) {
    let server = common::server_with_sliding_sync().await;
    server.mock_login().ok().mount().await;
    let dir = tempfile::tempdir().unwrap();
    let tessera = Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();
    (server, tessera, dir)
}

fn room_id() -> &'static RoomId {
    <&RoomId>::try_from("!r:localhost").unwrap()
}

#[tokio::test]
async fn mark_read_sends_a_receipt_on_the_newest_event() {
    let (server, tessera, _dir) = logged_in().await;
    let f = EventFactory::new()
        .room(room_id())
        .sender(<&matrix_sdk::ruma::UserId>::try_from("@bob:localhost").unwrap());
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id())
                .add_timeline_event(
                    f.text_msg("first").event_id(<&matrix_sdk::ruma::EventId>::try_from("$e1").unwrap()),
                )
                .add_timeline_event(
                    f.text_msg("second").event_id(<&matrix_sdk::ruma::EventId>::try_from("$e2").unwrap()),
                ),
        )
        .await;

    Mock::given(method("POST"))
        .and(path_regex(r"/rooms/.*/receipt/m\.read/(\$|%24)e2$"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({})))
        .expect(1)
        .mount(server.server())
        .await;
    tessera.mark_room_read("!r:localhost").await.unwrap();
}

#[tokio::test]
async fn unread_mark_pin_and_low_priority() {
    let (server, tessera, _dir) = logged_in().await;
    server.sync_room(tessera.client(), JoinedRoomBuilder::new(room_id())).await;

    server
        .mock_set_room_account_data("m.marked_unread".into())
        .ok()
        .expect(1)
        .named("marked unread")
        .mount()
        .await;
    tessera.mark_room_unread("!r:localhost").await.unwrap();

    server.mock_set_tag(&TagName::Favorite).ok().expect(1).named("favourite").mount().await;
    tessera.set_room_favourite("!r:localhost", true).await.unwrap();

    server.mock_set_tag(&TagName::LowPriority).ok().expect(1).named("low priority").mount().await;
    tessera.set_room_low_priority("!r:localhost", true).await.unwrap();

    assert!(tessera.set_room_favourite("!unknown:localhost", true).await.is_err());
}
