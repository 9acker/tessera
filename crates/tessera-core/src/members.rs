//! Chat details and people: a chat's name, topic, members and notification mode,
//! a person's profile, and moderation (invite, remove, ban, leave, ignore).

use anyhow::{Context, Result};
use matrix_sdk::notification_settings::{
    IsEncrypted, IsOneToOne, NotificationSettings, RoomNotificationMode,
};
use matrix_sdk::room::RoomMember;
use matrix_sdk::ruma::events::StateEventType;
use matrix_sdk::ruma::events::room::member::MembershipState;
use matrix_sdk::ruma::events::room::power_levels::UserPowerLevel;
use matrix_sdk::ruma::{RoomId, UserId};
use matrix_sdk::{Room, RoomMemberships};

use crate::Tessera;

/// What a chat's info screen shows.
#[derive(Clone, Debug, PartialEq)]
pub struct RoomDetails {
    pub id: String,
    pub name: String,
    pub topic: Option<String>,
    pub avatar_url: Option<String>,
    /// `#room:server`, if the room has one.
    pub alias: Option<String>,
    pub is_direct: bool,
    pub is_encrypted: bool,
    /// The user may change the name and topic.
    pub can_edit: bool,
    /// The user may change the chat's picture.
    pub can_set_avatar: bool,
    pub can_invite: bool,
    pub notifications: NotificationMode,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NotificationMode {
    All,
    MentionsOnly,
    Mute,
}

/// Rank in a chat, from its power levels.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Role {
    /// Room creator (room version 12+): can't be demoted.
    Owner,
    Admin,
    Moderator,
    Member,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Member {
    pub user_id: String,
    pub display_name: Option<String>,
    pub avatar_url: Option<String>,
    pub role: Role,
    /// Invited but not joined yet.
    pub invited: bool,
}

/// A person, as their profile screen shows them.
#[derive(Clone, Debug, PartialEq)]
pub struct UserProfile {
    pub user_id: String,
    pub display_name: Option<String>,
    pub avatar_url: Option<String>,
    pub is_me: bool,
    pub ignored: bool,
    /// Their identity is verified by the user.
    pub verified: bool,
    /// They were verified, but their identity has changed since: warn, offer to
    /// verify again ([`Tessera::withdraw_verification`] accepts the change).
    pub identity_changed: bool,
    /// They have an identity at all (set up cross-signing), so can be verified.
    pub can_verify: bool,
    /// An existing direct chat with them.
    pub direct_room: Option<String>,
    /// Their role in the chat the profile was opened from, if they're in it.
    pub role: Option<Role>,
    /// The user may remove / ban them from that chat.
    pub can_remove: bool,
    pub can_ban: bool,
}

impl Tessera {
    fn room(&self, room_id: &str) -> Result<Room> {
        self.client().get_room(<&RoomId>::try_from(room_id)?).context("unknown chat")
    }

    pub async fn room_details(&self, room_id: &str) -> Result<RoomDetails> {
        let room = self.room(room_id)?;
        let is_direct = room.is_direct().await.unwrap_or(false);
        let is_encrypted = room.encryption_state().is_encrypted();
        let me = room.get_member_no_sync(self.client().user_id().context("not logged in")?).await?;
        let may = |state| me.as_ref().is_some_and(|m| m.can_send_state(state));
        Ok(RoomDetails {
            id: room.room_id().to_string(),
            name: room.display_name().await.map(|n| n.to_string()).unwrap_or_default(),
            topic: room.topic().filter(|t| !t.trim().is_empty()),
            avatar_url: room.avatar_url().map(|u| u.to_string()),
            alias: room.canonical_alias().map(|a| a.to_string()),
            is_direct,
            is_encrypted,
            can_edit: may(StateEventType::RoomName) && may(StateEventType::RoomTopic),
            can_set_avatar: may(StateEventType::RoomAvatar),
            can_invite: me.as_ref().is_some_and(|m| m.can_invite()),
            notifications: self.notification_mode(&room).await,
        })
    }

    /// Joined and invited members: admins first, then by name.
    pub async fn room_members(&self, room_id: &str) -> Result<Vec<Member>> {
        let room = self.room(room_id)?;
        let members = room
            .members(RoomMemberships::JOIN | RoomMemberships::INVITE)
            .await
            .context("could not load the members")?;
        let mut members: Vec<Member> = members
            .iter()
            .map(|m| Member {
                user_id: m.user_id().to_string(),
                display_name: m.display_name().map(str::to_owned),
                avatar_url: m.avatar_url().map(|u| u.to_string()),
                role: role(m),
                invited: m.membership() == &MembershipState::Invite,
            })
            .collect();
        members.sort_by_cached_key(|m| {
            let name = m.display_name.as_deref().unwrap_or(m.user_id.trim_start_matches('@')).to_lowercase();
            (m.invited, m.role, name)
        });
        Ok(members)
    }

    /// `user_id`'s profile; with `room_id`, also their role there and what the user
    /// may do to them.
    pub async fn user_profile(&self, user_id: &str, room_id: Option<&str>) -> Result<UserProfile> {
        let user = <&UserId>::try_from(user_id).context("not a Matrix ID")?;
        let client = self.client();
        let me_id = client.user_id().context("not logged in")?;
        let mut profile = UserProfile {
            user_id: user.to_string(),
            display_name: None,
            avatar_url: None,
            is_me: user == me_id,
            ignored: client.is_user_ignored(user).await,
            verified: false,
            identity_changed: false,
            can_verify: false,
            direct_room: client
                .get_dm_rooms(user)
                .find(|r| r.state() == matrix_sdk::RoomState::Joined)
                .map(|r| r.room_id().to_string()),
            role: None,
            can_remove: false,
            can_ban: false,
        };
        if let Some(room) = room_id.map(|id| self.room(id)).transpose()?
            && let Some(member) = room.get_member_no_sync(user).await?
            && matches!(member.membership(), MembershipState::Join | MembershipState::Invite)
        {
            profile.display_name = member.display_name().map(str::to_owned);
            profile.avatar_url = member.avatar_url().map(|u| u.to_string());
            profile.role = Some(role(&member));
            if !profile.is_me
                && let Some(me) = room.get_member_no_sync(me_id).await?
            {
                // Only over people with a lower power level.
                let above = me.power_level() > member.power_level();
                profile.can_remove = above && me.can_kick();
                profile.can_ban = above && me.can_ban();
            }
        }
        if profile.display_name.is_none() {
            // Not in that room: ask their server. Profiles can be private; that's fine.
            if let Ok(p) = client.account().fetch_user_profile_of(user).await {
                let field = |name: &str| p.get(name).and_then(|v| v.as_str()).map(str::to_owned);
                profile.display_name = field("displayname");
                profile.avatar_url = profile.avatar_url.or_else(|| field("avatar_url"));
            }
        }
        // From the server, not just the store: someone never seen in an encrypted
        // chat isn't tracked yet. Offline, fall back to what's stored.
        let encryption = client.encryption();
        let identity = match encryption.request_user_identity(user).await {
            Ok(identity) => identity,
            Err(_) => encryption.get_user_identity(user).await.ok().flatten(),
        };
        if let Some(identity) = identity {
            profile.verified = identity.is_verified();
            profile.identity_changed = identity.has_verification_violation();
            profile.can_verify = !profile.is_me;
        }
        Ok(profile)
    }

    pub async fn set_room_name(&self, room_id: &str, name: &str) -> Result<()> {
        self.room(room_id)?.set_name(name.trim().to_owned()).await.context("could not rename the chat")?;
        Ok(())
    }

    pub async fn set_room_topic(&self, room_id: &str, topic: &str) -> Result<()> {
        self.room(room_id)?.set_room_topic(topic.trim()).await.context("could not change the topic")?;
        Ok(())
    }

    pub async fn invite(&self, room_id: &str, user_id: &str) -> Result<()> {
        let user = <&UserId>::try_from(user_id).context("not a Matrix ID")?;
        self.room(room_id)?.invite_user_by_id(user).await.with_context(|| format!("could not invite {user}"))
    }

    /// Removes `user_id` from the chat; they can come back if it's open or invited.
    pub async fn remove_member(&self, room_id: &str, user_id: &str, reason: Option<&str>) -> Result<()> {
        let user = <&UserId>::try_from(user_id).context("not a Matrix ID")?;
        self.room(room_id)?.kick_user(user, reason).await.context("could not remove them")
    }

    pub async fn ban(&self, room_id: &str, user_id: &str, reason: Option<&str>) -> Result<()> {
        let user = <&UserId>::try_from(user_id).context("not a Matrix ID")?;
        self.room(room_id)?.ban_user(user, reason).await.context("could not ban them")
    }

    pub async fn leave_room(&self, room_id: &str) -> Result<()> {
        self.room(room_id)?.leave().await.context("could not leave the chat")
    }

    /// Hides everything `user_id` sends, everywhere (or shows it again).
    pub async fn set_ignored(&self, user_id: &str, ignored: bool) -> Result<()> {
        let user = <&UserId>::try_from(user_id).context("not a Matrix ID")?;
        let account = self.client().account();
        if ignored { account.ignore_user(user).await } else { account.unignore_user(user).await }
            .context("could not change the ignore list")
    }

    /// Sets which messages in the chat notify. Choosing what the chat would do by
    /// default removes the chat's own rule instead of adding one.
    pub async fn set_notification_mode(&self, room_id: &str, mode: NotificationMode) -> Result<()> {
        let room = self.room(room_id)?;
        let settings = self.client().notification_settings().await;
        let mode = match mode {
            NotificationMode::All => RoomNotificationMode::AllMessages,
            NotificationMode::MentionsOnly => RoomNotificationMode::MentionsAndKeywordsOnly,
            NotificationMode::Mute => RoomNotificationMode::Mute,
        };
        if mode == default_mode(&settings, &room).await {
            settings.delete_user_defined_room_rules(room.room_id()).await
        } else {
            settings.set_room_notification_mode(room.room_id(), mode).await
        }
        .context("could not change notifications")
    }

    async fn notification_mode(&self, room: &Room) -> NotificationMode {
        let settings = self.client().notification_settings().await;
        let mode = match settings.get_user_defined_room_notification_mode(room.room_id()).await {
            Some(mode) => mode,
            None => default_mode(&settings, room).await,
        };
        match mode {
            RoomNotificationMode::AllMessages => NotificationMode::All,
            RoomNotificationMode::MentionsAndKeywordsOnly => NotificationMode::MentionsOnly,
            RoomNotificationMode::Mute => NotificationMode::Mute,
        }
    }
}

async fn default_mode(settings: &NotificationSettings, room: &Room) -> RoomNotificationMode {
    settings
        .get_default_room_notification_mode(
            IsEncrypted::from(room.encryption_state().is_encrypted()),
            IsOneToOne::from(room.active_members_count() == 2),
        )
        .await
}

fn role(member: &RoomMember) -> Role {
    match member.power_level() {
        UserPowerLevel::Infinite => Role::Owner,
        UserPowerLevel::Int(p) if i64::from(p) >= 100 => Role::Admin,
        UserPowerLevel::Int(p) if i64::from(p) >= 50 => Role::Moderator,
        _ => Role::Member,
    }
}
