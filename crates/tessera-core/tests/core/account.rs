//! The own account: name and sessions (list, rename, sign out with password).

use crate::common;

use serde_json::{Value, json};
use tessera_core::Tessera;
use tessera_core::account::SignOutError;
use wiremock::matchers::{body_partial_json, method, path};
use wiremock::{Mock, Request, ResponseTemplate};

#[tokio::test]
async fn sessions_are_listed_renamed_and_signed_out_with_the_password() {
    let server = common::server_with_sliding_sync().await;
    server.mock_login().ok().mount().await;
    let dir = tempfile::tempdir().unwrap();
    let tessera = Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();
    let me = tessera.client().device_id().unwrap().to_string();

    Mock::given(method("GET"))
        .and(path("/_matrix/client/v3/devices"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({ "devices": [
            { "device_id": "OLD", "display_name": "Laptop", "last_seen_ts": 1_000 },
            { "device_id": "PHONE", "display_name": "Phone", "last_seen_ts": 5_000, "last_seen_ip": "10.0.0.1" },
            { "device_id": me, "display_name": "Tessera", "last_seen_ts": 2_000 },
        ]})))
        .mount(server.server())
        .await;
    let sessions = tessera.sessions().await.unwrap();
    let order: Vec<_> = sessions.iter().map(|s| (s.device_id.as_str(), s.is_current)).collect();
    assert_eq!(order, [(me.as_str(), true), ("PHONE", false), ("OLD", false)], "this one, then newest");
    assert_eq!(sessions[1].last_seen_ip.as_deref(), Some("10.0.0.1"));

    Mock::given(method("PUT"))
        .and(path("/_matrix/client/v3/devices/PHONE"))
        .and(body_partial_json(json!({ "display_name": "Work phone" })))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({})))
        .expect(1)
        .mount(server.server())
        .await;
    tessera.rename_session("PHONE", " Work phone ").await.unwrap();

    // Like Synapse: user-interactive auth with the password.
    Mock::given(method("POST"))
        .and(path("/_matrix/client/v3/delete_devices"))
        .respond_with(|req: &Request| {
            let body: Value = req.body_json().unwrap();
            let challenge = |error: Option<&str>| {
                let mut b =
                    json!({ "flows": [{ "stages": ["m.login.password"] }], "params": {}, "session": "s1" });
                if let Some(e) = error {
                    b["errcode"] = json!("M_FORBIDDEN");
                    b["error"] = json!(e);
                }
                ResponseTemplate::new(401).set_body_json(b)
            };
            match body["auth"]["password"].as_str() {
                None => challenge(None),
                Some("pw") if body["auth"]["session"] == "s1" => {
                    ResponseTemplate::new(200).set_body_json(json!({}))
                }
                Some(_) => challenge(Some("Invalid password")),
            }
        })
        .mount(server.server())
        .await;
    assert!(matches!(tessera.sign_out_session("OLD", None).await, Err(SignOutError::PasswordNeeded)));
    assert!(matches!(tessera.sign_out_session("OLD", Some("nope")).await, Err(SignOutError::WrongPassword)));
    tessera.sign_out_session("OLD", Some("pw")).await.unwrap();
}
