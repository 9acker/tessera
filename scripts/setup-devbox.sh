#!/usr/bin/env bash
# One-time creation of the `tessera-dev` distrobox with the full toolchain.
# Run on the host (not inside a Flatpak). Idempotent.
set -euo pipefail
BOX=tessera-dev
NDK=28.2.13676358

distrobox list | grep -q " $BOX " || \
  distrobox create --yes --name "$BOX" --image registry.fedoraproject.org/fedora-toolbox:43

distrobox enter "$BOX" -- bash -lc "$(cat <<SETUP
set -euo pipefail
sudo dnf install -y -q clang lld cmake ninja-build pkgconf-pkg-config gtk3-devel xz-devel \
  libstdc++-static openssl-devel sqlite-devel libsecret-devel mpv-devel libepoxy-devel \
  java-21-openjdk-devel unzip which file git gh dbus-daemon

sudo tee /etc/profile.d/tessera-dev.sh >/dev/null <<'EOP'
export PATH="\$HOME/.cargo/bin:\$HOME/dev/sdk/flutter/bin:\$HOME/.pub-cache/bin:\$HOME/Android/Sdk/cmdline-tools/latest/bin:\$HOME/Android/Sdk/platform-tools:\$PATH"
export ANDROID_HOME="\$HOME/Android/Sdk"
export JAVA_HOME=/usr/lib/jvm/java-21-openjdk
EOP
. /etc/profile.d/tessera-dev.sh

[ -x ~/.cargo/bin/rustup ] || curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal -c rustfmt,clippy
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android

mkdir -p ~/dev/sdk
[ -d ~/dev/sdk/flutter ] || git clone --depth 1 -b stable https://github.com/flutter/flutter.git ~/dev/sdk/flutter
flutter --disable-analytics >/dev/null

if [ ! -d ~/Android/Sdk/cmdline-tools/latest ]; then
  mkdir -p ~/Android/Sdk/cmdline-tools && cd ~/Android/Sdk/cmdline-tools
  url=\$(curl -s https://developer.android.com/studio | grep -o 'https://dl.google.com/android/repository/commandlinetools-linux-[0-9]*_latest.zip' | head -1)
  curl -sSLo clt.zip "\$url" && unzip -q clt.zip && mv cmdline-tools latest && rm clt.zip
fi
yes | sdkmanager --licenses >/dev/null || true
sdkmanager --install platform-tools 'platforms;android-36' 'build-tools;36.0.0' 'ndk;$NDK'
flutter config --android-sdk ~/Android/Sdk >/dev/null

command -v flutter_rust_bridge_codegen >/dev/null || cargo install flutter_rust_bridge_codegen --version 2.13.0 --locked
flutter doctor
SETUP
)"
