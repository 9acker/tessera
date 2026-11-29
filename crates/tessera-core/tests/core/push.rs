//! UnifiedPush: finding the gateway, registering the pusher, turning pushes into
//! notifications.

use matrix_sdk::test_utils::mocks::MatrixMockServer;
use serde_json::json;
use tessera_core::Tessera;
use tessera_core::push::{FALLBACK_GATEWAY, discover_gateway};
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

use crate::common::server_with_sliding_sync;

async fn logged_in() -> (MatrixMockServer, Tessera, tempfile::TempDir) {
    let server = server_with_sliding_sync().await;
    server.mock_login().ok().mount().await;
    let dir = tempfile::tempdir().unwrap();
    let tessera = Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();
    (server, tessera, dir)
}

#[tokio::test]
async fn ntfy_servers_are_their_own_gateway() {
    let ntfy = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/_matrix/push/v1/notify"))
        .respond_with(
            ResponseTemplate::new(200).set_body_json(json!({ "unifiedpush": { "gateway": "matrix" } })),
        )
        .mount(&ntfy)
        .await;
    let endpoint = format!("{}/upAbC123?up=1", ntfy.uri());
    assert_eq!(discover_gateway(&endpoint).await, format!("{}/_matrix/push/v1/notify", ntfy.uri()));

    let plain = MockServer::start().await; // answers 404 to everything
    assert_eq!(discover_gateway(&format!("{}/up1", plain.uri())).await, FALLBACK_GATEWAY);
    assert_eq!(discover_gateway("not a url").await, FALLBACK_GATEWAY);
}

#[tokio::test]
async fn the_pusher_sends_only_event_ids() {
    let (server, tessera, _dir) = logged_in().await;
    Mock::given(method("POST"))
        .and(path("/_matrix/client/v3/pushers/set"))
        .and(wiremock::matchers::body_partial_json(json!({
            "pushkey": "https://ntfy.example.org/upAbC?up=1",
            "app_id": "chat.tessera.tessera",
            "kind": "http",
            "data": { "url": "https://ntfy.example.org/_matrix/push/v1/notify", "format": "event_id_only" },
            "app_display_name": "Tessera",
            "device_display_name": "Pixel",
        })))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({})))
        .expect(1)
        .mount(server.server())
        .await;
    tessera
        .register_pusher(
            "https://ntfy.example.org/upAbC?up=1",
            "https://ntfy.example.org/_matrix/push/v1/notify",
            "chat.tessera.tessera",
            "Pixel",
            "de",
        )
        .await
        .unwrap();
}

#[tokio::test]
async fn pushes_without_an_event_show_nothing() {
    let (_server, tessera, _dir) = logged_in().await;
    let counts_only = json!({ "notification": { "counts": { "unread": 0 }, "devices": [] } });
    assert!(tessera.notification_for_push(counts_only.to_string().as_bytes()).await.unwrap().is_none());
    assert!(tessera.notification_for_push(b"hello").await.is_err());
}
