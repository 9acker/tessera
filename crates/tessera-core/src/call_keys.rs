//! End-to-end encrypted call media: the per-participant keys, exchanged the way
//! Element Call does (matrix-js-sdk's to-device key transport).
//!
//! Each device in a call encrypts its media with its own random 16-byte key and
//! sends it to every other device in the call as an Olm-encrypted to-device
//! event `io.element.call.encryption_keys`. A new member gets the current key;
//! when someone leaves, we make a new key (next index), send it to those left
//! and switch to it a few seconds later, so the one who left can't follow.
//!
//! The LiveKit side (Dart) derives the frame key with HKDF from these bytes and
//! knows participants by `@user:server:DEVICE`, the identity lk-jwt-service's
//! `/sfu/get` gives.

use std::collections::BTreeSet;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use base64::Engine as _;
use matrix_sdk::Room;
use matrix_sdk::deserialized_responses::{EncryptionInfo, RawAnySyncOrStrippedState};
use matrix_sdk::event_handler::EventHandlerDropGuard;
use matrix_sdk::ruma::events::{AnyToDeviceEvent, AnyToDeviceEventContent, StateEventType};
use matrix_sdk::ruma::serde::Raw;
use matrix_sdk::ruma::{MilliSecondsSinceUnixEpoch, OwnedDeviceId, OwnedUserId};
use serde::Deserialize;
use serde_json::json;
use tokio::sync::broadcast;
use tokio::task::JoinHandle;

use crate::calls::{MEMBER_EVENT, parse_membership};

const KEYS_EVENT: &str = "io.element.call.encryption_keys";
/// How long after sending a new key we start using it (Element Call's value).
const USE_KEY_DELAY: Duration = Duration::from_secs(5);

/// A key for decrypting (or, if `own`, encrypting) one participant's media.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MediaKey {
    /// LiveKit identity: `@user:server:DEVICE`.
    pub participant: String,
    pub index: u8,
    pub key: Vec<u8>,
    /// Ours: encrypt with this index from now on.
    pub own: bool,
}

/// Every key so far, and a channel for the ones still to come.
struct KeyLog {
    all: Mutex<Vec<MediaKey>>,
    tx: broadcast::Sender<MediaKey>,
}

impl KeyLog {
    fn push(&self, key: MediaKey) {
        let mut all = self.all.lock().unwrap();
        all.push(key.clone());
        let _ = self.tx.send(key);
    }
}

/// Exchanges media keys for our membership in `room`'s call while it lives.
pub struct CallKeys {
    log: Arc<KeyLog>,
    sharing: JoinHandle<()>,
    _receiving: EventHandlerDropGuard,
}

impl Drop for CallKeys {
    fn drop(&mut self) {
        self.sharing.abort();
    }
}

impl CallKeys {
    /// Starts listening for the others' keys and sending ours. Call before
    /// publishing the membership, so no key sent in reply is missed.
    pub fn start(room: Room) -> Self {
        let (tx, _) = broadcast::channel(64);
        let log = Arc::new(KeyLog { all: Mutex::new(Vec::new()), tx });
        let _receiving = receive(&room, log.clone());
        let sharing = tokio::spawn(share(room, log.clone()));
        Self { log, sharing, _receiving }
    }

    /// The keys known so far and the ones that follow. Our own key comes as soon
    /// as it should be used.
    pub fn subscribe(&self) -> (Vec<MediaKey>, broadcast::Receiver<MediaKey>) {
        let all = self.log.all.lock().unwrap();
        (all.clone(), self.log.tx.subscribe())
    }
}

/// A device in the call.
type Member = (OwnedUserId, OwnedDeviceId);

fn identity(user: &OwnedUserId, device: &OwnedDeviceId) -> String {
    format!("{user}:{device}")
}

/// Sends our key to every device in the call and keeps doing so as the call
/// changes.
async fn share(room: Room, log: Arc<KeyLog>) {
    let client = room.client();
    let (Some(me), Some(my_device)) = (client.user_id(), client.device_id()) else { return };
    let me = (me.to_owned(), my_device.to_owned());
    let mut index: u8 = 0;
    let mut key: [u8; 16] = rand::random();
    log.push(MediaKey { participant: identity(&me.0, &me.1), index, key: key.to_vec(), own: true });

    let mut infos = room.subscribe_info();
    let mut sent_to: BTreeSet<Member> = BTreeSet::new();
    loop {
        let members: BTreeSet<Member> = call_devices(&room).await.into_iter().filter(|m| *m != me).collect();
        let left = sent_to.difference(&members).next().is_some();
        let recipients: Vec<Member> = if left {
            // Someone who had our key left: a new key for the rest.
            index = index.wrapping_add(1);
            key = rand::random();
            let own = MediaKey { participant: identity(&me.0, &me.1), index, key: key.to_vec(), own: true };
            let log = log.clone();
            tokio::spawn(async move {
                tokio::time::sleep(USE_KEY_DELAY).await;
                log.push(own);
            });
            members.iter().cloned().collect()
        } else {
            members.difference(&sent_to).cloned().collect()
        };
        if !recipients.is_empty() {
            match send_key(&room, &recipients, index, &key).await {
                Ok(()) => sent_to = members,
                // Retried with the next change; the sync loop brings one soon.
                Err(e) => tracing::warn!("couldn't send the call key: {e:#}"),
            }
        } else {
            sent_to = members;
        }
        if infos.next().await.is_none() {
            return;
        }
    }
}

/// The devices with an active membership in the room's call.
async fn call_devices(room: &Room) -> Vec<Member> {
    let now = u64::from(MilliSecondsSinceUnixEpoch::now().get());
    let Ok(events) = room.get_state_events(StateEventType::from(MEMBER_EVENT)).await else {
        return Vec::new();
    };
    events
        .iter()
        .filter_map(|e| match e {
            RawAnySyncOrStrippedState::Sync(raw) => parse_membership(raw.json().get()),
            RawAnySyncOrStrippedState::Stripped(_) => None,
        })
        .filter(|m| m.expires_at > now)
        .filter_map(|m| Some((m.user.clone()?, m.device.clone()?)))
        .collect()
}

async fn send_key(room: &Room, to: &[Member], index: u8, key: &[u8; 16]) -> anyhow::Result<()> {
    let client = room.client();
    let encryption = client.encryption();
    let device_id = client.device_id().map(ToOwned::to_owned);
    let mut devices = Vec::new();
    for (user, device) in to {
        match encryption.get_device(user, device).await? {
            Some(d) => devices.push(d),
            None => tracing::warn!(%user, %device, "call member's device keys unknown; no media key sent"),
        }
    }
    if devices.is_empty() {
        return Ok(());
    }
    let content = json!({
        "keys": { "index": index, "key": base64::engine::general_purpose::STANDARD_NO_PAD.encode(key) },
        "member": { "claimed_device_id": device_id },
        "room_id": room.room_id(),
        "session": { "application": "m.call", "call_id": "", "scope": "m.room" },
        "sent_ts": MilliSecondsSinceUnixEpoch::now(),
    });
    let content: Raw<AnyToDeviceEventContent> = Raw::new(&content)?.cast_unchecked();
    let failed = encryption
        .encrypt_and_send_raw_to_device(
            devices.iter().collect(),
            KEYS_EVENT,
            content,
            matrix_sdk_crypto::CollectStrategy::AllDevices,
        )
        .await?;
    for (user, device) in failed {
        tracing::warn!(%user, %device, "call key not delivered");
    }
    Ok(())
}

#[derive(Deserialize)]
struct KeysEvent {
    #[serde(rename = "type")]
    kind: String,
    content: KeysContent,
}

#[derive(Deserialize)]
struct KeysContent {
    keys: KeyContent,
    member: ClaimedMember,
    room_id: String,
}

#[derive(Deserialize)]
struct KeyContent {
    index: u8,
    key: String,
}

#[derive(Deserialize)]
struct ClaimedMember {
    claimed_device_id: OwnedDeviceId,
}

/// Listens for the others' keys for this room's call.
fn receive(room: &Room, log: Arc<KeyLog>) -> EventHandlerDropGuard {
    let client = room.client();
    let room_id = room.room_id().to_owned();
    let handle = client.add_event_handler(move |raw: Raw<AnyToDeviceEvent>, info: Option<EncryptionInfo>| {
        let log = log.clone();
        let room_id = room_id.clone();
        async move {
            let Ok(event) = raw.deserialize_as_unchecked::<KeysEvent>() else { return };
            if event.kind != KEYS_EVENT || event.content.room_id != room_id.as_str() {
                return;
            }
            // Only from Olm: the sending device is then known for sure.
            let Some(EncryptionInfo { sender, sender_device: Some(device), .. }) = info else {
                tracing::warn!("ignoring an unencrypted call key");
                return;
            };
            if device != event.content.member.claimed_device_id {
                tracing::warn!(%sender, %device, "call key claims another device; ignored");
                return;
            }
            let Some(key) = decode_key(&event.content.keys.key) else {
                tracing::warn!(%sender, "malformed call key");
                return;
            };
            log.push(MediaKey {
                participant: identity(&sender, &device),
                index: event.content.keys.index,
                key,
                own: false,
            });
        }
    });
    client.event_handler_drop_guard(handle)
}

/// Keys are unpadded standard base64; be lenient about padding and URL-safe ones.
fn decode_key(key: &str) -> Option<Vec<u8>> {
    use base64::engine::general_purpose::{STANDARD_NO_PAD, URL_SAFE_NO_PAD};
    let trimmed = key.trim_end_matches('=');
    STANDARD_NO_PAD.decode(trimmed).or_else(|_| URL_SAFE_NO_PAD.decode(trimmed)).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keys_decode_with_or_without_padding() {
        let bytes: Vec<u8> = (0..16).collect();
        let unpadded = base64::engine::general_purpose::STANDARD_NO_PAD.encode(&bytes);
        assert_eq!(decode_key(&unpadded), Some(bytes.clone()));
        assert_eq!(decode_key(&format!("{unpadded}==")), Some(bytes.clone()));
        assert_eq!(decode_key("not base64!"), None);
    }
}
