---
paths:
  - app/android/**
  - app/rust/src/android.rs
  - app/rust_builder/**
  - scripts/build-android
  - app/lib/state/push.dart
  - app/lib/state/share.dart
  - app/lib/screens/share_screen.dart
  - crates/tessera-core/src/push.rs
---

# Android

- **Running on the phone**: `scripts/build-android --install` = release APK for
  arm64 without LTO, installed over adb (`--dist` for full LTO). First build
  ~15 min, then minutes. Quick check:
  `scripts/dev adb logcat --pid=$(scripts/dev adb shell pidof chat.tessera.tessera)`;
  Rust panics don't reach logcat (stderr is dropped), they show in the UI as
  `AnyhowException`; `scripts/dev bash -lc 'adb exec-out screencap -p > target/run/phone.png'`
  for a screenshot.
- **Logging**: frb lets every `log` record through at Trace (html5ever logged every
  character); `log` is capped at Warn, tracing goes to logcat through
  `android::Logcat`.
- **Native init**: `TesseraApplication` (not `MainActivity`, so a headless push
  start gets it too) hands the context to Rust before Dart starts it:
  `Keyring.initializeNdkContext` (android-native-keyring-store) and
  `NativeInit.initTls` → `app/rust/src/android.rs` →
  `rustls_platform_verifier::android::init_with_env`. Without the latter every
  HTTPS request panics ("Expect rustls-platform-verifier to be initialized"). The
  verifier's Kotlin half is the `org.rustls:rustls-platform-verifier` AAR from its
  GitHub Maven repo, version read from `Cargo.lock`
  (`rustls-platform-verifier-android`) in `app/android/app/build.gradle.kts`.
- **Build quirks** (each has a comment where it lives): `window_manager` overridden
  to ^0.7.1 in `pubspec.yaml` (`unifiedpush_linux` pins 0.6, whose nativeapi 0.5
  uses an Isolate API Dart 3.14 removed; Flutter compiles every platform's plugin
  Dart code, so Android broke); `compileSdk` ≥ 37 (androidx.core 1.19);
  `rust_builder/cargokit/gradle/plugin.gradle` parses `android-37.0`.
- **APK size**: Android keeps native libraries uncompressed, so the APK was
  121 MB. Now only the ABIs of `--target-platform` are packed (`abiFilters`
  in `build.gradle.kts`, with `disable-abi-filtering=true` so Flutter's
  plugin doesn't reset them; flutter_webrtc alone shipped 23 MB for x86_64
  and 32-bit ARM), and Android's Rust is built with opt-level "s"
  (`CARGO_PROFILE_RELEASE_OPT_LEVEL`, scripts/build-android and CI) except
  the crates listed in Cargo.toml: crypto, SQLite, images, the stores and
  (de)serialisation, where the session restore spends its time (measured on
  desktop: "s" everywhere cost ~10 % there, with the exceptions nothing).
  Desktop packages are compressed and small; they stay at full speed.
- **Push**: UnifiedPush with a distributor app of the user's choice. The endpoint
  comes from the distributor app; gateway = the endpoint's own
  `/_matrix/push/v1/notify` if it answers `{"unifiedpush":{"gateway":"matrix"}}`,
  else the public UnifiedPush gateway. Pusher format `event_id_only` (no message
  text leaves the server); the message is fetched and decrypted on the device, also
  when a push starts the app headless (`--unifiedpush-bg`). One `Tessera` per data
  folder per process (registry in `app/rust/src/api/client.rs`), because two
  engines must never open the store twice. Several accounts: one UnifiedPush
  registration ("instance") and pusher per account, `push.json` in each
  account folder; the first account (`account/`) keeps the instance
  `default` from before, others are named after their folder. A push wakes
  only its own account. Desktop needs no push: the running app
  syncs. Verified end to end (messages and calls to a closed app) 2026-12-01.
- **Sharing into the app**: `ShareActivity` (translucent, its own entry for
  `SEND`/`SEND_MULTIPLE` of `image/*` and `video/*`, `SEND` of `text/plain` for
  links from a browser) copies the `content://` files into `cache/shared/<time>/`
  (the read grant ends with it; Dart can't read them), starts `MainActivity`
  (singleTop, so no second engine) with the paths; channel `tessera/share` →
  `SharedFiles.pending`. The chat list asks for the chat (`ShareTargetScreen`), the
  chat's composer shows the usual attachment dialog (`ShareRequest`, taken once);
  shared text goes into the composer unsent (with files: their caption). With
  several accounts the chat picker has the sending account in its corner;
  picking another puts the share back and switches, whose chat list asks again. Copies
  older than a day are removed on the next share.
- **Sharing out** (`ShareOut`, Android only; desktops copy) uses the share sheet:
  `MainActivity.shareOut` copies the files into `cache/outgoing/` and hands them out
  through `ShareFileProvider`.
- Video compression and calls on Android: see `media.md` and `calls.md`.
