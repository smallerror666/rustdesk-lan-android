#!/usr/bin/env bash
# Build a self-compiled RustDesk 1.5.5 Android APK whose LAN-discovery card
# connects directly to "<discovered ip>:21118" instead of the 9-digit ID.
#
# Run inside WSL2 Ubuntu 24.04 (see README.md). Steps mirror
# .github/workflows/flutter-build.yml (job build-rustdesk-android) and
# .github/workflows/bridge.yml.
#
# Usage:
#   ./build-android.sh deps     # apt packages, Android SDK/NDK, Flutter 3.24.5, Rust 1.75, vcpkg, source
#   ./build-android.sh bridge   # generate flutter-rust-bridge files (Flutter 3.22.3 + FRB 1.80.1)
#   ./build-android.sh apk      # apply patch, vcpkg deps, build .so, build + sign APK
#   ./build-android.sh all      # deps + bridge + apk
#   ./build-android.sh info     # print resolved paths/versions
#
# Everything lives under BUILD_ROOT (default ~/rd-build). Put BUILD_ROOT on a
# disk with >= 60 GB free.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PATCH_FILE="${PATCH_FILE:-$SCRIPT_DIR/lan-direct-connect.patch}"

BUILD_ROOT="${BUILD_ROOT:-$HOME/rd-build}"
RD_SRC="${RD_SRC:-$BUILD_ROOT/rustdesk}"
ANDROID_HOME="${ANDROID_HOME:-$BUILD_ROOT/android-sdk}"
ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-$BUILD_ROOT/android-ndk-r28c}"
FLUTTER_324="${FLUTTER_324:-$BUILD_ROOT/flutter-3.24.5}"
FLUTTER_322="${FLUTTER_322:-$BUILD_ROOT/flutter-3.22.3}"
VCPKG_ROOT="${VCPKG_ROOT:-$BUILD_ROOT/vcpkg}"
OUT_DIR="${OUT_DIR:-$BUILD_ROOT/out}"

FLUTTER_VERSION="3.24.5"
BRIDGE_FLUTTER_VERSION="3.22.3"
RUST_VERSION="1.75.0"
CARGO_NDK_VERSION="3.1.2"
CARGO_EXPAND_VERSION="1.0.95"
FRB_VERSION="1.80.1"
VCPKG_COMMIT="9e593bb18ea69cc5095e012465dcd675a822ed0d"
ANDROID_NDK_ZIP="android-ndk-r28c-linux.zip"
CMDLINE_TOOLS_ZIP="commandlinetools-linux-11076708_latest.zip"
JDK_HOME="/usr/lib/jvm/java-17-openjdk-amd64"
KEYSTORE="${KEYSTORE:-$BUILD_ROOT/rd-lan.keystore}"
KEY_ALIAS="rdlan"
KEY_PASS="rustdesklan"

export PATH="$HOME/.cargo/bin:$PATH"

log()  { printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m[!] %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31m[x] %s\033[0m\n' "$*" >&2; exit 1; }

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "missing command: $1"
}

retry() {
  # retry <n> <cmd...>
  local n="$1"; shift
  local i=1
  until "$@"; do
    if [ "$i" -ge "$n" ]; then
      die "command failed after $n attempts: $*"
    fi
    warn "attempt $i failed, retrying: $*"
    i=$((i + 1))
    sleep 3
  done
}

git_clone_tag() {
  # git_clone_tag <dir> <url> <tag/branch>
  local dir="$1" url="$2" ref="$3"
  if [ -d "$dir/.git" ]; then
    log "source already present: $dir"
    return 0
  fi
  mkdir -p "$(dirname "$dir")"
  local i=1
  until git clone --depth 1 --branch "$ref" "$url" "$dir"; do
    rm -rf "$dir"
    [ "$i" -ge 3 ] && die "git clone failed after 3 attempts: $url ($ref)"
    warn "clone attempt $i failed, retrying: $url"
    i=$((i + 1))
    sleep 3
  done
}

# ---------------------------------------------------------------------------
cmd_info() {
  cat <<EOF
BUILD_ROOT       = $BUILD_ROOT
RD_SRC           = $RD_SRC
PATCH_FILE       = $PATCH_FILE
ANDROID_HOME     = $ANDROID_HOME
ANDROID_NDK_HOME = $ANDROID_NDK_HOME
FLUTTER_324      = $FLUTTER_324
FLUTTER_322      = $FLUTTER_322
VCPKG_ROOT       = $VCPKG_ROOT
OUT_DIR          = $OUT_DIR
Flutter (APK)    = $FLUTTER_VERSION
Flutter (bridge) = $BRIDGE_FLUTTER_VERSION
Rust             = $RUST_VERSION
cargo-ndk        = $CARGO_NDK_VERSION
vcpkg commit     = $VCPKG_COMMIT
EOF
}

# ---------------------------------------------------------------------------
cmd_source() {
  log "Clone RustDesk 1.5.5 with submodules -> $RD_SRC"
  if [ -d "$RD_SRC/.git" ]; then
    log "source already present: $RD_SRC"
  else
    mkdir -p "$(dirname "$RD_SRC")"
    local i=1
    until git clone --depth 1 --branch 1.5.5 --recurse-submodules \
      https://github.com/rustdesk/rustdesk.git "$RD_SRC"; do
      rm -rf "$RD_SRC"
      [ "$i" -ge 3 ] && die "git clone rustdesk failed after 3 attempts"
      warn "clone attempt $i failed, retrying"
      i=$((i + 1))
      sleep 3
    done
  fi
  # hbb_common must be populated; the tarball does not contain it.
  [ -f "$RD_SRC/libs/hbb_common/Cargo.toml" ] || \
    (cd "$RD_SRC" && git submodule update --init --recursive)
  [ -f "$PATCH_FILE" ] || die "patch not found: $PATCH_FILE"
}

cmd_deps() {
  mkdir -p "$BUILD_ROOT"
  log "apt packages"
  sudo apt-get update
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
    clang cmake curl gcc g++ git \
    gcc-multilib g++-multilib \
    libclang-dev llvm-dev libc6-dev libunwind-dev \
    libgtk-3-dev libayatana-appindicator3-dev \
    libasound2-dev libpulse-dev libva-dev \
    libxcb-randr0-dev libxcb-shape0-dev libxcb-xfixes0-dev libxfixes-dev \
    libxdo-dev \
    libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev \
    nasm ninja-build pkg-config tree wget unzip zip file python3 \
    openjdk-17-jdk-headless

  cmd_source

  log "Android SDK -> $ANDROID_HOME"
  mkdir -p "$ANDROID_HOME/cmdline-tools"
  if [ ! -x "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" ]; then
    retry 3 curl -fL --retry 3 -o "$BUILD_ROOT/$CMDLINE_TOOLS_ZIP" \
      "https://dl.google.com/android/repository/$CMDLINE_TOOLS_ZIP"
    rm -rf "$ANDROID_HOME/cmdline-tools/latest" "$BUILD_ROOT/cmdline-tools"
    unzip -q -o "$BUILD_ROOT/$CMDLINE_TOOLS_ZIP" -d "$BUILD_ROOT/cmdline-tools"
    mv "$BUILD_ROOT/cmdline-tools/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest"
  fi
  yes | "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" --sdk_root="$ANDROID_HOME" --licenses >/dev/null || true
  "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" --sdk_root="$ANDROID_HOME" \
    "platform-tools" "platforms;android-36" "build-tools;36.0.0"

  log "Android NDK r28c -> $ANDROID_NDK_HOME"
  if [ ! -d "$ANDROID_NDK_HOME/toolchains" ]; then
    retry 3 curl -fL --retry 3 -o "$BUILD_ROOT/$ANDROID_NDK_ZIP" \
      "https://dl.google.com/android/repository/$ANDROID_NDK_ZIP"
    unzip -q -o "$BUILD_ROOT/$ANDROID_NDK_ZIP" -d "$BUILD_ROOT"
    [ -d "$ANDROID_NDK_HOME" ] || die "expected NDK dir $ANDROID_NDK_HOME after unzip"
  fi

  log "Rust $RUST_VERSION + targets + cargo-ndk $CARGO_NDK_VERSION"
  if ! command -v rustup >/dev/null 2>&1; then
    retry 3 curl -fL --retry 3 -o "$BUILD_ROOT/rustup-init" \
      https://static.rust-lang.org/rustup/dist/x86_64-unknown-linux-gnu/rustup-init
    chmod +x "$BUILD_ROOT/rustup-init"
    "$BUILD_ROOT/rustup-init" -y --profile minimal --default-toolchain "$RUST_VERSION"
  fi
  rustup toolchain install "$RUST_VERSION" --profile minimal --component rustfmt
  rustup default "$RUST_VERSION"
  rustup target add aarch64-linux-android armv7-linux-androideabi
  cargo install cargo-ndk --version "$CARGO_NDK_VERSION" --locked

  log "Flutter $FLUTTER_VERSION -> $FLUTTER_324"
  git_clone_tag "$FLUTTER_324" https://github.com/flutter/flutter.git "$FLUTTER_VERSION"
  local fpatch="$RD_SRC/.github/patches/flutter_3.24.4_dropdown_menu_enableFilter.diff"
  if [ -f "$fpatch" ] && ! (cd "$FLUTTER_324" && git apply --reverse --check "$fpatch" >/dev/null 2>&1); then
    (cd "$FLUTTER_324" && git apply "$fpatch")
    log "applied Flutter 3.24.5 dropdown patch"
  fi
  "$FLUTTER_324/bin/flutter" --version
  "$FLUTTER_324/bin/flutter" precache --android

  log "vcpkg ($VCPKG_COMMIT) -> $VCPKG_ROOT"
  if [ ! -d "$VCPKG_ROOT/.git" ]; then
    retry 3 git clone https://github.com/microsoft/vcpkg.git "$VCPKG_ROOT"
  fi
  (cd "$VCPKG_ROOT" && git fetch --depth 1 origin "$VCPKG_COMMIT" 2>/dev/null || true; git checkout "$VCPKG_COMMIT")
  [ -x "$VCPKG_ROOT/vcpkg" ] || "$VCPKG_ROOT/bootstrap-vcpkg.sh" -disableMetrics

  log "deps done"
}

# ---------------------------------------------------------------------------
cmd_bridge() {
  [ -d "$RD_SRC/flutter" ] || die "source missing, run: $0 source"
  log "Flutter $BRIDGE_FLUTTER_VERSION -> $FLUTTER_322 (only for bridge codegen)"
  git_clone_tag "$FLUTTER_322" https://github.com/flutter/flutter.git "$BRIDGE_FLUTTER_VERSION"
  "$FLUTTER_322/bin/flutter" --version

  log "cargo-expand $CARGO_EXPAND_VERSION + flutter_rust_bridge_codegen $FRB_VERSION"
  cargo install cargo-expand --version "$CARGO_EXPAND_VERSION" --locked
  cargo install flutter_rust_bridge_codegen --version "$FRB_VERSION" --features uuid --locked

  log "Generate bridge files"
  cd "$RD_SRC"
  # CI bridge job runs on a clean checkout: apply the Flutter 3.22 lock deltas,
  # generate, then restore pubspec so the 3.24.5 APK build stays untouched.
  if git apply --reverse --check .github/patches/flutter_3.22_bridge_pubspec.lock.diff >/dev/null 2>&1; then
    warn "bridge lock diff already applied, skipping"
  else
    sed -i -e 's/extended_text: 14.0.0/extended_text: 13.0.0/g' flutter/pubspec.yaml
    git apply .github/patches/flutter_3.22_bridge_pubspec.lock.diff
  fi
  (cd flutter && PATH="$FLUTTER_322/bin:$PATH" flutter pub get --enforce-lockfile)
  "$HOME/.cargo/bin/flutter_rust_bridge_codegen" \
    --rust-input ./src/flutter_ffi.rs \
    --dart-output ./flutter/lib/generated_bridge.dart \
    --c-output ./flutter/macos/Runner/bridge_generated.h
  cp ./flutter/macos/Runner/bridge_generated.h ./flutter/ios/Runner/bridge_generated.h
  git checkout -- flutter/pubspec.yaml flutter/pubspec.lock

  for f in src/bridge_generated.rs src/bridge_generated.io.rs \
           flutter/lib/generated_bridge.dart flutter/lib/generated_bridge.freezed.dart; do
    [ -s "$f" ] || die "bridge file missing after codegen: $f"
  done
  log "bridge done"
}

# ---------------------------------------------------------------------------
cmd_patch() {
  [ -d "$RD_SRC/.git" ] || die "source missing, run: $0 source"
  cd "$RD_SRC"
  if git apply --reverse --check "$PATCH_FILE" >/dev/null 2>&1; then
    log "LAN direct-connect patch already applied"
  else
    git apply --check "$PATCH_FILE"
    git apply "$PATCH_FILE"
    log "applied $PATCH_FILE"
  fi
  git --no-pager diff --stat
}

# ---------------------------------------------------------------------------
cmd_apk() {
  [ -x "$JDK_HOME/bin/keytool" ] || die "JDK 17 missing at $JDK_HOME (run: $0 deps)"
  [ -x "$FLUTTER_324/bin/flutter" ] || die "Flutter 3.24.5 missing, run: $0 deps"
  [ -d "$ANDROID_NDK_HOME/toolchains" ] || die "NDK missing: $ANDROID_NDK_HOME"
  [ -d "$VCPKG_ROOT/installed" ] || [ -x "$VCPKG_ROOT/vcpkg" ] || die "vcpkg missing, run: $0 deps"
  [ -f "$RD_SRC/src/bridge_generated.rs" ] || die "bridge files missing, run: $0 bridge"

  export ANDROID_HOME ANDROID_NDK_HOME
  export ANDROID_NDK_ROOT="$ANDROID_NDK_HOME"
  export VCPKG_ROOT
  export JAVA_HOME="$JDK_HOME"
  export PATH="$FLUTTER_324/bin:$JDK_HOME/bin:$ANDROID_HOME/platform-tools:$ANDROID_HOME/cmdline-tools/latest/bin:$HOME/.cargo/bin:$PATH"

  cmd_patch

  log "flutter pub get (lockfile enforced)"
  (cd "$RD_SRC/flutter" && flutter pub get --enforce-lockfile)

  log "vcpkg dependencies for arm64-v8a (aom/opus/libvpx/libyuv/... takes a while)"
  (cd "$RD_SRC" && ./flutter/build_android_deps.sh arm64-v8a)

  log "Build liblibrustdesk.so (aarch64-linux-android, release, flutter+hwcodec)"
  local ndk_sysroot="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/sysroot"
  (cd "$RD_SRC" && \
    BINDGEN_EXTRA_CLANG_ARGS="--target=aarch64-linux-android --sysroot=$ndk_sysroot -I$ndk_sysroot/usr/include -I$ndk_sysroot/usr/include/aarch64-linux-android" \
    ./flutter/ndk_arm64.sh)

  local jni="$RD_SRC/flutter/android/app/src/main/jniLibs/arm64-v8a"
  mkdir -p "$jni"
  cp "$RD_SRC/target/aarch64-linux-android/release/liblibrustdesk.so" "$jni/librustdesk.so"
  cp "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/sysroot/usr/lib/aarch64-linux-android/libc++_shared.so" "$jni/"

  log "Signing config"
  if [ ! -f "$RD_SRC/flutter/android/key.properties" ]; then
    if [ ! -f "$KEYSTORE" ]; then
      mkdir -p "$(dirname "$KEYSTORE")"
      "$JDK_HOME/bin/keytool" -genkeypair -v -keystore "$KEYSTORE" -alias "$KEY_ALIAS" \
        -keyalg RSA -keysize 2048 -validity 10000 \
        -storepass "$KEY_PASS" -keypass "$KEY_PASS" \
        -dname "CN=RustDesk LAN Direct Build, O=Local, C=CN"
    fi
    cat > "$RD_SRC/flutter/android/key.properties" <<EOF
storePassword=$KEY_PASS
keyPassword=$KEY_PASS
keyAlias=$KEY_ALIAS
storeFile=$KEYSTORE
EOF
    log "wrote $RD_SRC/flutter/android/key.properties (keystore: $KEYSTORE)"
  else
    log "using existing $RD_SRC/flutter/android/key.properties"
  fi

  # Same Gradle tweak as CI (more heap for the release build).
  sed -i "s/org.gradle.jvmargs=-Xmx1024M/org.gradle.jvmargs=-Xmx2g/g" "$RD_SRC/flutter/android/gradle.properties" || true

  log "flutter build apk --release --target-platform android-arm64 --split-per-abi"
  (cd "$RD_SRC/flutter" && flutter build apk --release --target-platform android-arm64 --split-per-abi)

  mkdir -p "$OUT_DIR"
  local apk="$RD_SRC/flutter/build/app/outputs/flutter-apk/app-arm64-v8a-release.apk"
  [ -f "$apk" ] || die "APK not found: $apk"
  local out="$OUT_DIR/rustdesk-1.5.5-arm64-lan-direct.apk"
  cp "$apk" "$out"
  sha256sum "$out" | tee "$out.sha256"
  log "APK ready: $out"
  cat <<EOF

Next:
  1. adb install -r "$out"   (or copy the APK to the phone and tap it)
     If the official RustDesk is installed, uninstall it first: signatures differ.
  2. On the phone: open RustDesk -> LAN discovery list -> tap this PC's card.
     It connects to <ip>:21118 directly and should show the password prompt.
  3. On the PC make sure:
       direct-server = Y
       allow-only-conn-window-open = N
     (and firewall allows TCP 21118 inbound for rustdesk.exe / RustDesk Service)
EOF
}

# ---------------------------------------------------------------------------
case "${1:-}" in
  info)   cmd_info ;;
  source) cmd_source ;;
  deps)   cmd_deps ;;
  bridge) cmd_bridge ;;
  patch)  cmd_patch ;;
  apk)    cmd_apk ;;
  all)    cmd_deps; cmd_bridge; cmd_apk ;;
  *)
    sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'
    exit 1
    ;;
esac
