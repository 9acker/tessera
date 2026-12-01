//! Calls: joining and leaving a MatrixRTC call, the way Element Call does.

use crate::common;

use matrix_sdk::ruma::RoomId;
use matrix_sdk::ruma::events::AnySyncStateEvent;
use matrix_sdk::ruma::serde::Raw;
use matrix_sdk_test::JoinedRoomBuilder;
use serde_json::{Value, json};
use tessera_core::Tessera;
use tessera_core::calls::CallKind;
use wiremock::matchers::{method, path, path_regex, query_param};
use wiremock::{Mock, ResponseTemplate};

fn state(kind: &str, key: &str, content: Value, ts: u64) -> Raw<AnySyncStateEvent> {
    serde_json::from_value(json!({
        "type": kind, "state_key": key, "content": content, "sender": key.trim_start_matches('_').split('_').next().unwrap_or("@example:localhost"),
        "event_id": format!("${}", ts), "origin_server_ts": ts,
    }))
    .unwrap()
}

fn now_ms() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_millis() as u64
}

/// Element Call's membership for `user`'s device `DEV`, using `service`.
fn membership(user: &str, service: &str, joined: u64) -> Raw<AnySyncStateEvent> {
    state(
        "org.matrix.msc3401.call.member",
        &format!("_{user}_DEV_m.call"),
        json!({
            "application": "m.call", "call_id": "", "scope": "m.room", "device_id": "DEV",
            "expires": 14_400_000,
            "focus_active": { "type": "livekit", "focus_selection": "oldest_membership" },
            "foci_preferred": [{ "type": "livekit", "livekit_service_url": service, "livekit_alias": "!c:localhost" }],
        }),
        joined,
    )
}

async fn mount_call_backend(server: &wiremock::MockServer, service_path: &str) {
    Mock::given(method("GET"))
        .and(path("/_matrix/client/unstable/org.matrix.msc4143/rtc/transports"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "rtc_transports": [{ "type": "livekit", "livekit_service_url": format!("{}/own-lk", server.uri()) }],
        })))
        .mount(server)
        .await;
    Mock::given(method("POST"))
        .and(path_regex(r"^/_matrix/client/v3/user/[^/]+/openid/request_token$"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "access_token": "openid-token", "token_type": "Bearer",
            "matrix_server_name": "localhost", "expires_in": 3600,
        })))
        .mount(server)
        .await;
    Mock::given(method("POST"))
        .and(path(format!("{service_path}/sfu/get")))
        .respond_with(
            ResponseTemplate::new(200).set_body_json(json!({ "url": "wss://sfu.example", "jwt": "the-jwt" })),
        )
        .mount(server)
        .await;
    // The delayed leave (MSC4140) answers with a delay id.
    Mock::given(method("PUT"))
        .and(path_regex(r"^/_matrix/client/v3/rooms/[^/]+/state/"))
        .and(query_param("org.matrix.msc4140.delay", "8000"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({ "delay_id": "leave-1" })))
        .with_priority(1)
        .mount(server)
        .await;
    Mock::given(method("PUT"))
        .and(path_regex(r"^/_matrix/client/v3/rooms/[^/]+/state/"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({ "event_id": "$joined" })))
        .mount(server)
        .await;
    Mock::given(method("PUT"))
        .and(path_regex(r"^/_matrix/client/v3/rooms/[^/]+/send/"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({ "event_id": "$ring" })))
        .mount(server)
        .await;
    Mock::given(method("POST"))
        .and(path_regex(r"/delayed_events/leave-1"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({})))
        .mount(server)
        .await;
}

async fn logged_in() -> (matrix_sdk::test_utils::mocks::MatrixMockServer, Tessera, tempfile::TempDir) {
    let server = common::server_with_sliding_sync().await;
    server.mock_login().ok().mount().await;
    let dir = tempfile::tempdir().unwrap();
    let tessera = Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();
    (server, tessera, dir)
}

#[tokio::test]
async fn starting_a_call_publishes_membership_and_rings() {
    let (server, tessera, _dir) = logged_in().await;
    mount_call_backend(server.server(), "/own-lk").await;
    server.mock_room_state_encryption().plain().mount().await;
    let id = <&RoomId>::try_from("!c:localhost").unwrap();
    server.sync_room(tessera.client(), JoinedRoomBuilder::new(id)).await;
    assert!(tessera.calls_available().await);
    assert!(tessera.call_participants("!c:localhost").unwrap().is_empty());

    let call = tessera.join_call("!c:localhost", CallKind::Video).await.unwrap();
    assert_eq!(call.livekit().url, "wss://sfu.example");
    assert_eq!(call.livekit().jwt, "the-jwt");

    let requests = server.server().received_requests().await.unwrap();
    let jwt_request = requests.iter().find(|r| r.url.path() == "/own-lk/sfu/get").unwrap();
    let body: Value = jwt_request.body_json().unwrap();
    assert_eq!(body["room"], "!c:localhost");
    assert_eq!(body["openid_token"]["access_token"], "openid-token");
    assert!(body["device_id"].is_string());

    let states: Vec<_> =
        requests.iter().filter(|r| r.method.as_str() == "PUT" && r.url.path().contains("/state/")).collect();
    assert_eq!(states.len(), 2, "delayed leave, then the membership");
    assert!(states[0].url.query().unwrap().contains("org.matrix.msc4140.delay=8000"));
    assert_eq!(states[0].body_json::<Value>().unwrap(), json!({}));
    let key = states[1].url.path().rsplit('/').next().unwrap().to_owned();
    assert!(key.starts_with("_@example:localhost_") && key.ends_with("_m.call"), "{key}");
    let content: Value = states[1].body_json().unwrap();
    assert_eq!(content["application"], "m.call");
    assert_eq!(content["scope"], "m.room");
    assert_eq!(content["m.call.intent"], "video");
    assert_eq!(content["focus_active"]["focus_selection"], "oldest_membership");
    assert_eq!(content["foci_preferred"][0]["livekit_service_url"], format!("{}/own-lk", server.uri()));

    let ring = requests
        .iter()
        .find(|r| r.url.path().contains("/send/org.matrix.msc4075.rtc.notification/"))
        .unwrap();
    let ring: Value = ring.body_json().unwrap();
    assert_eq!(ring["notification_type"], "notification", "a group gets a notification, not a ring");
    assert_eq!(ring["m.relates_to"]["event_id"], "$joined");

    call.leave().await.unwrap();
    let requests = server.server().received_requests().await.unwrap();
    assert!(
        requests.iter().any(|r| r.method.as_str() == "POST"
            && r.url.path().ends_with("/delayed_events/leave-1")
            && r.body_json::<Value>().unwrap()["action"] == "send"),
        "leaving sends the delayed leave"
    );
}

#[tokio::test]
async fn joining_uses_the_oldest_members_livekit_service() {
    let (server, tessera, _dir) = logged_in().await;
    mount_call_backend(server.server(), "/their-lk").await;
    let id = <&RoomId>::try_from("!c:localhost").unwrap();
    let theirs = format!("{}/their-lk", server.uri());
    let room = JoinedRoomBuilder::new(id)
        .add_state_event(membership("@bob:localhost", "https://newer.example", now_ms() - 1_000))
        .add_state_event(membership("@alice:localhost", &theirs, now_ms() - 60_000));
    server.sync_room(tessera.client(), room).await;
    assert_eq!(tessera.call_participants("!c:localhost").unwrap(), ["@alice:localhost", "@bob:localhost"]);

    let call = tessera.join_call("!c:localhost", CallKind::Voice).await.unwrap();
    assert_eq!(call.livekit().jwt, "the-jwt");
    let requests = server.server().received_requests().await.unwrap();
    assert!(requests.iter().any(|r| r.url.path() == "/their-lk/sfu/get"));
    assert!(!requests.iter().any(|r| r.url.path().contains("/send/")), "joining a running call doesn't ring");
    drop(call);
}

fn ring(event_id: &str, sender: &str, sent: u64, kind: &str) -> serde_json::Value {
    json!({
        "type": "org.matrix.msc4075.rtc.notification", "event_id": event_id, "sender": sender,
        "origin_server_ts": sent,
        "content": {
            "sender_ts": sent, "lifetime": 30_000, "notification_type": kind,
            "m.mentions": { "room": true }, "m.call.intent": "audio",
        },
    })
}

#[tokio::test]
async fn rings_from_others_until_declined() {
    use tessera_core::calls::RingEvent;
    let (server, tessera, _dir) = logged_in().await;
    let tessera = std::sync::Arc::new(tessera);
    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
    let watching = tessera.clone();
    tokio::spawn(async move {
        watching
            .watch_rings(|r| {
                let _ = tx.send(r);
                std::ops::ControlFlow::Continue(())
            })
            .await
    });
    let id = <&RoomId>::try_from("!c:localhost").unwrap();
    let now = now_ms();
    let timeline = JoinedRoomBuilder::new(id)
        .add_timeline_event(
            serde_json::from_value::<Raw<_>>(ring("$old", "@bob:localhost", now - 60_000, "ring")).unwrap(),
        )
        .add_timeline_event(
            serde_json::from_value::<Raw<_>>(ring("$own", "@example:localhost", now, "ring")).unwrap(),
        )
        .add_timeline_event(
            serde_json::from_value::<Raw<_>>(ring("$group", "@bob:localhost", now, "notification")).unwrap(),
        )
        .add_timeline_event(
            serde_json::from_value::<Raw<_>>(ring("$ring", "@bob:localhost", now, "ring")).unwrap(),
        )
        .add_timeline_event(
            serde_json::from_value::<Raw<_>>(json!({
                "type": "org.matrix.msc4310.rtc.decline", "event_id": "$decline",
                "sender": "@example:localhost", "origin_server_ts": now,
                "content": { "m.relates_to": { "rel_type": "m.reference", "event_id": "$ring" } },
            }))
            .unwrap(),
        )
        .add_timeline_event(
            // Bob declines a call we started.
            serde_json::from_value::<Raw<_>>(json!({
                "type": "org.matrix.msc4310.rtc.decline", "event_id": "$no",
                "sender": "@bob:localhost", "origin_server_ts": now,
                "content": { "m.relates_to": { "rel_type": "m.reference", "event_id": "$ours" } },
            }))
            .unwrap(),
        );
    server.sync_room(tessera.client(), timeline).await;

    let wait = std::time::Duration::from_secs(5);
    let RingEvent::Ringing(call) = tokio::time::timeout(wait, rx.recv()).await.unwrap().unwrap() else {
        panic!("expected a ring")
    };
    assert_eq!((call.event_id.as_str(), call.sender_id.as_str()), ("$ring", "@bob:localhost"));
    assert!(!call.video, "an audio call");
    assert!(call.expires_at > now && call.expires_at <= now + 30_000);
    assert_eq!(
        tokio::time::timeout(wait, rx.recv()).await.unwrap().unwrap(),
        RingEvent::Declined { event_id: "$ring".into() }
    );
    assert_eq!(
        tokio::time::timeout(wait, rx.recv()).await.unwrap().unwrap(),
        RingEvent::Rejected {
            room_id: "!c:localhost".into(),
            event_id: "$ours".into(),
            user_id: "@bob:localhost".into()
        }
    );
    assert!(rx.try_recv().is_err(), "expired, own and group rings don't ring");
}
