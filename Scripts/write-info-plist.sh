#!/bin/sh
# Writes the app's Info.plist. Used by run.sh (development) and make-release.sh (release).
# Usage: write-info-plist.sh <path> <version> <build>
set -eu
cat > "$1" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>DDReader</string>
<key>CFBundleIdentifier</key><string>local.ddreader.app</string>
<key>CFBundleName</key><string>DD Reader</string>
<key>CFBundleDisplayName</key><string>DD Reader</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$2</string>
<key>CFBundleVersion</key><string>$3</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.education</string>
<key>NSHumanReadableCopyright</key><string>© 2026 Staninbui · MIT License</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSMicrophoneUsageDescription</key><string>按住和读书精灵说话时使用麦克风。声音只在这台 Mac 上识别。</string>
<key>NSSpeechRecognitionUsageDescription</key><string>把你对读书精灵说的话转成文字，只用这台 Mac 上的离线识别。</string>
<key>CFBundleDocumentTypes</key>
<array><dict>
  <key>CFBundleTypeName</key><string>PDF Document</string>
  <key>CFBundleTypeRole</key><string>Viewer</string>
  <key>LSHandlerRank</key><string>Alternate</string>
  <key>LSItemContentTypes</key><array><string>com.adobe.pdf</string></array>
</dict></array>
</dict></plist>
PLIST
