#!/bin/sh
# Builds DD Reader for other people: one app for Apple silicon and Intel Macs, ad-hoc signed,
# packed as a .dmg (drag to Applications) and a .zip, in .build/release-dist/.
#
#   sh Scripts/make-release.sh            # version from Scripts/VERSION
#   sh Scripts/make-release.sh 1.0.1      # another version
#
# The app is not notarized (that needs a paid Apple Developer account), so on first launch
# macOS asks the reader to allow it in System Settings › Privacy & Security.
set -eu
cd "$(dirname "$0")/.."
VERSION="${1:-$(cat Scripts/VERSION)}"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
OUT=".build/release-dist"
APP="$OUT/DD Reader.app"

# A release always has the offline dictionary (ECDICT, downloaded once and checked).
python3 Scripts/build-dictionary.py --if-missing

if swift build -c release --arch arm64 --arch x86_64 >/dev/null 2>&1; then
  BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/DDReader"
  ARCHS="Apple 芯片和 Intel"
else
  echo "Universal build needs Xcode; building for this Mac's chip only." >&2
  swift build -c release
  BIN="$(swift build -c release --show-bin-path)/DDReader"
  ARCHS="$(uname -m)"
fi

rm -rf "$OUT"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Sample" "$APP/Contents/Resources/Dictionary"
cp "$BIN" "$APP/Contents/MacOS/DDReader"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/Sample/welcome.pdf "$APP/Contents/Resources/Sample/welcome.pdf"
cp Resources/Dictionary/ecdict.tsv Resources/Dictionary/ECDICT-LICENSE.txt "$APP/Contents/Resources/Dictionary/"
cp Resources/Credits.rtf "$APP/Contents/Resources/Credits.rtf"
sh Scripts/write-info-plist.sh "$APP/Contents/Info.plist" "$VERSION" "$BUILD"
codesign --force --deep --sign - "$APP"
codesign --verify --strict "$APP"

ditto -c -k --keepParent "$APP" "$OUT/DD-Reader-$VERSION-mac.zip"

STAGE="$OUT/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "DD Reader $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$OUT/DD-Reader-$VERSION-mac.dmg"
rm -rf "$STAGE"

echo "DD Reader $VERSION ($ARCHS):"
ls -lh "$OUT"/*.dmg "$OUT"/*.zip
lipo -archs "$APP/Contents/MacOS/DDReader"
