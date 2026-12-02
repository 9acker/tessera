//! Notifications while the app runs, for Dart to show.

use std::ops::ControlFlow;

use anyhow::Result;

use super::client::{on_runtime, TesseraClient};
use crate::frb_generated::StreamSink;

pub struct NewNotification {
    pub room_id: String,
    /// `None` for invitations.
    pub event_id: Option<String>,
    pub room_name: String,
    pub room_avatar: Option<String>,
    pub is_direct: bool,
    pub sender_id: String,
    pub sender_name: String,
    pub sender_avatar: Option<String>,
    /// The message text, "📷 Photo", "invited you", …
    pub body: String,
    pub is_mention: bool,
    pub is_noisy: bool,
    pub is_invite: bool,
    /// Someone calls: while the app is open, its ringing card is enough.
    pub is_call: bool,
    /// For a call: with video.
    pub call_video: bool,
    /// For a call: ring until then (ms since the Unix epoch), else 0.
    pub call_expires_at: u64,
    /// Milliseconds since the Unix epoch.
    pub timestamp: u64,
}

impl From<tessera_core::notifications::NewNotification> for NewNotification {
    fn from(n: tessera_core::notifications::NewNotification) -> Self {
        Self {
            room_id: n.room_id,
            event_id: n.event_id,
            room_name: n.room_name,
            room_avatar: n.room_avatar,
            is_direct: n.is_direct,
            sender_id: n.sender_id,
            sender_name: n.sender_name,
            sender_avatar: n.sender_avatar,
            body: n.body,
            is_mention: n.is_mention,
            is_noisy: n.is_noisy,
            is_invite: n.is_invite,
            is_call: n.is_call,
            call_video: n.call_video,
            call_expires_at: n.call_expires_at,
            timestamp: n.timestamp,
        }
    }
}

/// The Matrix push gateway for a UnifiedPush endpoint: the endpoint's own server
/// if it has one (ntfy does), else the public UnifiedPush gateway.
pub async fn discover_push_gateway(endpoint: String) -> String {
    on_runtime(async move { Ok(tessera_core::push::discover_gateway(&endpoint).await) })
        .await
        .unwrap_or_else(|_| tessera_core::push::FALLBACK_GATEWAY.to_owned())
}

impl TesseraClient {
    /// Has the homeserver push to `endpoint` through `gateway` (event IDs only).
    pub async fn register_pusher(
        &self,
        endpoint: String,
        gateway: String,
        app_id: String,
        device_name: String,
        lang: String,
    ) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(
            async move { inner.register_pusher(&endpoint, &gateway, &app_id, &device_name, &lang).await },
        )
        .await
    }

    pub async fn unregister_pusher(&self, endpoint: String, app_id: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.unregister_pusher(&endpoint, &app_id).await }).await
    }

    /// The notification for a received push, fetched and decrypted; `None` if
    /// there's nothing to show.
    pub async fn notification_for_push(&self, payload: Vec<u8>) -> Result<Option<NewNotification>> {
        let inner = self.inner.clone();
        let n = on_runtime(async move { inner.notification_for_push(&payload).await }).await?;
        Ok(n.map(NewNotification::from))
    }

    /// Emits messages the user's push rules say to notify about, as they arrive.
    /// Ones from before the app started are skipped.
    pub async fn watch_notifications(&self, sink: StreamSink<NewNotification>) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move {
            inner
                .watch_notifications(move |n| {
                    let n = NewNotification::from(n);
                    match sink.add(n) {
                        Ok(()) => ControlFlow::Continue(()),
                        Err(_) => ControlFlow::Break(()),
                    }
                })
                .await;
            Ok(())
        })
        .await
    }

    /// Emits chats whose notification is read now (on this or another device),
    /// so it can be taken back.
    pub async fn watch_reads(&self, sink: StreamSink<String>) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move {
            inner
                .watch_reads(move |room| match sink.add(room) {
                    Ok(()) => ControlFlow::Continue(()),
                    Err(_) => ControlFlow::Break(()),
                })
                .await;
            Ok(())
        })
        .await
    }
}
