//! Notifications follow the push rules and skip what isn't new.

use crate::common;

use std::ops::ControlFlow;
use std::time::Duration;

use common::server_with_sliding_sync;
use matrix_sdk::ruma::{EventId, MilliSecondsSinceUnixEpoch, RoomId, UInt, UserId};
use matrix_sdk::test_utils::mocks::MatrixMockServer;
use matrix_sdk_test::event_factory::EventFactory;
use matrix_sdk_test::{InvitedRoomBuilder, JoinedRoomBuilder};
use tessera_core::Tessera;
use tessera_core::notifications::NewNotification;
use tokio::sync::mpsc;

async fn logged_in() -> (MatrixMockServer, Tessera, tempfile::TempDir) {
    let server = server_with_sliding_sync().await;
    server.mock_login().ok().mount().await;
    server.mock_room_state_encryption().plain().mount().await;
    let dir = tempfile::tempdir().unwrap();
    let tessera = Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();
    (server, tessera, dir)
}

fn room_id() -> &'static RoomId {
    <&RoomId>::try_from("!family:localhost").unwrap()
}
fn ev(id: &str) -> &EventId {
    <&EventId>::try_from(id).unwrap()
}
fn alice() -> &'static UserId {
    <&UserId>::try_from("@alice:localhost").unwrap()
}
fn me() -> &'static UserId {
    <&UserId>::try_from("@example:localhost").unwrap()
}

fn now() -> MilliSecondsSinceUnixEpoch {
    MilliSecondsSinceUnixEpoch::now()
}

fn watch(tessera: &std::sync::Arc<Tessera>) -> mpsc::UnboundedReceiver<NewNotification> {
    let (tx, rx) = mpsc::unbounded_channel();
    let t = tessera.clone();
    tokio::spawn(async move {
        t.watch_notifications(move |n| match tx.send(n) {
            Ok(()) => ControlFlow::Continue(()),
            Err(_) => ControlFlow::Break(()),
        })
        .await;
    });
    rx
}

async fn next(rx: &mut mpsc::UnboundedReceiver<NewNotification>) -> NewNotification {
    tokio::time::timeout(Duration::from_secs(5), rx.recv()).await.expect("a notification").unwrap()
}

#[tokio::test]
async fn new_messages_notify_with_names_and_text() {
    let (server, tessera, _dir) = logged_in().await;
    let tessera = std::sync::Arc::new(tessera);
    let mut rx = watch(&tessera);
    tokio::task::yield_now().await;
    let f = EventFactory::new().room(room_id());
    let old = MilliSecondsSinceUnixEpoch(UInt::from(1_000_000u32));
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id())
                .add_state_event(f.member(me()).display_name("Example"))
                .add_state_event(f.member(alice()).display_name("Alice"))
                .add_state_event(f.room_name("Family").sender(alice()))
                .add_timeline_event(
                    f.text_msg("from before").sender(alice()).event_id(ev("$old")).server_ts(old),
                )
                .add_timeline_event(
                    f.text_msg("me talking").sender(me()).event_id(ev("$own")).server_ts(now()),
                )
                .add_timeline_event(
                    f.text_msg("> <@x:localhost> earlier\n\nDinner at 7?")
                        .sender(alice())
                        .event_id(ev("$new"))
                        .server_ts(now()),
                ),
        )
        .await;

    let n = next(&mut rx).await;
    assert_eq!(n.event_id.as_deref(), Some("$new"), "old and own messages don't notify");
    assert_eq!((n.room_name.as_str(), n.sender_name.as_str()), ("Family", "Alice"));
    assert_eq!(n.body, "Dinner at 7?", "the reply quote is left out");
    assert_eq!(n.room_id, "!family:localhost");
    assert!(!n.is_invite && !n.is_mention);

    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id()).add_timeline_event(
                f.text_msg("hey Example, look")
                    .sender(alice())
                    .event_id(ev("$m"))
                    .server_ts(now())
                    .mentions(matrix_sdk::ruma::events::Mentions::with_user_ids([me().to_owned()])),
            ),
        )
        .await;
    let n = next(&mut rx).await;
    assert!(n.is_mention, "mentions are highlighted");
}

#[tokio::test]
async fn invitations_notify() {
    let (server, tessera, _dir) = logged_in().await;
    let tessera = std::sync::Arc::new(tessera);
    let mut rx = watch(&tessera);
    tokio::task::yield_now().await;
    let f = EventFactory::new().room(room_id());
    server
        .sync_room(
            tessera.client(),
            InvitedRoomBuilder::new(room_id())
                .add_state_event(f.member(alice()).invited(me()).into_raw_sync_state().cast_unchecked()),
        )
        .await;
    let n = next(&mut rx).await;
    assert!(n.is_invite);
    assert_eq!(n.body, "invited you");
    assert_eq!(n.sender_id, "@alice:localhost");
}
