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
 ├─ session.rs       login / restore / logout, sync service
 ├─ rooms.rs         chat list (sliding sync room list)
 ├─ image_pack.rs    image pack model: parsing, usage rules, ordering, emote HTML
 └─ packs.rs         loading packs for a room (global → room → canonical spaces)
```

Built on [matrix-rust-sdk](https://github.com/matrix-org/matrix-rust-sdk) (`matrix-sdk` +
`matrix-sdk-ui`): E2EE, sliding sync and the timeline come from there. Calls will use
[matrix-rust-rtc](https://github.com/element-hq/matrix-rust-rtc) with LiveKit.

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
scripts/run-desktop --profile                # runs it on the host (GPU; the box has none)
scripts/build-desktop --dist                 # release build as shipped (full LTO, slow)
cd app
../scripts/dev flutter run -d <android-id>   # phone (adb devices)
../scripts/dev flutter_rust_bridge_codegen generate   # after changing app/rust/src/api
../scripts/dev flutter test integration_test -d linux
```

Your server must support sliding sync (Synapse ≥ 1.114, Conduit/continuwuity, Zendrite).

## Roadmap

**Milestone 1: chat + image packs**
- [x] Toolchain, workspace, Flutter ↔ Rust bridge, CI
- [x] Password login, session restore, sliding sync, chat list
- [x] Image pack model (stable `m.room.image_pack` / `m.image_pack.rooms` + legacy `im.ponies.*`)
- [x] Secrets in the OS keyring instead of `session.json`
- [ ] OIDC login (next-gen auth / MAS)
- [ ] Timeline: text, replies, edits, reactions, media, read receipts, typing
- [ ] E2EE UX: recovery key setup, device verification (QR / emoji), key backup
- [ ] Render inline emotes and stickers in the timeline
- [ ] Emoji/sticker picker, `:shortcode:` autocomplete
- [ ] Pack management: create/edit packs, enable globally ("My stickers" room)
- [ ] Avatars & media via authenticated media
- [ ] Adaptive layout: phone list→chat, desktop sidebar (spaces as "servers")
- [ ] Notifications

**Milestone 2: calls** (MatrixRTC, MSC4143/4195/4196 via matrix-rust-rtc + LiveKit)
