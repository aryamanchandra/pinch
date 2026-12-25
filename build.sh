#!/bin/bash
# Builds build/Pinch.app. Apple silicon only, as macOS 27 is.
#   ./build.sh           build only
#   ./build.sh install   also copies it to /Applications and reopens it
# Signed with your Apple Development certificate if there is one. Without it, macOS forgets the
# accessibility permission after every build. Set SIGN_IDENTITY to use another.
set -euo pipefail
cd "$(dirname "$0")"
APP="build/Pinch.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target arm64-apple-macosx27.0 *.swift -o "$APP/Contents/MacOS/Pinch"
cp Resources/Info.plist "$APP/Contents/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
if [ -z "${SIGN_IDENTITY:-}" ]; then
  SIGN_IDENTITY=-
  if security find-identity -v -p codesigning | grep -q "Apple Development"; then SIGN_IDENTITY="Apple Development"; fi
fi
SIGN=(--force --options runtime --sign "$SIGN_IDENTITY")
[ "$SIGN_IDENTITY" = - ] || SIGN+=(--timestamp)
codesign "${SIGN[@]}" "$APP"
echo "Built $APP"

if [ "${1:-}" = install ]; then
  pkill -x Pinch && sleep 1 || true
  rm -rf /Applications/Pinch.app
  ditto "$APP" /Applications/Pinch.app
  open /Applications/Pinch.app
  echo "Installed /Applications/Pinch.app"
fi
