//! Calls against a real local server: Synapse, lk-jwt-service and LiveKit from
//! `scripts/call-stack up`. Ignored in normal runs; run them with
//!
//!   scripts/call-stack up
//!   scripts/dev cargo test --workspace --test core live_ -- --ignored --nocapture
//!
//! `TESSERA_LIVE_HS` points elsewhere (default `http://localhost:18008`); the
//! server needs the users `alice` and `bob` with the password `tessera`.

use std::future::Future;
use std::ops::ControlFlow;
use std::sync::Arc;
use std::time::Duration;

use base64::Engine as _;
use matrix_sdk::RoomState;
use matrix_sdk::ruma::RoomId;
use tempfile::TempDir;
use tessera_core::Tessera;
use tessera_core::call_keys::MediaKey;
use tessera_core::calls::{CallKind, CallSession, RingEvent};
use tokio::sync::mpsc;

const PASSWORD: &str = "tessera";

fn homeserver() -> String {
    std::env::var("TESSERA_LIVE_HS").unwrap_or_else(|_| "http://localhost:18008".into())
}

/// A fresh device of `user`, syncing.
async fn device(user: &str) -> (Arc<Tessera>, TempDir) {
    let dir = TempDir::new().unwrap();
    let t = Tessera::login_password(dir.path(), &homeserver(), user, PASSWORD)
        .await
        .unwrap_or_else(|e| panic!("login as {user} failed (is `scripts/call-stack up` running?): {e:#}"));
    t.start_sync().await;
    (Arc::new(t), dir)
}

/// Polls `check` until it gives something, or fails after `secs` seconds.
async fn eventually<T, F, Fut>(what: &str, secs: u64, mut check: F) -> T
where
    F: FnMut() -> Fut,
    Fut: Future<Output = Option<T>>,
{
    let deadline = tokio::time::Instant::now() + Duration::from_secs(secs);
    loop {
        if let Some(v) = check().await {
            return v;
        }
        assert!(tokio::time::Instant::now() < deadline, "timed out waiting for: {what}");
        tokio::time::sleep(Duration::from_millis(200)).await;
    }
}

/// The LiveKit identity a JWT is for (`sub`).
fn jwt_identity(jwt: &str) -> String {
    let payload = jwt.split('.').nth(1).expect("a JWT");
    let json =
        base64::engine::general_purpose::URL_SAFE_NO_PAD.decode(payload.trim_end_matches('=')).unwrap();
    let claims: serde_json::Value = serde_json::from_slice(&json).unwrap();
    claims["sub"].as_str().unwrap().to_owned()
}

/// Collects a call's media keys as they come.
struct Keys {
    seen: Vec<MediaKey>,
    rx: tokio::sync::broadcast::Receiver<MediaKey>,
}

impl Keys {
    fn of(call: &CallSession) -> Self {
        let (seen, rx) = call.media_keys().expect("an encrypted call");
        Self { seen, rx }
    }

    fn drain(&mut self) {
        while let Ok(k) = self.rx.try_recv() {
            self.seen.push(k);
        }
    }

    async fn wait_for(&mut self, what: &str, secs: u64, pred: impl Fn(&MediaKey) -> bool) -> MediaKey {
        let deadline = tokio::time::Instant::now() + Duration::from_secs(secs);
        loop {
            self.drain();
            if let Some(k) = self.seen.iter().find(|k| pred(k)) {
                return k.clone();
            }
            assert!(tokio::time::Instant::now() < deadline, "timed out waiting for key: {what}");
            tokio::time::sleep(Duration::from_millis(200)).await;
        }
    }
}

fn participants(t: &Tessera, room: &str) -> Vec<String> {
    let mut p = t.call_participants(room).unwrap_or_default();
    p.sort();
    p
}

#[tokio::test(flavor = "multi_thread")]
#[ignore = "needs `scripts/call-stack up`"]
async fn live_encrypted_dm_call_rings_connects_and_exchanges_keys() {
    let (alice, _a) = device("alice").await;
    let (bob, _b) = device("bob").await;
    let alice_id = alice.user_id();
    let bob_id = bob.user_id();
    println!("alice = {alice_id}, bob = {bob_id}");

    // A fresh encrypted DM (not open_direct_chat: earlier runs left some).
    let room = alice
        .client()
        .create_dm(<&matrix_sdk::ruma::UserId>::try_from(bob_id.as_str()).unwrap())
        .await
        .unwrap();
    let room_id = room.room_id().to_string();
    let rid = <&RoomId>::try_from(room_id.as_str()).unwrap().to_owned();
    eventually("bob sees the invite", 30, || {
        let bob = bob.clone();
        let rid = rid.clone();
        async move { bob.client().get_room(&rid).filter(|r| r.state() == RoomState::Invited).map(|_| ()) }
    })
    .await;
    bob.accept_invite(&room_id).await.unwrap();
    eventually("alice sees bob joined, the room encrypted", 30, || {
        let alice = alice.clone();
        let rid = rid.clone();
        async move {
            let room = alice.client().get_room(&rid)?;
            let joined = room.joined_members_count() == 2;
            (joined && room.encryption_state().is_encrypted()).then_some(())
        }
    })
    .await;
    println!("room {room_id} ready");

    // Bob listens for rings.
    let (ring_tx, mut rings) = mpsc::unbounded_channel();
    let ring_watch = tokio::spawn({
        let bob = bob.clone();
        async move {
            bob.watch_rings(|r| {
                let _ = ring_tx.send(r);
                ControlFlow::Continue(())
            })
            .await
        }
    });

    assert!(alice.calls_available().await, "the server offers no LiveKit service");

    // Alice starts a video call: membership, JWT, ring.
    let alice_call = alice.join_call(&room_id, CallKind::Video).await.expect("alice joins");
    let lk = alice_call.livekit().clone();
    let alice_device = alice.client().device_id().unwrap().to_string();
    assert_eq!(jwt_identity(&lk.jwt), format!("{alice_id}:{alice_device}"));
    assert!(alice_call.encrypted());
    println!("alice in the call at {}", lk.url);

    let ring = tokio::time::timeout(Duration::from_secs(20), async {
        loop {
            match rings.recv().await {
                Some(RingEvent::Ringing(call)) if call.room_id == room_id => return call,
                Some(_) => {}
                None => panic!("ring watch ended"),
            }
        }
    })
    .await
    .expect("bob's phone rings");
    assert_eq!(ring.sender_id, alice_id);
    assert!(ring.video);
    println!("bob rings: {ring:?}");

    eventually("bob sees alice in the call", 20, || {
        let p = participants(&bob, &room_id);
        let alice_id = alice_id.clone();
        async move { (p == vec![alice_id]).then_some(()) }
    })
    .await;

    // Bob answers: same LiveKit server, his own identity.
    let bob_call = bob.join_call(&room_id, CallKind::Video).await.expect("bob joins");
    let bob_device = bob.client().device_id().unwrap().to_string();
    assert_eq!(bob_call.livekit().url, lk.url, "both in the same SFU");
    assert_eq!(jwt_identity(&bob_call.livekit().jwt), format!("{bob_id}:{bob_device}"));
    let mut both = vec![alice_id.clone(), bob_id.clone()];
    both.sort();
    for (who, t) in [("alice", &alice), ("bob", &bob)] {
        eventually(&format!("{who} sees both in the call"), 20, || {
            let p = participants(t, &room_id);
            let both = both.clone();
            async move { (p == both).then_some(()) }
        })
        .await;
    }
    println!("both in the call");

    // Media keys: each gets the other's, Olm-encrypted, and they match.
    let alice_identity = format!("{alice_id}:{alice_device}");
    let bob_identity = format!("{bob_id}:{bob_device}");
    let mut alice_keys = Keys::of(&alice_call);
    let mut bob_keys = Keys::of(&bob_call);
    let alice_own = alice_keys.wait_for("alice's own", 5, |k| k.own).await;
    let bob_own = bob_keys.wait_for("bob's own", 5, |k| k.own).await;
    let at_bob =
        bob_keys.wait_for("alice's key at bob", 30, |k| !k.own && k.participant == alice_identity).await;
    let at_alice =
        alice_keys.wait_for("bob's key at alice", 30, |k| !k.own && k.participant == bob_identity).await;
    assert_eq!((at_bob.index, &at_bob.key), (alice_own.index, &alice_own.key));
    assert_eq!((at_alice.index, &at_alice.key), (bob_own.index, &bob_own.key));
    println!("keys exchanged");

    // Alice hangs up: bob is alone and moves on to a new key (index 1).
    alice_call.leave().await.unwrap();
    eventually("bob sees alice leave", 20, || {
        let p = participants(&bob, &room_id);
        let bob_id = bob_id.clone();
        async move { (p == vec![bob_id]).then_some(()) }
    })
    .await;
    let rotated = bob_keys.wait_for("bob's next key", 15, |k| k.own && k.index == 1).await;
    assert_ne!(rotated.key, bob_own.key);
    println!("alice left, bob rotated his key");

    // Bob's app UI dies, the process doesn't (Android, swiped away): its
    // heartbeats stop, the membership isn't kept alive, the delayed leave
    // takes him out.
    bob_call.heartbeat();
    eventually("the server ends bob's membership (no more heartbeats)", 45, || {
        let p = participants(&alice, &room_id);
        async move { p.is_empty().then_some(()) }
    })
    .await;
    println!("bob's membership ended by the delayed leave");

    drop(bob_call);
    ring_watch.abort();
    alice.stop_sync().await;
    bob.stop_sync().await;
}

/// A late push for a message read on another device shows nothing; one for
/// an unread message still shows. (The push engine doesn't sync: it asks the
/// server for the receipts.)
#[tokio::test]
#[ignore]
async fn live_push_skips_messages_read_elsewhere() {
    use matrix_sdk::ruma::api::client::receipt::create_receipt::v3::ReceiptType;
    use matrix_sdk::ruma::api::client::room::create_room::v3::Request as CreateRoom;
    use matrix_sdk::ruma::events::receipt::ReceiptThread;
    use matrix_sdk::ruma::events::room::message::RoomMessageEventContent;

    let (alice, _a) = device("alice").await;
    let (bob, _b) = device("bob").await;
    let bob_id = bob.client().user_id().unwrap().to_owned();
    let mut request = CreateRoom::new();
    request.invite = vec![bob_id];
    let room = alice.client().create_room(request).await.unwrap();
    let room_id = room.room_id().to_owned();
    let bob_room = eventually("bob is invited", 20, || {
        let c = bob.client().clone();
        let id = room_id.clone();
        async move { c.get_room(&id) }
    })
    .await;
    bob_room.join().await.unwrap();
    eventually("bob joined", 20, || {
        let room = room.clone();
        let bob = bob.client().user_id().unwrap().to_owned();
        async move {
            room.get_member(&bob)
                .await
                .ok()
                .flatten()
                .filter(|m| m.membership() == &matrix_sdk::ruma::events::room::member::MembershipState::Join)
        }
    })
    .await;
    let one = bob_room.send(RoomMessageEventContent::text_plain("one")).await.unwrap().response.event_id;
    let two = bob_room.send(RoomMessageEventContent::text_plain("two")).await.unwrap().response.event_id;
    // Read up to "one" on alice's other device.
    room.send_single_receipt(ReceiptType::Read, ReceiptThread::Unthreaded, one.clone()).await.unwrap();

    // The phone: a device of its own that never syncs.
    let dir = TempDir::new().unwrap();
    let phone = Tessera::login_password(dir.path(), &homeserver(), "alice", PASSWORD).await.unwrap();
    let push = |event: &matrix_sdk::ruma::EventId| {
        serde_json::json!({"notification": {"room_id": room_id, "event_id": event}}).to_string().into_bytes()
    };
    assert!(phone.notification_for_push(&push(&one)).await.unwrap().is_none(), "read elsewhere");
    let n = phone.notification_for_push(&push(&two)).await.unwrap().expect("unread: shows");
    assert_eq!(n.body, "two");

    // Answered on the other device: read too.
    let three = bob_room.send(RoomMessageEventContent::text_plain("three")).await.unwrap().response.event_id;
    room.send(RoomMessageEventContent::text_plain("ok")).await.unwrap();
    assert!(phone.notification_for_push(&push(&three)).await.unwrap().is_none(), "answered elsewhere");
}
