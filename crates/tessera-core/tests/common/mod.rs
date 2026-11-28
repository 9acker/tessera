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
