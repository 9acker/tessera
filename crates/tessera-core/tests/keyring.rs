//! Secrets in the OS keyring (keyring-core's in-memory mock store).
//!
//! The default store is process-global, so these tests live in their own binary.

mod common;

use std::sync::Once;

use common::{read_session, server_with_sliding_sync};
use keyring_core::Entry;
use matrix_sdk::test_utils::mocks::LoginResponseTemplate200;
use tessera_core::Tessera;

fn use_mock_keyring() {
    static INIT: Once = Once::new();
    INIT.call_once(|| keyring_core::set_default_store(keyring_core::mock::Store::new().unwrap()));
}

fn keyring_id(dir: &std::path::Path) -> String {
    read_session(dir)["secrets"]["keyring"]["id"].as_str().expect("secrets should be in the keyring").into()
}

fn keyring_secrets(id: &str) -> Option<serde_json::Value> {
    match Entry::new("chat.tessera", id).unwrap().get_password() {
        Ok(json) => Some(serde_json::from_str(&json).unwrap()),
        Err(keyring_core::Error::NoEntry) => None,
        Err(err) => panic!("{err}"),
    }
}

#[tokio::test]
async fn secrets_go_to_the_keyring_not_the_file() {
    use_mock_keyring();
    let server = server_with_sliding_sync().await;
    server
        .mock_login()
        .ok_with(LoginResponseTemplate200::with_default_fields().refresh_token("r1"))
        .mount()
        .await;
    let dir = tempfile::tempdir().unwrap();

    let tessera = Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();
    let raw = std::fs::read_to_string(dir.path().join("session.json")).unwrap();
    for secret in ["access_token", "refresh_token", "store_passphrase", "r1"] {
        assert!(!raw.contains(secret), "session.json leaks {secret}: {raw}");
    }

    let secrets = keyring_secrets(&keyring_id(dir.path())).expect("keyring entry");
    assert_eq!(secrets["refresh_token"], "r1");
    assert_eq!(secrets["store_passphrase"].as_str().unwrap().len(), 64);
    drop(tessera);

    let restored = Tessera::restore(dir.path()).await.unwrap().expect("restores from keyring");
    assert_eq!(restored.user_id(), "@example:localhost");
}

#[tokio::test]
async fn refreshed_tokens_update_the_keyring() {
    use_mock_keyring();
    let server = server_with_sliding_sync().await;
    server
        .mock_login()
        .ok_with(LoginResponseTemplate200::with_default_fields().refresh_token("r1"))
        .mount()
        .await;
    server.mock_refresh(Some("r1")).ok_with_both_tokens("a2", "r2").mount().await;
    let dir = tempfile::tempdir().unwrap();

    let tessera = Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();
    let id = keyring_id(dir.path());
    let passphrase = keyring_secrets(&id).unwrap()["store_passphrase"].clone();
    tessera.client().refresh_access_token().await.unwrap();

    let mut secrets = None;
    for _ in 0..50 {
        let s = keyring_secrets(&id).unwrap();
        if s["access_token"] == "a2" {
            secrets = Some(s);
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    let secrets = secrets.expect("refreshed token never reached the keyring");
    assert_eq!(secrets["refresh_token"], "r2");
    assert_eq!(secrets["store_passphrase"], passphrase, "refresh must not touch the passphrase");
}

#[tokio::test]
async fn logout_removes_the_keyring_entry() {
    use_mock_keyring();
    let server = server_with_sliding_sync().await;
    server.mock_login().ok().mount().await;
    server.mock_logout().ok().mount().await;
    let dir = tempfile::tempdir().unwrap();

    let tessera = Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();
    let id = keyring_id(dir.path());
    tessera.logout().await.unwrap();
    assert!(keyring_secrets(&id).is_none());
}

#[tokio::test]
async fn a_new_login_removes_the_previous_entry() {
    use_mock_keyring();
    let server = server_with_sliding_sync().await;
    server.mock_login().ok().mount().await;
    let dir = tempfile::tempdir().unwrap();

    Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();
    let first = keyring_id(dir.path());
    Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();
    let second = keyring_id(dir.path());
    assert_ne!(first, second, "each login gets its own entry");
    assert!(keyring_secrets(&first).is_none(), "old entry must not linger");
    assert!(keyring_secrets(&second).is_some());
}

#[tokio::test]
async fn legacy_secrets_move_into_the_keyring() {
    use_mock_keyring();
    let server = server_with_sliding_sync().await;
    let dir = tempfile::tempdir().unwrap();
    common::write_legacy_session(dir.path(), &server.uri());

    let restored = Tessera::restore(dir.path()).await.unwrap().expect("legacy session should restore");
    assert_eq!(restored.client().device_id().map(|d| d.as_str()), Some("LEGACYDEV"));

    let raw = std::fs::read_to_string(dir.path().join("session.json")).unwrap();
    assert!(!raw.contains("legacy-token") && !raw.contains("legacy-passphrase"), "{raw}");
    let secrets = keyring_secrets(&keyring_id(dir.path())).unwrap();
    assert_eq!(secrets["access_token"], "legacy-token");
    assert_eq!(secrets["store_passphrase"], "legacy-passphrase");
    drop(restored);

    // Second start reads the migrated file.
    assert!(Tessera::restore(dir.path()).await.unwrap().is_some());
}

#[tokio::test]
async fn a_missing_keyring_entry_is_an_error_not_a_silent_logout() {
    use_mock_keyring();
    let server = server_with_sliding_sync().await;
    server.mock_login().ok().mount().await;
    let dir = tempfile::tempdir().unwrap();

    let tessera = Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();
    drop(tessera);
    Entry::new("chat.tessera", &keyring_id(dir.path())).unwrap().delete_credential().unwrap();

    let err = Tessera::restore(dir.path()).await.err().expect("must fail");
    assert!(format!("{err:#}").contains("OS keyring"), "{err:#}");
}

/// Talks to the real OS credential store. Opt-in, because CI has none:
/// `cargo test -p tessera-core --test keyring -- --ignored`
#[test]
#[ignore = "needs a real OS keyring"]
fn platform_store_round_trip() {
    tessera_core::secrets::use_platform_store().expect("platform store");
    let entry = keyring_core::Entry::new("chat.tessera", "tessera-selftest").unwrap();
    entry.set_password("{\"probe\":true}").unwrap();
    assert_eq!(entry.get_password().unwrap(), "{\"probe\":true}");
    entry.delete_credential().unwrap();
    assert!(matches!(entry.get_password(), Err(keyring_core::Error::NoEntry)));
}
