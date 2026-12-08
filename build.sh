#!/bin/bash

cd "$(dirname "$0")" || exit 1

APP_NAME="Paperlike13KControl"
APP_DISPLAY_NAME="Paperlike13KControl"
APP_VERSION="0.3"   # shown to the user (CFBundleShortVersionString)
APP_BUILD="3"       # increase on every build (CFBundleVersion)
MIN_MACOS="13.0"    # oldest macOS the app is built to run on
ARCH="${ARCH:-$(uname -m)}"   # arm64 or x86_64; this Mac's by default, set ARCH=... to cross-build
APP_DIR="$APP_DISPLAY_NAME.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "Creating App Bundle Directory Structure..."
mkdir -p "$MACOS_DIR"
mkdir -p "$RESOURCES_DIR"
cp src/Resources/AppIcon.icns "$RESOURCES_DIR/AppIcon.icns" || { echo "Icon copy failed."; exit 1; }

# Every src/Resources/<code>.lproj folder is a language. "en" is the source language and has no folder,
# but it is always listed.
LOCALIZATIONS_XML="        <string>en</string>"
for lproj in src/Resources/*.lproj; do
    cp -R "$lproj" "$RESOURCES_DIR/" || { echo "Localization copy failed: $lproj"; exit 1; }
    code=$(basename "$lproj" .lproj)
    LOCALIZATIONS_XML+=$'\n'"        <string>$code</string>"
done

echo "Writing Info.plist..."
cat <<EOF > "$CONTENTS_DIR/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>com.paperlike.control</string>
    <key>CFBundleName</key>
    <string>$APP_DISPLAY_NAME</string>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
$LOCALIZATIONS_XML
    </array>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleShortVersionString</key>
    <string>$APP_VERSION</string>
    <key>CFBundleVersion</key>
    <string>$APP_BUILD</string>
    <key>LSMinimumSystemVersion</key>
    <string>$MIN_MACOS</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
EOF

echo "Checking translations..."
python3 tools/check_strings.py || echo "Warning: some strings have no translation (run tools/check_strings.py --add to add them)."

echo "Compiling Swift UI App for $ARCH..."
# -target also sets the oldest macOS the binary runs on (the default is the macOS of this Mac).
swiftc src/Localization.swift src/PaperlikeCore.swift src/PaperlikeControlApp.swift src/CarbonHotkeyManager.swift \
    -target "$ARCH-apple-macos$MIN_MACOS" -o "$MACOS_DIR/$APP_NAME" || { echo "Build failed."; exit 1; }

echo "Done! The app is located at $APP_DIR"
