//! Searching a chat's messages on this device.

use crate::common;

use common::server_with_sliding_sync;
use matrix_sdk::ruma::{EventId, RoomId, UserId};
use matrix_sdk_test::JoinedRoomBuilder;
use matrix_sdk_test::event_factory::EventFactory;
use tessera_core::Tessera;

const ROOM: &str = "!chat:localhost";
const ME: &str = "@example:localhost";
const ALICE: &str = "@alice:localhost";
const MALLORY: &str = "@mallory:localhost";

fn room_id() -> &'static RoomId {
    <&RoomId>::try_from(ROOM).unwrap()
}

fn ev(id: &str) -> &EventId {
    <&EventId>::try_from(id).unwrap()
}

fn user(id: &str) -> &UserId {
    <&UserId>::try_from(id).unwrap()
}

#[tokio::test]
async fn finds_stored_messages_as_last_edited_newest_first() {
    let server = server_with_sliding_sync().await;
    server.mock_login().ok().mount().await;
    server.mock_room_state_encryption().plain().mount().await;
    let dir = tempfile::tempdir().unwrap();
    let tessera = Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();
    let f = EventFactory::new().room(room_id());
    let msg = |body: &str, sender: &str, id: &str, ts: u64| {
        f.text_msg(body).sender(user(sender)).event_id(ev(id)).server_ts(ts)
    };
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id())
                .add_state_event(f.member(user(ALICE)).display_name("Alice").into_raw_sync_state())
                .add_timeline_event(msg("Pizza tonight?", ALICE, "$1", 1_000))
                .add_timeline_event(msg("no, PIZZA tomorrow", ME, "$2", 2_000))
                .add_timeline_event(msg("pasta", ALICE, "$3", 3_000))
                // Alice turns "pasta" into "pizza with pasta".
                .add_timeline_event(
                    f.text_msg("* pizza with pasta")
                        .sender(user(ALICE))
                        .edit(
                            ev("$3"),
                            matrix_sdk::ruma::events::room::message::RoomMessageEventContent::text_plain(
                                "pizza with pasta",
                            )
                            .into(),
                        )
                        .event_id(ev("$4"))
                        .server_ts(4_000),
                )
                // Someone else's "edit" doesn't count.
                .add_timeline_event(
                    f.text_msg("* hacked pizza")
                        .sender(user(MALLORY))
                        .edit(
                            ev("$2"),
                            matrix_sdk::ruma::events::room::message::RoomMessageEventContent::text_plain(
                                "hacked",
                            )
                            .into(),
                        )
                        .event_id(ev("$5"))
                        .server_ts(5_000),
                )
                .add_timeline_event(msg("pizza secret", ALICE, "$6", 6_000))
                .add_timeline_event(
                    f.redaction(ev("$6")).sender(user(ALICE)).event_id(ev("$7")).server_ts(7_000),
                ),
        )
        .await;

    let timeline = tessera.timeline(ROOM).await.unwrap();
    let hits = timeline.search("pizza").await.unwrap();
    let keys: Vec<_> = hits.iter().map(|h| h.key.as_str()).collect();
    assert_eq!(keys, ["$3", "$2", "$1"]);
    assert_eq!(hits[0].snippet, "pizza with pasta");
    assert_eq!(hits[0].sender_name, "Alice");
    assert_eq!(hits[0].timestamp, 3_000);
    assert_eq!(hits[1].snippet, "no, PIZZA tomorrow");

    let both: Vec<_> =
        timeline.search("  TONIGHT pizza ").await.unwrap().into_iter().map(|h| h.key).collect();
    assert_eq!(both, ["$1"]);
    assert!(timeline.search("hacked").await.unwrap().is_empty());
    assert!(timeline.search("   ").await.unwrap().is_empty());
}
