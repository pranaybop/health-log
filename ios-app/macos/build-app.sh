#!/usr/bin/env bash
set -euo pipefail

# Builds a native macOS Log.app bundle (and optional .zip) from ios-app/macos.
# Usage:
#   ./build-app.sh [--debug] [--out <dir>] [--zip <path>] [--build-number <n>]

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CONFIG="release"
OUT_DIR="$SCRIPT_DIR/dist"
ZIP_PATH=""
BUILD_NUMBER=""

while [ $# -gt 0 ]; do
  case "$1" in
    --debug) CONFIG="debug"; shift ;;
    --out) OUT_DIR="$2"; shift 2 ;;
    --zip) ZIP_PATH="$2"; shift 2 ;;
    --build-number) BUILD_NUMBER="$2"; shift 2 ;;
    *) echo "Unknown flag: $1" >&2; exit 1 ;;
  esac
done

echo "Building LogMac ($CONFIG)…"
cd "$SCRIPT_DIR"
swift build -c "$CONFIG" --product LogMac
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
BIN_PATH="$BIN_DIR/LogMac"
[ -x "$BIN_PATH" ] || { echo "Expected executable at $BIN_PATH" >&2; exit 1; }

APP_DIR="$OUT_DIR/Log.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/Log"
cp "$SCRIPT_DIR/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"

if [ -n "$BUILD_NUMBER" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP_DIR/Contents/Info.plist"
fi

GIT_SHA="$(git -C "$REPO_ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)"
/usr/libexec/PlistBuddy -c "Delete :LogGitCommit" "$APP_DIR/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :LogGitCommit string $GIT_SHA" "$APP_DIR/Contents/Info.plist"

# Generate AppIcon.icns from the shared 1024x1024 iOS app icon if present.
ICON_SRC="$REPO_ROOT/ios-app/ios/App/App/Assets.xcassets/AppIcon.appiconset/AppIcon-512@2x.png"
if [ -f "$ICON_SRC" ]; then
  ICONSET_TMP="$(mktemp -d)/AppIcon.iconset"
  mkdir -p "$ICONSET_TMP"
  for sz in 16 32 128 256 512; do
    sips -z "$sz" "$sz" "$ICON_SRC" --out "$ICONSET_TMP/icon_${sz}x${sz}.png" >/dev/null
    sz2=$((sz * 2))
    sips -z "$sz2" "$sz2" "$ICON_SRC" --out "$ICONSET_TMP/icon_${sz}x${sz}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET_TMP" -o "$APP_DIR/Contents/Resources/AppIcon.icns"
  rm -rf "$(dirname "$ICONSET_TMP")"
fi

if [ "$CONFIG" = "debug" ] && [ -f "$REPO_ROOT/ios-app/ios/screenshots/demo.json" ]; then
  cp "$REPO_ROOT/ios-app/ios/screenshots/demo.json" "$APP_DIR/Contents/Resources/demo.json"
fi

codesign --force --deep --sign "${CODESIGN_IDENTITY:--}" "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
echo "Built and signed: $APP_DIR"

if [ -n "$ZIP_PATH" ]; then
  mkdir -p "$(dirname "$ZIP_PATH")"
  rm -f "$ZIP_PATH"
  ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ZIP_PATH"
  echo "Packaged: $ZIP_PATH"
fi
