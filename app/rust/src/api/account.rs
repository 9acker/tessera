//! The own account (name, picture) and its sessions, for Dart.

use std::sync::Arc;

use anyhow::Result;
use tessera_core::account::SignOutError;

use super::client::{on_runtime, TesseraClient};
use super::security::SessionVerification;

pub struct AccountSession {
    pub device_id: String,
    pub name: Option<String>,
    /// Milliseconds since the Unix epoch.
    pub last_seen: Option<i64>,
    pub last_seen_ip: Option<String>,
    pub is_current: bool,
    pub verified: bool,
}

pub enum SignOutResult {
    Done,
    /// Ask for the account password and try again with it.
    PasswordNeeded,
    WrongPassword,
}

impl TesseraClient {
    pub async fn set_display_name(&self, name: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.set_display_name(&name).await }).await
    }

    /// Uploads the picture at `path` as the user's avatar (squared, scaled down).
    pub async fn set_avatar(&self, path: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.set_avatar(tokio::fs::read(&path).await?).await }).await
    }

    pub async fn remove_avatar(&self) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.remove_avatar().await }).await
    }

    pub async fn set_room_avatar(&self, room_id: String, path: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.set_room_avatar(&room_id, tokio::fs::read(&path).await?).await }).await
    }

    /// This session first, then by last use.
    pub async fn sessions(&self) -> Result<Vec<AccountSession>> {
        let inner = self.inner.clone();
        let sessions = on_runtime(async move { inner.sessions().await }).await?;
        Ok(sessions
            .into_iter()
            .map(|s| AccountSession {
                device_id: s.device_id,
                name: s.name,
                last_seen: s.last_seen.and_then(|t| t.try_into().ok()),
                last_seen_ip: s.last_seen_ip,
                is_current: s.is_current,
                verified: s.verified,
            })
            .collect())
    }

    pub async fn rename_session(&self, device_id: String, name: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.rename_session(&device_id, &name).await }).await
    }

    pub async fn sign_out_session(
        &self,
        device_id: String,
        password: Option<String>,
    ) -> Result<SignOutResult> {
        let inner = self.inner.clone();
        on_runtime(async move {
            match inner.sign_out_session(&device_id, password.as_deref()).await {
                Ok(()) => Ok(SignOutResult::Done),
                Err(SignOutError::PasswordNeeded) => Ok(SignOutResult::PasswordNeeded),
                Err(SignOutError::WrongPassword) => Ok(SignOutResult::WrongPassword),
                Err(SignOutError::Other(e)) => Err(e),
            }
        })
        .await
    }

    /// Emoji verification with another of the user's sessions.
    pub async fn verify_session(&self, device_id: String) -> Result<SessionVerification> {
        let inner = self.inner.clone();
        let v = on_runtime(async move { inner.verify_session(&device_id).await }).await?;
        Ok(SessionVerification::new(Arc::new(v)))
    }
}
