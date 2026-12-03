//! The API the Flutter app sees. Keep this thin: logic belongs in `tessera-core`.

use std::collections::HashMap;
use std::ops::ControlFlow;
use std::sync::{Arc, LazyLock, Weak};

use anyhow::Result;
use flutter_rust_bridge::frb;
use tessera_core::spaces::{SpaceChild, SpaceSummary};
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

/// Runs `fut` on the bridge's runtime from a thread outside it (JNI hooks).
#[cfg_attr(not(target_os = "android"), allow(dead_code))] // JNI hooks only
pub(crate) fn block_on_runtime(fut: impl std::future::Future<Output = ()>) {
    RUNTIME.block_on(fut)
}

#[frb(init)]
pub fn init_app() {
    flutter_rust_bridge::setup_default_user_utils();
    // It lets every `log` record through (on Android to logcat): html5ever alone
    // logs each character of every message it parses.
    log::set_max_level(log::LevelFilter::Warn);
    let filter = tracing_subscriber::EnvFilter::try_from_default_env()
        .unwrap_or_else(|_| "info,matrix_sdk=warn,matrix_sdk_ui=warn".into());
    let fmt = tracing_subscriber::fmt().with_env_filter(filter);
    // Android drops stdout; send the lines to logcat instead.
    #[cfg(target_os = "android")]
    let fmt = fmt.with_ansi(false).without_time().with_writer(crate::android::Logcat);
    let _ = fmt.try_init();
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

    /// Emits whether the server is reachable (see the core's `watch_online`):
    /// the current value, then changes. Stops when the Dart stream is cancelled.
    pub async fn watch_online(&self, sink: StreamSink<bool>) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move {
            inner
                .watch_online(move |online| match sink.add(online) {
                    Ok(()) => ControlFlow::Continue(()),
                    Err(_) => ControlFlow::Break(()),
                })
                .await;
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

    /// Emits the joined spaces whenever they change: each top-level space
    /// followed by its sub-spaces, with the chats each one covers.
    pub async fn watch_spaces(&self, sink: StreamSink<Vec<SpaceEntry>>) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move {
            inner
                .watch_spaces(move |spaces| {
                    match sink.add(spaces.into_iter().map(SpaceEntry::from).collect()) {
                        Ok(()) => ControlFlow::Continue(()),
                        Err(_) => ControlFlow::Break(()),
                    }
                })
                .await
        })
        .await
    }

    /// The rooms and spaces directly inside a space, joined or not.
    pub async fn space_children(&self, space_id: String) -> Result<Vec<SpaceChildEntry>> {
        let inner = self.inner.clone();
        on_runtime(async move {
            Ok(inner.space_children(&space_id).await?.into_iter().map(SpaceChildEntry::from).collect())
        })
        .await
    }

    /// Joins a room found in a space. Returns its room ID.
    pub async fn join_space_child(&self, room_id: String, via: Vec<String>) -> Result<String> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.join_space_child(&room_id, &via).await }).await
    }

    /// Marks a chat as read up to its newest message.
    pub async fn mark_room_read(&self, room_id: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.mark_room_read(&room_id).await }).await
    }

    /// Marks a chat as unread until it's opened again.
    pub async fn mark_room_unread(&self, room_id: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.mark_room_unread(&room_id).await }).await
    }

    /// Pins a chat to the top of the list, or unpins it.
    pub async fn set_room_favourite(&self, room_id: String, favourite: bool) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.set_room_favourite(&room_id, favourite).await }).await
    }

    /// Moves a chat to "Low priority" (out of the main list), or back.
    pub async fn set_room_low_priority(&self, room_id: String, low_priority: bool) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.set_room_low_priority(&room_id, low_priority).await }).await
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

/// A space the chat list can be narrowed to.
pub struct SpaceEntry {
    pub id: String,
    pub name: String,
    pub avatar_url: Option<String>,
    /// 0 = top level, 1 = a space inside the one before it.
    pub level: u8,
    /// The chats it covers (a top-level space: those of its sub-spaces too).
    pub room_ids: Vec<String>,
}

impl From<SpaceSummary> for SpaceEntry {
    fn from(s: SpaceSummary) -> Self {
        Self { id: s.id, name: s.name, avatar_url: s.avatar_url, level: s.level, room_ids: s.room_ids }
    }
}

/// A room (or space) inside a space, joined or not.
pub struct SpaceChildEntry {
    pub id: String,
    pub name: String,
    pub topic: Option<String>,
    pub avatar_url: Option<String>,
    pub members: u32,
    pub is_space: bool,
    /// Recommended by the space's admins.
    pub suggested: bool,
    pub joined: bool,
    /// Can be joined without an invitation.
    pub can_join: bool,
    /// Servers to join through.
    pub via: Vec<String>,
}

impl From<SpaceChild> for SpaceChildEntry {
    fn from(c: SpaceChild) -> Self {
        Self {
            id: c.id,
            name: c.name,
            topic: c.topic,
            avatar_url: c.avatar_url,
            members: c.members.try_into().unwrap_or(u32::MAX),
            is_space: c.is_space,
            suggested: c.suggested,
            joined: c.joined,
            can_join: c.can_join,
            via: c.via,
        }
    }
}

/// One row of the chat list.
pub struct ChatListEntry {
    pub id: String,
    pub name: String,
    pub avatar_url: Option<String>,
    pub is_direct: bool,
    pub is_invite: bool,
    /// A space (only invitations to spaces are listed).
    pub is_space: bool,
    pub unread_messages: u32,
    pub unread_mentions: u32,
    /// Marked as unread by the user.
    pub marked_unread: bool,
    /// Pinned to the top.
    pub is_favourite: bool,
    /// Shown under "Low priority" instead of the main list.
    pub is_low_priority: bool,
    /// Milliseconds since the Unix epoch.
    pub last_activity: Option<i64>,
    /// One line of the newest message, e.g. "See you tomorrow!".
    pub last_message: Option<String>,
    /// Who sent it: a display name, or empty when it was the user.
    pub last_message_sender: Option<String>,
    /// People in the chat's call right now (0 = no call).
    pub call_participants: u32,
}

impl From<RoomSummary> for ChatListEntry {
    fn from(r: RoomSummary) -> Self {
        Self {
            id: r.id,
            name: r.name,
            avatar_url: r.avatar_url,
            is_direct: r.is_direct,
            is_invite: r.is_invite,
            is_space: r.is_space,
            unread_messages: r.unread_messages.try_into().unwrap_or(u32::MAX),
            unread_mentions: r.unread_mentions.try_into().unwrap_or(u32::MAX),
            marked_unread: r.marked_unread,
            is_favourite: r.is_favourite,
            is_low_priority: r.is_low_priority,
            last_activity: r.last_activity.and_then(|t| t.try_into().ok()),
            last_message_sender: r.last_message.as_ref().map(|m| {
                if m.is_own {
                    String::new()
                } else {
                    m.sender_name.clone()
                }
            }),
            last_message: r.last_message.map(|m| m.text),
            call_participants: r.call_participants,
        }
    }
}
