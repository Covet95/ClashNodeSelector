#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Clash测速助手"
EXECUTABLE_NAME="ClashNodeSelector"
DIST_DIR="$ROOT_DIR/.build/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
INSTALL_PATH="${HOME}/Applications/$APP_NAME.app"

INSTALL=false
REGEN_ICON=false

for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=true ;;
    --regen-icon) REGEN_ICON=true ;;
    *)
      echo "Unknown option: $arg" >&2
      echo "Usage: $0 [--install] [--regen-icon]" >&2
      exit 1
      ;;
  esac
done

cd "$ROOT_DIR"

if [[ "$REGEN_ICON" == true || ! -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
  echo "==> Generating AppIcon.icns..."
  ICONSET_TMP="$(mktemp -d)/AppIcon.iconset"
  swift "$ROOT_DIR/scripts/generate_icon.swift" "$ICONSET_TMP"
  iconutil -c icns "$ICONSET_TMP" -o "$ROOT_DIR/Resources/AppIcon.icns"
  rm -rf "$(dirname "$ICONSET_TMP")"
fi

echo "==> Building release binary..."
if ! swift build -c release; then
  echo "==> Retrying release build with --disable-sandbox..."
  swift build -c release --disable-sandbox --cache-path /tmp/swiftpm-cache --config-path /tmp/swiftpm-config
fi

BIN_PATH="$ROOT_DIR/.build/release/$EXECUTABLE_NAME"
if [[ ! -x "$BIN_PATH" ]]; then
  BIN_PATH="$(swift build -c release --show-bin-path --disable-sandbox --cache-path /tmp/swiftpm-cache --config-path /tmp/swiftpm-config 2>/dev/null || echo "$ROOT_DIR/.build/release")/$EXECUTABLE_NAME"
fi
if [[ ! -x "$BIN_PATH" ]]; then
  echo "Error: Release binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$EXECUTABLE_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$EXECUTABLE_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

echo "==> Signing bundle (ad-hoc)..."
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --verbose=2 "$APP_BUNDLE"

if [[ "$INSTALL" == true ]]; then
  echo "==> Installing to $INSTALL_PATH..."
  mkdir -p "$(dirname "$INSTALL_PATH")"
  if pgrep -f "$INSTALL_PATH/Contents/MacOS/$EXECUTABLE_NAME" >/dev/null 2>&1; then
    echo "==> Closing existing running $APP_NAME..."
    osascript -e 'tell application id "com.local.clashnodeselector" to quit' >/dev/null 2>&1 || true
    sleep 1
    pkill -TERM -f "$INSTALL_PATH/Contents/MacOS/$EXECUTABLE_NAME" >/dev/null 2>&1 || true
    sleep 0.5
  fi
  rm -rf "$INSTALL_PATH"
  ditto "$APP_BUNDLE" "$INSTALL_PATH"
  touch "$INSTALL_PATH"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$INSTALL_PATH" >/dev/null 2>&1 || true
  echo "==> Installed: $INSTALL_PATH"
else
  echo "==> Packaged: $APP_BUNDLE"
fi
