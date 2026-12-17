#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
swift build
app=".build/DD Reader.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build --show-bin-path)/DDReader" "$app/Contents/MacOS/DDReader"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>DDReader</string>
<key>CFBundleIdentifier</key><string>local.ddreader.app</string>
<key>CFBundleName</key><string>DD Reader</string>
<key>CFBundleDisplayName</key><string>DD Reader</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.3.0</string>
<key>CFBundleVersion</key><string>3</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSMicrophoneUsageDescription</key><string>按住和读书精灵说话时使用麦克风。声音只在这台 Mac 上识别。</string>
<key>NSSpeechRecognitionUsageDescription</key><string>把你对读书精灵说的话转成文字，只用这台 Mac 上的离线识别。</string>
</dict></plist>
PLIST
# Sign the bundle (ad hoc) so macOS ties the microphone permission to DD Reader's Info.plist.
codesign --force --sign - "$app" >/dev/null 2>&1 || true
# Nudge Finder/Dock to drop a cached blank icon from earlier builds.
touch "$app"
open "$app"
