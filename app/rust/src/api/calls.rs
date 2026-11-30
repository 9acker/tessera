//! Calls: joining and leaving a chat's call. The media (LiveKit) runs in Dart.

use anyhow::{Context, Result};
use flutter_rust_bridge::frb;
use tessera_core::calls::{CallKind, CallSession};

use super::client::{on_runtime, TesseraClient};
use crate::frb_generated::StreamSink;

/// Our membership in a chat's call. Opaque on the Dart side; `leave` ends it.
#[frb(opaque)]
pub struct ActiveCall {
    room_id: String,
    encrypted: bool,
    livekit_url: String,
    jwt: String,
    session: tokio::sync::Mutex<Option<CallSession>>,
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
            session: tokio::sync::Mutex::new(Some(session)),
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
