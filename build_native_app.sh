#!/bin/bash

cd "$(dirname "$0")" || exit 1

APP_NAME="PaperlikeNative"
APP_DIR="$APP_NAME.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "Creating App Bundle Directory Structure..."
mkdir -p "$MACOS_DIR"
mkdir -p "$RESOURCES_DIR"
cp AppIcon.icns "$RESOURCES_DIR/AppIcon.icns" || { echo "Icon copy failed."; exit 1; }

echo "Writing Info.plist..."
cat <<EOF > "$CONTENTS_DIR/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>com.paperlike.native</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleShortVersionString</key>
    <string>0.2</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
EOF

echo "Compiling Swift UI App..."
swiftc PaperlikeCore.swift PaperlikeNativeApp.swift CarbonHotkeyManager.swift -o "$MACOS_DIR/$APP_NAME" || { echo "Build failed."; exit 1; }

echo "Done! The app is located at $APP_DIR"
