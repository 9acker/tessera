# CI and releases

All in `.github/workflows/`:

| Workflow      | When                    | What                                                         |
|---------------|-------------------------|--------------------------------------------------------------|
| `pr.yml`      | every pull request      | checks + builds of all packages (like a release, from main's caches), downloadable from the run page for 14 days |
| `release.yml` | every push/merge to main (not docs-only) | checks + shipping builds, then tag `vX.Y.Z` and a GitHub release |
| `checks.yml`  | called by both          | `cargo fmt`, clippy, Rust tests, frb bindings up to date, `flutter analyze`, Flutter tests, integration test on Linux |
| `build.yml`   | called by both          | Flatpak (x86_64), Android APK (arm64), Windows zip (x64)     |

A release only happens when checks and all three builds pass. Rust caches are
saved by runs on main only: a PR's cache serves no other PR, and they pushed
the repository over GitHub's 10 GB, which evicted main's. PRs build Rust the
same way as releases, so main's caches serve them. Windows links with
`rust-lld` (`.cargo/config.toml`). Build logs show
cargo's output (`CARGOKIT_VERBOSE`) and Gradle's/MSBuild's steps (`-v`).
Rust is most of each build (cold: ~10 min on Linux and Android, ~21 min on
Windows), so it must run alongside the rest: Gradle with
`org.gradle.parallel` (app/android/gradle.properties), MSBuild with
`CMAKE_BUILD_PARALLEL_LEVEL`; Linux's ninja does by itself. (On Windows the
other projects still wait for Rust, and turning Defender's scanning off made
no difference.) Ubuntu packages go through `scripts/ci/apt-install`, whose
downloads are cached: the runners' mirror sometimes delivers ~100 kB/s.
Its files:
`tessera-X.Y.Z-x86_64.flatpak`, `tessera-X.Y.Z-android-arm64.apk`,
`tessera-X.Y.Z-windows-x64.zip`, `tessera-X.Y.Z-third-party-sources.tar.gz`
(the exact sources of libmpv, libplacebo and libass the Flatpak ships, as the
GPL/LGPL require; `scripts/ci/third-party-sources`), `SHA256SUMS`. The notes are generated from the merged PRs.

## Versions

`scripts/ci/version` decides: MAJOR.MINOR come from `version:` in `app/pubspec.yaml`,
the patch number counts the releases of that MINOR so far. So every merge to main
makes the next patch release (0.1.0, 0.1.1, …); to start 0.2, change pubspec to
`0.2.0+1` in a PR. The build number (Android `versionCode`) is the commit count of
main, so it always grows.

## One-time setup on GitHub

1. **Android release key.** Make it once and keep it safe (password manager plus a
   backup): if it's lost, no update can ever be installed over the app again.

   ```sh
   scripts/dev keytool -genkeypair -keystore tessera-release.jks -alias tessera \
     -keyalg RSA -keysize 4096 -validity 10000 -dname "CN=Tessera"
   base64 -w0 tessera-release.jks   # → ANDROID_KEYSTORE_BASE64
   ```

   Never commit it (`*.jks` is in `.gitignore`).

2. **Repository secrets** (Settings → Secrets and variables → Actions):
   `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`
   (`tessera`), `ANDROID_KEY_PASSWORD` (same as the store password unless you gave
   the key its own). Without them, main fails at the Android build instead of
   shipping a debug-signed APK. PR builds without them are debug-signed.

3. **Protect main** (Settings → Rules → Rulesets → new branch ruleset for `main`):
   require a pull request, require status checks `checks / rust`, `checks / flutter`
   and the three `build / …` jobs, block force pushes. "Squash merge only" keeps the
   generated release notes one line per PR.

4. **Actions permissions** (Settings → Actions → General): "Read and write
   permissions" isn't needed; `release.yml` asks for `contents: write` itself. For a
   public repo, keep "Require approval for first-time contributors".

## Licenses

Tessera is GPL-3.0-or-later with an OpenSSL exception (README.md). After changing
Rust dependencies run `scripts/licenses` (needs `cargo install cargo-about --locked
--features cli`) and commit `app/assets/licenses/`; CI fails while it's
stale, and on a crate whose license `about.toml` doesn't accept. Check a new
license is GPL-3.0-compatible before adding it there. Dart packages' licenses are
collected by Flutter itself (check new ones by hand: no GPL-incompatible ones).

## Local builds

Unchanged: `scripts/build-android`, `scripts/build-flatpak`, `scripts/build-desktop`.
To sign a local APK with the release key, set `TESSERA_KEYSTORE` (path),
`TESSERA_KEYSTORE_PASSWORD`, `TESSERA_KEY_ALIAS` and `TESSERA_KEY_PASSWORD`.
Note: an APK signed with another key can't be installed over the one on the phone;
switching between debug and release key means uninstalling first (and logging in again).

## Not covered yet

- Windows: a zip to unpack, no installer, not code-signed (SmartScreen warns once).
  No in-app player: videos and audio open in the system's player. media_kit's
  prebuilt Windows libmpv is from 2023 (old FFmpeg) and its GPL sources aren't at
  hand; building our own (LGPL, current FFmpeg) in CI would fix both.
- iOS and macOS are not built.
- The Flatpak bundle is single-file; no Flathub or own Flatpak repo yet.
