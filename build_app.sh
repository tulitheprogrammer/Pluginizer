#!/bin/bash
# Build Pluginizer (release) and install it to /Applications.
#
# The app finds its scanner by looking beside its own executable, so both binaries
# must live in Contents/MacOS/. Ad-hoc signing is used because this is an unsigned
# local build; it is enough for the app to launch on the machine that built it.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP="${PLUGINIZER_APP_PATH:-/Applications/Pluginizer.app}"
BIN="$ROOT/.build/release"
VERSION="${PLUGINIZER_VERSION:-1.0.0}"

echo "==> Building release"
swift build -c release --package-path "$ROOT"

echo "==> Staging bundle"
STAGE="$(mktemp -d)/Pluginizer.app"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp "$BIN/PluginizerApp"       "$STAGE/Contents/MacOS/PluginizerApp"
cp "$BIN/PluginScannerEngine" "$STAGE/Contents/MacOS/PluginScannerEngine"
chmod +x "$STAGE/Contents/MacOS/"*

cat > "$STAGE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Pluginizer</string>
    <key>CFBundleDisplayName</key><string>Pluginizer</string>
    <key>CFBundleIdentifier</key><string>com.pluginizer.app</string>
    <key>CFBundleExecutable</key><string>PluginizerApp</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
</dict>
</plist>
PLIST

echo "==> Installing to $APP"
rm -rf "$APP"
cp -R "$STAGE" "$APP"
rm -rf "$(dirname "$STAGE")"

echo "==> Signing (ad-hoc)"
codesign --force --deep --sign - "$APP"
codesign --verify --verbose=2 "$APP"

echo "==> Installed: $APP (version $VERSION)"
