//! Push notifications through UnifiedPush (e.g. a self-hosted ntfy), for phones
//! where the app isn't running.
//!
//! The UnifiedPush distributor on the device (the ntfy app) hands the app an
//! endpoint URL. The homeserver is told to push there through a Matrix push
//! gateway: the one the endpoint's server provides at `/_matrix/push/v1/notify`
//! (ntfy has one built in), else the public UnifiedPush gateway. Pushes carry only
//! room and event IDs (`event_id_only`); the message itself is fetched and
//! decrypted on the device.

use anyhow::{Context, Result};
use matrix_sdk::ruma::api::client::push::{Pusher, PusherIds, PusherInit, PusherKind};
use matrix_sdk::ruma::push::{HttpPusherData, PushFormat};
use matrix_sdk::ruma::{EventId, RoomId};
use matrix_sdk_ui::notification_client::{
    NotificationClient, NotificationEvent, NotificationProcessSetup, NotificationStatus,
};
use serde::Deserialize;

use crate::Tessera;
use crate::notifications::{NewNotification, message_text, shorten};

/// Used when the endpoint's server has no Matrix gateway of its own.
pub const FALLBACK_GATEWAY: &str = "https://matrix.gateway.unifiedpush.org/_matrix/push/v1/notify";

/// The Matrix push gateway to use for a UnifiedPush `endpoint`.
pub async fn discover_gateway(endpoint: &str) -> String {
    match own_gateway(endpoint).await {
        Ok(Some(url)) => url,
        Ok(None) => FALLBACK_GATEWAY.to_owned(),
        Err(e) => {
            tracing::warn!("push gateway discovery failed, using the public one: {e:#}");
            FALLBACK_GATEWAY.to_owned()
        }
    }
}

async fn own_gateway(endpoint: &str) -> Result<Option<String>> {
    let mut url = reqwest::Url::parse(endpoint).context("invalid push endpoint")?;
    url.set_path("/_matrix/push/v1/notify");
    url.set_query(None);
    url.set_fragment(None);

    #[derive(Deserialize)]
    struct Answer {
        unifiedpush: Option<Up>,
    }
    #[derive(Deserialize)]
    struct Up {
        gateway: Option<String>,
    }
    let response =
        reqwest::Client::new().get(url.clone()).timeout(std::time::Duration::from_secs(10)).send().await?;
    if !response.status().is_success() {
        return Ok(None);
    }
    let answer: Answer = match response.json().await {
        Ok(a) => a,
        Err(_) => return Ok(None),
    };
    let is_matrix = answer.unifiedpush.and_then(|u| u.gateway).as_deref() == Some("matrix");
    Ok(is_matrix.then(|| url.to_string()))
}

/// What a Matrix push gateway forwards (with the `event_id_only` format).
#[derive(Deserialize)]
struct PushPayload {
    notification: PushNotification,
}

#[derive(Deserialize)]
struct PushNotification {
    room_id: Option<String>,
    event_id: Option<String>,
}

impl Tessera {
    /// Tells the homeserver to push to `endpoint` through `gateway`. `app_id`
    /// identifies the app (its package name); `device_name` shows in the user's
    /// session list.
    pub async fn register_pusher(
        &self,
        endpoint: &str,
        gateway: &str,
        app_id: &str,
        device_name: &str,
        lang: &str,
    ) -> Result<()> {
        let mut data = HttpPusherData::new(gateway.to_owned());
        data.format = Some(PushFormat::EventIdOnly);
        let pusher: Pusher = PusherInit {
            ids: PusherIds::new(endpoint.to_owned(), app_id.to_owned()),
            kind: PusherKind::Http(data),
            app_display_name: "Tessera".to_owned(),
            device_display_name: device_name.to_owned(),
            profile_tag: None,
            lang: lang.to_owned(),
        }
        .into();
        self.client().pusher().set(pusher, false).await.context("could not turn on push notifications")?;
        Ok(())
    }

    /// Stops pushes to `endpoint` (on logout, or when the distributor drops it).
    pub async fn unregister_pusher(&self, endpoint: &str, app_id: &str) -> Result<()> {
        let ids = PusherIds::new(endpoint.to_owned(), app_id.to_owned());
        self.client().pusher().delete(ids).await.context("could not turn off push notifications")?;
        Ok(())
    }

    /// The notification to show for a push `payload`, fetched and decrypted.
    /// `None` when there's nothing to show (filtered by push rules, redacted, a
    /// counts-only push).
    pub async fn notification_for_push(&self, payload: &[u8]) -> Result<Option<NewNotification>> {
        let payload: PushPayload = serde_json::from_slice(payload).context("not a Matrix push")?;
        let (Some(room_id), Some(event_id)) = (payload.notification.room_id, payload.notification.event_id)
        else {
            return Ok(None);
        };
        self.notification_for_event(&room_id, &event_id).await
    }

    async fn notification_for_event(&self, room_id: &str, event_id: &str) -> Result<Option<NewNotification>> {
        let room_id = <&RoomId>::try_from(room_id)?;
        let event_id = <&EventId>::try_from(event_id)?;
        let client = NotificationClient::new(
            self.client().clone(),
            NotificationProcessSetup::SingleProcess { sync_service: self.sync_service().clone() },
        )
        .await?;
        let item = match client.get_notification(room_id, event_id).await? {
            NotificationStatus::Event(item) => item,
            _ => return Ok(None),
        };
        let own = self.client().user_id().context("not logged in")?;
        let (body, is_invite, ring) = match &item.event {
            NotificationEvent::Timeline(event) => {
                if event.sender() == own {
                    return Ok(None);
                }
                let Some(text) = message_text(event) else { return Ok(None) };
                (text, false, crate::notifications::ring_info(event))
            }
            NotificationEvent::Invite(_) => ("invited you".to_owned(), true, None),
        };
        let sender = item.event.sender().to_string();
        Ok(Some(NewNotification {
            room_id: room_id.to_string(),
            event_id: (!is_invite).then(|| event_id.to_string()),
            room_name: item.room_computed_display_name.clone(),
            room_avatar: item.room_avatar_url.clone(),
            is_direct: item.is_direct_message_room,
            sender_name: item.sender_display_name.clone().unwrap_or_else(|| sender.clone()),
            sender_avatar: item.sender_avatar_url.clone(),
            sender_id: sender,
            body: shorten(&body),
            is_mention: item.has_mention.unwrap_or(false),
            is_noisy: item.is_noisy.unwrap_or(false),
            is_invite,
            is_call: ring.is_some(),
            call_video: ring.is_some_and(|r| r.video),
            call_expires_at: ring.map_or(0, |r| r.expires_at),
            timestamp: match &item.event {
                NotificationEvent::Timeline(e) => e.origin_server_ts().0.into(),
                NotificationEvent::Invite(_) => matrix_sdk::ruma::MilliSecondsSinceUnixEpoch::now().0.into(),
            },
        }))
    }
}
