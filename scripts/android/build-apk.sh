#!/usr/bin/env bash
# Build `libanilla_android.so` (arm64-v8a) and package `android/app/build/outputs/apk/debug/app-debug.apk`.
# Works identically on GitHub Actions (Ubuntu) and local Linux/macOS developer machines.
#
# Optional env vars:
#   ANDROID_NDK_HOME   Path to Android NDK (auto-detected from ANDROID_HOME/ndk/* if unset)
#   ANILLA_ANDROID_LTO Rust LTO override for profile `play` (`off` default for lower RAM, or `thin`)
#   ANILLA_API_LEVEL   Android NDK platform API level (default: 26)
#   ANILLA_GRADLE_BIN  Gradle command (default: `gradle`, or `./gradlew` if present)
#   ANILLA_SKIP_APK    Set to `1` to build only the `.so` and copy `libc++_shared.so`

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

API_LEVEL="${ANILLA_API_LEVEL:-26}"
LTO_MODE="${ANILLA_ANDROID_LTO:-off}"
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

# 2. Locate libc++_shared.so for aarch64-linux-android inside the NDK.
LIBCXX_PATH="$(find "$NDK_DIR/toolchains/llvm/prebuilt" -path "*/sysroot/usr/lib/aarch64-linux-android/libc++_shared.so" 2>/dev/null | head -n 1 || true)"
if [ -z "$LIBCXX_PATH" ] || [ ! -f "$LIBCXX_PATH" ]; then
  echo "error: libc++_shared.so not found under $NDK_DIR" >&2
  exit 1
fi

echo "==> NDK:        $NDK_DIR"
echo "==> API level:  $API_LEVEL"
echo "==> LTO mode:   $LTO_MODE (profile: play)"
echo "==> libc++:     $LIBCXX_PATH"

# 3. Compile Rust `cdylib` (`libanilla_android.so`).
mkdir -p "$JNI_DIR/arm64-v8a"
CARGO_PROFILE_PLAY_LTO="$LTO_MODE" \
  cargo ndk \
    --target arm64-v8a \
    --platform "$API_LEVEL" \
    --output-dir "$JNI_DIR" \
    build \
    --package anilla-android \
    --no-default-features \
    --profile play

# 4. Bundle libc++_shared.so beside libanilla_android.so.
cp -f "$LIBCXX_PATH" "$JNI_DIR/arm64-v8a/libc++_shared.so"
ls -lh "$JNI_DIR/arm64-v8a/"

if [ "${ANILLA_SKIP_APK:-0}" = "1" ]; then
  echo "==> ANILLA_SKIP_APK=1 set; skipping Gradle packaging."
  exit 0
fi

# 5. Assemble APK with Gradle.
GRADLE_BIN="${ANILLA_GRADLE_BIN:-}"
if [ -z "$GRADLE_BIN" ]; then
  if [ -x "$ROOT_DIR/android/gradlew" ]; then
    GRADLE_BIN="$ROOT_DIR/android/gradlew"
  else
    GRADLE_BIN="gradle"
  fi
fi

"$GRADLE_BIN" -p "$ROOT_DIR/android" assembleDebug

APK_PATH="$ROOT_DIR/android/app/build/outputs/apk/debug/app-debug.apk"
echo "==> Built APK: $APK_PATH"
ls -lh "$APK_PATH"
