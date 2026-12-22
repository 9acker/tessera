//! Room timelines against a mocked homeserver.

use crate::common;

use std::ops::ControlFlow;
use std::sync::Arc;
use std::time::Duration;

use common::server_with_sliding_sync;
use matrix_sdk::ruma::{EventId, RoomId, UserId};
use matrix_sdk::test_utils::mocks::{MatrixMockServer, RoomMessagesResponseTemplate};
use matrix_sdk_test::JoinedRoomBuilder;
use matrix_sdk_test::event_factory::EventFactory;
use serde_json::json;
use tessera_core::Tessera;
use tessera_core::attachments::Quality;
use tessera_core::timeline::{
    EntryKind, EventContent, EventEntry, FileKind, Reaction, RoomTimeline, SendState, TextStyle,
    TimelineDiff, TimelineEntry,
};
use tokio::sync::mpsc;

const ROOM: &str = "!chat:localhost";
const ME: &str = "@example:localhost";
const ALICE: &str = "@alice:localhost";

fn room_id() -> &'static RoomId {
    <&RoomId>::try_from(ROOM).unwrap()
}

fn ev(id: &str) -> &EventId {
    <&EventId>::try_from(id).unwrap()
}

fn factory() -> EventFactory {
    EventFactory::new().room(room_id())
}

fn alice() -> &'static UserId {
    <&UserId>::try_from(ALICE).unwrap()
}

fn me() -> &'static UserId {
    <&UserId>::try_from(ME).unwrap()
}

async fn logged_in() -> (MatrixMockServer, Tessera, tempfile::TempDir) {
    let server = server_with_sliding_sync().await;
    server.mock_login().ok().mount().await;
    server.mock_room_state_encryption().plain().mount().await;
    let dir = tempfile::tempdir().unwrap();
    let tessera = Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();
    (server, tessera, dir)
}

/// Applies diffs exactly as the UI does, so the tests check the diff stream too.
struct Watched {
    rx: mpsc::UnboundedReceiver<Vec<TimelineDiff>>,
    items: Vec<TimelineEntry>,
}

impl Watched {
    fn start(timeline: Arc<RoomTimeline>) -> Self {
        let (tx, rx) = mpsc::unbounded_channel();
        tokio::spawn(async move {
            timeline
                .watch(move |diffs| match tx.send(diffs) {
                    Ok(()) => ControlFlow::Continue(()),
                    Err(_) => ControlFlow::Break(()),
                })
                .await;
        });
        Self { rx, items: Vec::new() }
    }

    fn apply(&mut self, diff: TimelineDiff) {
        let items = &mut self.items;
        match diff {
            TimelineDiff::Reset(v) => *items = v,
            TimelineDiff::Append(v) => items.extend(v),
            TimelineDiff::Clear => items.clear(),
            TimelineDiff::PushFront(e) => items.insert(0, e),
            TimelineDiff::PushBack(e) => items.push(e),
            TimelineDiff::PopFront => {
                items.remove(0);
            }
            TimelineDiff::PopBack => {
                items.pop();
            }
            TimelineDiff::Insert(i, e) => items.insert(i, e),
            TimelineDiff::Set(i, e) => items[i] = e,
            TimelineDiff::Remove(i) => {
                items.remove(i);
            }
            TimelineDiff::Truncate(n) => items.truncate(n),
        }
    }

    /// Applies updates until `done` holds for the event list.
    async fn until(&mut self, what: &str, done: impl Fn(&[&EventEntry]) -> bool) -> Vec<EventEntry> {
        let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
        loop {
            let events = self.events();
            if done(&events.iter().collect::<Vec<_>>()) {
                return events;
            }
            match tokio::time::timeout_at(deadline, self.rx.recv()).await {
                Ok(Some(diffs)) => diffs.into_iter().for_each(|d| self.apply(d)),
                _ => panic!("timed out waiting for: {what}\nevents: {:#?}", self.events()),
            }
        }
    }

    fn events(&self) -> Vec<EventEntry> {
        self.items
            .iter()
            .filter_map(|e| match &e.kind {
                EntryKind::Event(ev) => Some((**ev).clone()),
                _ => None,
            })
            .collect()
    }
}

fn body(e: &EventEntry) -> &str {
    match &e.content {
        EventContent::Text { body, .. } => body,
        EventContent::Notice(text) => text,
        _ => "",
    }
}

#[tokio::test]
async fn renders_messages_reactions_edits_replies_and_redactions() {
    let (server, tessera, _dir) = logged_in().await;
    let f = factory();
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id())
                .add_state_event(f.member(alice()).display_name("Alice").into_raw_sync_state())
                .add_timeline_event(f.text_msg("hello").sender(alice()).event_id(ev("$1")))
                .add_timeline_event(f.emote("waves").sender(alice()).event_id(ev("$2")))
                .add_timeline_event(f.notice("build passed").sender(alice()).event_id(ev("$3")))
                .add_timeline_event(f.text_html("**bold**", "<b>bold</b>").sender(me()).event_id(ev("$4")))
                .add_timeline_event(f.reaction(ev("$1"), "👍").sender(me()).event_id(ev("$r1")))
                .add_timeline_event(f.reaction(ev("$1"), "👍").sender(alice()).event_id(ev("$r2")))
                .add_timeline_event(f.reaction(ev("$1"), "🎉").sender(alice()).event_id(ev("$r3")))
                .add_timeline_event(f.text_msg("typo").sender(alice()).event_id(ev("$5")))
                .add_timeline_event(
                    f.text_msg("* fixed")
                        .sender(alice())
                        .edit(ev("$5"), msg_content("fixed"))
                        .event_id(ev("$6")),
                )
                .add_timeline_event(f.text_msg("oops").sender(alice()).event_id(ev("$7")))
                .add_timeline_event(f.redaction(ev("$7")).sender(alice()).event_id(ev("$8")))
                .add_timeline_event(f.text_msg("reply!").sender(me()).reply_to(ev("$1")).event_id(ev("$9"))),
        )
        .await;

    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let mut watched = Watched::start(timeline);
    let events = watched.until("all messages", |e| e.iter().any(|e| e.key == "$9")).await;

    let by_key = |k: &str| events.iter().find(|e| e.key == k).unwrap_or_else(|| panic!("no {k}"));

    let hello = by_key("$1");
    assert_eq!(body(hello), "hello");
    assert_eq!(hello.sender.name, "Alice");
    assert!(!hello.is_own);
    let mut reactions = hello.reactions.clone();
    reactions.sort_by(|a, b| a.key.cmp(&b.key));
    assert_eq!(
        reactions,
        [
            Reaction { key: "🎉".into(), count: 1, own: false },
            Reaction { key: "👍".into(), count: 2, own: true },
        ]
    );

    assert!(matches!(by_key("$2").content, EventContent::Text { style: TextStyle::Emote, .. }));
    assert!(matches!(by_key("$3").content, EventContent::Text { style: TextStyle::Notice, .. }));
    match &by_key("$4").content {
        EventContent::Text { html, .. } => assert_eq!(html.as_deref(), Some("<b>bold</b>")),
        other => panic!("{other:?}"),
    }
    assert!(by_key("$4").is_own && by_key("$4").can_edit);

    let edited = by_key("$5");
    assert_eq!(body(edited), "fixed");
    assert!(edited.edited);
    assert!(events.iter().all(|e| e.key != "$6"), "edits fold into the original");

    assert_eq!(by_key("$7").content, EventContent::Redacted);

    let reply = by_key("$9").reply_to.clone().expect("reply details");
    assert_eq!(reply.event_id, "$1");
    assert_eq!(reply.sender_name.as_deref(), Some("Alice"));
    assert_eq!(reply.text.as_deref(), Some("hello"));
}

#[tokio::test]
async fn senders_missing_from_the_lazy_member_list_get_their_names_from_the_server() {
    // Bridged rooms (many ghost users): sliding sync can
    // deliver a message without its sender's member event.
    let (server, tessera, _dir) = logged_in().await;
    let ghost = <&UserId>::try_from("@bridge_ghost-123:localhost").unwrap();
    let f = factory();
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id())
                .add_timeline_event(f.text_msg("hi through the bridge").sender(ghost).event_id(ev("$1"))),
        )
        .await;
    server
        .mock_get_members()
        .ok(vec![f.member(ghost).display_name("Maria (bridged)").into_raw()])
        .mock_once()
        .mount()
        .await;

    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let mut watched = Watched::start(timeline);
    let events = watched
        .until("ghost's name", |e| e.iter().any(|e| e.key == "$1" && e.sender.name == "Maria (bridged)"))
        .await;
    assert_eq!(events[0].sender.user_id, "@bridge_ghost-123:localhost");
}

fn msg_content(
    body: &str,
) -> matrix_sdk::ruma::events::room::message::RoomMessageEventContentWithoutRelation {
    matrix_sdk::ruma::events::room::message::RoomMessageEventContentWithoutRelation::text_plain(body)
}

#[tokio::test]
async fn sent_messages_show_up_immediately_and_then_as_sent() {
    let (server, tessera, _dir) = logged_in().await;
    server.sync_room(tessera.client(), JoinedRoomBuilder::new(room_id())).await;
    server
        .mock_room_send()
        .body_matches_partial_json(json!({ "body": "hi **there**", "format": "org.matrix.custom.html" }))
        .ok(ev("$sent"))
        .expect(1)
        .mount()
        .await;

    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let mut watched = Watched::start(timeline.clone());
    timeline.send_text("hi **there**", None).await.unwrap();

    let events = watched.until("local echo", |e| e.iter().any(|e| body(e) == "hi **there**")).await;
    let echo = events.iter().find(|e| body(e) == "hi **there**").unwrap();
    assert!(echo.is_own);
    watched
        .until("sent", |e| e.iter().any(|e| body(e) == "hi **there**" && e.send_state == SendState::Sent))
        .await;
}

#[tokio::test]
async fn mentions_are_pills_and_notify() {
    let (server, tessera, _dir) = logged_in().await;
    let f = factory();
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id()).add_state_event(f.member(alice()).display_name("Alice")),
        )
        .await;
    let href = format!("https://matrix.to/#/{}", alice());
    server
        .mock_room_send()
        .body_matches_partial_json(json!({
            "body": "hi Alice",
            "formatted_body": format!(r#"hi <a href="{href}">Alice</a>"#),
            "m.mentions": { "user_ids": [alice()] },
        }))
        .ok(ev("$m"))
        .expect(1)
        .mount()
        .await;

    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let mut watched = Watched::start(timeline.clone());
    timeline.send_text("hi @Alice", None).await.unwrap();
    watched
        .until("sent", |e| e.iter().any(|e| body(e) == "hi Alice" && e.send_state == SendState::Sent))
        .await;
}

#[tokio::test]
async fn rejected_messages_are_marked_failed() {
    let (server, tessera, _dir) = logged_in().await;
    server.sync_room(tessera.client(), JoinedRoomBuilder::new(room_id())).await;
    server
        .mock_room_send()
        .respond_with_code_and_json(403, json!({ "errcode": "M_FORBIDDEN", "error": "not allowed" }))
        .mount()
        .await;

    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let mut watched = Watched::start(timeline.clone());
    timeline.send_text("nope", None).await.unwrap();
    watched
        .until("failed", |e| e.iter().any(|e| body(e) == "nope" && e.send_state == SendState::Failed))
        .await;
}

#[tokio::test]
async fn replies_reference_the_original() {
    let (server, tessera, _dir) = logged_in().await;
    let f = factory();
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id())
                .add_timeline_event(f.text_msg("question?").sender(alice()).event_id(ev("$q"))),
        )
        .await;
    server
        .mock_room_send()
        .body_matches_partial_json(json!({ "m.relates_to": { "m.in_reply_to": { "event_id": "$q" } } }))
        .ok(ev("$a"))
        .expect(1)
        .mount()
        .await;

    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let mut watched = Watched::start(timeline.clone());
    watched.until("question", |e| !e.is_empty()).await;
    timeline.send_text("answer", Some("$q")).await.unwrap();
    let events = watched.until("reply echo", |e| e.iter().any(|e| body(e) == "answer")).await;
    let reply = events.iter().find(|e| body(e) == "answer").unwrap();
    assert_eq!(reply.reply_to.as_ref().unwrap().event_id, "$q");
    // The local echo shows before the request goes out; wait for the server's answer
    // so the mock's `expect(1)` has seen it.
    watched
        .until("reply sent", |e| e.iter().any(|e| body(e) == "answer" && e.send_state == SendState::Sent))
        .await;
}

#[tokio::test]
async fn reactions_toggle() {
    let (server, tessera, _dir) = logged_in().await;
    let f = factory();
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id())
                .add_timeline_event(f.text_msg("nice").sender(alice()).event_id(ev("$m"))),
        )
        .await;
    server.mock_room_send().ok(ev("$reaction")).expect(1).mount().await;
    server.mock_room_redact().ok(ev("$unreact")).expect(1).mount().await;

    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let mut watched = Watched::start(timeline.clone());
    watched.until("message", |e| !e.is_empty()).await;

    timeline.toggle_reaction("$m", "❤️", None).await.unwrap();
    watched
        .until("reaction added", |e| {
            e[0].reactions == [Reaction { key: "❤️".into(), count: 1, own: true }]
        })
        .await;

    // As on a real server, the sent reaction comes back down the sync.
    let txn = sent_transaction_id(&server, "/send/m.reaction/").await;
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id()).add_timeline_event(
                f.reaction(ev("$m"), "❤️")
                    .sender(me())
                    .event_id(ev("$reaction"))
                    .unsigned_transaction_id(&txn),
            ),
        )
        .await;

    timeline.toggle_reaction("$m", "❤️", None).await.unwrap();
    watched.until("reaction removed", |e| e[0].reactions.is_empty()).await;
    // Leave time for the redaction to reach the server (`expect(1)` checks on drop).
    for _ in 0..100 {
        let requests = server.received_requests().await.unwrap_or_default();
        if requests.iter().any(|r| r.url.path().contains("/redact/$reaction/")) {
            return;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("the reaction was never redacted on the server");
}

/// Waits for a send request to `path_part` and returns its transaction ID.
async fn sent_transaction_id(
    server: &MatrixMockServer,
    path_part: &str,
) -> matrix_sdk::ruma::OwnedTransactionId {
    for _ in 0..100 {
        let requests = server.received_requests().await.unwrap_or_default();
        if let Some(r) = requests.iter().find(|r| r.url.path().contains(path_part)) {
            return r.url.path_segments().unwrap().next_back().unwrap().into();
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("nothing was sent to {path_part}");
}

#[tokio::test]
async fn older_messages_load_on_demand() {
    let (server, tessera, _dir) = logged_in().await;
    let f = factory();
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id())
                .add_timeline_event(f.text_msg("newest").sender(alice()).event_id(ev("$new")))
                .set_timeline_limited()
                .set_timeline_prev_batch("before-new"),
        )
        .await;
    server
        .mock_room_messages()
        .match_from("before-new")
        .ok(RoomMessagesResponseTemplate::default().events(vec![
            f.text_msg("older").sender(alice()).event_id(ev("$old2")).into_raw_timeline(),
            f.text_msg("oldest").sender(alice()).event_id(ev("$old1")).into_raw_timeline(),
        ]))
        .mount()
        .await;

    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let mut watched = Watched::start(timeline.clone());
    watched.until("newest", |e| e.len() == 1).await;

    let reached_start = timeline.load_older(20).await.unwrap();
    assert!(reached_start, "no end token means there is nothing older");
    let events = watched.until("older messages", |e| e.len() == 3).await;
    assert_eq!(events.iter().map(body).collect::<Vec<_>>(), ["oldest", "older", "newest"]);
}

#[tokio::test]
async fn unknown_rooms_are_an_error() {
    let (_server, tessera, _dir) = logged_in().await;
    assert!(tessera.timeline("!nope:localhost").await.is_err());
}

fn pack_state(
    images: serde_json::Value,
) -> matrix_sdk::ruma::serde::Raw<matrix_sdk::ruma::events::AnySyncStateEvent> {
    serde_json::from_value(json!({
        "type": "m.room.image_pack",
        "state_key": "",
        "content": { "pack": { "display_name": "Room pack" }, "images": images },
        "sender": ALICE,
        "event_id": "$pack",
        "origin_server_ts": 1_700_000_000_000u64,
    }))
    .unwrap()
}

#[tokio::test]
async fn shortcodes_of_room_emotes_are_sent_as_inline_images() {
    let (server, tessera, _dir) = logged_in().await;
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id()).add_state_event(pack_state(json!({
                "wave": { "url": "mxc://localhost/wave", "body": "waving hand" },
            }))),
        )
        .await;
    server
        .mock_room_send()
        .body_matches_partial_json(
            json!({ "body": "hi :wave: :unknown:", "format": "org.matrix.custom.html" }),
        )
        .ok(ev("$sent"))
        .expect(1)
        .named("message with emote")
        .mount()
        .await;

    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let mut watched = Watched::start(timeline.clone());
    timeline.send_text("hi :wave: :unknown:", None).await.unwrap();
    let events = watched.until("sent", |e| e.iter().any(|e| e.send_state == SendState::Sent)).await;
    match &events[0].content {
        EventContent::Text { html: Some(html), .. } => {
            assert!(
                html.contains("data-mx-emoticon") && html.contains(r#"src="mxc://localhost/wave""#),
                "{html}"
            );
            assert!(html.contains(":unknown:"), "unknown shortcodes stay text");
        }
        other => panic!("{other:?}"),
    }
    let packs = timeline.packs().await.unwrap();
    assert_eq!(packs[0].display_name, "Room pack");
}

#[tokio::test]
async fn stickers_are_sent_as_sticker_events() {
    let (server, tessera, _dir) = logged_in().await;
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id()).add_state_event(pack_state(json!({
                "parrot": {
                    "url": "mxc://localhost/parrot",
                    "body": "party parrot",
                    "info": { "w": 128, "h": 128, "mimetype": "image/gif" },
                    "usage": ["sticker"],
                },
            }))),
        )
        .await;
    server
        .mock_room_send()
        .for_type("m.sticker".into())
        .body_matches_partial_json(json!({
            "body": "party parrot",
            "url": "mxc://localhost/parrot",
            "info": { "w": 128, "h": 128, "mimetype": "image/gif" },
        }))
        .ok(ev("$sticker"))
        .expect(1)
        .mount()
        .await;

    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let mut watched = Watched::start(timeline.clone());
    let packs = timeline.packs().await.unwrap();
    let parrot = packs[0].images.iter().find(|i| i.shortcode == "parrot").unwrap();
    assert!(parrot.sticker && !parrot.emoticon);
    timeline.send_sticker(parrot).await.unwrap();
    let events = watched.until("sticker sent", |e| e.iter().any(|e| e.send_state == SendState::Sent)).await;
    assert!(matches!(events[0].content, EventContent::Sticker { .. }));
}

#[tokio::test]
async fn packs_are_cached_while_the_chat_is_open() {
    let (server, tessera, _dir) = logged_in().await;
    server.sync_room(tessera.client(), JoinedRoomBuilder::new(room_id())).await;
    wiremock::Mock::given(wiremock::matchers::method("GET"))
        .and(wiremock::matchers::path_regex(r"/state/im\.ponies\.room_emotes/$"))
        .respond_with(wiremock::ResponseTemplate::new(200).set_body_json(json!({
            "images": { "parrot": { "url": "mxc://localhost/parrot" } },
        })))
        .expect(2)
        .mount(server.server())
        .await;

    let timeline = tessera.timeline(ROOM).await.unwrap();
    assert_eq!(timeline.packs().await.unwrap().len(), 1);
    assert_eq!(timeline.packs().await.unwrap().len(), 1, "second call is served from the cache");
    assert_eq!(timeline.refresh_packs().await.unwrap().len(), 1, "refresh asks the server again");
}

fn bob() -> &'static UserId {
    <&UserId>::try_from("@bob:localhost").unwrap()
}

#[tokio::test]
async fn read_receipts_name_who_read_up_to_where() {
    use matrix_sdk::ruma::events::receipt::{ReceiptThread, ReceiptType};
    let (server, tessera, _dir) = logged_in().await;
    let f = factory();
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id())
                .add_state_event(f.member(bob()).display_name("Bob").into_raw_sync_state())
                .add_timeline_event(f.text_msg("first").sender(me()).event_id(ev("$1")))
                .add_timeline_event(f.text_msg("second").sender(me()).event_id(ev("$2")))
                .add_receipt(
                    f.read_receipts()
                        .add(ev("$1"), bob(), ReceiptType::Read, ReceiptThread::Unthreaded)
                        .into_event(),
                ),
        )
        .await;

    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let mut watched = Watched::start(timeline);
    let events = watched.until("receipt", |e| e.iter().any(|e| !e.read_by.is_empty())).await;
    let first = events.iter().find(|e| e.key == "$1").unwrap();
    assert_eq!(first.read_by.len(), 1);
    assert_eq!(
        (first.read_by[0].user_id.as_str(), first.read_by[0].name.as_str()),
        ("@bob:localhost", "Bob")
    );
    let second = events.iter().find(|e| e.key == "$2").unwrap();
    assert!(second.read_by.is_empty(), "receipts show on the latest message read only");
}

#[tokio::test]
async fn typing_shows_names_and_typing_is_sent() {
    let (server, tessera, _dir) = logged_in().await;
    let f = factory();
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id())
                .add_state_event(f.member(bob()).display_name("Bob").into_raw_sync_state()),
        )
        .await;
    server.mock_update_typing().ok().expect(1).mount().await;

    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let (tx, mut rx) = mpsc::unbounded_channel();
    let t = timeline.clone();
    tokio::spawn(async move {
        t.watch_typing(move |names| match tx.send(names) {
            Ok(()) => ControlFlow::Continue(()),
            Err(_) => ControlFlow::Break(()),
        })
        .await;
    });
    tokio::time::sleep(Duration::from_millis(50)).await;
    server
        .sync_room(tessera.client(), JoinedRoomBuilder::new(room_id()).add_typing(f.typing(vec![bob()])))
        .await;
    let names = tokio::time::timeout(Duration::from_secs(5), rx.recv()).await.unwrap().unwrap();
    assert_eq!(names, ["Bob"]);

    timeline.set_typing(true).await.unwrap();
}

fn photo_with_location(width: u32, height: u32) -> Vec<u8> {
    use img_parts::ImageEXIF;
    let mut jpeg = Vec::new();
    image::DynamicImage::ImageRgb8(image::RgbImage::new(width, height))
        .write_to(&mut std::io::Cursor::new(&mut jpeg), image::ImageFormat::Jpeg)
        .unwrap();
    let mut parts = img_parts::jpeg::Jpeg::from_bytes(jpeg.into()).unwrap();
    parts.set_exif(Some(img_parts::Bytes::from_static(b"MM\0\x2a\0\0\0\x08\0\0\0\0\0\0GPS 52.52N 13.40E")));
    parts.encoder().bytes().to_vec()
}

#[tokio::test]
async fn photos_are_sent_with_size_thumbnail_and_caption_but_no_location() {
    let (server, tessera, dir) = logged_in().await;
    server.sync_room(tessera.client(), JoinedRoomBuilder::new(room_id())).await;
    server.mock_authenticated_media_config().ok_default().mount().await;
    let uploads = Arc::new(std::sync::Mutex::new(Vec::<Vec<u8>>::new()));
    let seen = uploads.clone();
    wiremock::Mock::given(wiremock::matchers::method("POST"))
        .and(wiremock::matchers::path("/_matrix/media/v3/upload"))
        .respond_with(move |r: &wiremock::Request| {
            let mut seen = seen.lock().unwrap();
            seen.push(r.body.clone());
            wiremock::ResponseTemplate::new(200)
                .set_body_json(json!({ "content_uri": format!("mxc://localhost/up{}", seen.len()) }))
        })
        .expect(2)
        .mount(server.server())
        .await;
    server
        .mock_room_send()
        .for_type("m.room.message".into())
        .body_matches_partial_json(json!({
            "msgtype": "m.image",
            "body": "Look at this",
            "filename": "IMG_0001.jpg",
            "info": {
                "mimetype": "image/jpeg",
                "w": 1600,
                "h": 1200,
                "thumbnail_info": { "w": 800, "h": 600, "mimetype": "image/jpeg" },
            },
        }))
        .ok(ev("$photo"))
        .expect(1)
        .mount()
        .await;

    let path = dir.path().join("IMG_0001.jpg");
    std::fs::write(&path, photo_with_location(1600, 1200)).unwrap();
    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let mut watched = Watched::start(timeline.clone());
    timeline.send_file(&path, Some("Look at this"), None, None, Quality::Original).await.unwrap();

    let events = watched
        .until("photo shown", |e| e.iter().any(|e| matches!(e.content, EventContent::Image { .. })))
        .await;
    let EventContent::Image { body, caption, width, .. } = &events[0].content else { unreachable!() };
    assert_eq!(
        (body.as_str(), caption.as_deref(), *width),
        ("IMG_0001.jpg", Some("Look at this"), Some(1600))
    );
    watched.until("photo sent", |e| e.iter().any(|e| e.send_state == SendState::Sent)).await;

    let uploads = uploads.lock().unwrap();
    assert!(
        uploads.iter().all(|u| !u.windows(3).any(|w| w == b"GPS")),
        "no location metadata leaves the device"
    );
}

#[tokio::test]
async fn files_are_sent_with_name_type_and_size() {
    let (server, tessera, dir) = logged_in().await;
    server.sync_room(tessera.client(), JoinedRoomBuilder::new(room_id())).await;
    server.mock_authenticated_media_config().ok_default().mount().await;
    server.mock_upload().ok(<&matrix_sdk::ruma::MxcUri>::from("mxc://localhost/doc")).expect(1).mount().await;
    server
        .mock_room_send()
        .body_matches_partial_json(json!({
            "msgtype": "m.file",
            "body": "notes.pdf",
            "url": "mxc://localhost/doc",
            "info": { "mimetype": "application/pdf", "size": 9 },
        }))
        .ok(ev("$file"))
        .expect(1)
        .mount()
        .await;

    let path = dir.path().join("notes.pdf");
    std::fs::write(&path, b"%PDF-1.7\n").unwrap();
    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let mut watched = Watched::start(timeline.clone());
    timeline.send_file(&path, None, None, None, Quality::Original).await.unwrap();
    let events = watched.until("file sent", |e| e.iter().any(|e| e.send_state == SendState::Sent)).await;
    let EventContent::File { body, kind, size, mimetype, media, .. } = &events[0].content else {
        panic!("{:?}", events[0].content)
    };
    assert_eq!((body.as_str(), *kind, *size), ("notes.pdf", FileKind::File, Some(9)));
    assert_eq!(mimetype.as_deref(), Some("application/pdf"));
    assert_eq!(media.as_deref(), Some("mxc://localhost/doc"));
}

#[tokio::test]
async fn received_videos_bring_their_preview_size_and_length() {
    let (server, tessera, _dir) = logged_in().await;
    let video: matrix_sdk::ruma::serde::Raw<matrix_sdk::ruma::events::AnySyncTimelineEvent> =
        serde_json::from_value(json!({
            "type": "m.room.message", "event_id": "$v", "sender": "@alice:localhost", "origin_server_ts": 1,
            "content": {
                "msgtype": "m.video", "body": "clip.mp4", "url": "mxc://localhost/clip",
                "info": {
                    "mimetype": "video/mp4", "size": 1000, "w": 1280, "h": 720, "duration": 12_500,
                    "thumbnail_url": "mxc://localhost/frame",
                },
            },
        }))
        .unwrap();
    server.sync_room(tessera.client(), JoinedRoomBuilder::new(room_id()).add_timeline_event(video)).await;
    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let mut watched = Watched::start(timeline);
    let events = watched.until("video", |e| e.iter().any(|e| e.key == "$v")).await;
    let EventContent::File { kind, thumbnail, width, height, duration_ms, .. } = &events[0].content else {
        panic!("{:?}", events[0].content)
    };
    assert_eq!(*kind, FileKind::Video);
    assert_eq!(thumbnail.as_deref(), Some("mxc://localhost/frame"));
    assert_eq!((*width, *height, *duration_ms), (Some(1280), Some(720), Some(12_500)));
}

#[tokio::test]
async fn custom_emoji_reactions_carry_their_shortcode() {
    let (server, tessera, _dir) = logged_in().await;
    let f = factory();
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id())
                .add_timeline_event(f.text_msg("nice").sender(alice()).event_id(ev("$m"))),
        )
        .await;
    server
        .mock_room_send()
        .for_type("m.reaction".into())
        .body_matches_partial_json(json!({
            "m.relates_to": { "rel_type": "m.annotation", "key": "mxc://localhost/blob", "event_id": "$m" },
            "shortcode": ":blobcat:",
            "com.beeper.reaction.shortcode": ":blobcat:",
        }))
        .ok(ev("$reaction"))
        .expect(1)
        .mount()
        .await;

    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let mut watched = Watched::start(timeline.clone());
    watched.until("message", |e| !e.is_empty()).await;
    timeline.toggle_reaction("$m", "mxc://localhost/blob", Some("blobcat")).await.unwrap();
    watched.until("reaction shown", |e| e[0].reactions.iter().any(|r| r.key == "mxc://localhost/blob")).await;
    sent_transaction_id(&server, "/send/m.reaction/").await;
}

#[tokio::test]
async fn sending_does_not_wait_for_packs_from_a_slow_server() {
    let (server, tessera, _dir) = logged_in().await;
    server.sync_room(tessera.client(), JoinedRoomBuilder::new(room_id())).await;
    let legacy_pack = || {
        wiremock::Mock::given(wiremock::matchers::method("GET"))
            .and(wiremock::matchers::path_regex(r"/state/im\.ponies\.room_emotes/$"))
    };
    let parrot = json!({ "images": { "parrot": { "url": "mxc://localhost/parrot" } } });
    // Answers at once the first time, then hangs.
    legacy_pack()
        .respond_with(wiremock::ResponseTemplate::new(200).set_body_json(parrot.clone()))
        .up_to_n_times(1)
        .mount(server.server())
        .await;
    legacy_pack()
        .respond_with(
            wiremock::ResponseTemplate::new(200)
                .set_body_json(parrot)
                .set_delay(std::time::Duration::from_secs(20)),
        )
        .mount(server.server())
        .await;
    server.mock_room_send().ok(ev("$sent")).mount().await;
    let quickly = std::time::Duration::from_millis(500);

    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let fresh = tessera.timeline(ROOM).await.unwrap();
    timeline.packs().await.unwrap();
    // The picker reloads the packs while the user sends.
    let refreshing = tokio::spawn({
        let timeline = timeline.clone();
        async move { timeline.refresh_packs().await }
    });
    tokio::task::yield_now().await;
    tokio::time::timeout(quickly, timeline.send_text("hi :parrot:", None))
        .await
        .expect("sending waited for the refresh")
        .unwrap();
    refreshing.abort();

    // Nothing loaded yet: text without shortcodes doesn't need packs at all.
    tokio::time::timeout(quickly, fresh.send_text("plain", None))
        .await
        .expect("sending waited for packs it doesn't need")
        .unwrap();
}

#[tokio::test]
async fn quoted_messages_missing_from_the_timeline_are_fetched() {
    let (server, tessera, _dir) = logged_in().await;
    let f = factory();
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id()).add_timeline_event(
                f.text_msg("answer").sender(alice()).event_id(ev("$a")).reply_to(ev("$q")),
            ),
        )
        .await;
    server
        .mock_room_event()
        .match_event_id()
        .ok(f.text_msg("long ago").sender(alice()).event_id(ev("$q")).room(room_id()).into_event())
        .expect(1)
        .mount()
        .await;

    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let mut watched = Watched::start(timeline.clone());
    let events = watched.until("reply", |e| e.iter().any(|e| body(e) == "answer")).await;
    let quote = events.iter().find(|e| body(e) == "answer").unwrap().reply_to.clone().unwrap();
    assert_eq!(quote.text, None, "not in the timeline yet");

    timeline.load_reply_details("$a").await.unwrap();
    watched
        .until("quote loaded", |e| {
            e.iter().any(|e| e.reply_to.as_ref().is_some_and(|r| r.text.as_deref() == Some("long ago")))
        })
        .await;
}

#[tokio::test]
async fn forwarding_sends_copies_to_another_chat() {
    let (server, tessera, _dir) = logged_in().await;
    let f = factory();
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id())
                .add_timeline_event(f.text_msg("hello").sender(alice()).event_id(ev("$1")))
                .add_timeline_event(f.text_msg("reply!").sender(me()).reply_to(ev("$1")).event_id(ev("$2")))
                .add_timeline_event(f.text_msg("oops").sender(alice()).event_id(ev("$3")))
                .add_timeline_event(f.redaction(ev("$3")).sender(alice()).event_id(ev("$4"))),
        )
        .await;
    let other = <&RoomId>::try_from("!other:localhost").unwrap();
    server.sync_room(tessera.client(), JoinedRoomBuilder::new(other)).await;
    server.mock_room_send().ok(ev("$new")).expect(2).mount().await;

    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let mut watched = Watched::start(timeline.clone());
    watched.until("loaded", |e| e.len() >= 3).await;
    let keys = ["$1", "$2", "$3", "not-sent-yet"].map(String::from);
    assert_eq!(timeline.forward(&keys, "!other:localhost").await.unwrap(), 2, "the deleted one is skipped");

    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    let sent = loop {
        let sent: Vec<_> = server
            .server()
            .received_requests()
            .await
            .unwrap()
            .into_iter()
            .filter(|r| r.method.as_str() == "PUT" && r.url.path().contains("/send/"))
            .collect();
        if sent.len() >= 2 || tokio::time::Instant::now() > deadline {
            break sent;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    };
    let bodies: Vec<serde_json::Value> =
        sent.iter().map(|r| serde_json::from_slice(&r.body).unwrap()).collect();
    assert!(sent.iter().all(|r| r.url.path().contains("other:localhost")), "{:?}", sent[0].url);
    assert_eq!(bodies[0]["body"], "hello");
    assert_eq!(bodies[1]["body"], "reply!");
    assert!(bodies[1].get("m.relates_to").is_none(), "no reply in the copy");
}

#[tokio::test]
async fn calls_and_polls_have_readable_lines_and_call_membership_is_hidden() {
    use matrix_sdk::ruma::MilliSecondsSinceUnixEpoch;
    use matrix_sdk::ruma::events::rtc::notification::{
        CallIntent, NotificationType, RtcNotificationEventContent,
    };
    let (server, tessera, _dir) = logged_in().await;
    let f = factory();
    let mut video = RtcNotificationEventContent::new(
        MilliSecondsSinceUnixEpoch::now(),
        Duration::from_secs(30),
        NotificationType::Ring,
    );
    video.call_intent = Some(CallIntent::Video);
    server
        .sync_room(
            tessera.client(),
            JoinedRoomBuilder::new(room_id())
                .add_state_event(f.member(bob()).display_name("Bob").into_raw_sync_state())
                .add_timeline_event(
                    f.rtc_notification(NotificationType::Ring).sender(bob()).event_id(ev("$call")),
                )
                .add_timeline_event(f.call_decline(ev("$call")).sender(me()).event_id(ev("$decline")))
                .add_timeline_event(f.event(video).sender(bob()).event_id(ev("$video")))
                .add_timeline_event(
                    f.call_membership_state(bob().to_owned(), "DEVICE".to_owned()).event_id(ev("$member")),
                )
                .add_timeline_event(
                    f.poll_start("Lunch?", "Where to eat?", vec!["Pizza", "Sushi"])
                        .sender(bob())
                        .event_id(ev("$poll")),
                )
                .add_timeline_event(f.text_msg("after").sender(bob()).event_id(ev("$after"))),
        )
        .await;

    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let mut watched = Watched::start(timeline);
    let events = watched
        .until("declined call", |e| {
            e.iter().any(|e| matches!(&e.content, EventContent::Notice(t) if t.ends_with("declined")))
                && e.iter().any(|e| e.key == "$after")
        })
        .await;
    let content = |key: &str| events.iter().find(|e| e.key == key).map(|e| e.content.clone());
    assert_eq!(content("$call"), Some(EventContent::Notice("Bob started a call · declined".into())));
    assert_eq!(content("$video"), Some(EventContent::Notice("Bob started a video call".into())));
    assert_eq!(content("$member"), None, "call membership isn't shown");
    assert_eq!(content("$decline"), None);
    assert_eq!(
        content("$poll"),
        Some(EventContent::Text {
            body: "Poll: Where to eat?\n• Pizza (0)\n• Sushi (0)".into(),
            html: None,
            style: TextStyle::Normal,
        })
    );
    assert!(!events.iter().any(|e| matches!(e.content, EventContent::Unsupported(_))));
}

#[tokio::test]
async fn messages_that_failed_on_a_network_error_are_sent_again_with_the_ones_after() {
    let (server, tessera, _dir) = logged_in().await;
    server.sync_room(tessera.client(), JoinedRoomBuilder::new(room_id())).await;
    // Fails until the SDK's own retries are used up; the room's send queue is
    // then disabled until something enables it again.
    server.mock_room_send().error500().up_to_n_times(3).mount().await;
    server.mock_room_send().ok(ev("$sent")).mount().await;

    let timeline = Arc::new(tessera.timeline(ROOM).await.unwrap());
    let mut watched = Watched::start(timeline.clone());
    timeline.send_text("written offline", None).await.unwrap();
    watched
        .until("failed", |e| {
            e.iter().any(|e| body(e) == "written offline" && e.send_state == SendState::Failed)
        })
        .await;
    timeline.send_text("written later", None).await.unwrap();
    watched
        .until("both sent", |e| {
            ["written offline", "written later"]
                .iter()
                .all(|b| e.iter().any(|e| body(e) == *b && e.send_state == SendState::Sent))
        })
        .await;
}
