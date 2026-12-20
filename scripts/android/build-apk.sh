#!/usr/bin/env bash
# Build `libanilla_android.so` (arm64-v8a), strip debug symbols, and package an installable APK.
# Works identically on GitHub Actions (Ubuntu) and local Linux/macOS developer machines.
#
# Optional env vars:
#   ANDROID_NDK_HOME    Path to Android NDK (auto-detected from ANDROID_HOME/ndk/* if unset)
#   ANILLA_BUILD_TYPE   Gradle build type: `debug` (default) or `release`
#   ANILLA_ANDROID_LTO  Rust LTO override for profile `play` (`off` default, or `thin` / `fat`)
#   ANILLA_ANDROID_RUSTFLAGS Extra rustflags for aarch64-linux-android (default: `-C target-feature=+lse,+fp16,+dotprod`)
#   ANILLA_STRIP        Set to `0` to keep unstripped `.so` symbols for ndk-stack (default: `1`)
#   ANILLA_API_LEVEL    Android NDK platform API level (default: 26)
#   ANILLA_VERSION_CODE Optional Android versionCode override
#   ANILLA_VERSION_NAME Optional Android versionName override
#   ANILLA_GRADLE_BIN   Gradle command (default: `gradle`, or `./gradlew` if present)
#   ANILLA_SKIP_APK     Set to `1` to build only the `.so` and copy `libc++_shared.so`

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

BUILD_TYPE="${ANILLA_BUILD_TYPE:-debug}"
if [ "$BUILD_TYPE" != "debug" ] && [ "$BUILD_TYPE" != "release" ]; then
  echo "error: ANILLA_BUILD_TYPE must be 'debug' or 'release' (got '$BUILD_TYPE')" >&2
  exit 1
fi

API_LEVEL="${ANILLA_API_LEVEL:-26}"
LTO_MODE="${ANILLA_ANDROID_LTO:-off}"
ANDROID_RUSTFLAGS="${ANILLA_ANDROID_RUSTFLAGS:--C target-feature=+lse,+fp16,+dotprod}"
STRIP_SO="${ANILLA_STRIP:-1}"
JNI_DIR="android/app/src/main/jniLibs"

# 1. Resolve Android NDK directory (prefer stable LTS ANDROID_NDK_ROOT over bleeding-edge previews).
NDK_DIR="${ANDROID_NDK_ROOT:-${ANDROID_NDK_HOME:-${ANDROID_NDK_LATEST_HOME:-}}}"
if [ -z "$NDK_DIR" ] && [ -n "${ANDROID_HOME:-}" ] && [ -d "$ANDROID_HOME/ndk" ]; then
  NDK_DIR="$(ls -d "$ANDROID_HOME"/ndk/* 2>/dev/null | sort -V | tail -n 1 || true)"
fi
if [ -z "$NDK_DIR" ] || [ ! -d "$NDK_DIR" ]; then
  echo "error: Android NDK not found. Set ANDROID_NDK_HOME or install NDK under ANDROID_HOME/ndk/." >&2
  exit 1
fi
export ANDROID_NDK_HOME="$NDK_DIR"
export ANDROID_NDK_ROOT="$NDK_DIR"

# 2. Locate libc++_shared.so and llvm-strip inside the NDK.
LIBCXX_PATH="$(find "$NDK_DIR/toolchains/llvm/prebuilt" -path "*/sysroot/usr/lib/aarch64-linux-android/libc++_shared.so" 2>/dev/null | head -n 1 || true)"
if [ -z "$LIBCXX_PATH" ] || [ ! -f "$LIBCXX_PATH" ]; then
  echo "error: libc++_shared.so not found under $NDK_DIR" >&2
  exit 1
fi
LLVM_STRIP="$(find "$NDK_DIR/toolchains/llvm/prebuilt" -path "*/bin/llvm-strip" 2>/dev/null | head -n 1 || true)"

echo "==> Build type: $BUILD_TYPE"
echo "==> NDK:        $NDK_DIR"
echo "==> API level:  $API_LEVEL"
echo "==> LTO mode:   $LTO_MODE (profile: play)"
echo "==> Rustflags:  $ANDROID_RUSTFLAGS"
echo "==> Strip .so:  $STRIP_SO (${LLVM_STRIP:-not found})"
echo "==> libc++:     $LIBCXX_PATH"

# 3. Compile Rust `cdylib` (`libanilla_android.so`).
mkdir -p "$JNI_DIR/arm64-v8a"
CARGO_PROFILE_PLAY_LTO="$LTO_MODE" \
CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS="$ANDROID_RUSTFLAGS" \
  cargo ndk \
    --target arm64-v8a \
    --platform "$API_LEVEL" \
    --output-dir "$JNI_DIR" \
    build \
    --package anilla-android \
    --no-default-features \
    --profile play

# 4. Strip non-exported debug symbols from `libanilla_android.so` (keeps all JNI / GameActivity exports).
SO_PATH="$JNI_DIR/arm64-v8a/libanilla_android.so"
if [ "$STRIP_SO" = "1" ] && [ -n "$LLVM_STRIP" ] && [ -x "$LLVM_STRIP" ]; then
  BEFORE_SIZE="$(ls -lh "$SO_PATH" | awk '{print $5}')"
  "$LLVM_STRIP" --strip-unneeded "$SO_PATH"
  AFTER_SIZE="$(ls -lh "$SO_PATH" | awk '{print $5}')"
  echo "==> Stripped libanilla_android.so: $BEFORE_SIZE -> $AFTER_SIZE"
fi

# 5. Bundle libc++_shared.so beside libanilla_android.so.
cp -f "$LIBCXX_PATH" "$JNI_DIR/arm64-v8a/libc++_shared.so"
ls -lh "$JNI_DIR/arm64-v8a/"

if [ "${ANILLA_SKIP_APK:-0}" = "1" ]; then
  echo "==> ANILLA_SKIP_APK=1 set; skipping Gradle packaging."
  exit 0
fi

# 6. Assemble APK with Gradle.
GRADLE_BIN="${ANILLA_GRADLE_BIN:-}"
if [ -z "$GRADLE_BIN" ]; then
  if [ -x "$ROOT_DIR/android/gradlew" ]; then
    GRADLE_BIN="$ROOT_DIR/android/gradlew"
  else
    GRADLE_BIN="gradle"
  fi
fi

if [ "$BUILD_TYPE" = "release" ]; then
  GRADLE_TASK="assembleRelease"
  RAW_APK="$ROOT_DIR/android/app/build/outputs/apk/release/app-release.apk"
  APK_PATH="$ROOT_DIR/android/app/build/outputs/apk/release/DRWOW.apk"
else
  GRADLE_TASK="assembleDebug"
  RAW_APK="$ROOT_DIR/android/app/build/outputs/apk/debug/app-debug.apk"
  APK_PATH="$ROOT_DIR/android/app/build/outputs/apk/debug/DRWOW.apk"
fi

"$GRADLE_BIN" -p "$ROOT_DIR/android" "$GRADLE_TASK"
cp -f "$RAW_APK" "$APK_PATH"

echo "==> Built APK: $APK_PATH"
ls -lh "$APK_PATH"
if command -v sha256sum >/dev/null 2>&1; then
  (cd "$(dirname "$APK_PATH")" && sha256sum "$(basename "$APK_PATH")" | tee "$(basename "$APK_PATH").sha256")
fi
