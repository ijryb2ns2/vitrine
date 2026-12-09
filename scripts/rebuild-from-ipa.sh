#!/usr/bin/env bash
# Rebuilds spotifyglass.dylib from current tweak/Sources and updates an existing Vitrine IPA.
# Used when reusing an existing build artifact (e.g. from an earlier GitHub Actions run) so the
# decrypted Spotify binary, Live Activity extension, App Group shim, and plist overlay are kept.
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

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "==> unpacking existing Vitrine IPA: $IN"
unzip -q "$IN" -d "$WORK"
APP="$(ls -d "$WORK"/Payload/*.app | head -1)"
[ -n "$APP" ] || { echo "no Payload/*.app in $IN" >&2; exit 1; }
[ -f "$APP/Frameworks/spotifyglass.dylib" ] || {
  echo "no Frameworks/spotifyglass.dylib in $IN (use scripts/pipeline.sh for a raw Spotify IPA)" >&2
  exit 1
}

SPOTIFY_VERSION="$(plutil -extract CFBundleShortVersionString raw -o - "$APP/Info.plist")"
echo "==> rebuilding Vitrine $MOD_VERSION on Spotify $SPOTIFY_VERSION -> $OUT"

FLAG_LIST="$ROOT/tweak/Sources/Shared/Flags/SGFlagList.m"
if ! head -1 "$FLAG_LIST" 2>/dev/null | grep -qF "from Spotify $SPOTIFY_VERSION."; then
  echo "==> extracting the flag table for Spotify $SPOTIFY_VERSION (about 40 s)"
  "$ROOT/scripts/extract-flags.py" "$IN"
fi

DRIVER=0
[ -f "$APP/Frameworks/autoflex.dylib" ] && DRIVER=1

export THEOS
if ! xcrun -sdk iphoneos --find clang >/dev/null 2>&1; then
  export TARGET_CC=clang TARGET_CXX=clang++ TARGET_LD=clang++ \
         TARGET_STRIP=strip TARGET_LIPO=lipo TARGET_CODESIGN_ALLOCATE=codesign_allocate TARGET_LIBTOOL=libtool
fi

echo "==> building tweak (SG_DRIVER=$DRIVER)"
env -u MAKELEVEL gmake -C "$ROOT/tweak" clean package SG_DRIVER="$DRIVER" >/dev/null
TWEAK_DEB="$(ls -t "$ROOT"/tweak/packages/*.deb | head -1)"
dpkg-deb -x "$TWEAK_DEB" "$WORK/deb"

DYLIB="$APP/Frameworks/spotifyglass.dylib"
NEW_DYLIB="$WORK/deb/Library/MobileSubstrate/DynamicLibraries/spotifyglass.dylib"
[ -f "$NEW_DYLIB" ] || NEW_DYLIB="$ROOT/tweak/.theos/obj/spotifyglass.dylib"
[ -f "$NEW_DYLIB" ] || { echo "failed to locate compiled spotifyglass.dylib" >&2; exit 1; }
cp "$NEW_DYLIB" "$DYLIB"

install_name_tool -id @rpath/spotifyglass.dylib "$DYLIB" 2>/dev/null || true
install_name_tool -change /Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate \
  @rpath/CydiaSubstrate.framework/CydiaSubstrate "$DYLIB" 2>/dev/null || true
ldid -S "$DYLIB"

find "$WORK/Payload" -type d -name SC_Info -prune -exec rm -rf {} +

OUT_ABS="$(cd "$(dirname "$OUT")" && pwd)/$(basename "$OUT")"
rm -f "$OUT_ABS"
(cd "$WORK" && zip -q -r "$OUT_ABS" Payload)
echo "==> done: $OUT"
