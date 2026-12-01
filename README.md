# Tessera

A Matrix chat client that aims to feel as simple as Signal, WhatsApp or Discord, while
supporting the parts of modern Matrix other clients lack: **custom emoji & sticker packs**
(spec v1.19 image packs) and, next, **MatrixRTC group calls**.

Runs on Android, iOS, Linux, Windows and macOS from one codebase.

## Architecture

```
app/                 Flutter UI: screens, layout, animation. No Matrix logic.
 ├─ lib/src/rust/    generated Dart bindings (do not edit)
 └─ rust/            tessera_bridge: thin FFI layer (flutter_rust_bridge 2)
crates/tessera-core  all Matrix logic, plain Rust, testable on its own
 ├─ session.rs       login / restore / logout, sync service, keyring secrets
 ├─ rooms.rs         chat list (sliding sync room list)
 ├─ timeline.rs      messages, replies, edits, reactions, receipts, typing, sending
 ├─ attachments.rs   photos and files: metadata stripping, thumbnails, saving
 ├─ directory.rs     people search, new chats and groups, joining, invitations
 ├─ security.rs      verification, recovery, key backup
 ├─ image_pack.rs    image pack model: parsing, usage rules, ordering, emote HTML
 ├─ packs.rs         loading packs for a room (global → room → canonical spaces)
 ├─ notifications.rs notifications from the push rules, while the app runs
 └─ push.rs          UnifiedPush (ntfy) for phones
```

Built on [matrix-rust-sdk](https://github.com/matrix-org/matrix-rust-sdk) (`matrix-sdk` +
`matrix-sdk-ui`): E2EE, sliding sync and the timeline come from there. Calls speak
MatrixRTC like Element Call (signalling in `tessera-core`) and carry media over LiveKit
with [livekit_client](https://pub.dev/packages/livekit_client).

Rule of thumb: if it touches Matrix, it goes in `tessera-core`. The bridge only converts
types and hops onto the tokio runtime; Dart only renders.

## Development setup

The toolchain lives in a distrobox called `tessera-dev` (Fedora 43), so the host stays clean:

```sh
scripts/setup-devbox.sh          # once, on the host: Rust, Flutter, Android SDK/NDK, frb codegen
```

Then run any command through `scripts/dev` (works from the host, from the VS Code Flatpak
terminal, and inside the box):

```sh
scripts/dev cargo test                       # core tests (~20 s after a change)
scripts/dev cargo test --workspace --test core timeline   # one area: seconds
                                             # (keep --workspace: -p builds matrix-sdk again)
scripts/dev cargo clippy --workspace
scripts/build-desktop                        # desktop profile build, quick to rebuild
scripts/build-flatpak                        # once: the Flatpak runtime with libmpv (minutes)
scripts/run-desktop --profile                # runs the build on the host, inside the Flatpak
scripts/build-flatpak --dist                 # shareable target/flatpak/tessera.flatpak
scripts/build-desktop --dist                 # release build as shipped (full LTO, slow)
scripts/call-stack up                        # local throwaway server for calls (Synapse, LiveKit, Element Call)
scripts/run-desktop --profile --account alice   # the app on a test account, e.g. on that server
scripts/call-media-test [--android]          # encrypted call media with Element Call (headless), both ways
scripts/build-android --install              # Android release APK (arm64, no LTO) onto the phone (adb)
scripts/build-android --dist                 # Android APK as shipped (full LTO, slow)
cd app
../scripts/dev flutter run -d <android-id>   # phone with hot reload (debug, adb devices)
../scripts/dev flutter_rust_bridge_codegen generate   # after changing app/rust/src/api
../scripts/dev flutter test integration_test -d linux
```

Your server must support sliding sync (Synapse ≥ 1.114, Conduit/continuwuity, Zendrite).

## Downloads and CI

Every merge to `main` that passes the checks becomes a release (Flatpak, Android
APK, Windows zip) on the GitHub releases page. Pull requests are tested and built
too. How it works and the one-time setup: [RELEASING.md](RELEASING.md).

## Roadmap

**Milestone 1: chat + image packs**
- [x] Toolchain, workspace, Flutter ↔ Rust bridge, CI
- [x] Password login, session restore, sliding sync, chat list with search
- [x] Image pack model (stable `m.room.image_pack` / `m.image_pack.rooms` + legacy `im.ponies.*`)
- [x] Secrets in the OS keyring instead of `session.json`
- [x] Timeline: text, replies, edits, reactions, media, read receipts, typing
- [x] E2EE UX: device verification, recovery key, key backup
- [x] Inline emotes and stickers in the timeline; picker with pack tabs; `:shortcode:` completion
- [x] Use room packs everywhere; reactions with custom emoji
- [x] Avatars & media via authenticated media; photos and files (send, save, open)
- [x] Adaptive layout: phone list→chat, desktop two panes
- [x] New chats, groups, joining by address/link, invitations
- [x] Notifications (desktop while running; Android via UnifiedPush, e.g. ntfy)
- [x] Chat info (name, topic, members, invite, leave, per-chat notifications) and profiles (message, ignore, remove, ban)
- [x] Verifying other people (emoji, in the direct chat); warning when their identity changes
- [x] Settings: own profile, sessions (verify, rename, sign out), notifications per device, push distributor
- [x] Video previews, in-app video and audio player
- [ ] Pack management: create/edit packs (postponed)
- [ ] OIDC login (next-gen auth / MAS)

**Milestone 2: calls** (MatrixRTC, compatible with Element Call; LiveKit media)
- [x] Join/start/leave calls, call screen with mic and camera, call shown in the chat list
- [x] End-to-end encrypted media (per-participant keys, Element Call's key exchange)
- [x] Incoming calls ring (answer, decline; stops when handled elsewhere)
- [x] Ringtone; calls keep running in the background on Android
- [x] Ringing when the app is closed and over the Android lock screen
- [x] Screen sharing

## License

Copyright © 2026 The Tessera contributors

Tessera is free software: you can redistribute it and/or modify it under the terms
of the GNU General Public License as published by the Free Software Foundation,
either version 3 of the License, or (at your option) any later version. It is
distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without
even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
See [LICENSE](LICENSE) for the full text.

**Additional permission under GNU GPL version 3 section 7:** If you modify this
Program, or any covered work, by linking or combining it with OpenSSL or BoringSSL
(or a modified version of those libraries), containing parts covered by the terms
of the OpenSSL License or the SSLeay License, the licensors of this Program grant
you additional permission to convey the resulting work. Corresponding Source for a
non-source form of such a combination shall include the source code for the parts
of OpenSSL or BoringSSL used as well as that of the covered work.

(Why: UnifiedPush pulls in `webcrypto`, which builds an older BoringSSL under the
OpenSSL/SSLeay licenses; those are not GPL-compatible on their own.)

Contributions are accepted under the same terms, including the additional
permission above.

Third-party licenses: the app's *Settings → About Tessera → View licenses* lists
every Dart package and Rust crate built in. Releases also carry the sources of
libmpv, libplacebo and libass that the Flatpak ships.
