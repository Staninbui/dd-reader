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
</dict></plist>
PLIST
# Nudge Finder/Dock to drop a cached blank icon from earlier builds.
touch "$app"
open "$app"
