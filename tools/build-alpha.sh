#!/usr/bin/env bash
# build-alpha.sh — Linux port of tools/build-alpha.ps1: builds the arm64 alpha APK
# (com.bluebubbles.messaging.alpha) reusing the stock OpenBubbles 1.15.0 Rust library.
# Usage: tools/build-alpha.sh <stock .apk | .xapk | librust_lib_bluebubbles.so>
# Needs Flutter 3.24.0, JDK 21 and an Android SDK (ANDROID_HOME, build-tools >= 35) on PATH.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
LIB=librust_lib_bluebubbles.so
ENTRY="lib/arm64-v8a/$LIB"
HASH=d8e7fc7f7a56d93634b7fe827ae7f2a8be3a39dd29d4a200a81cb7d959c110da
APK="$REPO/build/app/outputs/apk/alpha/debug/app-alpha-debug.apk"
die() { echo "build-alpha: $*" >&2; exit 1; }
[ $# -eq 1 ] && [ -f "$1" ] || die "usage: $0 <stock apk|xapk|$LIB>"
SRC="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
sha() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d" " -f1; }

flutter --version 2>/dev/null | head -1 | grep -q '^Flutter 3\.24\.0 ' || die "put Flutter 3.24.0 on PATH"
javac -version 2>&1 | grep -q '^javac 21' || die "put JDK 21 on PATH"
SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}"
BT="$(ls -d "$SDK"/build-tools/*/ 2>/dev/null | sort -V | tail -1)"; BT="${BT%/}"
[ -n "$BT" ] && [ "$(printf '%s\n' 35.0.0 "${BT##*/}" | sort -V | head -1)" = 35.0.0 ] || die "install build-tools 35.0.0+"

STAGE="$(mktemp -d)"; trap 'rm -rf -- "$STAGE"' EXIT
RUSTDIR="$STAGE/rust-build"; STOCK="$RUSTDIR/jniLibs/debug/arm64-v8a/$LIB"; mkdir -p "${STOCK%/*}"
case "$SRC" in
  *.so) cp -- "$SRC" "$STOCK" ;;
  *.xapk) unzip -p "$SRC" config.arm64_v8a.apk > "$STAGE/split.apk"; unzip -p "$STAGE/split.apk" "$ENTRY" > "$STOCK" ;;
  *) unzip -p "$SRC" "$ENTRY" > "$STOCK" ;;
esac
check() { [ "$(sha "$1")" = "$HASH" ] || die "unexpected native library hash in $1"; }
check "$STOCK"

cd "$REPO"
st="$(git submodule status --recursive)"
grep -q '^U' <<<"$st" && die "resolve submodule conflicts first"
if grep -q '^-' <<<"$st"; then
  git -c core.autocrlf=false -c core.eol=lf -c 'url.https://github.com/.insteadOf=git@github.com:' submodule update --init --recursive
fi
for pair in telephony_plus:telephony-plus.patch rustpush:rustpush.patch rustpush/apple-private-apis:apple-private-apis.patch; do
  r="${pair%%:*}"; p="$REPO/patches/${pair#*:}"
  git -C "$r" apply --reverse --check "$p" 2>/dev/null && continue
  git -C "$r" apply --check "$p" || die "cannot apply $p to $r (use a fresh clone)"
  git -C "$r" apply "$p"
done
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
