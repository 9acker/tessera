//! New chats, groups, joining rooms and invitations, for Dart.

use anyhow::Result;

use super::client::{on_runtime, TesseraClient};

pub struct Person {
    pub user_id: String,
    pub display_name: Option<String>,
    pub avatar_url: Option<String>,
}

pub struct InviteInfo {
    pub inviter_id: String,
    pub inviter_name: Option<String>,
    pub inviter_avatar: Option<String>,
    pub is_direct: bool,
}

impl TesseraClient {
    /// People to start a chat with; a typed full Matrix ID is offered too.
    pub async fn search_people(&self, query: String) -> Result<Vec<Person>> {
        let inner = self.inner.clone();
        let found = on_runtime(async move { inner.search_people(&query).await }).await?;
        Ok(found
            .into_iter()
            .map(|p| Person { user_id: p.user_id, display_name: p.display_name, avatar_url: p.avatar_url })
            .collect())
    }

    /// Room ID of the direct chat with `user_id` (existing, or new and encrypted).
    pub async fn open_direct_chat(&self, user_id: String) -> Result<String> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.open_direct_chat(&user_id).await }).await
    }

    /// Creates a private group inviting `people`; returns its room ID.
    pub async fn create_group(
        &self,
        name: String,
        topic: Option<String>,
        people: Vec<String>,
        encrypted: bool,
    ) -> Result<String> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.create_group(&name, topic.as_deref(), &people, encrypted).await }).await
    }

    /// Joins by `#alias:server`, `!id:server` or a matrix.to / matrix: link.
    pub async fn join_room(&self, address: String) -> Result<String> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.join_room(&address).await }).await
    }

    pub async fn invite_info(&self, room_id: String) -> Result<InviteInfo> {
        let inner = self.inner.clone();
        let i = on_runtime(async move { inner.invite_info(&room_id).await }).await?;
        Ok(InviteInfo {
            inviter_id: i.inviter_id,
            inviter_name: i.inviter_name,
            inviter_avatar: i.inviter_avatar,
            is_direct: i.is_direct,
        })
    }

    pub async fn accept_invite(&self, room_id: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.accept_invite(&room_id).await }).await
    }

    pub async fn decline_invite(&self, room_id: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.decline_invite(&room_id).await }).await
    }
}
