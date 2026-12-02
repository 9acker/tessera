# Tessera — notes for working on this repo

A Matrix client, written from scratch, that should feel as easy as any everyday
messenger while doing what other clients lack: **image packs** (custom emoji + stickers, spec
v1.19) and **MatrixRTC calls** (voice, video, screen sharing; compatible with
Element Call). Desktop and mobile from one codebase. The
owner likes Rust; polish and smoothness matter more than feature count.

README.md is the user-facing overview and roadmap; docs/DEVELOPMENT.md has the
architecture and setup; this file has the decisions and how to work.
Notes about the local machine, if any, are in CLAUDE.local.md (not committed).

## Architecture (decided, keep it)

- `crates/tessera-core`: **all** Matrix logic, plain Rust on matrix-sdk 0.20 +
  matrix-sdk-ui (sliding sync, `SyncService`, `RoomListService`, `Timeline`,
  `NotificationClient`). Testable without Flutter.
- `app/rust` (`tessera_bridge`): thin flutter_rust_bridge 2.13 layer. Converts types,
  hops onto its own tokio runtime (`on_runtime`). No logic.
- `app/lib`: Flutter UI only. `state/` = controllers (session, timeline, security,
  notifications, push, downloads, pack usage), `screens/`, `widgets/`.
- After changing `app/rust/src/api`: `cd app && ../scripts/dev flutter_rust_bridge_codegen generate`.
  Generated files (`app/lib/src/rust`, `app/rust/src/frb_generated.rs`) are committed.

## How to work (the user asked for this)

- **Keep builds and tests light** — they run on a developer machine.
  - While iterating: only the affected tests.
    `scripts/dev cargo test --workspace --test core <area>` (always `--workspace`;
    `-p tessera-core` resolves features differently and rebuilds matrix-sdk) and
    `cd app && ../scripts/dev flutter test test/<file>.dart`.
  - Full round (fmt, clippy, all Rust tests, flutter analyze + test) once, before a commit.
    Don't run clippy and tests in parallel. Never set `CARGO_INCREMENTAL=0`.
  - App builds: `scripts/build-desktop` (no LTO, ~10 s after a change).
    `scripts/build-desktop --dist` only for shipping (full LTO, minutes).
- **Run the app**: `scripts/run-desktop --profile`. It runs a private copy inside
  the Tessera Flatpak (its GNOME runtime + libmpv, so nothing needs installing
  outside the dev container), refuses a second instance; log in
  `target/run/tessera.log` (`perf:` / `tessera::perf` lines). Claude may close and
  restart the app itself (kill only the PID of `target/run/bundle/tessera`, or of
  `target/run/bundle-NAME/tessera`). `--account NAME` runs a test account
  (`TESSERA_ACCOUNT_DIR`) next to the real one; copy and log get the name as
  suffix, and different accounts may run side by side.
- **Flatpak** (`flatpak/chat.tessera.tessera.yml`, `scripts/build-flatpak`): needed
  once (and after changing the manifest) so `run-desktop` has its runtime;
  `--dist` makes the shareable `target/flatpak/tessera.flatpak`. libmpv/libass/
  libplacebo are built against `org.freedesktop.Sdk//25.08` (GNOME 49's base) to
  skip the GNOME SDK download; cached in `target/flatpak/state`. The Flatpak's data
  lives in `~/.var/app/chat.tessera.tessera` (its own session).
- **Android** (a phone over USB, seen via `adb`):
  `scripts/build-android --install` = release APK for arm64 without LTO, installed
  over adb (`--dist` for full LTO). First build ~15 min, then minutes. Quick check:
  `scripts/dev adb logcat --pid=$(scripts/dev adb shell pidof chat.tessera.tessera)`;
  Rust panics don't reach logcat (stderr is dropped), they show in the UI as
  `AnyhowException`; `scripts/dev bash -lc 'adb exec-out screencap -p > target/run/phone.png'`
  for a screenshot.
- Everything else runs through `scripts/dev …`, in the dev container that
  `scripts/setup-devbox.sh` sets up.
- Commit when a feature is done and green; the user wants to try each step in the app.
- Talk to the user in German; code, comments, commits and docs in English.

## Tests

- Rust: unit tests in modules; integration tests against `MatrixMockServer` as
  modules of **one** binary `crates/tessera-core/tests/core/` (add new files there and
  to `core/main.rs`, not to `tests/`: every test binary links all of matrix-sdk).
  `tests/keyring.rs` is separate because it sets a process-global keyring store.
  Helpers in `tests/common/mod.rs` (`server_with_sliding_sync`, `stateful_account_data`).
  Where the SDK's mocks are too narrow (user directory, alias resolution, uploads),
  use plain `wiremock` on `server.server()`.
- Flutter: widget tests with a fake Rust API (`app/test/fake_rust.dart`:
  `installFakeRust()`, `FakeClient`, `FakeTimeline`, `msg()`, `room()`,
  `FakeNotifications`). Platform plugins sit behind swappable hooks
  (`FilePlatform`, `NotificationPlatform.instance`, `PushDistributor`) so tests don't
  need them. Timers must be cancellable (no stray `Future.delayed`); use
  `tester.runAsync` for real I/O.
- `app/integration_test/frames_stress_test.dart` runs on the real engine (`-d linux`).
- **Calls against a real server**: `scripts/call-stack up` starts a throwaway local
  stack in `target/e2e/` (Synapse from pip in a venv, LiveKit, lk-jwt-service,
  Element Call web on :18090; users alice/bob/carol, password `tessera`, homeserver
  `http://localhost:18008`; `down`, `reset`, `up --lan` for a phone). Plain
  native processes in the dev container, no Docker. `tests/core/live_calls.rs` is
  `#[ignore]`d and runs against it: `scripts/dev cargo test --workspace --test core
  live_ -- --ignored`. For media, run the app with a test account next to the real
  one (`scripts/run-desktop --profile --account alice`, data in
  `target/run/accounts/alice`) and call it from Element Call or a second
  `--account bob`. Never log the default account into the local server.
- **Call media end to end**: `scripts/call-media-test` (~1 min after the first
  build): Element Call in headless Chromium (Playwright, fake camera/mic, as bob;
  `scripts/e2e/element_call_peer.py`) starts a call in a fresh encrypted room,
  `app/integration_test/call_media_test.dart` (alice, real engine in the dev container)
  joins and checks bob's video frames and audio decode (E2EE), then hangs up and
  checks the membership is gone; the browser checks Tessera's audio wasn't
  concealment. `--camera` sends the real webcam too. `--android` runs Tessera's
  side on the phone (stack on the LAN, `up --lan`; test app id
  `chat.tessera.tessera.e2e` via `TESSERA_APPLICATION_ID_SUFFIX`, so the real app
  and its session stay; mic permission granted over adb). Logs, screenshots,
  `phone.log` in `target/e2e/media-test/`.
- **Calls by hand on the phone**: `scripts/build-android --test-app --install`
  installs "Tessera Test" (`chat.tessera.tessera.e2e`) next to the real app; log
  it into the stack (`scripts/call-stack up --lan`, the LAN address it prints).

## Decisions and why

- **From scratch, no fork**; Rust core keeps the Matrix side of calls (MatrixRTC signalling) next to the rest.
- **Sync never stays dead**: `SyncService` with offline mode, a task restarting it
  after other errors (backoff up to 60 s), and `startSync` on app resume. Before,
  a phone's background network cut left it in `Error` for good: sending still
  worked (send queue), the chat list froze.
- **Chat list organisation** uses the standard tags so other clients agree:
  `m.favourite` = pinned on top, `m.lowpriority` = "Low priority" row (names of
  chats with news, no counts; mentions still red), `m.marked_unread`. Long press
  / right click opens the actions; `ChatListChanges` shows them before the sync
  confirms (dropped when confirmed or after 15 s).
- **Logging on Android**: frb lets every `log` record through at Trace (html5ever
  logged every character); `log` is capped at Warn, tracing goes to logcat
  through `android::Logcat`.
- **Our own HTTP client** (`session::http_client`): the SDK's settings plus a
  10 s connect timeout and HTTP/2 pings (10 s, 5 s timeout). A phone's
  connections die silently (Wi-Fi hiccup, waking from doze), and without pings
  every request (older messages, receipts, sync) sat on the dead connection
  until its 30 s timeout. Loading older messages retries by itself (2 s … 30 s),
  since a chat too short to scroll never asks again.
- **"No connection" bar** (`ConnectionController`, `OfflineBar`): from the
  sync's state (`watch_online`: offline or failed), shown after 3 s so a sync
  restarting after an error doesn't flash it; above everything, like the
  ongoing-call bar (only the topmost bar pads for the status bar). A failed
  load of older messages says so in the chat, with "Try again".
- **Sliding sync required** (MSC4186). Encryption via matrix-sdk; key backup download
  only after a decryption failure (`BackupDownloadStrategy::AfterDecryptionFailure`).
- **Opening the app offline keeps the session**: `session.json` keeps the
  server's sliding sync version from the login, so restoring builds the client
  without asking `/versions` (which failed offline and sent the user to the
  login screen); older files ask, and fall back to Synapse's version.
- **Secrets in the OS keyring** (keyring-core per platform); `session.json` keeps
  only non-secret data, with a file fallback when no keyring exists.
- **Security banner**: "confirm it's you" while the session isn't verified; ask for
  the recovery key only if verified but keys are missing and there's no backup.
- **Media** by opaque handles (`mxc://` or encrypted-file JSON), authenticated media,
  thumbnails in fixed sizes (64/128/320/800) so caches are reused.
- **Image packs**: stable `m.room.image_pack` + `m.image_pack.rooms`, legacy
  `im.ponies.*` (legacy room packs fetched from the server: sliding sync doesn't sync
  them; the answers, "no pack" included, are kept in the state store
  (`packs::Fetch`): opening a chat uses them and refreshes ones older than
  10 min in the background, opening the picker asks the server). Order: personal → enabled-everywhere → room → canonical spaces. Picker tabs
  per pack, recently used packs first (`pack_usage.json` in the account folder).
  Own pack creation/editing is postponed. Sending never waits for packs to
  load (legacy packs come from the server): cached packs are used, a refresh
  keeps the old ones meanwhile, and with none loaded only a message with `:`
  waits, at most 2 s. An open chat reloads its packs when a pack event arrives
  for it, a space or a room whose pack it offers, or the enabled-everywhere
  list changes (`RoomTimeline::watch_packs`, ended by `close`). Copies of a
  pack (same images, or same name and shortcodes) show once (`merge_packs`).
- **Sticker/animation performance**: `FrameCache` decodes once at display size
  (boxes rounded up to 16 px; a decode up to 1.5× larger, or at the image's own
  size, serves smaller boxes), at most 2 decodes at a time, stills (pack tabs)
  ahead of animations, background prefetch; decoded frames live in memory only; `MxcImage(transparent: true)`
  skips JPEG thumbnails (they lose transparency) and uses the original file. GIF/WebP
  decoding is CPU-only; that's expected.
- **Photos/files**: EXIF/GPS/XMP/IPTC stripped before upload, 800 px thumbnail,
  sent through the send queue (local echo at once). **Standard quality** (the
  default; the attachment dialog's "Original quality" switch turns it off):
  photos at most 2048 px, JPEG 82 unless transparent (then PNG), kept as they
  are if re-encoding saves less than a fifth; GIFs never touched
  (`attachments::Quality`). Videos on Android go through Media3 Transformer
  first (`VideoCompressor.kt`: H.264 ≤ 720 px short side, 2.5 Mbit/s, AAC;
  skipped if already that small; same Media3 version as video_player_android's
  ExoPlayer, they must match), with progress above the composer; desktop has no
  encoder (no FFmpeg linking, see Video/audio) and sends videos as they are.
  Original quality: pixels kept (lossless unless the photo must be rotated
  upright). Received files: saved to Downloads, never overwriting, opened
  with the system app.
- **Mobile data** (`widgets/data_saver.dart`, `NetworkPlatform.onMobileData`:
  Android without Wi-Fi/Ethernet; desktops never): transfers from 5 MB on ask
  first, they're never blocked. Downloads: playing video/audio, opening or
  saving a file (not when it's here already, `Downloads.isLocal`), the image
  viewer's original (declined: the 800 px thumbnail). Uploads: after videos are
  compressed, the estimate (photos in standard quality count ≤ 1.5 MB each);
  declined, nothing is sent and the caption returns. Unasked downloads (video
  previews) happen on Wi-Fi only.
- **Reactions with custom emoji**: key = `mxc://` URL, plus `shortcode` and
  `com.beeper.reaction.shortcode` (MSC4027).
- **Notifications** follow the server's push rules (`register_notification_handler`
  in sync); one notification per chat (last 4 lines), none for the chat on screen
  while focused, none for events from before app start; deduplicated by event ID.
- **Push (Android)**: UnifiedPush with a distributor app of the user's choice. The endpoint comes
  from the distributor app; gateway = the endpoint's own `/_matrix/push/v1/notify` if
  it answers `{"unifiedpush":{"gateway":"matrix"}}`, else the public UnifiedPush
  gateway. Pusher format `event_id_only` (no message text leaves the server); the
  message is fetched and decrypted on the device, also when a push starts the app
  headless (`--unifiedpush-bg`). One `Tessera` per data folder per process (registry in
  `app/rust/src/api/client.rs`), because two engines must never open the store twice.
  Desktop needs no push: the running app syncs.
- **Sharing into the app (Android)**: `ShareActivity` (translucent, its own
  entry for `SEND`/`SEND_MULTIPLE` of `image/*` and `video/*`, `SEND` of
  `text/plain` for links from a browser) copies the `content://` files
  into `cache/shared/<time>/` (the read grant ends with it; Dart can't read
  them), starts `MainActivity` (singleTop, so no second engine) with the paths;
  channel `tessera/share` → `SharedFiles.pending`. The chat list asks for the
  chat (`ShareTargetScreen`), the chat's composer shows the usual attachment
  dialog (`ShareRequest`, taken once); shared text goes into the composer
  unsent (with files: their caption). Copies older than a day are removed on
  the next share.
- **Forwarding** (`RoomTimeline::forward`) sends the original content (as
  last edited, no reply/thread/mentions) through the target room's send
  queue: media keep their file and key, nothing is downloaded or uploaded
  again, and it works on desktop. Not through Android's share sheet (the
  user asked): that would re-upload in "standard quality" and lose
  stickers/formatting. **Sharing out** (`ShareOut`, Android only; desktops
  copy) does use the share sheet: `MainActivity.shareOut` copies the files
  into `cache/outgoing/` and hands them out through `ShareFileProvider`.
  Messages can be selected (menu "Select", then tap) to copy, share or
  forward several at once.
- **Galleries** (`ChatView._galleries`): photos/videos next to each other
  from one sender within 2 min of the first show as one bubble with a grid
  (the user's choice); only the first may carry a caption or reply (Tessera
  sends several files that way). Each tile keeps its own menu; reactions are
  shown added up; selecting takes the gallery as a unit. Display only: each
  photo is still its own event (no MSC4274 `m.gallery`).
- **Attachment confirmation**: phones (< 600 dp wide) get a full-screen page
  (preview takes what the keyboard leaves, caption + round send button at the
  bottom, keyboard up at once, "HD" toggle for original quality in the app
  bar), wider screens a
  dialog. A dialog had no room above a phone's keyboard. Filled buttons are
  full width by theme (login and the like); dialogs use `dialogFilledButton`.
- **Cropping photos before sending**: the attachment dialog (also for shares)
  opens `PhotoEditorScreen` per photo (not GIFs): crop with free or fixed
  ratio, quarter turns. Rust (`attachments::edit_image_file`) applies it to the
  *original* each time (re-editing doesn't stack losses): upright, turn, crop,
  JPEG stays JPEG (quality 95), others become PNG; written to a folder of its
  own in the temp dir so the name stays.
- **Video/audio**: one API (`video_player`) everywhere; Android uses ExoPlayer, Linux
  libmpv via `video_player_media_kit` (libmpv comes with the Flatpak; the dev
  container has its headers to build against). mimalloc from media_kit is off.
  Media is downloaded once into `<account>/media/` and played from there; one
  player at a time (`NowPlaying`). Rust can't decode video, so for sending the app
  probes size, length and a frame (Linux: mpv screenshot; Android:
  `video_thumbnail`) and Rust scales and attaches it. Received videos without a
  preview (some bridges send none) get one made locally (`LocalPreviews`: ≤ 20 MB right
  away, bigger once played; saved as `.tessera-preview.*` next to the cached file).
  `third_party/media_kit_video` is patched so Linux video renders on the GPU
  (Flutter's EGL context isn't current on the platform thread); see its
  "Tessera patch" comments, drop when upstream fixes it. Don't add plugins that link
  FFmpeg directly: the FFmpeg they'd build against isn't the one the app runs with.
- **Calls (MatrixRTC)**: Matrix side in `tessera-core/src/calls.rs`, media in Dart
  with `livekit_client` (flutter_webrtc ships a prebuilt libwebrtc; FrameCryptor
  for E2EE on every platform). Wire format = Element Call's, so calls are shared
  with Element X/Web: `org.matrix.msc3401.call.member` state per device
  (`_@user:server_DEVICE_m.call`), focus = the oldest member's
  `livekit_service_url`, else our homeserver's (`/rtc/transports`, well-known
  fallback); JWT from lk-jwt-service `/sfu/get` (LiveKit identity
  `@user:server:DEVICE`). Leaving on a crash: a delayed empty membership
  (MSC4140) restarted every 5 s. matrix-sdk 0.20's `into_delayed` and
  `update_delayed_event` use a newer MSC4140 revision than Synapse, so we send the
  query-parameter variant ourselves and update via the v1 endpoint first.
  **Why still `/sfu/get`** (checked 2026-12-01): lk-jwt-service 0.10 calls it
  legacy, but its successor `/get_token` (MSC4195) hands out a *hashed*
  LiveKit identity and belongs to MatrixRTC's "Matrix 2.0" mode (other
  membership events, member IDs). Element Call 0.29's default
  ("Compatibility") still uses `/sfu/get` with `@user:server:DEVICE`, which
  its E2EE keys are bound to. Move together with Element Call's default,
  membership format and identity at once, not the endpoint alone.
  Starting a call sends `m.rtc.notification` (ring in DMs). In DMs the call
  ends when the other one leaves (after 2 s alone, a reconnect may follow),
  declines our ring (`m.rtc.decline` from them, `CallRing.rejected`) or doesn't
  answer within the ring's 30 s ("No answer"); group calls go on.
  **Heartbeat**: Dart calls `ActiveCall.heartbeat()` every 5 s; once they stop
  for 20 s, Rust stops restarting the delayed leave, so the server ends the
  membership. Needed on Android: swiping the app away kills the Flutter engine
  (media, UI) but the call's foreground service keeps the process, and with it
  the Rust keep-alive, which left a ghost membership ("Join · 1") for minutes.
  `CallService.onTaskRemoved` leaves the calls right away through JNI
  (`NativeInit.leaveCalls` → `api::calls::leave_all_calls`) and stops the
  service. The other side of a direct call also ends when our Matrix membership
  goes, not only our LiveKit connection (which may linger after the engine died).
  **Ringing in the background / closed / locked (Android)**: a ring that
  arrives by push (headless engine; `NotificationController(headless: true)`,
  which never counts as "on screen") or by sync while in the background becomes
  a call notification (`showCall`: channel `incoming_calls`, ringtone with
  FLAG_INSISTENT, call vibration, `fullScreenIntent`, Answer/Decline, payload
  `call|{json}` = `CallNotice`). The app, opened by it, rings in its card instead
  (`IncomingCalls`; the notification is cancelled; in the background only the
  notification rings). On a locked phone the card becomes an opaque full-screen
  page *before* `overLockScreen` (setShowWhenLocked) shows the app there, so the
  chats never show without unlocking; Answer asks to unlock
  (requestDismissKeyguard), Decline doesn't. Android 14+ needs the user's
  permission for full-screen intents (Settings shows a tile while it's missing).
  **Screen sharing**: `CallController.toggleScreenShare`; Android asks the
  system's consent first (`Helper.requestCapturePermission`), then restarts
  `CallService` with the mediaProjection type (Android 14+ wants it before
  capturing), desktop picks a screen/window (`ScreenPicker`, flutter_webrtc's
  `desktopCapturer`). **Linux lists screens only**: windows come from X11,
  which a Flatpak on Wayland doesn't get, and libwebrtc then calls its missing
  window capturer (SIGSEGV in `RTCDesktopMediaListImpl`); screens go through
  the desktop portal (PipeWire), whose dialog picks screen or window, so with
  one source our picker steps aside. **Android "stop sharing"**: flutter_webrtc
  ignores `MediaProjection.Callback.onStop` (the call kept a black screen);
  `MainActivity.watchScreenCapture` reaches the capturer by reflection (its
  classes are kept from R8) and reports it (`CallPlatform.screenCaptureStopped`).
  Windows/macOS: enabled, untried. Received screens are a tile of their own (`CallTile.screen`,
  shown large and whole). `scripts/call-media-test --screen` has Element Call
  share a fake screen that Tessera must decode.
  Group calls don't ring; their start notifies only through the
  standard push rules (`m.mentions.room`: only if the starter may notify the
  room, moderators by default). The user chose to keep that standard
  (2026-12-01), not to notify every group call start. While the app is open, a
  ringing call gets no system
  notification (the card rings; `NewNotification.isCall`); Android vibrates
  like a call (ringtone vibration, not in silent mode). One call at a time
  (`CallController.current`); closing the call screen keeps it (`OngoingCallBar`).
  Tiles show the chat member's display name (and picture without camera), the
  Matrix ID small below it (names can repeat); `CallController` loads the chat's
  members on connect and again when someone unknown joins.
  Camera in the Flatpak needs `--device=all` (V4L2, no portal in libwebrtc).
  E2EE (in encrypted chats, like Element Call): `call_keys.rs` sends each device's
  random 16-byte key as an Olm-encrypted to-device `io.element.call.encryption_keys`
  (`member.claimed_device_id` must match the Olm sender device), sends the current
  key to newcomers, rotates on leave and uses the new key after 5 s. Dart builds
  the key provider itself (livekit_client doesn't expose it): HKDF, no ratchet,
  key ring 256, keys per identity `@user:server:DEVICE`. Keys sent as room events
  (older Element Call) are not read.
  Incoming: `m.rtc.notification` with `notification_type: ring` from others, still
  within its lifetime, rings (`IncomingCalls`, a card above the navigator, so no
  tooltips there); it stops on our own `m.rtc.decline`, when our user shows up
  in the call (answered elsewhere), when the caller's membership goes, or at
  expiry. System notifications say "📞 Incoming call". Ringtone (`Ringtone`):
  Android plays the user's ringtone (`MainActivity`, channel
  `tessera/call_service`), Linux/macOS a chime synthesized in Dart (no sound file
  to license), Windows none. Android keeps calls alive in the background with
  `CallService` (foreground service, types microphone|camera as granted).
- **Android native init**: `TesseraApplication` (not `MainActivity`, so a headless
  push start gets it too) hands the context to Rust before Dart starts it:
  `Keyring.initializeNdkContext` (android-native-keyring-store) and
  `NativeInit.initTls` → `app/rust/src/android.rs` → `rustls_platform_verifier::android::init_with_env`.
  Without the latter every HTTPS request panics ("Expect rustls-platform-verifier to
  be initialized"). The verifier's Kotlin half is the `org.rustls:rustls-platform-verifier`
  AAR from its GitHub Maven repo, version read from `Cargo.lock`
  (`rustls-platform-verifier-android`) in `app/android/app/build.gradle.kts`.
- **Android build quirks** (each has a comment where it lives): `window_manager`
  overridden to ^0.7.1 in `pubspec.yaml` (`unifiedpush_linux` pins 0.6, whose
  nativeapi 0.5 uses an Isolate API Dart 3.14 removed; Flutter compiles every
  platform's plugin Dart code, so Android broke); `compileSdk` ≥ 37 (androidx.core
  1.19); `rust_builder/cargokit/gradle/plugin.gradle` parses `android-37.0`.
- **CI/releases** (RELEASING.md): `pr.yml` and `release.yml` both call `checks.yml`
  and `build.yml`. Every merge to main releases `vMAJOR.MINOR.<n>` (`scripts/ci/version`;
  MAJOR.MINOR from `app/pubspec.yaml`, versionCode = commit count). The Flatpak job
  builds the Flutter bundle on Ubuntu (libmpv-dev only to compile against) and packs it
  with the same manifest as `scripts/build-flatpak`. Android release signing comes from
  `TESSERA_KEYSTORE*` env vars (CI secrets); without them it falls back to the debug
  key, which `release.yml` refuses. The Windows zip carries the MSVC runtime.
- **License: GPL-3.0-or-later + OpenSSL exception** (README.md), because
  `webcrypto` (UnifiedPush) ships an old BoringSSL under OpenSSL/SSLeay terms.
  The app's licenses page = Flutter's Dart notices + `app/assets/licenses/`
  (`scripts/licenses`, cargo-about; CI checks it's current). Releases carry the
  Flatpak's GPL/LGPL library sources (`scripts/ci/third-party-sources`). New
  dependencies must be GPL-3.0-compatible.
- **App icon** (a speech bubble laid as a mosaic; on a dark rounded square for
  Android/iOS/macOS, free-standing on Linux/Windows) is defined as geometry in
  `scripts/make-icons`, which writes the Flatpak SVG, Android's adaptive vector icon
  (+ monochrome, PNGs for API 24/25, and `ic_stat_tessera`, the status bar icon
  of notifications: filling its 24 dp, kept from shrinking by `res/raw/keep.xml`), the Windows .ico, iOS and macOS sets. No
  image tools needed; change the design there and rerun.
- **Windows has no in-app player** (`PlayerPlatform.inApp`): media_kit's prebuilt
  Windows libmpv is from 2023 with no sources at hand; media opens in the system
  player until we build our own libmpv.
- **Linux runner links libgcc_s first** (`app/linux/runner/CMakeLists.txt`): the
  Flutter engine exports part of its own unwinder, and before that change it won the
  symbol lookup, so every Rust panic and every error capturing a backtrace (anyhow,
  with frb's `RUST_BACKTRACE=1`) crashed the app with SIGSEGV. Showed up in CI, where
  no keyring exists and `use_platform_store` returns an error at start.
- **livekit_client asks NetworkManager** (connectivity_plus, system D-Bus) before
  connecting: the Flatpak has `--system-talk-name=org.freedesktop.NetworkManager`;
  the dev container has no system bus of its own, so the media test uses the
  host's.
- **Groups let members join calls**: `create_group` sets the power level of
  `org.matrix.msc3401.call.member` to 0 (like Element); otherwise only moderators
  could send the membership (Element Call got 403 in such a room).
- **Leaving a call must not wait for the key stream**: cancelling the Dart
  subscription to `watchMediaKeys` only completes once Rust ends the stream, which
  happens when the call is left; awaiting it first meant hanging up never left.
- Linux runner exits with `_exit` after flushing (avoids an NVIDIA EGL crash on exit);
  sync is stopped before exit.

## State (2026-11-29)

Done: login/restore, chat list + search, timeline (replies, edits, reactions,
redactions, read receipts, typing), media, photos/files, verification + recovery,
image packs (render, picker, send, use everywhere, legacy), custom reactions, new
chats/groups/join/invites, notifications, UnifiedPush, chat info (members, invite,
leave, per-chat notification mode) and profiles (tap a name, avatar or mention;
message, ignore, remove, ban, verify by emoji in the DM; warning when a verified
person's identity changed), settings (own name/picture, sessions: verify, rename,
sign out with password via UIAA; notifications on/off per device in
`settings.json`, which also removes the pusher; Android push distributor choice),
chat pictures, video previews (received and sent) and an in-app player for video
(full screen) and audio (in the bubble). Dialogs with text fields go through `widgets/text_dialog.dart`
(it owns the controllers; disposing them right after `showDialog` crashes during
the closing animation).

Chat list: mark read/unread, pin, low priority (2026-11-30).

Android: runs on a real phone (login, sync, chat list; 2026-11-30); UnifiedPush
end to end (messages and calls to a closed app) verified 2026-12-01.

Calls (2026-12-01): join/start/leave, call screen (grid, mic, camera, screen
share, hang up), call indicator in list and header, E2EE media keys, incoming
calls ring (answer/decline) with a ringtone, also with the app closed and over
the Android lock screen, Android foreground service. Encrypted media both ways
with Element Call 0.29 verified on the local stack, from Linux and from an
Android phone (`scripts/call-media-test`). Tried by hand on an Android phone
against the desktop and Element Call: DM video
calls both ways, mic/camera toggles, background with the service, ringing with
ringtone and vibration, decline, no answer, hang-up ending both sides, swiping
the app away, a group call of three; then (same day) ringing in the background,
over the lock screen and with the app closed (push), messages to a closed app,
and screen sharing from the phone (incl. Android's "stop sharing") and from
Linux (desktop portal). Not tried (user's choice): Element X, a real server.
Screen sharing on Windows/macOS is untried.

Open / next ideas: bring window to front on notification click. Postponed by the user: own pack creation/editing, drag & drop / paste of
files, OIDC login.
