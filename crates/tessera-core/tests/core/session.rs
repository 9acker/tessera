//! Login, restore and logout against a mocked homeserver.

use crate::common;

use common::{read_session, server_with_sliding_sync};
use matrix_sdk::test_utils::mocks::{LoginResponseTemplate200, MatrixMockServer};
use tessera_core::Tessera;

#[tokio::test]
async fn login_persists_a_private_session_that_restores() {
    let server = server_with_sliding_sync().await;
    server.mock_login().ok().expect(1).mount().await;
    let dir = tempfile::tempdir().unwrap();

    let tessera = Tessera::login_password(dir.path(), &server.uri(), "example", "hunter2").await.unwrap();
    let user_id = tessera.user_id();
    assert_eq!(user_id, "@example:localhost");

    let path = dir.path().join("session.json");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mode = std::fs::metadata(&path).unwrap().permissions().mode();
        assert_eq!(mode & 0o777, 0o600, "session.json holds secrets and must be private");
    }
    let stored = read_session(dir.path());
    assert_eq!(stored["homeserver"].as_str().unwrap().trim_end_matches('/'), server.uri());
    // No keyring in this test binary: secrets fall back to the private file.
    assert_eq!(stored["secrets"]["file"]["store_passphrase"].as_str().unwrap().len(), 64);
    assert_eq!(stored["user_id"], "@example:localhost");
    drop(tessera);

    let restored = Tessera::restore(dir.path()).await.unwrap().expect("session should restore");
    assert_eq!(restored.user_id(), user_id);
    assert_eq!(restored.client().device_id().map(|d| d.as_str()), Some("MYD3V1C31D"));
}

/// Points the stored session at a server nobody answers at.
fn server_gone(dir: &std::path::Path, keep_version: bool) {
    let mut stored = read_session(dir);
    stored["homeserver"] = "http://127.0.0.1:9".into();
    if !keep_version {
        stored.as_object_mut().unwrap().remove("sliding_sync");
    }
    std::fs::write(dir.join("session.json"), serde_json::to_vec(&stored).unwrap()).unwrap();
}

#[tokio::test]
async fn a_session_restores_while_the_server_is_unreachable() {
    let server = server_with_sliding_sync().await;
    server.mock_login().ok().mount().await;
    let dir = tempfile::tempdir().unwrap();
    drop(Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap());
    assert!(read_session(dir.path())["sliding_sync"].is_string(), "the version is kept at login");

    // Opening the app offline: the session (and its chats) stay, sync waits.
    server_gone(dir.path(), true);
    let restored = Tessera::restore(dir.path()).await.unwrap().expect("restores offline");
    assert_eq!(restored.user_id(), "@example:localhost");
    drop(restored);

    // Logged in before the version was kept: still restores, on Synapse's.
    server_gone(dir.path(), false);
    assert!(Tessera::restore(dir.path()).await.unwrap().is_some());
}

#[tokio::test]
async fn restore_without_session_is_none() {
    let dir = tempfile::tempdir().unwrap();
    assert!(Tessera::restore(dir.path()).await.unwrap().is_none());
}

#[tokio::test]
async fn corrupt_session_file_is_an_error() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(dir.path().join("session.json"), b"{not json").unwrap();
    let err = Tessera::restore(dir.path()).await.err().expect("must fail");
    assert!(format!("{err:#}").contains("corrupt session file"), "{err:#}");
}

#[tokio::test]
async fn servers_without_sliding_sync_are_rejected() {
    let server = MatrixMockServer::new().await;
    server.mock_versions().ok().mount().await;
    server.mock_login().ok().expect(0).mount().await;
    let dir = tempfile::tempdir().unwrap();

    let err = Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.err().unwrap();
    assert!(format!("{err:#}").contains("sliding sync"), "{err:#}");
    assert!(!dir.path().join("session.json").exists());
}

#[tokio::test]
async fn wrong_password_is_reported_and_nothing_is_stored() {
    let server = server_with_sliding_sync().await;
    server
        .mock_login()
        .respond_with_code_and_json(
            403,
            serde_json::json!({"errcode": "M_FORBIDDEN", "error": "Invalid password"}),
        )
        .mount()
        .await;
    let dir = tempfile::tempdir().unwrap();

    let err = Tessera::login_password(dir.path(), &server.uri(), "example", "nope").await.err().unwrap();
    assert!(format!("{err:#}").contains("login failed"), "{err:#}");
    // The login screen recognises a wrong password by this code; frb sends `{:?}` to Dart.
    assert!(format!("{err:?}").contains("M_FORBIDDEN"), "{err:?}");
    assert!(!dir.path().join("session.json").exists());
}

#[tokio::test]
async fn fresh_login_starts_with_a_fresh_store() {
    let server = server_with_sliding_sync().await;
    server.mock_login().ok().mount().await;
    let dir = tempfile::tempdir().unwrap();
    let stale = dir.path().join("store").join("stale-device-keys");
    std::fs::create_dir_all(stale.parent().unwrap()).unwrap();
    std::fs::write(&stale, b"old").unwrap();

    Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();
    assert!(!stale.exists(), "keys of a previous device must not leak into the new one");
}

#[tokio::test]
async fn refreshed_tokens_are_written_back() {
    let server = server_with_sliding_sync().await;
    server
        .mock_login()
        .ok_with(LoginResponseTemplate200::with_default_fields().refresh_token("refresh-1"))
        .mount()
        .await;
    server.mock_refresh(Some("refresh-1")).ok_with_both_tokens("access-2", "refresh-2").mount().await;
    let dir = tempfile::tempdir().unwrap();

    let tessera = Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();
    tessera.client().refresh_access_token().await.unwrap();

    // The write happens on a background task; give it a moment.
    let mut tokens = None;
    for _ in 0..50 {
        let stored = read_session(dir.path());
        let tok = &stored["secrets"]["file"];
        if tok["access_token"] == "access-2" {
            tokens = Some(tok.clone());
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    let tokens = tokens.expect("refreshed access token was never persisted");
    assert_eq!(tokens["refresh_token"], "refresh-2");
}

#[tokio::test]
async fn logout_wipes_local_data() {
    let server = server_with_sliding_sync().await;
    server.mock_login().ok().mount().await;
    server.mock_logout().ok().expect(1).mount().await;
    let dir = tempfile::tempdir().unwrap();
    let data = dir.path().join("account");

    let tessera = Tessera::login_password(&data, &server.uri(), "example", "pw").await.unwrap();
    tessera.logout().await.unwrap();
    assert!(!data.exists());
    assert!(Tessera::restore(&data).await.unwrap().is_none());
}

#[tokio::test]
async fn logout_wipes_local_data_even_if_the_server_fails() {
    let server = server_with_sliding_sync().await;
    server.mock_login().ok().mount().await;
    server.mock_logout().respond_with_code_and_json(500, serde_json::json!({})).mount().await;
    let dir = tempfile::tempdir().unwrap();
    let data = dir.path().join("account");

    let tessera = Tessera::login_password(&data, &server.uri(), "example", "pw").await.unwrap();
    tessera.logout().await.unwrap();
    assert!(!data.exists());
}

#[tokio::test]
async fn legacy_session_files_are_migrated() {
    let server = server_with_sliding_sync().await;
    let dir = tempfile::tempdir().unwrap();
    common::write_legacy_session(dir.path(), &server.uri());

    let restored = Tessera::restore(dir.path()).await.unwrap().expect("legacy session should restore");
    assert_eq!(restored.user_id(), "@example:localhost");
    let stored = read_session(dir.path());
    assert!(stored.get("session").is_none(), "old layout must be gone: {stored}");
    assert_eq!(stored["secrets"]["file"]["access_token"], "legacy-token");
}

#[tokio::test]
async fn reports_when_the_server_cannot_be_reached() {
    let server = server_with_sliding_sync().await;
    server.mock_login().ok().mount().await;
    let dir = tempfile::tempdir().unwrap();
    let tessera = Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();

    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
    let watcher = std::sync::Arc::new(tessera);
    let watching = tokio::spawn({
        let watcher = watcher.clone();
        async move {
            watcher
                .watch_online(|online| match tx.send(online) {
                    Ok(()) => std::ops::ControlFlow::Continue(()),
                    Err(_) => std::ops::ControlFlow::Break(()),
                })
                .await
        }
    });
    assert_eq!(rx.recv().await, Some(true), "not syncing yet: nothing to report");

    drop(server); // the connection is refused from now on
    watcher.start_sync().await;
    let next = tokio::time::timeout(std::time::Duration::from_secs(20), rx.recv()).await;
    assert_eq!(next.expect("offline in time"), Some(false));
    watcher.stop_sync().await;
    watching.abort();
}
