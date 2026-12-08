#!/usr/bin/env bash
# build-alpha.sh — Linux/macOS port of tools/build-alpha.ps1: builds the arm64 alpha APK
# (com.bluebubbles.messaging.alpha).
# Usage: tools/build-alpha.sh <stock .apk | .xapk | librust_lib_bluebubbles.so>
#            reuse the stock OpenBubbles 1.15.0 Rust library (sha256 checked)
#        tools/build-alpha.sh --rust-from-source
#            compile the Rust library from rustpush + patches/ (needs cargo with the aarch64-linux-android target,
#            ANDROID_NDK_HOME and protoc; PROTOC may point at it)
# Needs Flutter 3.24.0, JDK 21 and an Android SDK (ANDROID_HOME, build-tools >= 35) on PATH.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
LIB=librust_lib_bluebubbles.so
ENTRY="lib/arm64-v8a/$LIB"
HASH=d8e7fc7f7a56d93634b7fe827ae7f2a8be3a39dd29d4a200a81cb7d959c110da
APK="$REPO/build/app/outputs/apk/alpha/debug/app-alpha-debug.apk"
MIN_API=24
die() { echo "build-alpha: $*" >&2; exit 1; }
sha() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d" " -f1; }
[ $# -eq 1 ] || die "usage: $0 <stock apk|xapk|$LIB> | --rust-from-source"
FROM_SOURCE=0
if [ "$1" = --rust-from-source ]; then FROM_SOURCE=1
else [ -f "$1" ] || die "no such file: $1"; SRC="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; fi

flutter --version 2>/dev/null | head -1 | grep -q '^Flutter 3\.24\.0 ' || die "put Flutter 3.24.0 on PATH"
javac -version 2>&1 | grep -q '^javac 21' || die "put JDK 21 on PATH"
SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}"
BT="$(ls -d "$SDK"/build-tools/*/ 2>/dev/null | sort -V | tail -1)"; BT="${BT%/}"
[ -n "$BT" ] && [ "$(printf '%s\n' 35.0.0 "${BT##*/}" | sort -V | head -1)" = 35.0.0 ] || die "install build-tools 35.0.0+"

STAGE="$(mktemp -d)"; trap 'rm -rf -- "$STAGE"' EXIT
RUSTDIR="$STAGE/rust-build"; STOCK="$RUSTDIR/jniLibs/debug/arm64-v8a/$LIB"; mkdir -p "${STOCK%/*}"
check() { [ "$(sha "$1")" = "$HASH" ] || die "unexpected native library hash in $1"; }

cd "$REPO"
st="$(git submodule status --recursive)"
grep -q '^U' <<<"$st" && die "resolve submodule conflicts first"
if grep -q '^-' <<<"$st"; then
  git -c core.autocrlf=false -c core.eol=lf -c 'url.https://github.com/.insteadOf=git@github.com:' submodule update --init --recursive
fi
# patches/rustpush-*.patch beyond rustpush.patch are our own Rust fixes: they only take effect with --rust-from-source
PATCHES="telephony_plus:telephony-plus.patch rustpush:rustpush.patch rustpush/apple-private-apis:apple-private-apis.patch"
for p in patches/rustpush-*.patch; do [ -f "$p" ] && PATCHES="$PATCHES rustpush:${p#patches/}"; done
for pair in $PATCHES; do
  r="${pair%%:*}"; p="$REPO/patches/${pair#*:}"
  git -C "$r" apply --reverse --check "$p" 2>/dev/null && continue
  git -C "$r" apply --check "$p" || die "cannot apply $p to $r (use a fresh clone)"
  git -C "$r" apply "$p"
done

if [ $FROM_SOURCE = 1 ]; then
  : "${ANDROID_NDK_HOME:?set ANDROID_NDK_HOME}"
  TC="$(ls -d "$ANDROID_NDK_HOME"/toolchains/llvm/prebuilt/*/ | head -1)"; TC="${TC%/}"
  export CC_aarch64_linux_android="$TC/bin/aarch64-linux-android$MIN_API-clang"
  export CXX_aarch64_linux_android="$TC/bin/aarch64-linux-android$MIN_API-clang++"
  export AR_aarch64_linux_android="$TC/bin/llvm-ar"
  export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$CC_aarch64_linux_android"
  # vendored OpenSSL's make calls the GNU-prefixed ranlib, which modern NDKs no longer ship
  mkdir -p "$STAGE/ndk-bin"; ln -s "$TC/bin/llvm-ranlib" "$STAGE/ndk-bin/aarch64-linux-android-ranlib"
  export PATH="$STAGE/ndk-bin:$PATH" RANLIB_aarch64_linux_android="$TC/bin/llvm-ranlib"
  (cd rust && cargo build --locked --release --target aarch64-linux-android --lib)
  "$TC/bin/llvm-strip" --strip-debug -o "$STOCK" "rust/target/aarch64-linux-android/release/$LIB"
  HASH="$(sha "$STOCK")"
  echo "build-alpha: Rust library built from source, sha256 $HASH"
else
  case "$SRC" in
    *.so) cp -- "$SRC" "$STOCK" ;;
    *.xapk) unzip -p "$SRC" config.arm64_v8a.apk > "$STAGE/split.apk"; unzip -p "$STAGE/split.apk" "$ENTRY" > "$STOCK" ;;
    *) unzip -p "$SRC" "$ENTRY" > "$STOCK" ;;
  esac
  check "$STOCK"
fi

[ -f .env ] || : > .env
flutter pub get --enforce-lockfile
flutter build apk --config-only --flavor alpha --debug --target-platform android-arm64 --no-pub
(cd android && ./gradlew --init-script "$REPO/tools/stock-native.init.gradle" \
  "-PopenBubblesStockRustBuildDir=$RUSTDIR" -Ptarget-platform=android-arm64 :app:assembleAlphaDebug)

[ "$("$BT/aapt2" dump packagename "$APK")" = com.bluebubbles.messaging.alpha ] || die "wrong package id"
if unzip -Z1 "$APK" | grep -E '^lib/' | grep -vq '^lib/arm64-v8a/'; then die "unexpected native ABI in APK"; fi
unzip -p "$APK" "$ENTRY" > "$STAGE/packaged.so"; check "$STAGE/packaged.so"
"$BT/apksigner" verify "$APK"
echo "$(sha "$APK")  $APK"
