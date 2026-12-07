//! Login, session persistence and the sync loop.

use std::path::{Path, PathBuf};
use std::sync::Arc;

use anyhow::{Context, Result};
use matrix_sdk::authentication::SessionTokens;
use matrix_sdk::authentication::matrix::MatrixSession;
use matrix_sdk::encryption::{BackupDownloadStrategy, EncryptionSettings};
use matrix_sdk::sliding_sync::VersionBuilder;
use matrix_sdk::{AuthSession, Client, ClientBuildError, SessionMeta};
use matrix_sdk_ui::sync_service::SyncService;
use rand::RngCore;
use serde::{Deserialize, Serialize};

use crate::secrets::{self, Secrets};

const SESSION_FILE: &str = "session.json";
const STORE_DIR: &str = "store";
const DEVICE_NAME: &str = "Tessera";
/// The SDK retries failing requests with backoff; logging out must not hang on a dead server.
const LOGOUT_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(10);

/// What `session.json` holds. Secrets live in the OS keyring when there is one.
#[derive(Serialize, Deserialize)]
struct SessionFile {
    homeserver: String,
    #[serde(flatten)]
    meta: SessionMeta,
    secrets: SecretsAt,
    /// The server's sliding sync, found at login: restoring then needs no
    /// network (opening the app offline must not end in the login screen).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    sliding_sync: Option<SlidingSync>,
}

#[derive(Clone, Copy, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum SlidingSync {
    /// MSC4186 as Synapse serves it (`org.matrix.simplified_msc3575`).
    Unstable,
    Stable,
}

impl SlidingSync {
    fn of(client: &Client) -> Option<Self> {
        match client.sliding_sync_version() {
            matrix_sdk::sliding_sync::Version::Unstable => Some(Self::Unstable),
            matrix_sdk::sliding_sync::Version::Stable => Some(Self::Stable),
            matrix_sdk::sliding_sync::Version::None => None,
        }
    }

    fn builder(self) -> VersionBuilder {
        match self {
            Self::Unstable => VersionBuilder::Unstable,
            Self::Stable => VersionBuilder::Stable,
        }
    }
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum SecretsAt {
    /// In the OS keyring under this id (one per login, so devices never share an entry).
    Keyring { id: String },
    /// Inline, because the platform offered no keyring. The file is 0600.
    File(Secrets),
}

/// The format before secrets moved to the keyring; migrated on restore.
#[derive(Deserialize)]
struct LegacySessionFile {
    homeserver: String,
    store_passphrase: String,
    session: MatrixSession,
}

#[derive(Deserialize)]
#[serde(untagged)]
enum AnySessionFile {
    Current(SessionFile),
    Legacy(LegacySessionFile),
}

/// A logged-in account and its sync machinery.
pub struct Tessera {
    client: Client,
    sync: Arc<SyncService>,
    data_dir: PathBuf,
    pub(crate) notifications: tokio::sync::broadcast::Sender<crate::notifications::NewNotification>,
    pub(crate) reads: Arc<crate::notifications::Reads>,
    pub(crate) rings: tokio::sync::broadcast::Sender<crate::calls::RingEvent>,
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
        forget_local_session(&data_dir).await;
        tokio::fs::create_dir_all(&data_dir).await?;

        let passphrase = random_hex();
        let client =
            build_client(&data_dir, &passphrase, Server::Discover(server), VersionBuilder::Discover).await?;
        client
            .matrix_auth()
            .login_username(user, password)
            .initial_device_display_name(DEVICE_NAME)
            .await
            .context("login failed")?;

        let session = client.matrix_auth().session().context("no session after login")?;
        let secrets = Secrets { store_passphrase: passphrase, tokens: session.tokens };
        let secrets = if secrets::available() {
            let id = random_hex();
            match secrets::save(&id, &secrets).await {
                Ok(()) => SecretsAt::Keyring { id },
                Err(err) => {
                    tracing::warn!("keeping secrets in session.json: {err:#}");
                    SecretsAt::File(secrets)
                }
            }
        } else {
            tracing::warn!("no OS keyring available; keeping secrets in session.json");
            SecretsAt::File(secrets)
        };
        let file = SessionFile {
            homeserver: client.homeserver().to_string(),
            meta: session.meta,
            secrets,
            sliding_sync: SlidingSync::of(&client),
        };
        write_session(&data_dir, &file).await?;

        Self::finish(client, data_dir).await
    }

    /// Restores the session stored in `data_dir`, if there is one.
    pub async fn restore(data_dir: impl AsRef<Path>) -> Result<Option<Self>> {
        let started = std::time::Instant::now();
        let restored = Self::restore_inner(data_dir).await;
        if let Ok(Some(_)) = &restored {
            tracing::info!(target: "tessera::perf", ms = started.elapsed().as_millis(), "session restored");
        }
        restored
    }

    async fn restore_inner(data_dir: impl AsRef<Path>) -> Result<Option<Self>> {
        let data_dir = data_dir.as_ref().to_owned();
        let Some(mut file) = read_session(&data_dir).await? else { return Ok(None) };
        let t = std::time::Instant::now();
        let secrets = match &file.secrets {
            SecretsAt::Keyring { id } => secrets::load(id).await?,
            SecretsAt::File(secrets) => secrets.clone(),
        };
        let keyring_ms = t.elapsed().as_millis();
        let t = std::time::Instant::now();
        let server = Server::Url(&file.homeserver);
        let client = match file.sliding_sync {
            Some(known) => {
                build_client(&data_dir, &secrets.store_passphrase, server, known.builder()).await?
            }
            // Logged in before the version was kept: ask the server, and when it
            // can't be reached, go on with Synapse's (sync fixes it up later).
            None => {
                let asked =
                    build_client(&data_dir, &secrets.store_passphrase, server, VersionBuilder::Discover)
                        .await;
                match asked {
                    Ok(client) => {
                        file.sliding_sync = SlidingSync::of(&client);
                        if let Err(e) = write_session(&data_dir, &file).await {
                            tracing::warn!("couldn't keep the sliding sync version: {e:#}");
                        }
                        client
                    }
                    Err(e) if e.downcast_ref::<NoSlidingSync>().is_some() => return Err(e),
                    Err(e) => {
                        tracing::warn!("server unreachable at start ({e:#}); restoring offline");
                        build_client(
                            &data_dir,
                            &secrets.store_passphrase,
                            Server::Url(&file.homeserver),
                            VersionBuilder::Unstable,
                        )
                        .await?
                    }
                }
            }
        };
        let stores_ms = t.elapsed().as_millis();
        let t = std::time::Instant::now();
        let session = MatrixSession { meta: file.meta.clone(), tokens: secrets.tokens };
        client.restore_session(AuthSession::Matrix(session)).await?;
        let session_ms = t.elapsed().as_millis();
        let t = std::time::Instant::now();
        let tessera = Self::finish(client, data_dir).await?;
        tracing::info!(
            target: "tessera::perf",
            keyring_ms,
            stores_ms,
            session_ms,
            sync_setup_ms = t.elapsed().as_millis(),
            "restore steps"
        );
        Ok(Some(tessera))
    }

    async fn finish(client: Client, data_dir: PathBuf) -> Result<Self> {
        persist_token_refreshes(&client, &data_dir);
        // Offline mode: after a network failure (a phone in the background, a lost
        // connection) the service waits for the server and resumes by itself instead
        // of stopping for good.
        let sync = Arc::new(SyncService::builder(client.clone()).with_offline_mode().build().await?);
        restart_after_errors(&sync);
        resume_send_queue(&client, &sync);
        let (notifications, _) = tokio::sync::broadcast::channel(64);
        let reads = crate::notifications::Reads::new();
        crate::notifications::register(&client, notifications.clone(), reads.clone()).await;
        let (rings, _) = tokio::sync::broadcast::channel(16);
        crate::calls::register_rings(&client, rings.clone());
        Ok(Self { client, sync, data_dir, notifications, reads, rings })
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
        self.client.send_queue().set_enabled(true).await;
    }

    /// Pauses syncing, e.g. when the app goes to the background.
    pub async fn stop_sync(&self) {
        self.sync.stop().await;
    }

    /// Calls `on_change` with whether the server is reachable, as far as the
    /// sync knows (it retries by itself while not), first with the current
    /// value, then on every change, until it returns [`ControlFlow::Break`].
    /// A paused sync (app in the background) counts as reachable.
    pub async fn watch_online(&self, mut on_change: impl FnMut(bool) -> std::ops::ControlFlow<()>) {
        use matrix_sdk_ui::sync_service::State;
        let mut states = self.sync.state();
        let mut state = states.get();
        let mut last = None;
        loop {
            let online = !matches!(state, State::Offline | State::Error(_));
            if last != Some(online) {
                last = Some(online);
                if on_change(online).is_break() {
                    return;
                }
            }
            match states.next().await {
                Some(next) => state = next,
                None => return,
            }
        }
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
        forget_local_session(&self.data_dir).await;
        tokio::fs::remove_dir_all(&self.data_dir).await.ok();
        Ok(())
    }
}

/// Errors other than a lost connection still stop the [`SyncService`]; nothing in
/// the app would ever start it again (the chat list would freeze while sending
/// still works), so restart it with a growing delay. Ends with the service.
fn restart_after_errors(sync: &Arc<SyncService>) {
    use matrix_sdk_ui::sync_service::State;
    const FIRST: std::time::Duration = std::time::Duration::from_secs(1);
    const MAX: std::time::Duration = std::time::Duration::from_secs(60);

    let mut states = sync.state();
    let sync = Arc::downgrade(sync);
    tokio::spawn(async move {
        let mut delay = FIRST;
        while let Some(state) = states.next().await {
            match state {
                State::Error(err) => {
                    tracing::warn!("sync stopped: {err}; restarting in {}s", delay.as_secs());
                    tokio::time::sleep(delay).await;
                    delay = (delay * 2).min(MAX);
                    let Some(sync) = sync.upgrade() else { break };
                    // Stopped on purpose meanwhile (logout, app exit): leave it.
                    if matches!(sync.state().get(), State::Error(_)) {
                        sync.start().await;
                    }
                }
                State::Running => delay = FIRST,
                _ => {}
            }
        }
    });
}

/// A network error while sending disables that room's send queue: the message
/// and everything sent after it in the room wait until the app enables it
/// again, which nothing did (a message written offline was never sent, nor
/// any after it). Retry with a growing delay, and at once whenever the sync
/// gets through again. Ends with the [`SyncService`].
fn resume_send_queue(client: &Client, sync: &Arc<SyncService>) {
    use matrix_sdk_ui::sync_service::State;
    const FIRST: std::time::Duration = std::time::Duration::from_secs(2);
    const MAX: std::time::Duration = std::time::Duration::from_secs(30);

    let mut errors = client.send_queue().subscribe_errors();
    let mut states = sync.state();
    let client = client.clone();
    tokio::spawn(async move {
        let mut delay = FIRST;
        let mut retry_at: Option<tokio::time::Instant> = None;
        loop {
            let retry = async {
                match retry_at {
                    Some(at) => tokio::time::sleep_until(at).await,
                    None => std::future::pending().await,
                }
            };
            tokio::select! {
                error = errors.recv() => match error {
                    Ok(error) if error.is_recoverable => {
                        tracing::warn!("sending failed in {}: {}; retrying in {}s", error.room_id, error.error, delay.as_secs());
                        retry_at.get_or_insert(tokio::time::Instant::now() + delay);
                        delay = (delay * 2).min(MAX);
                    }
                    Ok(_) | Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {}
                    Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
                },
                state = states.next() => match state {
                    Some(State::Running) => {
                        delay = FIRST;
                        retry_at = None;
                        client.send_queue().set_enabled(true).await;
                    }
                    Some(_) => {}
                    None => break,
                },
                () = retry => {
                    retry_at = None;
                    client.send_queue().set_enabled(true).await;
                }
            }
        }
    });
}

enum Server<'a> {
    Discover(&'a str),
    Url(&'a str),
}

/// The server lacks simplified sliding sync (MSC4186).
#[derive(Debug, thiserror::Error)]
#[error("this server does not support sliding sync, which Tessera requires")]
struct NoSlidingSync;

/// [`VersionBuilder::Discover`] asks the server (fails offline); a known
/// version doesn't.
async fn build_client(
    data_dir: &Path,
    passphrase: &str,
    server: Server<'_>,
    sliding_sync: VersionBuilder,
) -> Result<Client> {
    let mut builder = Client::builder()
        .http_client(http_client()?)
        .sqlite_store(data_dir.join(STORE_DIR), Some(passphrase))
        .sliding_sync_version_builder(sliding_sync)
        .with_encryption_settings(EncryptionSettings {
            // New accounts get an identity and a backup right away.
            auto_enable_cross_signing: true,
            auto_enable_backups: true,
            // Old messages: fetch their keys from the backup when they fail to decrypt.
            backup_download_strategy: BackupDownloadStrategy::AfterDecryptionFailure,
        })
        .handle_refresh_tokens()
        // Fills gaps in the background where they hide something the app shows:
        // after a limited sync (a phone waking up) that brought only a
        // reaction, the chat list's last message was otherwise the one before
        // the gap. Also used to find read receipts; not a full history download.
        .with_enable_automatic_back_pagination(true);
    builder = match server {
        Server::Discover(name) => builder.server_name_or_homeserver_url(name.trim()),
        Server::Url(url) => builder.homeserver_url(url),
    };
    builder.build().await.map_err(|err| match err {
        // Discovery fails the build when /versions lacks simplified sliding sync (MSC4186).
        ClientBuildError::SlidingSyncVersion(_) => anyhow::Error::new(NoSlidingSync),
        err => anyhow::Error::new(err).context("could not reach the server"),
    })
}

/// The HTTP client for the homeserver: the SDK's defaults, plus noticing dead
/// connections quickly. A phone's connections die silently (Wi-Fi hiccups,
/// waking from doze); every request then sat on the dead HTTP/2 connection
/// until its 30 s timeout: older messages, read receipts, the sync.
fn http_client() -> Result<reqwest::Client> {
    use std::time::Duration;
    Ok(reqwest::Client::builder()
        .user_agent(concat!("Tessera/", env!("CARGO_PKG_VERSION")))
        // As the SDK does (BCP 195).
        .min_tls_version(reqwest::tls::Version::TLS_1_2)
        // The SDK's default; requests with their own timeout (sync) set it themselves.
        .timeout(Duration::from_secs(30))
        .connect_timeout(Duration::from_secs(10))
        // The sync's long poll keeps a stream open, so pings run all the time
        // while the app syncs: a dead connection is dropped within ~15 s, and
        // the next request opens a new one.
        .http2_keep_alive_interval(Duration::from_secs(10))
        .http2_keep_alive_timeout(Duration::from_secs(5))
        .http2_keep_alive_while_idle(true)
        // Servers speaking HTTP/1.1 only.
        .tcp_keepalive(Duration::from_secs(30))
        .build()?)
}

/// Reads `session.json`, moving secrets of the legacy format into the keyring.
async fn read_session(data_dir: &Path) -> Result<Option<SessionFile>> {
    let path = data_dir.join(SESSION_FILE);
    let bytes = match tokio::fs::read(&path).await {
        Ok(bytes) => bytes,
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(err) => return Err(err.into()),
    };
    match serde_json::from_slice(&bytes).context("corrupt session file")? {
        AnySessionFile::Current(file) => Ok(Some(file)),
        AnySessionFile::Legacy(legacy) => {
            let secrets =
                Secrets { store_passphrase: legacy.store_passphrase, tokens: legacy.session.tokens };
            let mut file = SessionFile {
                homeserver: legacy.homeserver,
                meta: legacy.session.meta,
                secrets: SecretsAt::File(secrets.clone()),
                sliding_sync: None,
            };
            if secrets::available() {
                let id = random_hex();
                match secrets::save(&id, &secrets).await {
                    Ok(()) => file.secrets = SecretsAt::Keyring { id },
                    Err(err) => tracing::warn!("could not move secrets to the keyring: {err:#}"),
                }
            }
            write_session(data_dir, &file).await?;
            tracing::info!("migrated session.json to the current format");
            Ok(Some(file))
        }
    }
}

/// Deletes the stored session and store of `data_dir`, including its keyring entry.
async fn forget_local_session(data_dir: &Path) {
    if let Ok(bytes) = tokio::fs::read(data_dir.join(SESSION_FILE)).await
        && let Ok(SessionFile { secrets: SecretsAt::Keyring { id }, .. }) = serde_json::from_slice(&bytes)
        && let Err(err) = secrets::delete(&id).await
    {
        tracing::warn!("could not delete old keyring entry: {err:#}");
    }
    tokio::fs::remove_file(data_dir.join(SESSION_FILE)).await.ok();
    tokio::fs::remove_dir_all(data_dir.join(STORE_DIR)).await.ok();
}

/// Keeps the stored tokens up to date when the SDK refreshes the access token.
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
            if let Err(err) = store_tokens(&data_dir, session.tokens).await {
                tracing::error!("failed to persist refreshed tokens: {err:#}");
            }
        }
    });
}

async fn store_tokens(data_dir: &Path, tokens: SessionTokens) -> Result<()> {
    let mut file = read_session(data_dir).await?.context("session file disappeared")?;
    match &mut file.secrets {
        SecretsAt::Keyring { id } => {
            let mut secrets = secrets::load(id).await?;
            secrets.tokens = tokens;
            secrets::save(id, &secrets).await
        }
        SecretsAt::File(secrets) => {
            secrets.tokens = tokens;
            write_session(data_dir, &file).await
        }
    }
}

async fn write_session(data_dir: &Path, file: &SessionFile) -> Result<()> {
    let path = data_dir.join(SESSION_FILE);
    let tmp = path.with_extension("json.tmp");
    tokio::fs::write(&tmp, serde_json::to_vec(file)?).await?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        tokio::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o600)).await?;
    }
    tokio::fs::rename(&tmp, &path).await?;
    Ok(())
}

fn random_hex() -> String {
    let mut bytes = [0u8; 32];
    rand::rng().fill_bytes(&mut bytes);
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}
