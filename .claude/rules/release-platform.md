---
paths:
  - .github/**
  - scripts/ci/**
  - scripts/licenses
  - scripts/make-icons
  - scripts/build-flatpak
  - scripts/build-desktop
  - scripts/run-desktop
  - flatpak/**
  - about.toml
  - app/assets/licenses/**
  - app/assets/fonts/**
  - app/lib/emoji_font.dart
  - app/linux/**
  - app/windows/**
  - app/macos/**
  - app/pubspec.yaml
  - Cargo.toml
  - RELEASING.md
---

# Release, CI, licenses, desktop platforms

- **Flatpak** (`flatpak/chat.tessera.tessera.yml`, `scripts/build-flatpak`): needed
  once (and after changing the manifest) so `run-desktop` has its runtime; `--dist`
  makes the shareable `target/flatpak/tessera.flatpak`. libmpv/libass/libplacebo
  are built against `org.freedesktop.Sdk//25.08` (GNOME 49's base) to skip the
  GNOME SDK download; cached in `target/flatpak/state`. The Flatpak's data lives in
  `~/.var/app/chat.tessera.tessera` (its own session).
- **CI/releases** (RELEASING.md): `pr.yml` and `release.yml` both call `checks.yml`
  and `build.yml`. Every merge to main releases `vMAJOR.MINOR.<n>`
  (`scripts/ci/version`; MAJOR.MINOR from `app/pubspec.yaml`, versionCode = commit
  count). The Flatpak job builds the Flutter bundle on Ubuntu (libmpv-dev only to
  compile against) and packs it with the same manifest as `scripts/build-flatpak`.
  Android release signing comes from `TESSERA_KEYSTORE*` env vars (CI secrets);
  without them it falls back to the debug key, which `release.yml` refuses. The
  Windows zip carries the MSVC runtime.
- **License: GPL-3.0-or-later + OpenSSL exception** (README.md), because
  `webcrypto` (UnifiedPush) ships an old BoringSSL under OpenSSL/SSLeay terms. The
  app's licenses page = Flutter's Dart notices + `app/assets/licenses/`
  (`scripts/licenses`, cargo-about; CI checks it's current). Releases carry the
  Flatpak's GPL/LGPL library sources (`scripts/ci/third-party-sources`). New
  dependencies must be GPL-3.0-compatible.
- **Emoji font on Linux**: Flutter's Linux text fallback (Ubuntu, Adwaita Sans,
  Cantarell, DejaVu Sans, …) draws many emoji in black and white, the system's
  fallback after it is luck. So Linux bundles Noto Color Emoji COLRv1
  (`app/assets/fonts/`, asset `platforms: [linux]`, OFL on the licenses page,
  made by `scripts/emoji-font TAG`) and the theme's `fontFamilyFallback`
  (`lib/emoji_font.dart`) puts it first; that list replaces Flutter's, so it
  repeats it. The emoji file has no cmap entries for text characters (space,
  digits, `#`, `*`, ©, ®, ™: with them, digits and spaces turned into emoji
  glyphs); keycaps come from an 8 KB keycap-only font after the text fonts.
  Other platforms keep their system emoji (Android has Noto already).
- **App icon** (a speech bubble laid as a mosaic; on a dark rounded square for
  Android/iOS/macOS, free-standing on Linux/Windows) is defined as geometry in
  `scripts/make-icons`, which writes the Flatpak SVG, Android's adaptive vector
  icon (+ monochrome, PNGs for API 24/25, and `ic_stat_tessera`, the status bar
  icon of notifications: filling its 24 dp, kept from shrinking by
  `res/raw/keep.xml`), the Windows .ico, iOS and macOS sets. No image tools needed;
  change the design there and rerun.
- **Linux runner links libgcc_s first** (`app/linux/runner/CMakeLists.txt`): the
  Flutter engine exports part of its own unwinder, and before that change it won
  the symbol lookup, so every Rust panic and every error capturing a backtrace
  (anyhow, with frb's `RUST_BACKTRACE=1`) crashed the app with SIGSEGV. Showed up
  in CI, where no keyring exists and `use_platform_store` returns an error at start.
- Linux runner exits with `_exit` after flushing (avoids an NVIDIA EGL crash on
  exit); sync is stopped before exit.
