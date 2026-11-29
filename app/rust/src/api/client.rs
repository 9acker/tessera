//! The API the Flutter app sees. Keep this thin: logic belongs in `tessera-core`.

use std::collections::HashMap;
use std::ops::ControlFlow;
use std::sync::{Arc, LazyLock, Weak};

use anyhow::Result;
use flutter_rust_bridge::frb;
use tessera_core::{RoomSummary, Tessera};

use crate::frb_generated::StreamSink;

/// matrix-sdk needs tokio; flutter_rust_bridge runs async fns on its own executor.
/// Every call therefore hops onto this runtime.
static RUNTIME: LazyLock<tokio::runtime::Runtime> = LazyLock::new(|| {
    tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .thread_name("tessera-rt")
        .build()
        .expect("failed to start tokio runtime")
});

pub(crate) async fn on_runtime<T: Send + 'static>(
    fut: impl std::future::Future<Output = Result<T>> + Send + 'static,
) -> Result<T> {
    RUNTIME.spawn(fut).await?
}

#[frb(init)]
pub fn init_app() {
    flutter_rust_bridge::setup_default_user_utils();
    let filter = tracing_subscriber::EnvFilter::try_from_default_env()
        .unwrap_or_else(|_| "info,matrix_sdk=warn,matrix_sdk_ui=warn".into());
    let _ = tracing_subscriber::fmt().with_env_filter(filter).try_init();
    if let Err(err) = tessera_core::secrets::use_platform_store() {
        tracing::warn!("{err:#}; sessions will be kept in a private file instead");
    }
}

/// A logged-in account. Opaque on the Dart side.
#[frb(opaque)]
pub struct TesseraClient {
    pub(crate) inner: Arc<Tessera>,
}

/// Logs in with a password. `server` is a server name or homeserver URL.
pub async fn login(
    data_dir: String,
    server: String,
    user: String,
    password: String,
) -> Result<TesseraClient> {
    let inner = on_runtime(async move {
        let mut open = OPEN.lock().await;
        let t = Arc::new(Tessera::login_password(&data_dir, &server, &user, &password).await?);
        open.insert(data_dir, Arc::downgrade(&t));
        Ok(t)
    })
    .await?;
    Ok(TesseraClient { inner })
}

/// Restores the stored session, or returns `None` if nobody is logged in.
pub async fn restore(data_dir: String) -> Result<Option<TesseraClient>> {
    let inner = on_runtime(async move {
        // Held while restoring, so two engines starting together don't both open it.
        let mut open = OPEN.lock().await;
        if let Some(t) = open.get(&data_dir).and_then(Weak::upgrade) {
            return Ok(Some(t));
        }
        let Some(t) = Tessera::restore(&data_dir).await? else { return Ok(None) };
        let t = Arc::new(t);
        open.insert(data_dir, Arc::downgrade(&t));
        Ok(Some(t))
    })
    .await?;
    Ok(inner.map(|inner| TesseraClient { inner }))
}

/// Accounts open in this process, by data folder. On Android a push can start a
/// second Flutter engine (in the background) next to the app's: both must share
/// one client, never open the encrypted store twice.
static OPEN: LazyLock<tokio::sync::Mutex<HashMap<String, Weak<Tessera>>>> = LazyLock::new(Default::default);

impl TesseraClient {
    #[frb(sync)]
    pub fn user_id(&self) -> String {
        self.inner.user_id()
    }

    pub async fn start_sync(&self) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move {
            inner.start_sync().await;
            Ok(())
        })
        .await
    }

    pub async fn stop_sync(&self) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move {
            inner.stop_sync().await;
            Ok(())
        })
        .await
    }

    /// Emits the full chat list whenever it changes. Stops when the Dart stream is
    /// cancelled.
    pub async fn watch_rooms(&self, sink: StreamSink<Vec<ChatListEntry>>) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move {
            inner
                .watch_rooms(move |rooms| {
                    match sink.add(rooms.into_iter().map(ChatListEntry::from).collect()) {
                        Ok(()) => ControlFlow::Continue(()),
                        Err(_) => ControlFlow::Break(()),
                    }
                })
                .await
        })
        .await
    }

    /// Bytes of an image (avatar, photo, sticker) by media handle or `mxc://` URI.
    /// `max_size` asks for a server thumbnail at least that many pixels wide.
    pub async fn media(&self, handle: String, max_size: Option<u32>, animated: bool) -> Result<Vec<u8>> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.media(&handle, max_size, animated).await }).await
    }

    /// Downloads media into `dir` as `filename` (made safe, never overwriting).
    /// Returns the saved file's path.
    pub async fn save_media(&self, handle: String, dir: String, filename: String) -> Result<String> {
        let inner = self.inner.clone();
        let path =
            on_runtime(async move { inner.save_media(&handle, std::path::Path::new(&dir), &filename).await })
                .await?;
        Ok(path.to_string_lossy().into_owned())
    }

    /// Offers a room's pack in every chat (`enabled`), or only in its room again.
    pub async fn set_pack_everywhere(
        &self,
        room_id: String,
        state_key: String,
        legacy: bool,
        enabled: bool,
    ) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.set_pack_everywhere(&room_id, &state_key, legacy, enabled).await })
            .await
    }

    pub async fn logout(&self) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move {
            OPEN.lock().await.retain(|_, open| !open.ptr_eq(&Arc::downgrade(&inner)));
            inner.logout().await
        })
        .await
    }
}

/// One row of the chat list.
pub struct ChatListEntry {
    pub id: String,
    pub name: String,
    pub avatar_url: Option<String>,
    pub is_direct: bool,
    pub is_invite: bool,
    pub unread_messages: u32,
    pub unread_mentions: u32,
    /// Milliseconds since the Unix epoch.
    pub last_activity: Option<i64>,
    /// One line of the newest message, e.g. "See you tomorrow!".
    pub last_message: Option<String>,
    /// Who sent it: a display name, or empty when it was the user.
    pub last_message_sender: Option<String>,
}

impl From<RoomSummary> for ChatListEntry {
    fn from(r: RoomSummary) -> Self {
        Self {
            id: r.id,
            name: r.name,
            avatar_url: r.avatar_url,
            is_direct: r.is_direct,
            is_invite: r.is_invite,
            unread_messages: r.unread_messages.try_into().unwrap_or(u32::MAX),
            unread_mentions: r.unread_mentions.try_into().unwrap_or(u32::MAX),
            last_activity: r.last_activity.and_then(|t| t.try_into().ok()),
            last_message_sender: r.last_message.as_ref().map(|m| {
                if m.is_own {
                    String::new()
                } else {
                    m.sender_name.clone()
                }
            }),
            last_message: r.last_message.map(|m| m.text),
        }
    }
}
