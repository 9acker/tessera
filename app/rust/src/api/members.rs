//! Chat details, members, profiles and moderation, for Dart.

use anyhow::Result;
use tessera_core::members as core;

use super::client::{on_runtime, TesseraClient};

pub struct RoomDetails {
    pub id: String,
    pub name: String,
    pub topic: Option<String>,
    pub avatar_url: Option<String>,
    pub alias: Option<String>,
    pub is_direct: bool,
    pub is_encrypted: bool,
    /// The user may change the name and topic.
    pub can_edit: bool,
    pub can_set_avatar: bool,
    pub can_invite: bool,
    pub notifications: NotificationMode,
}

#[derive(Clone, Copy)]
pub enum NotificationMode {
    All,
    MentionsOnly,
    Mute,
}

#[derive(Clone, Copy)]
pub enum Role {
    Owner,
    Admin,
    Moderator,
    Member,
}

pub struct Member {
    pub user_id: String,
    pub display_name: Option<String>,
    pub avatar_url: Option<String>,
    pub role: Role,
    pub invited: bool,
}

pub struct UserProfile {
    pub user_id: String,
    pub display_name: Option<String>,
    pub avatar_url: Option<String>,
    pub is_me: bool,
    pub ignored: bool,
    pub verified: bool,
    /// They were verified, but their identity changed since.
    pub identity_changed: bool,
    pub can_verify: bool,
    /// An existing direct chat with them.
    pub direct_room: Option<String>,
    /// Their role in the chat the profile was opened from.
    pub role: Option<Role>,
    pub can_remove: bool,
    pub can_ban: bool,
}

impl From<core::NotificationMode> for NotificationMode {
    fn from(m: core::NotificationMode) -> Self {
        match m {
            core::NotificationMode::All => Self::All,
            core::NotificationMode::MentionsOnly => Self::MentionsOnly,
            core::NotificationMode::Mute => Self::Mute,
        }
    }
}

impl From<NotificationMode> for core::NotificationMode {
    fn from(m: NotificationMode) -> Self {
        match m {
            NotificationMode::All => Self::All,
            NotificationMode::MentionsOnly => Self::MentionsOnly,
            NotificationMode::Mute => Self::Mute,
        }
    }
}

impl From<core::Role> for Role {
    fn from(r: core::Role) -> Self {
        match r {
            core::Role::Owner => Self::Owner,
            core::Role::Admin => Self::Admin,
            core::Role::Moderator => Self::Moderator,
            core::Role::Member => Self::Member,
        }
    }
}

impl TesseraClient {
    pub async fn room_details(&self, room_id: String) -> Result<RoomDetails> {
        let inner = self.inner.clone();
        let d = on_runtime(async move { inner.room_details(&room_id).await }).await?;
        Ok(RoomDetails {
            id: d.id,
            name: d.name,
            topic: d.topic,
            avatar_url: d.avatar_url,
            alias: d.alias,
            is_direct: d.is_direct,
            is_encrypted: d.is_encrypted,
            can_edit: d.can_edit,
            can_set_avatar: d.can_set_avatar,
            can_invite: d.can_invite,
            notifications: d.notifications.into(),
        })
    }

    /// Joined and invited members: admins first, then by name.
    pub async fn room_members(&self, room_id: String) -> Result<Vec<Member>> {
        let inner = self.inner.clone();
        let members = on_runtime(async move { inner.room_members(&room_id).await }).await?;
        Ok(members
            .into_iter()
            .map(|m| Member {
                user_id: m.user_id,
                display_name: m.display_name,
                avatar_url: m.avatar_url,
                role: m.role.into(),
                invited: m.invited,
            })
            .collect())
    }

    /// A person's profile; with `room_id`, also their role there.
    pub async fn user_profile(&self, user_id: String, room_id: Option<String>) -> Result<UserProfile> {
        let inner = self.inner.clone();
        let p = on_runtime(async move { inner.user_profile(&user_id, room_id.as_deref()).await }).await?;
        Ok(UserProfile {
            user_id: p.user_id,
            display_name: p.display_name,
            avatar_url: p.avatar_url,
            is_me: p.is_me,
            ignored: p.ignored,
            verified: p.verified,
            identity_changed: p.identity_changed,
            can_verify: p.can_verify,
            direct_room: p.direct_room,
            role: p.role.map(Into::into),
            can_remove: p.can_remove,
            can_ban: p.can_ban,
        })
    }

    pub async fn set_room_name(&self, room_id: String, name: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.set_room_name(&room_id, &name).await }).await
    }

    pub async fn set_room_topic(&self, room_id: String, topic: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.set_room_topic(&room_id, &topic).await }).await
    }

    pub async fn invite(&self, room_id: String, user_id: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.invite(&room_id, &user_id).await }).await
    }

    pub async fn remove_member(
        &self,
        room_id: String,
        user_id: String,
        reason: Option<String>,
    ) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.remove_member(&room_id, &user_id, reason.as_deref()).await }).await
    }

    pub async fn ban(&self, room_id: String, user_id: String, reason: Option<String>) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.ban(&room_id, &user_id, reason.as_deref()).await }).await
    }

    pub async fn leave_room(&self, room_id: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.leave_room(&room_id).await }).await
    }

    pub async fn set_ignored(&self, user_id: String, ignored: bool) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.set_ignored(&user_id, ignored).await }).await
    }

    pub async fn set_notification_mode(&self, room_id: String, mode: NotificationMode) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.set_notification_mode(&room_id, mode.into()).await }).await
    }
}
