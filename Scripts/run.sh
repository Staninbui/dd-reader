#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
# The offline dictionary is downloaded once. Without a network the app still runs, with the macOS dictionary alone.
python3 Scripts/build-dictionary.py --if-missing || echo "No offline dictionary this time; run Scripts/build-dictionary.py later." >&2
swift build
app=".build/DD Reader.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build --show-bin-path)/DDReader" "$app/Contents/MacOS/DDReader"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
mkdir -p "$app/Contents/Resources/Sample"
cp Resources/Sample/welcome.pdf "$app/Contents/Resources/Sample/welcome.pdf"
mkdir -p "$app/Contents/Resources/Dictionary"
cp Resources/Dictionary/* "$app/Contents/Resources/Dictionary/"
cp Resources/Credits.rtf "$app/Contents/Resources/Credits.rtf"
sh Scripts/write-info-plist.sh "$app/Contents/Info.plist" "$(cat Scripts/VERSION)" "$(git rev-list --count HEAD 2>/dev/null || echo 1)"
# Sign the bundle (ad hoc) so macOS ties the microphone permission to DD Reader's Info.plist.
codesign --force --sign - "$app" >/dev/null 2>&1 || true
# Nudge Finder/Dock to drop a cached blank icon from earlier builds.
touch "$app"
open "$app"
