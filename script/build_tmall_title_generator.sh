#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
EXECUTABLE_NAME="TmallTitleGenerator"
DISPLAY_NAME="天猫标题生成"
BUNDLE_ID="com.gd.TmallTitleGenerator"
MIN_SYSTEM_VERSION="14.0"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$DISPLAY_NAME.app"
APP_CONTENTS="$APP_BUNDLE/Contents"
APP_MACOS="$APP_CONTENTS/MacOS"
APP_RESOURCES="$APP_CONTENTS/Resources"
APP_BINARY="$APP_MACOS/$EXECUTABLE_NAME"
INFO_PLIST="$APP_CONTENTS/Info.plist"
SOURCE_ICON="$ROOT_DIR/Resources/TmallTitleGeneratorIcon.png"
OUTPUT_ICON="$ROOT_DIR/Resources/TmallTitleGeneratorIcon.icns"
WORKER_SOURCE="$ROOT_DIR/worker/tmall_title_worker.py"

build_icon() {
  if [ ! -f "$SOURCE_ICON" ]; then
    echo "Missing icon source: $SOURCE_ICON" >&2
    exit 1
  fi

  local temp_dir iconset_dir
  temp_dir="$(mktemp -d "$ROOT_DIR/.build/tmall-title-icon.XXXXXX")"
  iconset_dir="$temp_dir/TmallTitleGeneratorIcon.iconset"
  mkdir -p "$iconset_dir"

  for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$SOURCE_ICON" --out "$iconset_dir/icon_${size}x${size}.png" >/dev/null
    local double_size=$((size * 2))
    sips -z "$double_size" "$double_size" "$SOURCE_ICON" --out "$iconset_dir/icon_${size}x${size}@2x.png" >/dev/null
  done

  iconutil -c icns "$iconset_dir" -o "$OUTPUT_ICON"
  rm -rf "$temp_dir"
}

if [ ! -f "$WORKER_SOURCE" ]; then
  echo "Missing worker: $WORKER_SOURCE" >&2
  exit 1
fi

pkill -x "$EXECUTABLE_NAME" >/dev/null 2>&1 || true
build_icon

swift build --product "$EXECUTABLE_NAME"
BUILD_BINARY="$(swift build --show-bin-path)/$EXECUTABLE_NAME"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_MACOS" "$APP_RESOURCES"
cp "$BUILD_BINARY" "$APP_BINARY"
chmod +x "$APP_BINARY"
cp "$WORKER_SOURCE" "$APP_RESOURCES/tmall_title_worker.py"
chmod +x "$APP_RESOURCES/tmall_title_worker.py"
cp "$OUTPUT_ICON" "$APP_RESOURCES/AppIcon.icns"

cat >"$INFO_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>$EXECUTABLE_NAME</string>
  <key>CFBundleIdentifier</key>
  <string>$BUNDLE_ID</string>
  <key>CFBundleName</key>
  <string>$DISPLAY_NAME</string>
  <key>CFBundleDisplayName</key>
  <string>$DISPLAY_NAME</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon.icns</string>
  <key>CFBundleIconName</key>
  <string>AppIcon</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>LSMinimumSystemVersion</key>
  <string>$MIN_SYSTEM_VERSION</string>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
PLIST

open_app() {
  /usr/bin/open -n "$APP_BUNDLE"
}

case "$MODE" in
  run)
    open_app
    ;;
  --verify|verify)
    open_app
    sleep 1
    pgrep -x "$EXECUTABLE_NAME" >/dev/null
    ;;
  --build-only|build)
    echo "Built app: $APP_BUNDLE"
    ;;
  --logs|logs)
    open_app
    /usr/bin/log stream --info --style compact --predicate "process == \"$EXECUTABLE_NAME\""
    ;;
  *)
    echo "usage: $0 [run|--verify|--build-only|--logs]" >&2
    exit 2
    ;;
esac
