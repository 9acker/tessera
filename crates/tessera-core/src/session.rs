//! Login, session persistence and the sync loop.

use std::path::{Path, PathBuf};
use std::sync::Arc;

use anyhow::{Context, Result, anyhow};
use matrix_sdk::authentication::matrix::MatrixSession;
use matrix_sdk::sliding_sync::VersionBuilder;
use matrix_sdk::{AuthSession, Client, ClientBuildError};
use matrix_sdk_ui::sync_service::SyncService;
use rand::RngCore;
use serde::{Deserialize, Serialize};

const SESSION_FILE: &str = "session.json";
const STORE_DIR: &str = "store";
const DEVICE_NAME: &str = "Tessera";
/// The SDK retries failing requests with backoff; logging out must not hang on a dead server.
const LOGOUT_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(10);

/// What we persist between app starts.
///
/// TODO(security): the access token and store passphrase belong in the OS keyring
/// (Secret Service / Keychain / Android Keystore). Until then the file is written 0600.
#[derive(Serialize, Deserialize)]
struct StoredSession {
    homeserver: String,
    store_passphrase: String,
    session: MatrixSession,
}

/// A logged-in account and its sync machinery.
pub struct Tessera {
    client: Client,
    sync: Arc<SyncService>,
    data_dir: PathBuf,
}

impl Tessera {
    /// Logs in with a password and persists the session in `data_dir`.
    ///
    /// `server` may be a server name (`matrix.org`, discovered via `.well-known`) or a
    /// full homeserver URL. `user` may be a localpart or a full Matrix ID.
    pub async fn login_password(
        data_dir: impl AsRef<Path>,
        server: &str,
        user: &str,
        password: &str,
    ) -> Result<Self> {
        let data_dir = data_dir.as_ref().to_owned();
        // A fresh login always gets a fresh store: never mix keys of two devices.
        let store = data_dir.join(STORE_DIR);
        if store.exists() {
            tokio::fs::remove_dir_all(&store).await.context("clearing old store")?;
        }
        tokio::fs::create_dir_all(&data_dir).await?;

        let passphrase = random_passphrase();
        let client = build_client(&data_dir, &passphrase, Server::Discover(server)).await?;
        client
            .matrix_auth()
            .login_username(user, password)
            .initial_device_display_name(DEVICE_NAME)
            .await
            .context("login failed")?;

        let session = client.matrix_auth().session().context("no session after login")?;
        let stored = StoredSession {
            homeserver: client.homeserver().to_string(),
            store_passphrase: passphrase,
            session,
        };
        write_session(&data_dir, &stored).await?;

        Self::finish(client, data_dir).await
    }

    /// Restores the session stored in `data_dir`, if there is one.
    pub async fn restore(data_dir: impl AsRef<Path>) -> Result<Option<Self>> {
        let data_dir = data_dir.as_ref().to_owned();
        let path = data_dir.join(SESSION_FILE);
        if !path.exists() {
            return Ok(None);
        }
        let stored: StoredSession =
            serde_json::from_slice(&tokio::fs::read(&path).await?).context("corrupt session file")?;
        let client =
            build_client(&data_dir, &stored.store_passphrase, Server::Url(&stored.homeserver)).await?;
        client.restore_session(AuthSession::Matrix(stored.session)).await?;
        Ok(Some(Self::finish(client, data_dir).await?))
    }

    async fn finish(client: Client, data_dir: PathBuf) -> Result<Self> {
        persist_token_refreshes(&client, &data_dir);
        let sync = Arc::new(SyncService::builder(client.clone()).build().await?);
        Ok(Self { client, sync, data_dir })
    }

    pub fn client(&self) -> &Client {
        &self.client
    }

    pub fn sync_service(&self) -> &Arc<SyncService> {
        &self.sync
    }

    pub fn user_id(&self) -> String {
        self.client.user_id().map(|u| u.to_string()).unwrap_or_default()
    }

    /// Starts (or resumes) syncing in the background.
    pub async fn start_sync(&self) {
        self.sync.start().await;
    }

    /// Pauses syncing, e.g. when the app goes to the background.
    pub async fn stop_sync(&self) {
        self.sync.stop().await;
    }

    /// Logs out on the server and deletes all local data of this account.
    ///
    /// The instance must not be used afterwards.
    pub async fn logout(&self) -> Result<()> {
        self.sync.stop().await;
        match tokio::time::timeout(LOGOUT_TIMEOUT, self.client.logout()).await {
            Ok(Ok(())) => {}
            Ok(Err(err)) => tracing::warn!("server-side logout failed, wiping local data anyway: {err}"),
            Err(_) => tracing::warn!("server-side logout timed out, wiping local data anyway"),
        }
        tokio::fs::remove_dir_all(&self.data_dir).await.ok();
        Ok(())
    }
}

enum Server<'a> {
    Discover(&'a str),
    Url(&'a str),
}

async fn build_client(data_dir: &Path, passphrase: &str, server: Server<'_>) -> Result<Client> {
    let mut builder = Client::builder()
        .sqlite_store(data_dir.join(STORE_DIR), Some(passphrase))
        .sliding_sync_version_builder(VersionBuilder::Discover)
        .handle_refresh_tokens();
    builder = match server {
        Server::Discover(name) => builder.server_name_or_homeserver_url(name.trim()),
        Server::Url(url) => builder.homeserver_url(url),
    };
    builder.build().await.map_err(|err| match err {
        // Discovery fails the build when /versions lacks simplified sliding sync (MSC4186).
        ClientBuildError::SlidingSyncVersion(_) => {
            anyhow!("this server does not support sliding sync, which Tessera requires")
        }
        err => anyhow::Error::new(err).context("could not reach the server"),
    })
}

/// Keeps `session.json` up to date when the SDK refreshes the access token.
fn persist_token_refreshes(client: &Client, data_dir: &Path) {
    let client = client.clone();
    let data_dir = data_dir.to_owned();
    tokio::spawn(async move {
        let mut changes = client.subscribe_to_session_changes();
        while let Ok(change) = changes.recv().await {
            if !matches!(change, matrix_sdk::SessionChange::TokensRefreshed) {
                continue;
            }
            let Some(session) = client.matrix_auth().session() else { continue };
            let path = data_dir.join(SESSION_FILE);
            let result = async {
                let mut stored: StoredSession = serde_json::from_slice(&tokio::fs::read(&path).await?)?;
                stored.session = session;
                write_session(&data_dir, &stored).await
            }
            .await;
            if let Err(err) = result {
                tracing::error!("failed to persist refreshed tokens: {err:#}");
            }
        }
    });
}

async fn write_session(data_dir: &Path, stored: &StoredSession) -> Result<()> {
    let path = data_dir.join(SESSION_FILE);
    let tmp = path.with_extension("json.tmp");
    tokio::fs::write(&tmp, serde_json::to_vec(stored)?).await?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        tokio::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o600)).await?;
    }
    tokio::fs::rename(&tmp, &path).await?;
    Ok(())
}

fn random_passphrase() -> String {
    let mut bytes = [0u8; 32];
    rand::rng().fill_bytes(&mut bytes);
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}
