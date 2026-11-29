//! The user's own account: display name, avatar, and the sessions (devices)
//! signed in to it.

use anyhow::{Context, Result};
use matrix_sdk::ruma::api::client::uiaa::{AuthData, MatrixUserIdentifier, Password, UserIdentifier};
use matrix_sdk::ruma::events::room::avatar::ImageInfo;
use matrix_sdk::ruma::{DeviceId, OwnedDeviceId, RoomId, UInt};

use crate::Tessera;
use crate::attachments::prepare_avatar;
use crate::security::Verification;

/// One session (device) signed in to the account.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Session {
    pub device_id: String,
    pub name: Option<String>,
    /// Milliseconds since the Unix epoch.
    pub last_seen: Option<u64>,
    pub last_seen_ip: Option<String>,
    /// The session this app runs in.
    pub is_current: bool,
    /// Cross-signed by the user: trusted with their messages.
    pub verified: bool,
}

/// Why a session couldn't be signed out.
#[derive(Debug, thiserror::Error)]
pub enum SignOutError {
    /// The server wants the account password first.
    #[error("enter your password to sign out that session")]
    PasswordNeeded,
    #[error("that password isn't right")]
    WrongPassword,
    #[error(transparent)]
    Other(#[from] anyhow::Error),
}

impl Tessera {
    pub async fn set_display_name(&self, name: &str) -> Result<()> {
        let name = name.trim();
        let name = (!name.is_empty()).then_some(name);
        self.client().account().set_display_name(name).await.context("could not change your name")
    }

    /// Uploads `bytes` (a picture) as the user's avatar, squared and scaled down.
    pub async fn set_avatar(&self, bytes: Vec<u8>) -> Result<()> {
        let (data, mime, _) = tokio::task::spawn_blocking(move || prepare_avatar(&bytes)).await??;
        self.client().account().upload_avatar(&mime, data).await.context("could not change your picture")?;
        Ok(())
    }

    pub async fn remove_avatar(&self) -> Result<()> {
        self.client().account().set_avatar_url(None).await.context("could not remove your picture")
    }

    /// Sets a chat's picture, squared and scaled down like the user's avatar.
    pub async fn set_room_avatar(&self, room_id: &str, bytes: Vec<u8>) -> Result<()> {
        let room = self.client().get_room(<&RoomId>::try_from(room_id)?).context("unknown chat")?;
        let (data, mime, side) = tokio::task::spawn_blocking(move || prepare_avatar(&bytes)).await??;
        let mut info = ImageInfo::new();
        info.width = Some(UInt::from(side));
        info.height = Some(UInt::from(side));
        info.size = UInt::try_from(data.len() as u64).ok();
        room.upload_avatar(&mime, data, Some(info)).await.context("could not change the picture")?;
        Ok(())
    }

    /// The account's sessions: this one first, then by when they were last used.
    pub async fn sessions(&self) -> Result<Vec<Session>> {
        let client = self.client();
        let me = client.user_id().context("not logged in")?;
        let current = client.device_id().context("not logged in")?;
        let devices = client.devices().await.context("could not load your sessions")?.devices;
        let mut sessions = Vec::with_capacity(devices.len());
        for d in devices {
            let verified = match client.encryption().get_device(me, &d.device_id).await {
                Ok(Some(device)) => device.is_cross_signed_by_owner(),
                _ => false,
            };
            sessions.push(Session {
                is_current: d.device_id == current,
                device_id: d.device_id.to_string(),
                name: d.display_name.filter(|n| !n.trim().is_empty()),
                last_seen: d.last_seen_ts.map(|t| u64::from(t.0)),
                last_seen_ip: d.last_seen_ip,
                verified,
            });
        }
        sessions.sort_by_key(|s| (!s.is_current, std::cmp::Reverse(s.last_seen)));
        Ok(sessions)
    }

    pub async fn rename_session(&self, device_id: &str, name: &str) -> Result<()> {
        let device: &DeviceId = device_id.into();
        self.client().rename_device(device, name.trim()).await.context("could not rename the session")?;
        Ok(())
    }

    /// Signs another session out. Servers usually ask for the password: call
    /// again with it after [`SignOutError::PasswordNeeded`].
    pub async fn sign_out_session(
        &self,
        device_id: &str,
        password: Option<&str>,
    ) -> Result<(), SignOutError> {
        let client = self.client();
        let devices = [OwnedDeviceId::from(device_id)];
        let first = match client.delete_devices(&devices, None).await {
            Ok(_) => return Ok(()),
            Err(err) => err,
        };
        let Some(info) = first.as_uiaa_response() else {
            return Err(anyhow::Error::from(first).context("could not sign out the session").into());
        };
        let Some(password) = password else { return Err(SignOutError::PasswordNeeded) };
        let user = client.user_id().context("not logged in")?;
        let mut auth = Password::new(
            UserIdentifier::Matrix(MatrixUserIdentifier::new(user.to_string())),
            password.to_owned(),
        );
        auth.session = info.session.clone();
        match client.delete_devices(&devices, Some(AuthData::Password(auth))).await {
            Ok(_) => Ok(()),
            Err(err) if err.as_uiaa_response().is_some() => Err(SignOutError::WrongPassword),
            Err(err) => Err(anyhow::Error::from(err).context("could not sign out the session").into()),
        }
    }

    /// Emoji verification with another of the user's sessions.
    pub async fn verify_session(&self, device_id: &str) -> Result<Verification> {
        Verification::request_device(self.client(), device_id.into()).await
    }
}
