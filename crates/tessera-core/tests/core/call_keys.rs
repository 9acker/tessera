//! Media keys for encrypted calls, between two real crypto clients.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use matrix_sdk::ruma::events::AnySyncStateEvent;
use matrix_sdk::ruma::room_id;
use matrix_sdk::ruma::serde::Raw;
use matrix_sdk::test_utils::mocks::MatrixMockServer;
use matrix_sdk::test_utils::mocks::encryption::PendingToDeviceMessages;
use matrix_sdk_test::JoinedRoomBuilder;
use serde_json::json;
use tessera_core::call_keys::{CallKeys, MediaKey};

fn now_ms() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_millis() as u64
}

fn event(kind: &str, key: &str, sender: &str, content: serde_json::Value, n: u64) -> Raw<AnySyncStateEvent> {
    serde_json::from_value(json!({
        "type": kind, "state_key": key, "sender": sender, "content": content,
        "event_id": format!("$e{n}"), "origin_server_ts": now_ms() - 1_000 + n,
    }))
    .unwrap()
}

fn membership(user: &str, device: &str, n: u64) -> Raw<AnySyncStateEvent> {
    event(
        "org.matrix.msc3401.call.member",
        &format!("_{user}_{device}_m.call"),
        user,
        json!({
            "application": "m.call", "call_id": "", "scope": "m.room", "device_id": device,
            "expires": 14_400_000,
            "focus_active": { "type": "livekit", "focus_selection": "oldest_membership" },
            "foci_preferred": [{ "type": "livekit", "livekit_service_url": "https://lk.example.org" }],
        }),
        n,
    )
}

async fn wait_for(keys: &CallKeys, what: impl Fn(&MediaKey) -> bool) -> MediaKey {
    let (known, mut more) = keys.subscribe();
    if let Some(k) = known.into_iter().find(|k| what(k)) {
        return k;
    }
    tokio::time::timeout(Duration::from_secs(10), async {
        loop {
            let k = more.recv().await.unwrap();
            if what(&k) {
                return k;
            }
        }
    })
    .await
    .expect("key never came")
}

#[tokio::test]
async fn media_keys_reach_the_other_device_olm_encrypted() {
    let server = MatrixMockServer::new().await;
    server.mock_crypto_endpoints_preset().await;
    let (alice, bob) = server.set_up_alice_and_bob_for_encryption().await;
    let room = room_id!("!call:example.org");
    for client in [&alice, &bob] {
        let builder = JoinedRoomBuilder::new(room)
            .add_state_event(event(
                "m.room.encryption",
                "",
                "@alice:example.org",
                json!({ "algorithm": "m.megolm.v1.aes-sha2" }),
                0,
            ))
            .add_state_event(membership("@alice:example.org", "4L1C3", 1))
            .add_state_event(membership("@bob:example.org", "B0B0B0B0B", 2));
        server.sync_room(client, builder).await;
    }

    // Everything sent to devices is held back here until synced to the recipient.
    let queue: Arc<Mutex<PendingToDeviceMessages>> = Default::default();
    let _capture = server.capture_put_to_device_traffic(alice.user_id().unwrap(), queue.clone()).await;

    let bob_keys = CallKeys::start(bob.get_room(room).unwrap());
    let alice_keys = CallKeys::start(alice.get_room(room).unwrap());
    let alice_own = wait_for(&alice_keys, |k| k.own).await;
    assert_eq!(alice_own.participant, "@alice:example.org:4L1C3");
    assert_eq!((alice_own.index, alice_own.key.len()), (0, 16));

    // Wait until Alice's key for Bob went out, then let Bob sync it.
    tokio::time::timeout(Duration::from_secs(10), async {
        loop {
            let for_bob = queue
                .lock()
                .unwrap()
                .get(bob.user_id().unwrap())
                .is_some_and(|devices| devices.values().any(|m| !m.is_empty()));
            if for_bob {
                break;
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .expect("alice never sent her key");
    {
        let queue = queue.lock().unwrap();
        let sent = &queue[bob.user_id().unwrap()].values().next().unwrap()[0];
        let sent = sent.json().get();
        assert!(sent.contains("m.room.encrypted"), "keys travel Olm-encrypted: {sent}");
    }
    server.sync_back_pending_to_device_messages(queue.clone(), &bob).await;

    let got = wait_for(&bob_keys, |k| !k.own).await;
    assert_eq!(got, MediaKey { own: false, ..alice_own });
}
