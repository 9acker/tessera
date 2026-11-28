//! Secrets (access/refresh tokens, store passphrase) in the OS credential store.
//!
//! The app calls [`use_platform_store`] once at startup. Without a usable store (no
//! Secret Service on a Linux desktop, or in tests that set none), sessions fall back to
//! the 0600 `session.json`; see `session.rs`.

use std::sync::Arc;

use anyhow::{Context, Result, anyhow};
use keyring_core::{CredentialStore, Entry};
use matrix_sdk::authentication::SessionTokens;
use serde::{Deserialize, Serialize};

const SERVICE: &str = "chat.tessera";

/// Everything that must not sit in a plain file.
#[derive(Clone, Serialize, Deserialize)]
pub(crate) struct Secrets {
    pub store_passphrase: String,
    #[serde(flatten)]
    pub tokens: SessionTokens,
}

/// Installs the platform's credential store as the default.
///
/// On Android, `Keyring.initializeNdkContext` must have run first (see `MainActivity`).
pub fn use_platform_store() -> Result<()> {
    let store = platform_store().map_err(|e| anyhow!("no OS credential store: {e}"))?;
    keyring_core::set_default_store(store);
    Ok(())
}

#[cfg(all(unix, not(any(target_os = "macos", target_os = "ios", target_os = "android"))))]
fn platform_store() -> keyring_core::Result<Arc<CredentialStore>> {
    Ok(zbus_secret_service_keyring_store::Store::new()?)
}

#[cfg(target_os = "macos")]
fn platform_store() -> keyring_core::Result<Arc<CredentialStore>> {
    Ok(apple_native_keyring_store::keychain::Store::new()?)
}

#[cfg(target_os = "ios")]
fn platform_store() -> keyring_core::Result<Arc<CredentialStore>> {
    Ok(apple_native_keyring_store::protected::Store::new()?)
}

#[cfg(target_os = "windows")]
fn platform_store() -> keyring_core::Result<Arc<CredentialStore>> {
    Ok(windows_native_keyring_store::Store::new()?)
}

#[cfg(target_os = "android")]
fn platform_store() -> keyring_core::Result<Arc<CredentialStore>> {
    Ok(android_native_keyring_store::Store::new()?)
}

/// Whether a credential store has been installed.
pub(crate) fn available() -> bool {
    keyring_core::get_default_store().is_some()
}

/// Writes `secrets` under `id`, replacing what was there.
pub(crate) async fn save(id: &str, secrets: &Secrets) -> Result<()> {
    let json = serde_json::to_string(secrets)?;
    blocking(id, move |entry| entry.set_password(&json)).await.context("saving secrets to the OS keyring")
}

pub(crate) async fn load(id: &str) -> Result<Secrets> {
    let json =
        blocking(id, |entry| entry.get_password()).await.context("reading secrets from the OS keyring")?;
    serde_json::from_str(&json).context("corrupt secrets in the OS keyring")
}

/// Removes the secrets under `id`. Missing entries are fine.
pub(crate) async fn delete(id: &str) -> Result<()> {
    match blocking(id, |entry| entry.delete_credential()).await {
        Ok(()) => Ok(()),
        Err(err) if matches!(err.downcast_ref(), Some(keyring_core::Error::NoEntry)) => Ok(()),
        Err(err) => Err(err.context("deleting secrets from the OS keyring")),
    }
}

/// Credential stores are synchronous and may block (D-Bus, unlock prompts).
async fn blocking<T: Send + 'static>(
    id: &str,
    op: impl FnOnce(&Entry) -> keyring_core::Result<T> + Send + 'static,
) -> Result<T> {
    let id = id.to_owned();
    tokio::task::spawn_blocking(move || {
        let entry = Entry::new(SERVICE, &id)?;
        op(&entry)
    })
    .await?
    .map_err(anyhow::Error::new)
}
