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

fn at(offset_ms: u32) -> MilliSecondsSinceUnixEpoch {
    MilliSecondsSinceUnixEpoch(now().0 + UInt::from(offset_ms))
}

fn watch_reads(tessera: &std::sync::Arc<Tessera>) -> mpsc::UnboundedReceiver<String> {
    let (tx, rx) = mpsc::unbounded_channel();
    let t = tessera.clone();
    tokio::spawn(async move {
        t.watch_reads(move |room| match tx.send(room) {
            Ok(()) => ControlFlow::Continue(()),
            Err(_) => ControlFlow::Break(()),
        })
        .await;
    });
    rx
}

#[tokio::test]
async fn messages_read_or_answered_elsewhere_dont_notify() {
    use matrix_sdk::ruma::events::receipt::{ReceiptThread, ReceiptType};
    let (server, tessera, _dir) = logged_in().await;
    let tessera = std::sync::Arc::new(tessera);
    let mut rx = watch(&tessera);
    tokio::task::yield_now().await;
    let f = EventFactory::new().room(room_id());
    // A phone catching up: read on another device up to $b meanwhile.
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id())
                .add_state_event(f.member(me()))
                .add_state_event(f.member(alice()))
                .add_timeline_event(f.text_msg("a").sender(alice()).event_id(ev("$a")).server_ts(at(100)))
                .add_timeline_event(f.text_msg("b").sender(alice()).event_id(ev("$b")).server_ts(at(200)))
                .add_timeline_event(f.text_msg("c").sender(alice()).event_id(ev("$c")).server_ts(at(300)))
                .add_receipt(
                    f.read_receipts()
                        .add_with_timestamp(
                            ev("$b"),
                            me(),
                            ReceiptType::Read,
                            ReceiptThread::Unthreaded,
                            Some(at(400)),
                        )
                        .into_event(),
                ),
        )
        .await;
    assert_eq!(next(&mut rx).await.event_id.as_deref(), Some("$c"), "$a and $b were read");

    // Answered on another device: that one was read too.
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id())
                .add_timeline_event(f.text_msg("d").sender(alice()).event_id(ev("$d")).server_ts(at(500)))
                .add_timeline_event(f.text_msg("sure").sender(me()).event_id(ev("$e")).server_ts(at(600)))
                .add_timeline_event(f.text_msg("f").sender(alice()).event_id(ev("$f")).server_ts(at(700))),
        )
        .await;
    assert_eq!(next(&mut rx).await.event_id.as_deref(), Some("$f"), "$d was answered");
}

#[tokio::test]
async fn reading_elsewhere_takes_the_notification_back() {
    use matrix_sdk::ruma::events::receipt::{ReceiptThread, ReceiptType};
    let (server, tessera, _dir) = logged_in().await;
    let tessera = std::sync::Arc::new(tessera);
    let mut rx = watch(&tessera);
    let mut reads = watch_reads(&tessera);
    tokio::task::yield_now().await;
    let f = EventFactory::new().room(room_id());
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id())
                .add_state_event(f.member(me()))
                .add_state_event(f.member(alice()))
                .add_timeline_event(f.text_msg("hi").sender(alice()).event_id(ev("$x")).server_ts(at(100))),
        )
        .await;
    next(&mut rx).await;
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id()).add_receipt(
                f.read_receipts()
                    .add_with_timestamp(
                        ev("$x"),
                        me(),
                        ReceiptType::ReadPrivate,
                        ReceiptThread::Main,
                        Some(at(200)),
                    )
                    .into_event(),
            ),
        )
        .await;
    let room = tokio::time::timeout(Duration::from_secs(5), reads.recv()).await.expect("taken back").unwrap();
    assert_eq!(room, "!family:localhost");
}
