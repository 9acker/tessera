---
paths:
  - crates/tessera-core/src/session.rs
  - crates/tessera-core/src/rooms.rs
  - crates/tessera-core/src/spaces.rs
  - app/lib/widgets/spaces.dart
  - crates/tessera-core/src/timeline.rs
  - crates/tessera-core/src/secrets.rs
  - crates/tessera-core/src/security.rs
  - crates/tessera-core/tests/core/session.rs
  - crates/tessera-core/tests/core/rooms.rs
  - crates/tessera-core/tests/core/timeline.rs
  - crates/tessera-core/tests/core/recovery.rs
  - crates/tessera-core/tests/core/verification.rs
  - app/rust/src/api/client.rs
  - app/lib/state/session.dart
  - app/lib/state/accounts.dart
  - app/lib/widgets/account_switcher.dart
  - app/lib/state/connection.dart
  - app/lib/state/security.dart
  - app/lib/state/timeline_controller.dart
  - app/lib/state/chat_list_changes.dart
  - app/lib/screens/chat_list_screen.dart
  - app/lib/screens/chat_view.dart
  - app/lib/screens/login_screen.dart
  - app/lib/screens/security_screens.dart
---

# Sync, session, network, chat list

- **Sync never stays dead**: `SyncService` with offline mode, a task restarting it
  after other errors (backoff up to 60 s), and `startSync` on app resume. Before, a
  phone's background network cut left it in `Error` for good: sending still worked
  (send queue), the chat list froze.
- **Sending never stays stuck** (`session::resume_send_queue`): a network error
  while sending disables that room's send queue in matrix-sdk, and the message
  plus everything after it waits until the app enables it again. We do: retry
  after 2 s … 30 s, at once when the sync is `Running` again, and on `startSync`.
  Before, a message written offline was never sent, nor any after it.
- **Our own HTTP client** (`session::http_client`): the SDK's settings plus a 10 s
  connect timeout and HTTP/2 pings (10 s, 5 s timeout). A phone's connections die
  silently (Wi-Fi hiccup, waking from doze), and without pings every request (older
  messages, receipts, sync) sat on the dead connection until its 30 s timeout.
  Loading older messages retries by itself (2 s … 30 s), since a chat too short to
  scroll never asks again.
- **Automatic back-pagination is on** (`build_client`): the chat list's last
  message comes from the SDK's latest events, which stop at a gap and keep the
  old value unless they may fill it in the background. A phone waking up got a
  limited sync with only a reaction, and the list kept showing the message
  before the user's reply. It only fills gaps that hide something (latest
  event, receipts), no full history download.
- **Opening a chat never spins forever**: `timeline()` gives up after 20 s (it
  once hung in the SDK's `build()`, cause unknown: no stack, the app was a
  Flatpak) and logs which SDK step waits; the chat then says so with "Try again".
- **Back everywhere**: the mouse's back button and Alt+← call `maybePop` like
  Android's back (`_BackKeys` in `app.dart`), so the same `PopScope`s apply.
- **"No connection" bar** (`ConnectionController`, `OfflineBar`): from the sync's
  state (`watch_online`: offline or failed), shown after 3 s so a sync restarting
  after an error doesn't flash it; above everything, like the ongoing-call bar
  (only the topmost bar pads for the status bar). A failed load of older messages
  says so in the chat, with "Try again".
- **Opening the app offline keeps the session**: `session.json` keeps the server's
  sliding sync version from the login, so restoring builds the client without
  asking `/versions` (which failed offline and sent the user to the login screen);
  older files ask, and fall back to Synapse's version.
- **Chat search is local** (`search.rs`): it reads the room's events from the
  SDK's event cache store (`get_room_events`, SQLite, already decrypted, edits by
  their sender applied, redacted ones dropped) and matches every word, case
  ignored; newest first, at most 200. No server search (can't see encrypted
  chats) and no full-text index (`experimental-search`/tantivy: a big dependency
  for chats of a few thousand messages). A hit jumps like a reply's quote, but
  pages back up to 1000 pages (it is in the local cache, so that's fast).
  Ctrl+F opens it wherever the focus is; Escape/back closes it.
- **Secrets in the OS keyring** (keyring-core per platform); `session.json` keeps
  only non-secret data, with a file fallback when no keyring exists.
- **Encryption** via matrix-sdk; key backup download only after a decryption
  failure (`BackupDownloadStrategy::AfterDecryptionFailure`).
- **Security banner**: "confirm it's you" while the session isn't verified; ask for
  the recovery key only if verified but keys are missing and there's no backup.
- **Chat list organisation** uses the standard tags so other clients agree:
  `m.favourite` = pinned on top, `m.lowpriority` = "Low priority" row (names of
  chats with news, no counts; mentions still red) that unfolds its chats below it
  (the owner's wish; it was a separate view before); back folds it again,
  `m.marked_unread`. Long press /
  right click opens the actions; `ChatListChanges` shows them before the sync
  confirms (dropped when confirmed or after 15 s).
- **Spaces filter the chat list**, they aren't chats: `rooms.rs` drops them
  (invitations to them stay, "Invitation to a space"; accepting one selects it).
  `watch_spaces` (SDK `SpaceService` filters, 2 levels) gives each space its
  chats; a top-level space also covers its sub-spaces' chats (the SDK gives only
  direct children). Dart filters the one room-list snapshot; badges sum the
  chats (mentions in red, dot for other news outside low priority). Desktop: a bar
  left of the list (sub-spaces of the chosen one below it), hideable, kept in
  `DeviceSettings.spaceRail`; hidden and on phones the title (▾) picks, with ✕ /
  back for all chats. The choice isn't kept across restarts (the owner mostly
  wants all chats); opening a chat outside the space goes back to all.
  A chosen space also lists, below its chats, what it holds that the user isn't
  in ("More in this space": `space_children`, the server's `/hierarchy`, direct
  children only, up to 10 pages), with Join (through the space's `via`
  servers) or "Invite only"; joined ones drop out at once, a joined room opens.
- **Several accounts** (`Accounts`, one `SessionController` each): all of them
  sync and notify at once, one is on screen. `accounts.json` in the support
  folder keeps order and the active one; the first account stays in `account/`
  (where the only account lived before, so nothing moves), new ones go to
  `accounts/<id>`. `TESSERA_ACCOUNT_DIR` is that base folder for test accounts
  (an old test account in it moves into `account/`). Switcher: the own avatar
  in the chat list's corner, with a dot for news on the others (each account
  then watches its room list; with one account nobody does). Signing in to the
  same account twice is refused; signing out drops the account, the last one
  stays for the login screen. Switching pops everything above the chat list.
  Appearance is shared, the rest (settings, pack usage, media) per account.
