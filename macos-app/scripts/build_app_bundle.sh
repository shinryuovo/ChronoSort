#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
EXEC_NAME="PhotosSortFix"
BUNDLE_NAME="ChronoSort"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/${BUNDLE_NAME}.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"

echo "[1/4] Building release binary with SwiftPM..."
cd "$ROOT_DIR"
SWIFT_FLAGS=(${=SWIFT_BUILD_FLAGS:-})
swift build -c release \
  -Xswiftc -file-prefix-map -Xswiftc "$ROOT_DIR=." \
  "${SWIFT_FLAGS[@]}"

BIN_PATH="$(swift build -c release "${SWIFT_FLAGS[@]}" --show-bin-path)/${EXEC_NAME}"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: built binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "[2/4] Ensuring AppIcon.icns exists..."
if [[ ! -f "$ROOT_DIR/Assets/AppIcon.icns" ]]; then
  mkdir -p "$ROOT_DIR/Assets"
  swift "$ROOT_DIR/scripts/generate_icon.swift" "$ROOT_DIR/Assets/AppIcon_1024.png" "$ROOT_DIR/Assets/AppIcon.icns"
fi

echo "[3/4] Assembling ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE" "$BUILD_DIR/PhotosSortFix.app"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/$EXEC_NAME"
strip -x "$MACOS_DIR/$EXEC_NAME" || true
chmod +x "$MACOS_DIR/$EXEC_NAME"
cp "$ROOT_DIR/Assets/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleExecutable</key>
  <string>PhotosSortFix</string>
  <key>CFBundleIdentifier</key>
  <string>com.opensource.chronosort</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>归序</string>
  <key>CFBundleDisplayName</key>
  <string>归序</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.2.0</string>
  <key>CFBundleVersion</key>
  <string>2</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSPhotoLibraryUsageDescription</key>
  <string>「归序」需要访问你的照片图库，通过系统官方接口短暂切换并立刻还原收藏红心，从而触发 iCloud 同步新的添加日期。</string>
  <key>NSPhotoLibraryAddUsageDescription</key>
  <string>「归序」只在本机切换并还原收藏状态，不会删除或上传你的照片。</string>
</dict>
</plist>
PLIST

echo "[4/4] Applying local ad-hoc code signature..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "Done! App bundle ready at:"
echo "  $APP_BUNDLE"
