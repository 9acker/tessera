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
    /// Milliseconds since the Unix epoch.
    pub timestamp: u64,
}

impl TesseraClient {
    /// Emits messages the user's push rules say to notify about, as they arrive.
    /// Ones from before the app started are skipped.
    pub async fn watch_notifications(&self, sink: StreamSink<NewNotification>) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move {
            inner
                .watch_notifications(move |n| {
                    let n = NewNotification {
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
                        timestamp: n.timestamp,
                    };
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
}
