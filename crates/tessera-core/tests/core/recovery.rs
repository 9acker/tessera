//! Setting up recovery on one session and unlocking another with the key, with
//! real crypto and a mock server that remembers account data and the backup.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};

use matrix_sdk::Client;
use matrix_sdk::ruma::{DeviceId, UserId};
use matrix_sdk::test_utils::mocks::MatrixMockServer;
use serde_json::{Value, json};
use tessera_core::security::{RecoverError, Recovery, enable_recovery, recover, security_status};
use wiremock::matchers::{method, path_regex};
use wiremock::{Mock, Request, ResponseTemplate};

fn alice() -> &'static UserId {
    <&UserId>::try_from("@alice:example.org").unwrap()
}

/// Global account data and the key backup, kept like a real server would.
async fn stateful_storage(server: &MatrixMockServer) {
    let data: Arc<Mutex<HashMap<String, Value>>> = Arc::default();
    let account_data = r"^/_matrix/client/v3/user/[^/]+/account_data/([^/]+)$";
    let kind = |req: &Request| req.url.path_segments().unwrap().next_back().unwrap().to_owned();

    let store = data.clone();
    Mock::given(method("GET"))
        .and(path_regex(account_data))
        .respond_with(move |req: &Request| match store.lock().unwrap().get(&kind(req)) {
            Some(v) => ResponseTemplate::new(200).set_body_json(v),
            None => {
                ResponseTemplate::new(404).set_body_json(json!({ "errcode": "M_NOT_FOUND", "error": "" }))
            }
        })
        .mount(server.server())
        .await;
    let store = data.clone();
    Mock::given(method("PUT"))
        .and(path_regex(account_data))
        .respond_with(move |req: &Request| {
            store.lock().unwrap().insert(kind(req), req.body_json().unwrap());
            ResponseTemplate::new(200).set_body_json(json!({}))
        })
        .mount(server.server())
        .await;

    let backup: Arc<Mutex<Option<Value>>> = Arc::default();
    let b = backup.clone();
    Mock::given(method("POST"))
        .and(path_regex(r"/room_keys/version$"))
        .respond_with(move |req: &Request| {
            let mut v: Value = req.body_json().unwrap();
            v["version"] = "1".into();
            v["count"] = 0.into();
            v["etag"] = "0".into();
            *b.lock().unwrap() = Some(v);
            ResponseTemplate::new(200).set_body_json(json!({ "version": "1" }))
        })
        .mount(server.server())
        .await;
    let b = backup.clone();
    Mock::given(method("GET"))
        .and(path_regex(r"/room_keys/version(/1)?$"))
        .respond_with(move |_: &Request| match b.lock().unwrap().clone() {
            Some(v) => ResponseTemplate::new(200).set_body_json(v),
            None => {
                ResponseTemplate::new(404).set_body_json(json!({ "errcode": "M_NOT_FOUND", "error": "" }))
            }
        })
        .mount(server.server())
        .await;
    Mock::given(method("PUT"))
        .and(path_regex(r"/room_keys/keys"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({ "count": 0, "etag": "0" })))
        .mount(server.server())
        .await;
}

async fn session(server: &MatrixMockServer, device: &str) -> Client {
    let client =
        server.client_builder_for_crypto_end_to_end(alice(), <&DeviceId>::from(device)).build().await;
    server.mock_sync().ok_and_run(&client, |_| {}).await;
    client.encryption().wait_for_e2ee_initialization_tasks().await;
    client
}

#[tokio::test]
async fn a_recovery_key_unlocks_a_new_session() {
    let server = MatrixMockServer::new().await;
    server.mock_crypto_endpoints_preset().await;
    stateful_storage(&server).await;

    let laptop = session(&server, "LAPTOP").await;
    laptop.encryption().bootstrap_cross_signing(None).await.unwrap();
    let key = enable_recovery(&laptop).await.unwrap();
    assert_eq!(key.split(' ').count(), 12, "recovery keys are 12 groups of 4: {key}");

    let phone = session(&server, "PHONE").await;
    phone.update_tracked_users_for_testing([alice()]).await;
    server.mock_sync().ok_and_run(&phone, |_| {}).await;

    // A typo is caught by the key's checksum.
    let mut typo = key.clone();
    typo.replace_range(0..1, if key.starts_with('E') { "F" } else { "E" });
    assert!(matches!(recover(&phone, &typo).await, Err(RecoverError::WrongKey)));

    // Extra spaces around a pasted key don't matter.
    recover(&phone, &format!("  {key}\n")).await.unwrap();
    let status = security_status(&phone).await;
    assert_eq!(status.recovery, Recovery::Ready);
    assert!(status.backup);
    assert!(phone.encryption().backups().are_enabled().await, "the phone can now read the backup");
}

#[tokio::test]
async fn accounts_without_recovery_say_so() {
    let server = MatrixMockServer::new().await;
    server.mock_crypto_endpoints_preset().await;
    stateful_storage(&server).await;
    let phone = session(&server, "PHONE").await;
    assert!(matches!(
        recover(&phone, "EsTj 3yST y93F SLpB jJsz eAXc 2XzA ygD3 w69H fGaN TKBj jXEd").await,
        Err(RecoverError::NotSetUp)
    ));
}
