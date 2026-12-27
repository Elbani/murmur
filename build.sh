#!/bin/bash
# Builds build/Murmur.app. With --install, also copies it to ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"
APP=build/Murmur.app
# Build files go to the temporary folder: they take almost 1 GB.
SCRATCH="${TMPDIR:-/tmp}/murmur-build"
swift build -c release --scratch-path "$SCRATCH" --product Murmur
BIN="$(swift build -c release --scratch-path "$SCRATCH" --show-bin-path)"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/"
cp Icon/AppIcon.icns "$APP/Contents/Resources/"
cp "$BIN/Murmur" "$APP/Contents/MacOS/"
find "$BIN" -maxdepth 1 -name '*.bundle' -exec cp -R {} "$APP/Contents/Resources/" \;
# A stable identity keeps the Microphone and Accessibility permissions across rebuilds.
# Put the name of a code signing certificate in .signing-identity, or set SIGN_IDENTITY.
IDENTITY="${SIGN_IDENTITY:-$(cat .signing-identity 2>/dev/null || echo -)}"
security find-identity -v -p codesigning | grep -qF "\"$IDENTITY\"" || IDENTITY=-
codesign --force --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"
if [[ "${1:-}" == --install ]]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/Murmur.app
  ditto "$APP" ~/Applications/Murmur.app
  echo "Installed ~/Applications/Murmur.app"
fi
