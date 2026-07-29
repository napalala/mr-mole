#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$PROJECT_DIR/.build/release"
APP_DIR="$PROJECT_DIR/Mr. Mole.app"

swift build -c release --package-path "$PROJECT_DIR"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BUILD_DIR/MrMole" "$APP_DIR/Contents/MacOS/MrMole"
cp "$PROJECT_DIR/Resources/MrMoleIcon.png" "$APP_DIR/Contents/Resources/MrMoleIcon.png"

ICONSET_DIR="$PROJECT_DIR/.build/MrMole.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"
sips -z 16 16 "$PROJECT_DIR/Resources/MrMoleIcon.png" --out "$ICONSET_DIR/icon_16x16.png" >/dev/null
sips -z 32 32 "$PROJECT_DIR/Resources/MrMoleIcon.png" --out "$ICONSET_DIR/icon_32x32.png" >/dev/null
sips -z 64 64 "$PROJECT_DIR/Resources/MrMoleIcon.png" --out "$ICONSET_DIR/icon_32x32@2x.png" >/dev/null
sips -z 128 128 "$PROJECT_DIR/Resources/MrMoleIcon.png" --out "$ICONSET_DIR/icon_128x128.png" >/dev/null
sips -z 256 256 "$PROJECT_DIR/Resources/MrMoleIcon.png" --out "$ICONSET_DIR/icon_128x128@2x.png" >/dev/null
sips -z 256 256 "$PROJECT_DIR/Resources/MrMoleIcon.png" --out "$ICONSET_DIR/icon_256x256.png" >/dev/null
sips -z 512 512 "$PROJECT_DIR/Resources/MrMoleIcon.png" --out "$ICONSET_DIR/icon_512x512.png" >/dev/null
iconutil --convert icns --output "$APP_DIR/Contents/Resources/MrMole.icns" "$ICONSET_DIR"

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDisplayName</key>
    <string>Mr. Mole</string>
    <key>CFBundleExecutable</key>
    <string>MrMole</string>
    <key>CFBundleIdentifier</key>
    <string>com.mrmole.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Mr. Mole</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleIconFile</key>
    <string>MrMole.icns</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
</dict>
</plist>
PLIST

echo "Built: $APP_DIR"
