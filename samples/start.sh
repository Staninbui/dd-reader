#!/bin/sh
# 用法：sh start.sh            第一次：放好 1.0.1 格式的旧数据，再启动测试版
#       sh start.sh again      重新启动，保留上次的数据
#       sh start.sh stop       只关掉这个测试版
#       sh start.sh cleanup    关掉并删掉测试版自己的设置
# 测试版用自己的程序标识和 /tmp 里的数据，不碰已安装的 DD Reader 和它的数据、设置、钥匙串。
set -eu
ID=local.ddreader.library-test
ROOT=/tmp/ddr-library
HERE="$ROOT/samples"; SRC="$ROOT/src"; DATA="$ROOT/data"; PID="$ROOT/app.pid"
stop() { if [ -f "$PID" ]; then kill "$(cat "$PID")" 2>/dev/null || true; rm -f "$PID"; sleep 2; fi; }
case "${1:-first}" in
  stop) stop; exit 0;;
  cleanup) stop; defaults delete $ID 2>/dev/null || true; exit 0;;
  first)
    stop
    if [ -d "$DATA" ]; then mv "$DATA" "$DATA-$(date +%H%M%S)"; fi
    mkdir -p "$DATA"
    cp "$HERE/data/reading-history.json" "$HERE/data/notes.json" "$DATA/"
    # 带上一份现有工具栏排法的副本，用来检查旧工具栏会不会补上「书库」。只读原来的设置。
    defaults delete $ID 2>/dev/null || true
    old=$(defaults export local.ddreader.app - 2>/dev/null | plutil -extract "NSToolbar Configuration DDReaderMain" xml1 -o - - 2>/dev/null || true)
    case "$old" in *"<dict>"*) defaults write $ID "NSToolbar Configuration DDReaderMain" "$old" || echo "工具栏副本没放进去，按默认工具栏测";; *) echo "现有设置里没有自定义工具栏";; esac;;
  again) stop;;
esac
cd "$SRC"
app="$ROOT/书库测试.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Sample"
cp "$(swift build --show-bin-path)/DDReader" "$app/Contents/MacOS/DDReader"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp Resources/Sample/welcome.pdf "$app/Contents/Resources/Sample/"
sh Scripts/write-info-plist.sh "$app/Contents/Info.plist" "$(cat Scripts/VERSION)" 1
plutil -replace CFBundleIdentifier -string $ID "$app/Contents/Info.plist"
plutil -replace CFBundleName -string "书库测试" "$app/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string "书库测试" "$app/Contents/Info.plist"
plutil -remove CFBundleDocumentTypes "$app/Contents/Info.plist"
codesign --force --sign - "$app"
DDREADER_HISTORY_PATH="$DATA/reading-history.json" DDREADER_NOTES_PATH="$DATA/notes.json" \
DDREADER_LIBRARY_PATH="$DATA/library.json" DDREADER_COVERS_PATH="$DATA/covers" \
DDREADER_VOCABULARY_PATH="$DATA/vocabulary.json" DDREADER_NOTION_QUEUE_PATH="$DATA/notion-queue.json" \
DDREADER_NOTION_CONFIG_PATH="$DATA/notion.json" DDREADER_AI_CONFIG_PATH="$DATA/ai.json" \
DDREADER_ANKI_CONFIG_PATH="$DATA/anki.json" DDREADER_OBSIDIAN_CONFIG_PATH="$DATA/obsidian.json" \
DDREADER_ONLINE_ACCESS_PATH="$DATA/online.json" DDREADER_LOOKUP_GESTURES_PATH="$DATA/gestures.json" \
DDREADER_TRANSLATION_LANGUAGES_PATH="$DATA/languages.json" DDREADER_COMPANION_VOICES_PATH="$DATA/voices.json" \
DDREADER_KEYCHAIN_SERVICE=$ID DDREADER_AI_KEYCHAIN_SERVICE=$ID DDREADER_SKIP_QUICK_START=1 \
nohup "$app/Contents/MacOS/DDReader" >"$ROOT/app.log" 2>&1 &
echo $! > "$PID"
echo "已启动，进程 $(cat "$PID")，数据在 $DATA"
