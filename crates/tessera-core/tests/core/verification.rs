//! Emoji verification between two sessions of one account, over the mock server
//! with real crypto on both ends.

use std::ops::ControlFlow;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use matrix_sdk::Client;
use matrix_sdk::ruma::serde::Raw;
use matrix_sdk::ruma::{DeviceId, UserId};
use matrix_sdk::test_utils::mocks::MatrixMockServer;
use matrix_sdk::test_utils::mocks::encryption::PendingToDeviceMessages;
use serde_json::{Value, json};
use tessera_core::security::{Verification, VerificationStep, watch_requests};
use tokio::sync::mpsc;
use wiremock::matchers::{method, path_regex};
use wiremock::{Mock, MockGuard, Request, ResponseTemplate};

fn alice() -> &'static UserId {
    <&UserId>::try_from("@alice:example.org").unwrap()
}

fn device(id: &str) -> &DeviceId {
    id.into()
}

/// Two sessions of Alice that know each other; the first has a cross-signing identity.
async fn two_sessions(server: &MatrixMockServer) -> (Client, Client) {
    server.mock_crypto_endpoints_preset().await;
    let laptop = server.client_builder_for_crypto_end_to_end(alice(), device("LAPTOP")).build().await;
    server.mock_sync().ok_and_run(&laptop, |_| {}).await;
    laptop.encryption().bootstrap_cross_signing(None).await.unwrap();

    let phone = server.set_up_new_device_for_encryption(&laptop, device("PHONE"), vec![]).await;
    phone.update_tracked_users_for_testing([alice()]).await;
    server.mock_sync().ok_and_run(&phone, |_| {}).await;
    server
        .mock_sync()
        .ok_and_run(&laptop, |b| {
            b.add_change_device(alice());
        })
        .await;
    (laptop, phone)
}

/// Captures `/sendToDevice` from Alice's sessions into `queue`. Unlike the SDK
/// helper, this also handles `*` (all devices), which secret requests use.
async fn capture(server: &MatrixMockServer, queue: Arc<Mutex<PendingToDeviceMessages>>) -> MockGuard {
    Mock::given(method("PUT"))
        .and(path_regex(r"^/_matrix/client/.*/sendToDevice/([^/]+)/.*"))
        .respond_with(move |req: &Request| {
            let body: Value = req.body_json().unwrap();
            let event_type = req.url.path_segments().unwrap().rev().nth(1).unwrap().to_owned();
            let mut q = queue.lock().unwrap();
            for (user, devices) in body["messages"].as_object().unwrap() {
                for (target, content) in devices.as_object().unwrap() {
                    let targets: Vec<&str> =
                        if target == "*" { vec!["LAPTOP", "PHONE"] } else { vec![target.as_str()] };
                    for d in targets {
                        let event = json!({ "sender": user, "type": event_type, "content": content });
                        q.entry(<&UserId>::try_from(user.as_str()).unwrap().to_owned())
                            .or_default()
                            .entry(d.into())
                            .or_default()
                            .push(Raw::from_json(serde_json::value::to_raw_value(&event).unwrap()));
                    }
                }
            }
            ResponseTemplate::new(200).set_body_json(json!({}))
        })
        .mount_as_scoped(server.server())
        .await
}

/// Delivers queued to-device messages to `to`, removing them from the queue.
async fn deliver(
    server: &MatrixMockServer,
    queue: &Arc<Mutex<PendingToDeviceMessages>>,
    to: &Client,
) -> bool {
    let pending = {
        let mut q = queue.lock().unwrap();
        q.get_mut(to.user_id().unwrap())
            .and_then(|by_device| by_device.remove(to.device_id().unwrap()))
            .unwrap_or_default()
    };
    let any = !pending.is_empty();
    for message in pending {
        server
            .mock_sync()
            .ok_and_run(to, |b| {
                b.add_to_device_event(message.deserialize_as().unwrap());
            })
            .await;
    }
    any
}

fn watch(v: Arc<Verification>) -> mpsc::UnboundedReceiver<VerificationStep> {
    let (tx, rx) = mpsc::unbounded_channel();
    tokio::spawn(async move {
        v.watch(|step| match tx.send(step) {
            Ok(()) => ControlFlow::Continue(()),
            Err(_) => ControlFlow::Break(()),
        })
        .await;
    });
    rx
}

/// Shuttles messages until `rx` yields a step matching `want`.
async fn until(
    server: &MatrixMockServer,
    queue: &Arc<Mutex<PendingToDeviceMessages>>,
    clients: [&Client; 2],
    rx: &mut mpsc::UnboundedReceiver<VerificationStep>,
    want: impl Fn(&VerificationStep) -> bool,
) -> VerificationStep {
    let deadline = tokio::time::Instant::now() + Duration::from_secs(10);
    let mut seen = Vec::new();
    loop {
        while let Ok(step) = rx.try_recv() {
            seen.push(step.clone());
            if want(&step) {
                return step;
            }
            if let VerificationStep::Cancelled(reason) = step {
                panic!("cancelled: {reason}");
            }
        }
        for c in clients {
            deliver(server, queue, c).await;
        }
        assert!(tokio::time::Instant::now() < deadline, "timed out; steps seen: {seen:?}");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
}

#[tokio::test]
async fn sessions_verify_each_other_by_emoji() {
    let server = MatrixMockServer::new().await;
    let (laptop, phone) = two_sessions(&server).await;
    let queue = Arc::new(Mutex::new(PendingToDeviceMessages::default()));
    let _capture = capture(&server, queue.clone()).await;

    // The laptop listens for requests from Alice's other sessions.
    let (incoming_tx, mut incoming_rx) = mpsc::unbounded_channel();
    let listener = laptop.clone();
    tokio::spawn(async move {
        watch_requests(&listener, move |v| match incoming_tx.send(v) {
            Ok(()) => ControlFlow::Continue(()),
            Err(_) => ControlFlow::Break(()),
        })
        .await;
    });

    // The new phone asks to be confirmed.
    let phone_v = Arc::new(Verification::request_self(&phone).await.unwrap());
    let mut phone_steps = watch(phone_v.clone());
    let clients = [&laptop, &phone];

    let laptop_v = loop {
        deliver(&server, &queue, &laptop).await;
        if let Ok(v) = incoming_rx.try_recv() {
            break Arc::new(v);
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    };
    let mut laptop_steps = watch(laptop_v.clone());
    until(&server, &queue, clients, &mut laptop_steps, |s| *s == VerificationStep::Incoming).await;
    laptop_v.accept().await.unwrap();

    let VerificationStep::Compare(on_phone) =
        until(&server, &queue, clients, &mut phone_steps, |s| matches!(s, VerificationStep::Compare(_)))
            .await
    else {
        unreachable!()
    };
    let VerificationStep::Compare(on_laptop) =
        until(&server, &queue, clients, &mut laptop_steps, |s| matches!(s, VerificationStep::Compare(_)))
            .await
    else {
        unreachable!()
    };
    assert_eq!(on_phone.len(), 7);
    assert_eq!(on_phone, on_laptop, "both screens show the same emoji");

    phone_v.confirm().await.unwrap();
    laptop_v.confirm().await.unwrap();
    until(&server, &queue, clients, &mut phone_steps, |s| *s == VerificationStep::Done).await;
    until(&server, &queue, clients, &mut laptop_steps, |s| *s == VerificationStep::Done).await;

    let phone_device = laptop.encryption().get_device(alice(), device("PHONE")).await.unwrap().unwrap();
    assert!(phone_device.is_verified(), "the laptop now trusts the phone");
}

#[tokio::test]
async fn a_mismatch_cancels_on_both_sides() {
    let server = MatrixMockServer::new().await;
    let (laptop, phone) = two_sessions(&server).await;
    let queue = Arc::new(Mutex::new(PendingToDeviceMessages::default()));
    let _capture = capture(&server, queue.clone()).await;

    let (incoming_tx, mut incoming_rx) = mpsc::unbounded_channel();
    let listener = laptop.clone();
    tokio::spawn(async move {
        watch_requests(&listener, move |v| match incoming_tx.send(v) {
            Ok(()) => ControlFlow::Continue(()),
            Err(_) => ControlFlow::Break(()),
        })
        .await;
    });

    let phone_v = Arc::new(Verification::request_self(&phone).await.unwrap());
    let mut phone_steps = watch(phone_v.clone());
    let clients = [&laptop, &phone];
    let laptop_v = loop {
        deliver(&server, &queue, &laptop).await;
        if let Ok(v) = incoming_rx.try_recv() {
            break Arc::new(v);
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    };
    let mut laptop_steps = watch(laptop_v.clone());
    until(&server, &queue, clients, &mut laptop_steps, |s| *s == VerificationStep::Incoming).await;
    laptop_v.accept().await.unwrap();
    until(&server, &queue, clients, &mut phone_steps, |s| matches!(s, VerificationStep::Compare(_))).await;

    phone_v.mismatch().await.unwrap();
    for c in clients {
        deliver(&server, &queue, c).await;
    }
    let cancelled = loop {
        deliver(&server, &queue, &laptop).await;
        match laptop_steps.try_recv() {
            Ok(VerificationStep::Cancelled(reason)) => break reason,
            Ok(_) | Err(_) => tokio::time::sleep(Duration::from_millis(20)).await,
        }
    };
    assert!(!cancelled.is_empty());
    let phone_device = laptop.encryption().get_device(alice(), device("PHONE")).await.unwrap().unwrap();
    assert!(!phone_device.is_verified());
}
