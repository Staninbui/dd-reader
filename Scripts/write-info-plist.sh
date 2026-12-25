#!/bin/sh
# Writes the app's Info.plist, and beside it Resources/<language>.lproj, which tells macOS the four
# languages of the app and holds the words of its two permission questions.
# Used by run.sh (development) and make-release.sh (release).
# Usage: write-info-plist.sh <path> <version> <build>
set -eu
cat > "$1" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key>
<array><string>en</string><string>zh-Hans</string><string>zh-Hant</string><string>ja</string></array>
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
<key>NSMicrophoneUsageDescription</key><string>Used while you hold to talk to the reading companion. Speech is recognized only on this Mac.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Turns what you say to the reading companion into text, using only offline recognition on this Mac.</string>
<key>CFBundleDocumentTypes</key>
<array><dict>
  <key>CFBundleTypeName</key><string>PDF Document</string>
  <key>CFBundleTypeRole</key><string>Viewer</string>
  <key>LSHandlerRank</key><string>Alternate</string>
  <key>LSItemContentTypes</key><array><string>com.adobe.pdf</string></array>
</dict></array>
</dict></plist>
PLIST

resources="$(dirname "$1")/Resources"
words() {
  mkdir -p "$resources/$1.lproj"
  cat > "$resources/$1.lproj/InfoPlist.strings" <<STRINGS
"NSMicrophoneUsageDescription" = "$2";
"NSSpeechRecognitionUsageDescription" = "$3";
STRINGS
}
words en "Used while you hold to talk to the reading companion. Speech is recognized only on this Mac." \
  "Turns what you say to the reading companion into text, using only offline recognition on this Mac."
words zh-Hans "按住和读书精灵说话时使用麦克风。声音只在这台 Mac 上识别。" \
  "把你对读书精灵说的话转成文字，只用这台 Mac 上的离线识别。"
words zh-Hant "按住和讀書精靈說話時使用麥克風。聲音只在這部 Mac 上辨識。" \
  "把你對讀書精靈說的話轉成文字，只用這部 Mac 上的離線辨識。"
words ja "読書マスコットに押しながら話すときにマイクを使います。音声の認識はこのMacの中だけで行います。" \
  "読書マスコットに話した言葉をテキストにします。このMacのオフライン認識だけを使います。"
