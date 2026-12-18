#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
swift build -c "$CONFIG"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
APP="build/SkyAgent.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/SkyAgent" "$APP/Contents/MacOS/SkyAgent"
if [ -d "$BIN_DIR/SkyAgent_SkyAgent.bundle" ]; then
  cp -R "$BIN_DIR/SkyAgent_SkyAgent.bundle" "$APP/Contents/Resources/"
fi
# Also expose the bundled resources at the top of Contents/Resources so
# Bundle.main lookups (and NSImage(named:)) resolve them directly.
cp -R Sources/SkyAgent/Resources/. "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleExecutable</key>
	<string>SkyAgent</string>
	<key>CFBundleIdentifier</key>
	<string>app.skyagent.mac</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>SkyAgent</string>
	<key>CFBundleDisplayName</key>
	<string>SkyAgent</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>0.1.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>LSMinimumSystemVersion</key>
	<string>26.0</string>
	<key>LSApplicationCategoryType</key>
	<string>public.app-category.productivity</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
	<key>NSSupportsAutomaticGraphicsSwitching</key>
	<true/>
	<key>NSMicrophoneUsageDescription</key>
	<string>SkyAgent uses your mic so you can control your Mac with your voice.</string>
	<key>NSScreenCaptureUsageDescription</key>
	<string>SkyAgent looks at your screen to help you use your Mac.</string>
	<key>NSSpeechRecognitionUsageDescription</key>
	<string>SkyAgent listens to your voice so you can talk to it and steer tasks.</string>
	<key>NSHumanReadableCopyright</key>
	<string>SkyAgent — a native Swift macOS agent.</string>
</dict>
</plist>
PLIST

chmod +x "$APP/Contents/MacOS/SkyAgent"
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $APP"
