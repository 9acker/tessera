//! Calls: the Matrix side of MatrixRTC (MSC4143), the way Element Call and
//! Element X do it, so Tessera can share a call with them.
//!
//! - Who is in a call: `org.matrix.msc3401.call.member` state events, one per
//!   device (`_@user:server_DEVICE_m.call`). matrix-sdk tracks them per room
//!   (sliding sync has them in its required state).
//! - Media goes through a LiveKit SFU. Which one: the oldest member's preferred
//!   focus (`focus_selection: oldest_membership`), else the first LiveKit
//!   transport our homeserver advertises. A JWT for it comes from the SFU's
//!   lk-jwt-service in exchange for an OpenID token (`/sfu/get`; the LiveKit
//!   identity is then `@user:server:DEVICE`, which Element Call maps keys to).
//! - Leaving when the app dies: a delayed empty membership (MSC4140), restarted
//!   while we're in the call; the server sends it once we stop restarting.
//! - Ringing: an `m.rtc.notification` when we start a call (ring in DMs, a plain
//!   notification in groups).
//!
//! The media itself (LiveKit connection, E2EE frame keys) is not in here.

use std::sync::Arc;
use std::time::{Duration, Instant};

use anyhow::{Context, Result, bail};
use matrix_sdk::Room;
use matrix_sdk::deserialized_responses::RawAnySyncOrStrippedState;
use matrix_sdk::ruma::api::client::delayed_events::update_delayed_event::{UpdateAction, msc4140_v1};
use matrix_sdk::ruma::api::client::delayed_events::{DelayParameters, delayed_state_event};
use matrix_sdk::ruma::api::client::rtc::RtcTransport;
use matrix_sdk::ruma::events::rtc::notification::{
    CallIntent, NotificationType, RtcNotificationEventContent,
};
use matrix_sdk::ruma::events::{Mentions, StateEventType};
use matrix_sdk::ruma::serde::Raw;
use matrix_sdk::ruma::{
    EventId, MilliSecondsSinceUnixEpoch, OwnedDeviceId, OwnedEventId, OwnedUserId, RoomId,
};
use serde::Deserialize;
use serde_json::{Value, json};
use tokio::sync::Mutex;
use tokio::task::JoinHandle;

use crate::Tessera;
use crate::call_keys::{CallKeys, MediaKey};

/// The membership event type (the unstable name every client uses).
pub(crate) const MEMBER_EVENT: &str = "org.matrix.msc3401.call.member";
/// How long a membership is valid unless renewed.
const MEMBERSHIP_EXPIRES: Duration = Duration::from_secs(4 * 60 * 60);
/// Renew the membership this long before it expires.
const RENEW_BEFORE: Duration = Duration::from_secs(10 * 60);
/// How long the app may stay silent (no [`CallSession::heartbeat`]) before we
/// stop keeping its membership alive.
pub const HEARTBEAT_TIMEOUT: Duration = Duration::from_secs(20);
/// The delayed leave fires this long after our last sign of life
/// (Element Call's values).
const LEAVE_DELAY: Duration = Duration::from_secs(8);
const LEAVE_RESTART_EVERY: Duration = Duration::from_secs(5);
/// How long other devices ring.
const RING_LIFETIME: Duration = Duration::from_secs(30);

/// Audio-only or video call; other clients use it to pick the call screen.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CallKind {
    Voice,
    Video,
}

impl CallKind {
    fn intent(self) -> CallIntent {
        match self {
            CallKind::Voice => CallIntent::Audio,
            CallKind::Video => CallIntent::Video,
        }
    }
}

/// Where to connect the media: a LiveKit server and an access token for it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LiveKitAccess {
    /// `wss://` URL of the SFU.
    pub url: String,
    pub jwt: String,
}

/// Our membership in a call. Keep it while connected; [`CallSession::leave`]
/// ends it. Dropping it without leaving stops the keep-alive, so the server's
/// delayed leave takes us out within seconds.
pub struct CallSession {
    room: Room,
    access: LiveKitAccess,
    inner: Arc<Mutex<SessionState>>,
    keepalive: JoinHandle<()>,
    /// In encrypted chats: the media keys (no keys = unencrypted media).
    keys: Option<CallKeys>,
    direct: bool,
    ring: Option<OwnedEventId>,
    /// The app's last sign of life (see [`CallSession::heartbeat`]).
    heartbeat: Arc<std::sync::Mutex<Option<Instant>>>,
}

struct SessionState {
    delay_id: Option<String>,
    left: bool,
}

impl CallSession {
    pub fn room_id(&self) -> &RoomId {
        self.room.room_id()
    }

    pub fn livekit(&self) -> &LiveKitAccess {
        &self.access
    }

    /// Whether the media is end-to-end encrypted (it is in encrypted chats, like
    /// Element Call does).
    pub fn encrypted(&self) -> bool {
        self.keys.is_some()
    }

    /// The app is still there. Once called, it must be called again at least
    /// every [`HEARTBEAT_TIMEOUT`]; else we stop keeping the membership alive
    /// and the delayed leave ends it. For when the app's UI and media die but
    /// this process doesn't (Android keeps it for the call's foreground
    /// service when the app is swiped away).
    pub fn heartbeat(&self) {
        self.heartbeat_handle().beat();
    }

    /// [`CallSession::heartbeat`] without holding the session.
    pub fn heartbeat_handle(&self) -> Heartbeat {
        Heartbeat(self.heartbeat.clone())
    }

    /// A direct chat: the call is between two, and ends when one leaves.
    pub fn is_direct(&self) -> bool {
        self.direct
    }

    /// The ring we sent when starting the call (direct chats only): a decline
    /// refers to it.
    pub fn ring_event_id(&self) -> Option<&EventId> {
        self.ring.as_deref()
    }

    /// Media keys known so far and those to come; `None` when not encrypted.
    pub fn media_keys(&self) -> Option<(Vec<MediaKey>, tokio::sync::broadcast::Receiver<MediaKey>)> {
        self.keys.as_ref().map(CallKeys::subscribe)
    }

    /// Leaves the call: our membership is emptied (through the delayed leave
    /// when we have one, so it can't be sent twice).
    pub async fn leave(self) -> Result<()> {
        self.keepalive.abort();
        let mut state = self.inner.lock().await;
        if std::mem::replace(&mut state.left, true) {
            return Ok(());
        }
        if let Some(delay_id) = state.delay_id.take() {
            match update_delayed(&self.room.client(), &delay_id, UpdateAction::Send).await {
                Ok(()) => return Ok(()),
                Err(e) => tracing::warn!("sending the delayed call leave failed: {e}"),
            }
        }
        let (room, key) = (&self.room, member_state_key(&self.room)?);
        room.send_state_event_raw(MEMBER_EVENT, &key, json!({})).await?;
        Ok(())
    }
}

/// See [`CallSession::heartbeat`].
#[derive(Clone)]
pub struct Heartbeat(Arc<std::sync::Mutex<Option<Instant>>>);

impl Heartbeat {
    pub fn beat(&self) {
        *self.0.lock().unwrap() = Some(Instant::now());
    }
}

impl Drop for CallSession {
    fn drop(&mut self) {
        self.keepalive.abort();
    }
}

impl Tessera {
    /// Users in the chat's call, oldest member first, each once.
    pub fn call_participants(&self, room_id: &str) -> Result<Vec<String>> {
        let room = self.client().get_room(<&RoomId>::try_from(room_id)?).context("unknown chat")?;
        Ok(participants(&room))
    }

    /// Calls `on_change` with the chat's call participants now and whenever they
    /// change, until it returns `Break` or the room goes away.
    pub async fn watch_call(
        &self,
        room_id: &str,
        mut on_change: impl FnMut(Vec<String>) -> std::ops::ControlFlow<()>,
    ) -> Result<()> {
        let room = self.client().get_room(<&RoomId>::try_from(room_id)?).context("unknown chat")?;
        let mut infos = room.subscribe_info();
        let mut last = participants(&room);
        if on_change(last.clone()).is_break() {
            return Ok(());
        }
        while infos.next().await.is_some() {
            let now = participants(&room);
            if now != last {
                last = now.clone();
                if on_change(now).is_break() {
                    break;
                }
            }
        }
        Ok(())
    }

    /// Whether our homeserver offers a LiveKit server for calls.
    pub async fn calls_available(&self) -> bool {
        matches!(own_service_url(self.client()).await, Ok(Some(_)))
    }

    /// Joins (or starts) the chat's call. Starting one rings the other people.
    pub async fn join_call(&self, room_id: &str, kind: CallKind) -> Result<CallSession> {
        let room = self.client().get_room(<&RoomId>::try_from(room_id)?).context("unknown chat")?;
        let starting = participants(&room).is_empty();
        let service_url = match oldest_member_service_url(&room).await? {
            Some(url) => url,
            None => own_service_url(self.client()).await?.with_context(|| {
                let server = self.client().user_id().map(|u| u.server_name().to_string()).unwrap_or_default();
                format!(
                    "your server ({server}) can't start calls: it has no call service (LiveKit) set up. \
                     Calls others start still work, so ask them to call you."
                )
            })?,
        };
        let access = livekit_access(&room, &service_url).await?;

        let key = member_state_key(&room)?;
        let encrypted = match room.latest_encryption_state().await {
            Ok(state) => state.is_encrypted(),
            Err(e) => {
                tracing::warn!("encryption state unknown ({e}); going by what sync said");
                room.encryption_state().is_encrypted()
            }
        };
        let keys = encrypted.then(|| CallKeys::start(room.clone()));
        // The delayed leave first, so a crash right after joining still cleans up.
        // matrix-sdk's `into_delayed` uses a newer MSC4140 path than servers
        // (Synapse) and Element Call do: the delay as a query parameter.
        let delayed = delayed_state_event::msc4140::Request::new_raw(
            room.room_id().to_owned(),
            key.clone(),
            MEMBER_EVENT.into(),
            DelayParameters::Timeout { timeout: LEAVE_DELAY },
            Raw::from_json(serde_json::value::to_raw_value(&json!({}))?),
        );
        let delay_id = match self.client().send(delayed).await {
            Ok(response) => Some(response.delay_id),
            Err(e) => {
                tracing::info!("no delayed call leave (MSC4140): {e}");
                None
            }
        };
        let joined_at = MilliSecondsSinceUnixEpoch::now();
        let content = membership(&room, &service_url, kind, None, MEMBERSHIP_EXPIRES)?;
        let sent = room.send_state_event_raw(MEMBER_EVENT, &key, content).await?;

        let direct = room.is_direct().await.unwrap_or(false);
        let ring = if starting { ring(&room, &sent.event_id, kind, direct).await } else { None };

        let inner = Arc::new(Mutex::new(SessionState { delay_id, left: false }));
        let heartbeat = Arc::new(std::sync::Mutex::new(None));
        let keepalive = tokio::spawn(keep_alive(
            room.clone(),
            inner.clone(),
            heartbeat.clone(),
            service_url,
            kind,
            joined_at,
        ));
        Ok(CallSession { room, access, inner, keepalive, keys, direct, ring, heartbeat })
    }
}

/// Restarts the delayed leave and renews the membership before it expires.
async fn keep_alive(
    room: Room,
    state: Arc<Mutex<SessionState>>,
    heartbeat: Arc<std::sync::Mutex<Option<Instant>>>,
    service_url: String,
    kind: CallKind,
    joined_at: MilliSecondsSinceUnixEpoch,
) {
    let started = Instant::now();
    let mut valid_for = MEMBERSHIP_EXPIRES;
    let mut tick = tokio::time::interval(LEAVE_RESTART_EVERY);
    loop {
        tick.tick().await;
        let last_heard = *heartbeat.lock().unwrap();
        if last_heard.is_some_and(|t| t.elapsed() > HEARTBEAT_TIMEOUT) {
            tracing::warn!("the app stopped answering during a call; the delayed leave ends it");
            return;
        }
        let state = state.lock().await;
        if state.left {
            return;
        }
        if let Some(delay_id) = &state.delay_id
            && let Err(e) = update_delayed(&room.client(), delay_id, UpdateAction::Restart).await
        {
            tracing::warn!("restarting the delayed call leave failed: {e}");
        }
        if started.elapsed() + RENEW_BEFORE >= valid_for {
            // `expires` counts from `created_ts`, which stays the first join.
            valid_for = started.elapsed() + MEMBERSHIP_EXPIRES;
            let renewed = membership(&room, &service_url, kind, Some(joined_at), valid_for)
                .and_then(|content| Ok((member_state_key(&room)?, content)));
            match renewed {
                Ok((key, content)) => {
                    if let Err(e) = room.send_state_event_raw(MEMBER_EVENT, &key, content).await {
                        tracing::warn!("renewing the call membership failed: {e}");
                    }
                }
                Err(e) => tracing::warn!("renewing the call membership failed: {e}"),
            }
        }
    }
}

/// Restarts, sends or cancels a delayed event: the first MSC4140 revision's
/// endpoint (what Synapse has), else the newer one.
async fn update_delayed(client: &matrix_sdk::Client, delay_id: &str, action: UpdateAction) -> Result<()> {
    let v1 = msc4140_v1::Request::new(delay_id.to_owned(), action.clone());
    match client.send(v1).await {
        Ok(_) => Ok(()),
        Err(e) if e.is_endpoint_not_implemented() => {
            client.update_delayed_event(delay_id.to_owned(), action, None).await?;
            Ok(())
        }
        Err(e) => Err(e.into()),
    }
}

/// Users with an active call membership in `room`, oldest first, deduplicated.
fn participants(room: &Room) -> Vec<String> {
    let mut seen = std::collections::HashSet::new();
    room.active_room_call_participants()
        .into_iter()
        .filter(|u| seen.insert(u.clone()))
        .map(|u| u.to_string())
        .collect()
}

/// Our device's membership state key, in Element Call's format.
fn member_state_key(room: &Room) -> Result<String> {
    let client = room.client();
    let user = client.user_id().context("not logged in")?;
    let device = client.device_id().context("no device")?;
    Ok(format!("_{user}_{device}_m.call"))
}

/// The content of our call membership.
fn membership(
    room: &Room,
    service_url: &str,
    kind: CallKind,
    created_ts: Option<MilliSecondsSinceUnixEpoch>,
    expires: Duration,
) -> Result<Value> {
    let client = room.client();
    let device = client.device_id().context("no device")?;
    let mut content = json!({
        "application": "m.call",
        "call_id": "",
        "scope": "m.room",
        "device_id": device,
        "expires": expires.as_millis() as u64,
        "focus_active": { "type": "livekit", "focus_selection": "oldest_membership" },
        "foci_preferred": [{
            "type": "livekit",
            "livekit_service_url": service_url,
            "livekit_alias": room.room_id(),
        }],
        "m.call.intent": kind.intent().as_str(),
    });
    if let Some(ts) = created_ts {
        content["created_ts"] = json!(ts);
    }
    Ok(content)
}

/// One membership as found in room state, reduced to what focus selection needs.
#[derive(Debug, PartialEq)]
pub(crate) struct FoundMembership {
    pub(crate) user: Option<OwnedUserId>,
    pub(crate) device: Option<OwnedDeviceId>,
    /// When the member joined (ms since the epoch).
    pub(crate) joined: u64,
    pub(crate) expires_at: u64,
    pub(crate) service_url: Option<String>,
}

#[derive(Deserialize)]
struct RawMember {
    origin_server_ts: u64,
    sender: Option<OwnedUserId>,
    content: RawMemberContent,
}

#[derive(Deserialize)]
struct RawMemberContent {
    application: Option<String>,
    scope: Option<String>,
    device_id: Option<OwnedDeviceId>,
    created_ts: Option<u64>,
    expires: Option<u64>,
    #[serde(default)]
    foci_preferred: Vec<Value>,
}

/// Reads one `call.member` state event; `None` for empty (left) or other kinds.
pub(crate) fn parse_membership(json: &str) -> Option<FoundMembership> {
    let event: RawMember = serde_json::from_str(json).ok()?;
    let c = event.content;
    if c.application.as_deref() != Some("m.call") || c.scope.as_deref() != Some("m.room") {
        return None;
    }
    let joined = c.created_ts.unwrap_or(event.origin_server_ts).min(event.origin_server_ts);
    let expires_at = joined + c.expires.unwrap_or(MEMBERSHIP_EXPIRES.as_millis() as u64);
    let service_url = c.foci_preferred.iter().find_map(|focus| {
        let kind = focus.get("type")?.as_str()?;
        (kind == "livekit").then(|| focus.get("livekit_service_url")?.as_str().map(str::to_owned))?
    });
    Some(FoundMembership { user: event.sender, device: c.device_id, joined, expires_at, service_url })
}

/// The oldest active member's LiveKit service, which everyone in the call uses.
async fn oldest_member_service_url(room: &Room) -> Result<Option<String>> {
    let now = u64::from(MilliSecondsSinceUnixEpoch::now().get());
    let events = room.get_state_events(StateEventType::from(MEMBER_EVENT)).await?;
    let oldest = events
        .iter()
        .filter_map(|e| match e {
            RawAnySyncOrStrippedState::Sync(raw) => parse_membership(raw.json().get()),
            RawAnySyncOrStrippedState::Stripped(_) => None,
        })
        .filter(|m| m.expires_at > now)
        .min_by_key(|m| m.joined);
    Ok(oldest.and_then(|m| m.service_url))
}

/// Our homeserver's LiveKit JWT service (the legacy `livekit_service_url`).
async fn own_service_url(client: &matrix_sdk::Client) -> Result<Option<String>> {
    let transports = client.discover_rtc_transports().await?.unwrap_or_default();
    Ok(transports.iter().find_map(service_url))
}

#[allow(deprecated)] // `service_url` is what lk-jwt-service deployments advertise
fn service_url(transport: &RtcTransport) -> Option<String> {
    match transport {
        RtcTransport::LegacyLiveKit(t) => t.service_url.clone(),
        RtcTransport::LiveKit(t) => t.service_url.clone(),
        _ => None,
    }
}

/// Exchanges an OpenID token for a LiveKit JWT at `service_url`.
async fn livekit_access(room: &Room, service_url: &str) -> Result<LiveKitAccess> {
    let client = room.client();
    let device = client.device_id().context("no device")?;
    let openid = client.account().request_openid_token().await?;
    let body = json!({
        "room": room.room_id(),
        "openid_token": {
            "access_token": openid.access_token,
            "token_type": openid.token_type.as_str(),
            "matrix_server_name": openid.matrix_server_name,
            "expires_in": openid.expires_in.as_secs(),
        },
        "device_id": device,
    });
    let url = format!("{}/sfu/get", service_url.trim_end_matches('/'));
    let response = client
        .http_client()
        .raw()
        .post(&url)
        .json(&body)
        .timeout(Duration::from_secs(15))
        .send()
        .await
        .with_context(|| format!("can't reach the call service at {}", host(service_url)))?;
    let status = response.status();
    if !status.is_success() {
        let body = response.text().await.unwrap_or_default();
        tracing::warn!(%status, %body, service_url, "call service refused");
        bail!("{}", refusal(service_url, status.as_u16(), &body));
    }
    #[derive(Deserialize)]
    struct Access {
        url: String,
        jwt: String,
    }
    let access: Access = response.json().await.context("unexpected answer from the call service")?;
    Ok(LiveKitAccess { url: access.url, jwt: access.jwt })
}

fn host(url: &str) -> &str {
    let rest = url.split_once("://").map_or(url, |(_, rest)| rest);
    rest.split('/').next().unwrap_or(rest)
}

/// Why the call service (lk-jwt-service) didn't hand out a token, in words.
fn refusal(service_url: &str, status: u16, body: &str) -> String {
    let host = host(service_url);
    // lk-jwt-service answers with Matrix-style errors: {"errcode": …, "error": …}.
    let detail = serde_json::from_str::<Value>(body)
        .ok()
        .and_then(|v| v.get("error").and_then(Value::as_str).map(str::to_owned))
        .filter(|e| !e.is_empty());
    let why = match status {
        401 | 403 => format!(
            "the call service at {host} didn't let you in. It may only admit people from its own \
             server, or only once the caller is connected; try again in a moment"
        ),
        404 => format!("there's no call service at {host} (it may have moved)"),
        500..=599 => format!("the call service at {host} has a problem right now"),
        _ => format!("the call service at {host} refused"),
    };
    match detail {
        Some(detail) => format!("{why} ({status}: {detail})"),
        None => format!("{why} ({status})"),
    }
}

/// Lets the others know a call started: rings in a DM, notifies in a group.
/// Tells the room a call started: it rings in direct chats (the ring's event
/// ID is returned then), else it's a plain notification.
async fn ring(room: &Room, membership_event: &EventId, kind: CallKind, direct: bool) -> Option<OwnedEventId> {
    let ring_type = if direct { NotificationType::Ring } else { NotificationType::Notification };
    let mut content =
        RtcNotificationEventContent::new(MilliSecondsSinceUnixEpoch::now(), RING_LIFETIME, ring_type);
    content.mentions = Some(Mentions::with_room_mention());
    content.relates_to =
        Some(matrix_sdk::ruma::events::relation::Reference::new(membership_event.to_owned()));
    content.call_intent = Some(kind.intent());
    match room.send(content).await {
        Ok(sent) => direct.then_some(sent.response.event_id),
        Err(e) => {
            tracing::warn!("couldn't ring: {e}");
            None
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn refusals_name_the_service_and_its_reason() {
        let text = refusal(
            "https://livekit-jwt.example.org/",
            403,
            r#"{"errcode":"M_FORBIDDEN","error":"Remote users can't create rooms"}"#,
        );
        assert!(text.contains("livekit-jwt.example.org"), "{text}");
        assert!(text.contains("(403: Remote users can't create rooms)"), "{text}");
        assert_eq!(
            refusal("https://x.org/jwt", 502, "Bad Gateway"),
            "the call service at x.org has a problem right now (502)"
        );
    }

    #[test]
    fn reads_memberships_like_element_call_writes_them() {
        let event = json!({
            "origin_server_ts": 2_000,
            "content": {
                "application": "m.call", "call_id": "", "scope": "m.room",
                "device_id": "DEV", "expires": 14_400_000, "created_ts": 1_000,
                "focus_active": { "type": "livekit", "focus_selection": "oldest_membership" },
                "foci_preferred": [
                    { "type": "other" },
                    { "type": "livekit", "livekit_service_url": "https://lk.example", "livekit_alias": "!r" },
                ],
            },
        });
        assert_eq!(
            parse_membership(&event.to_string()),
            Some(FoundMembership {
                user: None,
                device: Some("DEV".into()),
                joined: 1_000,
                expires_at: 14_401_000,
                service_url: Some("https://lk.example".into()),
            })
        );
        let left = json!({ "origin_server_ts": 2_000, "content": {} });
        assert_eq!(parse_membership(&left.to_string()), None);
    }
}

/// Someone calls us, or a ring we were told about is over.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RingEvent {
    /// Ring until `expires_at` (ms since the epoch) unless something ends it.
    Ringing(IncomingCall),
    /// Declined on one of our devices.
    Declined { event_id: String },
    /// Someone else declined our ring `event_id` (a call we started).
    Rejected { room_id: String, event_id: String, user_id: String },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct IncomingCall {
    pub room_id: String,
    pub room_name: String,
    /// The `m.rtc.notification` event (what a decline refers to).
    pub event_id: String,
    pub sender_id: String,
    pub sender_name: String,
    pub sender_avatar: Option<String>,
    pub video: bool,
    pub expires_at: u64,
}

/// Starts turning `m.rtc.notification` rings (and our own declines) into
/// [`RingEvent`]s on `sender`.
pub(crate) fn register_rings(client: &matrix_sdk::Client, sender: tokio::sync::broadcast::Sender<RingEvent>) {
    use matrix_sdk::ruma::events::{AnySyncMessageLikeEvent, SyncMessageLikeEvent};
    client.add_event_handler(move |raw: Raw<AnySyncMessageLikeEvent>, room: Room| {
        let sender = sender.clone();
        async move {
            let Ok(event) = raw.deserialize() else { return };
            let Some(own) = room.client().user_id().map(ToOwned::to_owned) else { return };
            match event {
                AnySyncMessageLikeEvent::RtcNotification(SyncMessageLikeEvent::Original(n)) => {
                    if n.sender == own || n.content.notification_type != NotificationType::Ring {
                        return;
                    }
                    let expires_at = n.content.expiration_ts(n.origin_server_ts, None);
                    if expires_at <= MilliSecondsSinceUnixEpoch::now() {
                        return;
                    }
                    let room_name = match room.cached_display_name() {
                        Some(name) => name.to_string(),
                        None => room.display_name().await.map(|n| n.to_string()).unwrap_or_default(),
                    };
                    let member = room.get_member_no_sync(&n.sender).await.ok().flatten();
                    let _ = sender.send(RingEvent::Ringing(IncomingCall {
                        room_id: room.room_id().to_string(),
                        room_name,
                        event_id: n.event_id.to_string(),
                        sender_id: n.sender.to_string(),
                        sender_name: member
                            .as_ref()
                            .and_then(|m| m.display_name().map(ToOwned::to_owned))
                            .unwrap_or_else(|| n.sender.localpart().to_owned()),
                        sender_avatar: member.and_then(|m| m.avatar_url().map(|u| u.to_string())),
                        video: n.content.call_intent != Some(CallIntent::Audio),
                        expires_at: u64::from(expires_at.get()),
                    }));
                }
                AnySyncMessageLikeEvent::RtcDecline(SyncMessageLikeEvent::Original(d)) => {
                    let event_id = d.content.relates_to.event_id.to_string();
                    let _ = sender.send(if d.sender == own {
                        RingEvent::Declined { event_id }
                    } else {
                        RingEvent::Rejected {
                            room_id: room.room_id().to_string(),
                            event_id,
                            user_id: d.sender.to_string(),
                        }
                    });
                }
                _ => {}
            }
        }
    });
}

impl Tessera {
    /// Calls `on_ring` for each incoming call (and decline) until it breaks.
    pub async fn watch_rings(&self, mut on_ring: impl FnMut(RingEvent) -> std::ops::ControlFlow<()>) {
        let mut rx = self.rings.subscribe();
        loop {
            match rx.recv().await {
                Ok(ring) => {
                    if on_ring(ring).is_break() {
                        return;
                    }
                }
                Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {}
                Err(tokio::sync::broadcast::error::RecvError::Closed) => return,
            }
        }
    }

    /// Declines an incoming call (stops it ringing on our other devices and
    /// tells the caller).
    pub async fn decline_call(&self, room_id: &str, event_id: &str) -> Result<()> {
        let room = self.client().get_room(<&RoomId>::try_from(room_id)?).context("unknown chat")?;
        let content = room.make_decline_call_event(<&EventId>::try_from(event_id)?).await?;
        room.send(content).await?;
        Ok(())
    }
}
