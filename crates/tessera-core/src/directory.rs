//! Finding people and rooms: starting direct chats, creating groups, joining
//! rooms by address, and answering invitations.

use anyhow::{Context, Result, bail};
use matrix_sdk::RoomState;
use matrix_sdk::ruma::api::client::room::create_room::v3::{Request as CreateRoom, RoomPreset};
use matrix_sdk::ruma::events::room::encryption::RoomEncryptionEventContent;
use matrix_sdk::ruma::events::{EmptyStateKey, InitialStateEvent};
use matrix_sdk::ruma::serde::Raw;
use matrix_sdk::ruma::{OwnedRoomOrAliasId, OwnedServerName, OwnedUserId, RoomId, RoomOrAliasId, UserId};

use crate::Tessera;

/// A person to start a chat with.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Person {
    pub user_id: String,
    pub display_name: Option<String>,
    pub avatar_url: Option<String>,
}

/// Who invited the user to a room, for the invitation screen.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct InviteInfo {
    pub inviter_id: String,
    pub inviter_name: Option<String>,
    pub inviter_avatar: Option<String>,
    pub is_direct: bool,
}

impl Tessera {
    /// People matching `query` in the server's user directory. A full Matrix ID
    /// that isn't listed (e.g. on another server) is offered too, with its profile
    /// if the server can find one.
    pub async fn search_people(&self, query: &str) -> Result<Vec<Person>> {
        let query = query.trim();
        if query.is_empty() {
            return Ok(Vec::new());
        }
        let me = self.client().user_id().map(ToOwned::to_owned);
        let found = self.client().search_users(query, 20).await.context("could not search")?;
        let mut people: Vec<Person> = found
            .results
            .into_iter()
            .filter(|u| Some(&u.user_id) != me.as_ref())
            .map(|u| Person {
                user_id: u.user_id.to_string(),
                display_name: u.display_name,
                avatar_url: u.avatar_url.map(|a| a.to_string()),
            })
            .collect();

        if let Ok(user_id) = <&UserId>::try_from(query)
            && Some(user_id) != me.as_deref()
            && !people.iter().any(|p| p.user_id == user_id.as_str())
        {
            let profile = self.client().account().fetch_user_profile_of(user_id).await.ok();
            let field = |name: &str| {
                profile.as_ref().and_then(|p| p.get(name)).and_then(|v| v.as_str()).map(str::to_owned)
            };
            people.insert(
                0,
                Person {
                    user_id: user_id.to_string(),
                    display_name: field("displayname"),
                    avatar_url: field("avatar_url"),
                },
            );
        }
        Ok(people)
    }

    /// The direct chat with `user_id`: an existing one if there is, else a new,
    /// encrypted one. Returns its room ID.
    pub async fn open_direct_chat(&self, user_id: &str) -> Result<String> {
        let user = <&UserId>::try_from(user_id).context("not a Matrix ID")?;
        if let Some(room) = self
            .client()
            .get_dm_rooms(user)
            .find(|r| matches!(r.state(), RoomState::Joined | RoomState::Invited))
        {
            return Ok(room.room_id().to_string());
        }
        let room = self.client().create_dm(user).await.context("could not start the chat")?;
        Ok(room.room_id().to_string())
    }

    /// Creates a private group and invites `people`. Returns its room ID.
    pub async fn create_group(
        &self,
        name: &str,
        topic: Option<&str>,
        people: &[String],
        encrypted: bool,
    ) -> Result<String> {
        let name = name.trim();
        if name.is_empty() {
            bail!("a group needs a name");
        }
        let invite = people
            .iter()
            .map(|p| OwnedUserId::try_from(p.as_str()).with_context(|| format!("{p} is not a Matrix ID")))
            .collect::<Result<Vec<_>>>()?;
        let mut request = CreateRoom::new();
        request.name = Some(name.to_owned());
        request.topic = topic.map(str::trim).filter(|t| !t.is_empty()).map(str::to_owned);
        request.invite = invite;
        request.preset = Some(RoomPreset::PrivateChat);
        // Everyone may join calls: a call membership is a state event, which
        // only moderators could send otherwise (Element does the same).
        request.power_level_content_override = Some(
            Raw::new(&serde_json::json!({ "events": { crate::calls::MEMBER_EVENT: 0 } }))?.cast_unchecked(),
        );
        if encrypted {
            let event = InitialStateEvent::<RoomEncryptionEventContent>::new(
                EmptyStateKey,
                RoomEncryptionEventContent::with_recommended_defaults(),
            );
            request.initial_state = vec![Raw::new(&event)?.cast_unchecked()];
        }
        let room = self.client().create_room(request).await.context("could not create the group")?;
        Ok(room.room_id().to_string())
    }

    /// Joins a room by address (`#room:server`), ID (`!id:server`), or a
    /// `matrix.to` / `matrix:` link. Returns its room ID.
    pub async fn join_room(&self, address: &str) -> Result<String> {
        let (target, via) = parse_room_address(address)?;
        let room =
            self.client().join_room_by_id_or_alias(&target, &via).await.context("could not join the room")?;
        Ok(room.room_id().to_string())
    }

    /// Who invited the user to `room_id`.
    pub async fn invite_info(&self, room_id: &str) -> Result<InviteInfo> {
        let room = self.client().get_room(<&RoomId>::try_from(room_id)?).context("unknown room")?;
        let invite = room.invite_details().await?;
        Ok(InviteInfo {
            inviter_id: invite.inviter_id.to_string(),
            inviter_name: invite.inviter.as_ref().and_then(|m| m.display_name().map(str::to_owned)),
            inviter_avatar: invite.inviter.as_ref().and_then(|m| m.avatar_url()).map(|u| u.to_string()),
            is_direct: room.is_direct().await.unwrap_or(false),
        })
    }

    pub async fn accept_invite(&self, room_id: &str) -> Result<()> {
        let room = self.client().get_room(<&RoomId>::try_from(room_id)?).context("unknown room")?;
        room.join().await.context("could not join")?;
        Ok(())
    }

    pub async fn decline_invite(&self, room_id: &str) -> Result<()> {
        let room = self.client().get_room(<&RoomId>::try_from(room_id)?).context("unknown room")?;
        room.leave().await.context("could not decline")?;
        Ok(())
    }
}

/// `#room:server`, `!id:server`, `https://matrix.to/#/#room:server?via=x`, or
/// `matrix:r/room:server` → what to join, and servers to try.
pub fn parse_room_address(address: &str) -> Result<(OwnedRoomOrAliasId, Vec<OwnedServerName>)> {
    let address = address.trim();
    let (target, query) = if let Some(rest) = address.strip_prefix("https://matrix.to/#/") {
        let (t, q) = rest.split_once('?').unwrap_or((rest, ""));
        (percent_decode(t), q.to_owned())
    } else if let Some(rest) = address.strip_prefix("matrix:") {
        let (t, q) = rest.split_once('?').unwrap_or((rest, ""));
        let t = if let Some(alias) = t.strip_prefix("r/") {
            format!("#{alias}")
        } else if let Some(id) = t.strip_prefix("roomid/") {
            format!("!{id}")
        } else {
            bail!("that link doesn't point to a room");
        };
        (percent_decode(&t), q.to_owned())
    } else {
        (address.to_owned(), String::new())
    };
    // An event link (`#/!room/$event`) still names the room first.
    let target = target.split('/').next().unwrap_or_default();
    let target =
        <&RoomOrAliasId>::try_from(target).context("that's not a room address like #room:example.org")?;
    let via = query
        .split('&')
        .filter_map(|kv| kv.strip_prefix("via="))
        .filter_map(|s| OwnedServerName::try_from(percent_decode(s)).ok())
        .collect();
    Ok((target.to_owned(), via))
}

fn percent_decode(s: &str) -> String {
    let mut out = Vec::with_capacity(s.len());
    let b = s.as_bytes();
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%'
            && let Some(hex) = s.get(i + 1..i + 3)
            && let Ok(v) = u8::from_str_radix(hex, 16)
        {
            out.push(v);
            i += 3;
            continue;
        }
        out.push(b[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn room_addresses() {
        let (t, via) = parse_room_address(" #tessera:example.org ").unwrap();
        assert_eq!((t.as_str(), via.len()), ("#tessera:example.org", 0));
        let (t, _) = parse_room_address("!abc:example.org").unwrap();
        assert_eq!(t.as_str(), "!abc:example.org");
        let (t, via) =
            parse_room_address("https://matrix.to/#/%23tessera%3Aexample.org?via=example.org&via=other.net")
                .unwrap();
        assert_eq!(t.as_str(), "#tessera:example.org");
        assert_eq!(via.iter().map(|s| s.as_str()).collect::<Vec<_>>(), ["example.org", "other.net"]);
        let (t, _) = parse_room_address("https://matrix.to/#/!abc:example.org/$event?via=x.org").unwrap();
        assert_eq!(t.as_str(), "!abc:example.org", "event links name their room");
        let (t, _) = parse_room_address("matrix:r/tessera:example.org").unwrap();
        assert_eq!(t.as_str(), "#tessera:example.org");
        assert!(parse_room_address("hello").is_err());
        assert!(parse_room_address("matrix:u/alice:example.org").is_err());
    }
}
