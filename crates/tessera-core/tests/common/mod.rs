#![allow(dead_code)] // each test binary uses a different subset

use std::path::Path;

use matrix_sdk::test_utils::mocks::MatrixMockServer;

/// A mock homeserver that advertises simplified sliding sync (MSC4186), which Tessera requires.
pub async fn server_with_sliding_sync() -> MatrixMockServer {
    let server = MatrixMockServer::new().await;
    server.mock_versions().with_simplified_sliding_sync().ok().mount().await;
    server.mock_well_known().error404().mount().await;
    server
}

pub fn read_session(dir: &Path) -> serde_json::Value {
    serde_json::from_slice(&std::fs::read(dir.join("session.json")).unwrap()).unwrap()
}

/// A `session.json` as written before secrets moved to the keyring.
pub fn write_legacy_session(dir: &Path, homeserver: &str) {
    std::fs::create_dir_all(dir).unwrap();
    let legacy = serde_json::json!({
        "homeserver": homeserver,
        "store_passphrase": "legacy-passphrase",
        "session": {
            "user_id": "@example:localhost",
            "device_id": "LEGACYDEV",
            "access_token": "legacy-token",
            "refresh_token": "legacy-refresh",
        },
    });
    std::fs::write(dir.join("session.json"), serde_json::to_vec(&legacy).unwrap()).unwrap();
}

/// Global account data kept like a real server would; returns the stored values.
pub async fn stateful_account_data(
    server: &MatrixMockServer,
) -> std::sync::Arc<std::sync::Mutex<std::collections::HashMap<String, serde_json::Value>>> {
    use wiremock::matchers::{method, path_regex};
    use wiremock::{Mock, Request, ResponseTemplate};
    let data: std::sync::Arc<std::sync::Mutex<std::collections::HashMap<String, serde_json::Value>>> =
        Default::default();
    let path = r"^/_matrix/client/v3/user/[^/]+/account_data/([^/]+)$";
    let kind = |req: &Request| req.url.path_segments().unwrap().next_back().unwrap().to_owned();
    let store = data.clone();
    Mock::given(method("GET"))
        .and(path_regex(path))
        .respond_with(move |req: &Request| match store.lock().unwrap().get(&kind(req)) {
            Some(v) => ResponseTemplate::new(200).set_body_json(v),
            None => ResponseTemplate::new(404)
                .set_body_json(serde_json::json!({ "errcode": "M_NOT_FOUND", "error": "" })),
        })
        .mount(server.server())
        .await;
    let store = data.clone();
    Mock::given(method("PUT"))
        .and(path_regex(path))
        .respond_with(move |req: &Request| {
            store.lock().unwrap().insert(kind(req), req.body_json().unwrap());
            ResponseTemplate::new(200).set_body_json(serde_json::json!({}))
        })
        .mount(server.server())
        .await;
    data
}
