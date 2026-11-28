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
