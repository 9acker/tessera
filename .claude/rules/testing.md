---
paths:
  - crates/tessera-core/tests/**
  - app/test/**
  - app/integration_test/**
  - scripts/call-stack
  - scripts/call-media-test
  - scripts/e2e/**
---

# Tests

- Rust: unit tests in modules; integration tests against `MatrixMockServer` as
  modules of **one** binary `crates/tessera-core/tests/core/` (add new files there
  and to `core/main.rs`, not to `tests/`: every test binary links all of
  matrix-sdk). `tests/keyring.rs` is separate because it sets a process-global
  keyring store. Helpers in `tests/common/mod.rs` (`server_with_sliding_sync`,
  `stateful_account_data`). Where the SDK's mocks are too narrow (user directory,
  alias resolution, uploads), use plain `wiremock` on `server.server()`.
- Flutter: widget tests with a fake Rust API (`app/test/fake_rust.dart`:
  `installFakeRust()`, `FakeClient`, `FakeTimeline`, `msg()`, `room()`,
  `FakeNotifications`). Platform plugins sit behind swappable hooks
  (`FilePlatform`, `NotificationPlatform.instance`, `PushDistributor`) so tests
  don't need them. Timers must be cancellable (no stray `Future.delayed`); use
  `tester.runAsync` for real I/O.
- `app/integration_test/frames_stress_test.dart` runs on the real engine (`-d linux`).
- **Calls against a real server**: `scripts/call-stack up` starts a throwaway local
  stack in `target/e2e/` (Synapse from pip in a venv, LiveKit, lk-jwt-service,
  Element Call web on :18090; users alice/bob/carol, password `tessera`,
  homeserver `http://localhost:18008`; `down`, `reset`, `up --lan` for a phone).
  Plain native processes in the dev container, no Docker. `tests/core/live_calls.rs`
  is `#[ignore]`d and runs against it: `scripts/dev cargo test --workspace --test
  core live_ -- --ignored`. For media, run the app with a test account next to the
  real one (`scripts/run-desktop --profile --account alice`, data in
  `target/run/accounts/alice`) and call it from Element Call or a second
  `--account bob`. Never log the default account into the local server.
- **Call media end to end**: `scripts/call-media-test` (~1 min after the first
  build): Element Call in headless Chromium (Playwright, fake camera/mic, as bob;
  `scripts/e2e/element_call_peer.py`) starts a call in a fresh encrypted room,
  `app/integration_test/call_media_test.dart` (alice, real engine in the dev
  container) joins and checks bob's video frames and audio decode (E2EE), then
  hangs up and checks the membership is gone; the browser checks Tessera's audio
  wasn't concealment. `--camera` sends the real webcam too. `--android` runs
  Tessera's side on the phone (stack on the LAN, `up --lan`; test app id
  `chat.tessera.tessera.e2e` via `TESSERA_APPLICATION_ID_SUFFIX`, so the real app
  and its session stay; mic permission granted over adb). Logs, screenshots,
  `phone.log` in `target/e2e/media-test/`.
- **Calls by hand on the phone**: `scripts/build-android --test-app --install`
  installs "Tessera Test" (`chat.tessera.tessera.e2e`) next to the real app; log it
  into the stack (`scripts/call-stack up --lan`, the LAN address it prints).
