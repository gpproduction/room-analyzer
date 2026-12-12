#!/bin/zsh
# Builds "Room Analyzer.app" (release) next to this script.
set -e
cd "$(dirname "$0")"
MODE=${1:-release}
# The release workflow sets these from the tag (v1.2.0 → 1.2.0) and run number.
VERSION=${VERSION:-1.0.0}
BUILD=${BUILD:-1}
swift build -c $MODE
BIN="$(swift build -c $MODE --show-bin-path)/RoomAnalyzer"
APP="Room Analyzer.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/RoomAnalyzer"
cp Resources/Figtree-VariableFont_wght.ttf "$APP/Contents/Resources/"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Room Analyzer</string>
  <key>CFBundleDisplayName</key><string>Room Analyzer</string>
  <key>CFBundleIdentifier</key><string>com.gpproduction.roomanalyzer</string>
  <key>CFBundleExecutable</key><string>RoomAnalyzer</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSMicrophoneUsageDescription</key><string>Room Analyzer measures the sound level and spectrum in the room from the measurement mic on your audio interface.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Room Analyzer sends the room's sound level to Backstage on your network.</string>
</dict>
</plist>
PLIST
codesign --force --deep --sign - "$APP"
# Tell Finder and the Dock the bundle changed, so they drop the icon they remembered.
touch "$APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" 2>/dev/null || true
echo "Built $(pwd)/$APP"
