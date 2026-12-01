//! Notifications while the app runs: messages the user's push rules say to notify
//! about, worded for display.
//!
//! The server's push rules (mentions, DMs, muted rooms, keywords) are evaluated by
//! the SDK on every sync; this turns their results into ready-to-show
//! notifications. Events from before the app started are skipped, so a restart
//! doesn't replay old messages.

use std::ops::ControlFlow;

use matrix_sdk::deserialized_responses::RawAnySyncOrStrippedTimelineEvent;
use matrix_sdk::ruma::events::room::member::MembershipState;
use matrix_sdk::ruma::events::room::message::{MessageType, Relation};
use matrix_sdk::ruma::events::{
    AnyStrippedStateEvent, AnySyncMessageLikeEvent, AnySyncTimelineEvent, SyncMessageLikeEvent,
};
use matrix_sdk::ruma::push::{Action, Tweak};
use matrix_sdk::ruma::{MilliSecondsSinceUnixEpoch, UserId};
use matrix_sdk::sync::Notification;
use matrix_sdk::{Client, Room};
use tokio::sync::broadcast;

use crate::Tessera;

/// Longest notification text; the rest is cut with an ellipsis.
const MAX_BODY: usize = 300;

#[derive(Clone, Debug, PartialEq)]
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
    /// What to show: the message text, "Photo", "invited you", …
    pub body: String,
    /// The user was mentioned (or a keyword matched): worth highlighting.
    pub is_mention: bool,
    /// The push rules ask for a sound.
    pub is_noisy: bool,
    pub is_invite: bool,
    /// Someone calls: the app shows its own ringing card instead while open.
    pub is_call: bool,
    /// For a call: with video.
    pub call_video: bool,
    /// For a call: ring until then (ms since the Unix epoch), else 0.
    pub call_expires_at: u64,
    /// Milliseconds since the Unix epoch.
    pub timestamp: u64,
}

/// Starts turning push-rule notifications into [`NewNotification`]s on `sender`.
pub(crate) async fn register(client: &Client, sender: broadcast::Sender<NewNotification>) {
    let since = MilliSecondsSinceUnixEpoch::now();
    client
        .register_notification_handler(move |notification: Notification, room: Room, client: Client| {
            let sender = sender.clone();
            async move {
                if let Some(n) = describe(&notification, &room, &client, since).await {
                    // No receivers (nobody watching) is fine.
                    let _ = sender.send(n);
                }
            }
        })
        .await;
}

impl Tessera {
    /// Calls `on_notification` for each new notification until it breaks.
    pub async fn watch_notifications(
        &self,
        mut on_notification: impl FnMut(NewNotification) -> ControlFlow<()>,
    ) {
        let mut rx = self.notifications.subscribe();
        loop {
            match rx.recv().await {
                Ok(n) => {
                    if on_notification(n).is_break() {
                        return;
                    }
                }
                Err(broadcast::error::RecvError::Lagged(skipped)) => {
                    tracing::warn!(skipped, "notifications came faster than shown");
                }
                Err(broadcast::error::RecvError::Closed) => return,
            }
        }
    }
}

async fn describe(
    notification: &Notification,
    room: &Room,
    client: &Client,
    since: MilliSecondsSinceUnixEpoch,
) -> Option<NewNotification> {
    if !notification.actions.iter().any(Action::should_notify) {
        return None;
    }
    let own = client.user_id()?;
    let (sender, event_id, timestamp, body, is_invite, ring) = match &notification.event {
        RawAnySyncOrStrippedTimelineEvent::Sync(raw) => {
            let event = raw.deserialize().ok()?;
            if event.sender() == own || event.origin_server_ts() < since {
                return None;
            }
            let body = message_text(&event)?;
            (
                event.sender().to_owned(),
                Some(event.event_id().to_string()),
                event.origin_server_ts(),
                body,
                false,
                ring_info(&event),
            )
        }
        RawAnySyncOrStrippedTimelineEvent::Stripped(raw) => match raw.deserialize().ok()? {
            AnyStrippedStateEvent::RoomMember(m)
                if m.content.membership == MembershipState::Invite && m.state_key == *own =>
            {
                // Stripped events carry no timestamp: invitations always notify.
                (m.sender, None, MilliSecondsSinceUnixEpoch::now(), "invited you".to_owned(), true, None)
            }
            _ => return None,
        },
    };

    let room_name = match room.cached_display_name() {
        Some(name) => name.to_string(),
        None => room.display_name().await.map(|n| n.to_string()).unwrap_or_default(),
    };
    let (sender_name, sender_avatar) = sender_profile(room, &sender, is_invite).await;
    let tweak =
        |f: fn(&Tweak) -> bool| notification.actions.iter().any(|a| matches!(a, Action::SetTweak(t) if f(t)));
    Some(NewNotification {
        room_id: room.room_id().to_string(),
        event_id,
        room_name,
        room_avatar: room.avatar_url().map(|u| u.to_string()),
        is_direct: room.is_direct().await.unwrap_or(false),
        sender_id: sender.to_string(),
        sender_name,
        sender_avatar,
        body: shorten(&body),
        is_mention: notification.actions.iter().any(Action::is_highlight),
        is_noisy: tweak(|t| matches!(t, Tweak::Sound(_))),
        is_invite,
        is_call: ring.is_some(),
        call_video: ring.is_some_and(|r| r.video),
        call_expires_at: ring.map_or(0, |r| r.expires_at),
        timestamp: timestamp.0.into(),
    })
}

async fn sender_profile(room: &Room, sender: &UserId, invite: bool) -> (String, Option<String>) {
    let member = if invite { None } else { room.get_member_no_sync(sender).await.ok().flatten() };
    match member {
        Some(m) => (
            m.display_name().map(str::to_owned).unwrap_or_else(|| sender.to_string()),
            m.avatar_url().map(|u| u.to_string()),
        ),
        None => {
            // Invites: the inviter's details come with the invitation.
            let details = if invite { room.invite_details().await.ok() } else { None };
            let inviter = details.and_then(|d| d.inviter);
            (
                inviter
                    .as_ref()
                    .and_then(|m| m.display_name().map(str::to_owned))
                    .unwrap_or_else(|| sender.to_string()),
                inviter.and_then(|m| m.avatar_url().map(|u| u.to_string())),
            )
        }
    }
}

/// The text to show for an event, or `None` if it isn't worth a notification
/// (edits, reactions, state changes).
/// A call that rings (not just "started a call").
#[derive(Clone, Copy)]
pub(crate) struct Ring {
    pub video: bool,
    /// ms since the Unix epoch.
    pub expires_at: u64,
}

pub(crate) fn ring_info(event: &AnySyncTimelineEvent) -> Option<Ring> {
    use matrix_sdk::ruma::events::rtc::notification::{CallIntent, NotificationType};
    let AnySyncTimelineEvent::MessageLike(AnySyncMessageLikeEvent::RtcNotification(
        SyncMessageLikeEvent::Original(n),
    )) = event
    else {
        return None;
    };
    (n.content.notification_type == NotificationType::Ring).then(|| Ring {
        video: n.content.call_intent != Some(CallIntent::Audio),
        expires_at: n.content.expiration_ts(n.origin_server_ts, None).get().into(),
    })
}

pub(crate) fn message_text(event: &AnySyncTimelineEvent) -> Option<String> {
    let AnySyncTimelineEvent::MessageLike(event) = event else { return None };
    match event {
        AnySyncMessageLikeEvent::RoomMessage(SyncMessageLikeEvent::Original(m)) => {
            if matches!(m.content.relates_to, Some(Relation::Replacement(_))) {
                return None; // an edit: the message was already notified
            }
            let with_caption = |what: &str, caption: Option<&str>| match caption {
                Some(c) => format!("{what}: {c}"),
                None => what.to_owned(),
            };
            Some(match &m.content.msgtype {
                MessageType::Text(t) => strip_reply_fallback(&t.body),
                MessageType::Notice(t) => strip_reply_fallback(&t.body),
                MessageType::Emote(t) => format!("* {}", t.body),
                MessageType::Image(i) => with_caption("📷 Photo", i.caption()),
                MessageType::Video(v) => with_caption("🎬 Video", v.caption()),
                MessageType::Audio(a) => with_caption("🎵 Audio", a.caption()),
                MessageType::File(f) => format!("📎 {}", f.filename()),
                MessageType::Location(_) => "📍 Location".to_owned(),
                other => other.body().to_owned(),
            })
        }
        AnySyncMessageLikeEvent::Sticker(SyncMessageLikeEvent::Original(s)) => {
            Some(if s.content.body.is_empty() {
                "Sticker".to_owned()
            } else {
                format!("Sticker: {}", s.content.body)
            })
        }
        AnySyncMessageLikeEvent::RtcNotification(SyncMessageLikeEvent::Original(n)) => {
            use matrix_sdk::ruma::events::rtc::notification::NotificationType;
            Some(match n.content.notification_type {
                NotificationType::Ring => "📞 Incoming call".to_owned(),
                _ => "📞 Started a call".to_owned(),
            })
        }
        // Not decrypted (yet): still worth knowing about.
        AnySyncMessageLikeEvent::RoomEncrypted(_) => Some("New message".to_owned()),
        AnySyncMessageLikeEvent::UnstablePollStart(_) | AnySyncMessageLikeEvent::PollStart(_) => {
            Some("📊 Poll".to_owned())
        }
        _ => None,
    }
}

/// Old clients quote the replied-to message as `> ` lines first.
fn strip_reply_fallback(body: &str) -> String {
    if !body.starts_with("> ") {
        return body.to_owned();
    }
    body.lines()
        .skip_while(|l| l.starts_with('>'))
        .skip_while(|l| l.trim().is_empty())
        .collect::<Vec<_>>()
        .join("\n")
}

pub(crate) fn shorten(text: &str) -> String {
    let text = text.trim();
    match text.char_indices().nth(MAX_BODY) {
        Some((cut, _)) => format!("{}…", text[..cut].trim_end()),
        None => text.to_owned(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn text_is_cleaned_and_cut() {
        assert_eq!(strip_reply_fallback("> <@a:x> hi\n> there\n\nsure!"), "sure!");
        assert_eq!(strip_reply_fallback("plain > text"), "plain > text");
        let long = "ä".repeat(400);
        let short = shorten(&long);
        assert_eq!(short.chars().count(), MAX_BODY + 1);
        assert!(short.ends_with('…'));
        assert_eq!(shorten("  hi  "), "hi");
    }
}
