# Tessera — notes for working on this repo

A Matrix client, written from scratch, that should feel as easy as any everyday
messenger while doing what other clients lack: **image packs** (custom emoji +
stickers, spec v1.19) and **MatrixRTC calls** (voice, video, screen sharing;
compatible with Element Call). Desktop and mobile from one codebase. The owner
likes Rust; polish and smoothness matter more than feature count.

README.md is the user-facing overview and roadmap; docs/DEVELOPMENT.md has the
architecture and setup; this file has how to work and the core decisions.
Notes about the local machine are in CLAUDE.local.md (not committed).

**Topic decisions live in `.claude/rules/`** and load when matching files are
touched: `calls.md`, `media.md` (attachments, video, galleries, forwarding),
`packs.md` (image packs, stickers, custom reactions), `sync-session.md` (sync,
HTTP client, offline, keyring, chat list tags), `notifications.md`, `android.md`
(phone builds, native init, push, sharing), `testing.md` (test layout, call
stack, media e2e), `release-platform.md` (CI, Flatpak, licenses, icon, Linux
runner). Read the relevant one before changing an area it covers; keep each
decision in exactly one file and add new ones there, not here.

## Architecture (decided, keep it)

- `crates/tessera-core`: **all** Matrix logic, plain Rust on matrix-sdk 0.20 +
  matrix-sdk-ui (sliding sync, `SyncService`, `RoomListService`, `Timeline`,
  `NotificationClient`). Testable without Flutter.
- `app/rust` (`tessera_bridge`): thin flutter_rust_bridge 2.13 layer. Converts
  types, hops onto its own tokio runtime (`on_runtime`). No logic.
- `app/lib`: Flutter UI only. `state/` = controllers, `screens/`, `widgets/`.
- After changing `app/rust/src/api`: `cd app && ../scripts/dev flutter_rust_bridge_codegen generate`.
  Generated files (`app/lib/src/rust`, `app/rust/src/frb_generated.rs`) are committed.
- From scratch, no fork; sliding sync (MSC4186) required.

## How to work (the user asked for this)

- **Keep builds and tests light** — they run on a developer machine.
  - While iterating: only the affected tests.
    `scripts/dev cargo test --workspace --test core <area>` (always `--workspace`;
    `-p tessera-core` resolves features differently and rebuilds matrix-sdk) and
    `cd app && ../scripts/dev flutter test test/<file>.dart`.
  - Full round (fmt, clippy, all Rust tests, flutter analyze + test) once, before
    a commit. Don't run clippy and tests in parallel. Never set `CARGO_INCREMENTAL=0`.
  - App builds: `scripts/build-desktop` (no LTO, ~10 s after a change).
    `scripts/build-desktop --dist` only for shipping (full LTO, minutes).
- **Run the app**: `scripts/run-desktop --profile`. It runs a private copy inside
  the Tessera Flatpak (its GNOME runtime + libmpv), refuses a second instance; log
  in `target/run/tessera.log` (`perf:` / `tessera::perf` lines). Claude may close
  and restart the app itself (kill only the PID of `target/run/bundle/tessera`, or
  of `target/run/bundle-NAME/tessera`). `--account NAME` runs a test account
  (`TESSERA_ACCOUNT_DIR`) next to the real one; copy and log get the name as
  suffix, and different accounts may run side by side.
- Integration tests: one binary `crates/tessera-core/tests/core/` (new files go
  there and into `core/main.rs`); Flutter tests use `app/test/fake_rust.dart`.
  Details in `.claude/rules/testing.md`.
- Everything else runs through `scripts/dev …`, in the dev container that
  `scripts/setup-devbox.sh` sets up.
- Dialogs with text fields go through `widgets/text_dialog.dart` (it owns the
  controllers; disposing them right after `showDialog` crashes during the closing
  animation).
- Commit when a feature is done and green; the user wants to try each step in the app.
- Talk to the user in German; code, comments, commits and docs in English.

## State (2026-12-02)

Done: login/restore, chat list (search, pin, low priority, read/unread),
timeline (replies, edits, reactions, redactions, receipts, typing, jump to
quote, mentions as in Element, text selection in the bubble), search in a chat (on this device), media, photos/files/video/audio, galleries, forward/share/select,
verification + recovery, image packs (incl. legacy) and custom reactions, new
chats/groups/join/invites, notifications, UnifiedPush, chat info and profiles,
settings (profile, sessions, notifications, appearance), calls (see
`calls.md`). Android runs on a real phone. Look: "Mosaik" (square tiles, rounded
square avatars, grid behind the chat, compact), any accent colour (`theme.dart`,
`state/appearance.dart`; Lapis by default).

Open / next ideas: bring window to front on notification click. Postponed by the
user: own pack creation/editing, drag & drop / paste of files, OIDC login.
