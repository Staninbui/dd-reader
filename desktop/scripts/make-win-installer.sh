#!/bin/sh
# Builds the Windows installer and zip on Linux: electron-builder makes the app folder and the
# zip; makensis (from electron-builder's NSIS bundle) makes a per-user setup.exe.
set -eu
cd "$(dirname "$0")/.."
VERSION=$(node -p "require('./package.json').version")
npm run build
npx electron-builder --win dir zip --x64 --publish never
NSIS=$(ls -d "$HOME"/.cache/electron-builder/nsis-3*/nsis-3* | head -1)
export NSISDIR="$NSIS"
"$NSIS/linux/makensis" -V2 -DVERSION="$VERSION" -DOUTFILE="../release/DD-Reader-$VERSION-win-x64-setup.exe" build/installer.nsi
ls -la release/*win*
