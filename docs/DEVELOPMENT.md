# Developing Tessera

How the code is laid out and how to build it. The [README](../README.md) is the
user-facing overview; [RELEASING.md](../RELEASING.md) covers CI and releases.

## Architecture

```
app/                 Flutter UI: screens, layout, animation. No Matrix logic.
 ├─ lib/src/rust/    generated Dart bindings (do not edit)
 └─ rust/            tessera_bridge: thin FFI layer (flutter_rust_bridge 2)
crates/tessera-core  all Matrix logic, plain Rust, testable on its own
 ├─ session.rs       login / restore / logout, sync service, keyring secrets
 ├─ rooms.rs         chat list (sliding sync room list)
 ├─ spaces.rs        joined spaces as chat list filters
 ├─ timeline.rs      messages, replies, edits, reactions, receipts, typing, sending
 ├─ search.rs        searching a chat's messages stored on this device
 ├─ attachments.rs   photos and files: metadata stripping, thumbnails, saving
 ├─ directory.rs     people search, new chats and groups, joining, invitations
 ├─ security.rs      verification, recovery, key backup
 ├─ image_pack.rs    image pack model: parsing, usage rules, ordering, emote HTML
 ├─ packs.rs         loading packs for a room (global → room → canonical spaces)
 ├─ notifications.rs notifications from the push rules, while the app runs
 ├─ push.rs          UnifiedPush for phones
 ├─ calls.rs         MatrixRTC calls: membership, LiveKit access, ringing
 └─ call_keys.rs     end-to-end encrypted call media: the per-participant keys
```

Built on [matrix-rust-sdk](https://github.com/matrix-org/matrix-rust-sdk) (`matrix-sdk` +
`matrix-sdk-ui`): E2EE, sliding sync and the timeline come from there. Calls speak
MatrixRTC the way Element Call does (signalling in `tessera-core`) and carry media over
LiveKit with [livekit_client](https://pub.dev/packages/livekit_client).

Rule of thumb: if it touches Matrix, it goes in `tessera-core`. The bridge only converts
types and hops onto the tokio runtime; Dart only renders.

## Setup

You need Rust (stable), Flutter 3.50, `flutter_rust_bridge_codegen` 2.13 and, for
Android, the Android SDK with NDK 28; on Linux also clang, cmake, ninja, the GTK 3,
libmpv and libepoxy headers. `.github/workflows/` shows the exact setup. The scripts
can keep all of that in a dev container instead (`scripts/setup-devbox.sh` once,
then `scripts/dev <command>` runs a command in it):

```sh
scripts/dev cargo test                       # core tests (~20 s after a change)
scripts/dev cargo test --workspace --test core timeline   # one area: seconds
                                             # (keep --workspace: -p builds matrix-sdk again)
scripts/dev cargo clippy --workspace
scripts/build-desktop                        # desktop profile build, quick to rebuild
scripts/build-flatpak                        # once: the Flatpak runtime with libmpv (minutes)
scripts/run-desktop --profile                # runs the build inside the Flatpak's runtime
scripts/build-flatpak --dist                 # shareable target/flatpak/tessera.flatpak
scripts/build-desktop --dist                 # release build as shipped (full LTO, slow)
scripts/build-android --install              # Android release APK (arm64, no LTO) onto the phone (adb)
scripts/build-android --test-app --install   # … as a separate "Tessera Test" app next to the real one
scripts/call-stack up [--lan]                # local throwaway server for calls (Synapse, LiveKit, Element Call)
scripts/run-desktop --profile --account alice   # the app on a test account, e.g. on that server
scripts/call-media-test [--android] [--screen]  # encrypted call media with Element Call (headless), both ways
scripts/build-android --dist                 # Android APK as shipped (full LTO, slow)
scripts/readme-screenshots                   # README screenshots, from widget tests with made-up chats
cd app
../scripts/dev flutter run -d <android-id>   # phone with hot reload (debug, adb devices)
../scripts/dev flutter_rust_bridge_codegen generate   # after changing app/rust/src/api
../scripts/dev flutter test integration_test -d linux
```

Your server must support sliding sync (Synapse ≥ 1.114, Conduit/continuwuity, Zendrite).

## Screenshots

`docs/screenshots/` is rendered by `app/tool/readme_screenshots_test.dart`: widget tests
on the fake Rust core with invented people and chats. Avatars, custom emoji, stickers,
the photo and the call's camera pictures are drawn in that file, so the images carry no real data and no third-party
art. It loads Roboto and the Material icons from the Flutter SDK and Noto Color Emoji
from the dev container. Rerun `scripts/readme-screenshots` after visible UI changes.
