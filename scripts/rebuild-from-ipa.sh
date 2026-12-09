#!/usr/bin/env bash
# Rebuilds spotifyglass.dylib from current tweak/Sources and updates an existing Vitrine IPA in place.
# Avoids full 150MB unpack/repack and skips redundant work for fast CI & local rebuilds.
#
#   scripts/rebuild-from-ipa.sh <existing-vitrine.ipa> [-o out.ipa]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
THEOS="${THEOS:-$HOME/theos}"

IN="${1:?usage: $0 <existing-vitrine.ipa> [-o out.ipa]}"
shift
OUT=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) OUT="$2"; shift 2 ;;
    *) echo "unknown option: $1" >&2; exit 1 ;;
  esac
done
[ -f "$IN" ] || { echo "no such file: $IN" >&2; exit 1; }

need() { command -v "$1" >/dev/null 2>&1 || { echo "missing $1 -> $2" >&2; exit 1; }; }
need gmake "brew install make"
need ldid "brew install ldid"
need dpkg-deb "brew install dpkg"
{ ls -d "$THEOS"/sdks/iPhoneOS*.sdk "$(xcode-select -p 2>/dev/null)"/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS*.sdk 2>/dev/null || true; } \
  | grep -qE 'iPhoneOS(2[6-9]|[3-9][0-9])\.' \
  || { echo "no iPhoneOS 26+ SDK: xcode-select an Xcode 26 or newer, or put the SDK in $THEOS/sdks" >&2; exit 1; }

mkdir -p "$ROOT/out"
MOD_VERSION="$(cat "$ROOT/version.txt" 2>/dev/null || true)"
: "${MOD_VERSION:=0.0.0}"
OUT="${OUT:-$ROOT/out/vitrine-$MOD_VERSION.ipa}"
mkdir -p "$(dirname "$OUT")"

APP_DIR="$(unzip -Z1 "$IN" | grep -oE '^Payload/[^/]+\.app/' | sort -u | head -1)"
[ -n "$APP_DIR" ] || { echo "no Payload/*.app in $IN" >&2; exit 1; }
unzip -Z1 "$IN" "${APP_DIR}Frameworks/spotifyglass.dylib" >/dev/null 2>&1 || {
  echo "no ${APP_DIR}Frameworks/spotifyglass.dylib in $IN (use scripts/pipeline.sh for a raw Spotify IPA)" >&2
  exit 1
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

unzip -q "$IN" "${APP_DIR}Info.plist" -d "$WORK"
SPOTIFY_VERSION="$(plutil -extract CFBundleShortVersionString raw -o - "$WORK/${APP_DIR}Info.plist")"
echo "==> rebuilding Vitrine $MOD_VERSION on Spotify $SPOTIFY_VERSION -> $OUT"

FLAG_LIST="$ROOT/tweak/Sources/Shared/Flags/SGFlagList.m"
if ! head -1 "$FLAG_LIST" 2>/dev/null | grep -qF "from Spotify $SPOTIFY_VERSION."; then
  echo "==> extracting the flag table for Spotify $SPOTIFY_VERSION (about 40 s)"
  "$ROOT/scripts/extract-flags.py" "$IN"
fi

DRIVER=0
if unzip -Z1 "$IN" "${APP_DIR}Frameworks/autoflex.dylib" >/dev/null 2>&1; then
  DRIVER=1
fi

export THEOS
if ! xcrun -sdk iphoneos --find clang >/dev/null 2>&1; then
  export TARGET_CC=clang TARGET_CXX=clang++ TARGET_LD=clang++ \
         TARGET_STRIP=strip TARGET_LIPO=lipo TARGET_CODESIGN_ALLOCATE=codesign_allocate TARGET_LIBTOOL=libtool
fi

JOBS="$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)"
echo "==> building tweak (SG_DRIVER=$DRIVER, -j$JOBS)"
BUILD_LOG="$WORK/build.log"
run_make() {
  if ! env -u MAKELEVEL gmake -C "$ROOT/tweak" "$@" >"$BUILD_LOG" 2>&1; then
    echo "==> gmake $* failed; last 60 lines:" >&2
    tail -n 60 "$BUILD_LOG" >&2 || true
    if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
      LC_ALL=C sed -E $'s/\x1b\\[[0-9;]*[A-Za-z]//g' "$BUILD_LOG" \
        | grep -v 'ld: warning:' \
        | grep -E '(error:|fatal error:|Undefined symbols|referenced from:|ld: |No such file|layers:|^[[:space:]]*_[A-Za-z0-9_$.]+|^[[:space:]]*"_)' \
        | awk '!seen[$0]++' \
        | head -n 10 \
        | while IFS= read -r line; do
            echo "::error::$line"
          done
      if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
        {
          echo "### \`gmake $*\` failed"
          echo '```'
          tail -n 120 "$BUILD_LOG"
          echo '```'
        } >> "$GITHUB_STEP_SUMMARY" || true
      fi
    fi
    return 1
  fi
}
run_make sg-audio
run_make -j"$JOBS" package SG_DRIVER="$DRIVER"
TWEAK_DEB="$(ls -t "$ROOT"/tweak/packages/*.deb | head -1)"
dpkg-deb -x "$TWEAK_DEB" "$WORK/deb"

DYLIB_REL="${APP_DIR}Frameworks/spotifyglass.dylib"
DYLIB="$WORK/$DYLIB_REL"
mkdir -p "$(dirname "$DYLIB")"
NEW_DYLIB="$WORK/deb/Library/MobileSubstrate/DynamicLibraries/spotifyglass.dylib"
[ -f "$NEW_DYLIB" ] || NEW_DYLIB="$ROOT/tweak/.theos/obj/spotifyglass.dylib"
[ -f "$NEW_DYLIB" ] || { echo "failed to locate compiled spotifyglass.dylib" >&2; exit 1; }
cp "$NEW_DYLIB" "$DYLIB"
chmod 0755 "$DYLIB"

install_name_tool -id @rpath/spotifyglass.dylib "$DYLIB" 2>/dev/null || true
install_name_tool -change /Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate \
  @rpath/CydiaSubstrate.framework/CydiaSubstrate "$DYLIB" 2>/dev/null || true
ldid -S "$DYLIB"

OUT_ABS="$(cd "$(dirname "$OUT")" && pwd)/$(basename "$OUT")"
IN_ABS="$(cd "$(dirname "$IN")" && pwd)/$(basename "$IN")"
if [ "$IN_ABS" != "$OUT_ABS" ]; then
  cp -f "$IN_ABS" "$OUT_ABS"
fi

if unzip -Z1 "$OUT_ABS" | grep -q '/SC_Info/'; then
  zip -q -d "$OUT_ABS" '*/SC_Info/*' >/dev/null 2>&1 || true
fi
(cd "$WORK" && zip -q -u "$OUT_ABS" "$DYLIB_REL")
echo "==> done: $OUT"
