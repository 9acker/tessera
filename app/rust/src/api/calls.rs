//! Calls: joining and leaving a chat's call. The media (LiveKit) runs in Dart.

use std::sync::{Arc, Weak};

use anyhow::{Context, Result};
use flutter_rust_bridge::frb;
use tessera_core::calls::{CallKind, CallSession, Heartbeat};

use super::client::{on_runtime, TesseraClient};
use crate::frb_generated::StreamSink;

/// Our membership in a chat's call. Opaque on the Dart side; `leave` ends it.
#[frb(opaque)]
pub struct ActiveCall {
    room_id: String,
    encrypted: bool,
    livekit_url: String,
    jwt: String,
    direct: bool,
    ring_event_id: Option<String>,
    heartbeat: Heartbeat,
    session: Arc<tokio::sync::Mutex<Option<CallSession>>>,
}

/// Every call joined in this process, for [`leave_all_calls`].
static JOINED: std::sync::Mutex<Vec<Weak<tokio::sync::Mutex<Option<CallSession>>>>> =
    std::sync::Mutex::new(Vec::new());

/// Leaves every call this process is in, waiting up to a few seconds. For when
/// the app's UI goes away but the process stays (Android: swiped away during a
/// call); the heartbeat would end the call too, but only after 20 s.
#[frb(ignore)]
#[cfg_attr(not(target_os = "android"), allow(dead_code))] // JNI hook only
pub(crate) fn leave_all_calls() {
    let sessions: Vec<_> = JOINED.lock().unwrap().drain(..).filter_map(|w| w.upgrade()).collect();
    if sessions.is_empty() {
        return;
    }
    super::client::block_on_runtime(async move {
        for session in sessions {
            let Some(call) = session.lock().await.take() else { continue };
            match tokio::time::timeout(std::time::Duration::from_secs(3), call.leave()).await {
                Ok(Ok(())) => tracing::info!("left the call as the app went away"),
                Ok(Err(e)) => tracing::warn!("leaving the call as the app went away failed: {e:#}"),
                Err(_) => tracing::warn!("leaving the call as the app went away timed out"),
            }
        }
    });
}

impl TesseraClient {
    /// Whether the homeserver offers calls (a LiveKit service).
    pub async fn calls_available(&self) -> Result<bool> {
        let inner = self.inner.clone();
        on_runtime(async move { Ok(inner.calls_available().await) }).await
    }

    /// Joins the chat's call, or starts one (which rings the others).
    pub async fn join_call(&self, room_id: String, video: bool) -> Result<ActiveCall> {
        let inner = self.inner.clone();
        let kind = if video { CallKind::Video } else { CallKind::Voice };
        let session = on_runtime(async move { inner.join_call(&room_id, kind).await }).await?;
        Ok(ActiveCall {
            room_id: session.room_id().to_string(),
            encrypted: session.encrypted(),
            livekit_url: session.livekit().url.clone(),
            jwt: session.livekit().jwt.clone(),
            direct: session.is_direct(),
            ring_event_id: session.ring_event_id().map(ToString::to_string),
            heartbeat: session.heartbeat_handle(),
            session: {
                let session = Arc::new(tokio::sync::Mutex::new(Some(session)));
                let mut joined = JOINED.lock().unwrap();
                joined.retain(|w| w.strong_count() > 0);
                joined.push(Arc::downgrade(&session));
                session
            },
        })
    }

    /// Emits who is in the chat's call (user IDs, first joined first) now and on
    /// every change. Stops when the Dart stream is cancelled.
    pub async fn watch_call(&self, room_id: String, sink: StreamSink<Vec<String>>) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move {
            inner
                .watch_call(&room_id, move |users| match sink.add(users) {
                    Ok(()) => std::ops::ControlFlow::Continue(()),
                    Err(_) => std::ops::ControlFlow::Break(()),
                })
                .await
        })
        .await
    }
}

impl ActiveCall {
    #[frb(sync)]
    pub fn room_id(&self) -> String {
        self.room_id.clone()
    }

    /// `wss://` URL of the LiveKit server.
    #[frb(sync)]
    pub fn livekit_url(&self) -> String {
        self.livekit_url.clone()
    }

    /// Access token for the LiveKit server.
    #[frb(sync)]
    pub fn livekit_token(&self) -> String {
        self.jwt.clone()
    }

    /// The app is still there: call every few seconds while in the call. Once
    /// they stop for 20 s, the membership isn't kept alive any more and the
    /// server ends it (the UI died, but not this process).
    #[frb(sync)]
    pub fn heartbeat(&self) {
        self.heartbeat.beat();
    }

    /// A direct chat: the call ends when the other one leaves or declines.
    #[frb(sync)]
    pub fn is_direct(&self) -> bool {
        self.direct
    }

    /// The ring we sent starting this call (direct chats); a `rejected`
    /// [`CallRing`] with this ID means the other one declined.
    #[frb(sync)]
    pub fn ring_event_id(&self) -> Option<String> {
        self.ring_event_id.clone()
    }

    /// Whether the media must be end-to-end encrypted (keys from `watch_media_keys`).
    #[frb(sync)]
    pub fn encrypted(&self) -> bool {
        self.encrypted
    }

    /// Emits every media key known so far, then each new one, until the Dart
    /// stream is cancelled or the call is left.
    pub async fn watch_media_keys(&self, sink: StreamSink<CallMediaKey>) -> Result<()> {
        let Some((known, mut more)) = self.session.lock().await.as_ref().and_then(|s| s.media_keys()) else {
            return Ok(());
        };
        on_runtime(async move {
            for key in known {
                if sink.add(key.into()).is_err() {
                    return Ok(());
                }
            }
            loop {
                match more.recv().await {
                    Ok(key) => {
                        if sink.add(key.into()).is_err() {
                            return Ok(());
                        }
                    }
                    Err(tokio::sync::broadcast::error::RecvError::Lagged(n)) => {
                        tracing::warn!("{n} call keys skipped");
                    }
                    Err(tokio::sync::broadcast::error::RecvError::Closed) => return Ok(()),
                }
            }
        })
        .await
    }

    /// Leaves the call. Safe to call twice.
    pub async fn leave(&self) -> Result<()> {
        let Some(session) = self.session.lock().await.take() else { return Ok(()) };
        on_runtime(async move { session.leave().await.context("couldn't leave the call") }).await
    }
}

/// A key for one participant's media (see `tessera_core::call_keys`).
pub struct CallMediaKey {
    /// LiveKit identity: `@user:server:DEVICE`.
    pub participant: String,
    pub index: u8,
    pub key: Vec<u8>,
    /// Ours: encrypt with this index from now on.
    pub own: bool,
}

impl From<tessera_core::call_keys::MediaKey> for CallMediaKey {
    fn from(k: tessera_core::call_keys::MediaKey) -> Self {
        Self { participant: k.participant, index: k.index, key: k.key, own: k.own }
    }
}

/// An incoming call ringing, or (`declined`) one declined on another device.
pub struct CallRing {
    /// Declined on one of our devices: stop ringing for `event_id`.
    pub declined: bool,
    /// `sender_id` declined our ring `event_id` (a call we started).
    pub rejected: bool,
    pub event_id: String,
    pub room_id: String,
    pub room_name: String,
    pub sender_id: String,
    pub sender_name: String,
    pub sender_avatar: Option<String>,
    pub video: bool,
    /// Stop ringing then (ms since the Unix epoch).
    pub expires_at: u64,
}

impl From<tessera_core::calls::RingEvent> for CallRing {
    fn from(r: tessera_core::calls::RingEvent) -> Self {
        use tessera_core::calls::RingEvent;
        match r {
            RingEvent::Ringing(c) => Self {
                declined: false,
                rejected: false,
                event_id: c.event_id,
                room_id: c.room_id,
                room_name: c.room_name,
                sender_id: c.sender_id,
                sender_name: c.sender_name,
                sender_avatar: c.sender_avatar,
                video: c.video,
                expires_at: c.expires_at,
            },
            RingEvent::Rejected { room_id, event_id, user_id } => Self {
                declined: false,
                rejected: true,
                event_id,
                room_id,
                room_name: String::new(),
                sender_id: user_id,
                sender_name: String::new(),
                sender_avatar: None,
                video: false,
                expires_at: 0,
            },
            RingEvent::Declined { event_id } => Self {
                declined: true,
                rejected: false,
                event_id,
                room_id: String::new(),
                room_name: String::new(),
                sender_id: String::new(),
                sender_name: String::new(),
                sender_avatar: None,
                video: false,
                expires_at: 0,
            },
        }
    }
}

impl TesseraClient {
    /// Emits incoming calls (and declines from our other devices) until the
    /// Dart stream is cancelled.
    pub async fn watch_rings(&self, sink: StreamSink<CallRing>) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move {
            inner
                .watch_rings(move |r| match sink.add(r.into()) {
                    Ok(()) => std::ops::ControlFlow::Continue(()),
                    Err(_) => std::ops::ControlFlow::Break(()),
                })
                .await;
            Ok(())
        })
        .await
    }

    /// Declines an incoming call.
    pub async fn decline_call(&self, room_id: String, event_id: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.decline_call(&room_id, &event_id).await }).await
    }
}
