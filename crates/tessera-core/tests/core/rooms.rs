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

/// After a gap (a limited sync, e.g. the phone woke up) that brought only a
/// reaction, the chat list's last message is the one hidden in the gap, not
/// the one before it.
#[tokio::test]
async fn last_message_behind_a_gap_is_found() {
    use matrix_sdk::ruma::{EventId, UserId};
    use matrix_sdk::test_utils::mocks::RoomMessagesResponseTemplate;

    let (server, tessera, _dir) = logged_in().await;
    let f = EventFactory::new().room(room_id()).sender(<&UserId>::try_from("@bob:localhost").unwrap());
    let id = |s: &str| <&EventId>::try_from(s).unwrap().to_owned();
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id()).add_timeline_event(f.text_msg("old").event_id(id("$1"))),
        )
        .await;

    server
        .mock_room_messages()
        .match_from("gap")
        .ok(RoomMessagesResponseTemplate::default()
            .events(vec![f.text_msg("my reply").event_id(id("$reply"))]))
        .mount()
        .await;
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id())
                .set_timeline_limited()
                .set_timeline_prev_batch("gap")
                .add_timeline_event(f.reaction(id("$reply"), "👍").event_id(id("$r"))),
        )
        .await;

    let latest = tessera.client().latest_events().await.expect("latest events are on");
    let mut value = latest.listen_and_subscribe_to_room(room_id()).await.unwrap().unwrap();
    let found = tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            if value.get().await.event_id().as_deref() == Some(&*id("$reply")) {
                return;
            }
            value.next().await;
        }
    })
    .await;
    assert!(found.is_ok(), "the last message stayed {:?}", value.get().await.event_id());
}
