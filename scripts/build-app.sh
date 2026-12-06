#!/bin/bash
# Builds build/Everywhere.app (universal: Apple silicon + Intel).
#
#   scripts/build-app.sh            release build, ad-hoc signed
#   CONFIG=debug scripts/build-app.sh
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" scripts/build-app.sh
#   ARCHS="arm64" scripts/build-app.sh   build one architecture only
#
# Needs only the Xcode Command Line Tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
ARCHS="${ARCHS:-arm64 x86_64}"
BUNDLE_ID="${BUNDLE_ID:-app.everywhere.Everywhere}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
VERSION="$(tr -d '[:space:]' < VERSION)"
BUILD="${BUILD:-1}"
APP="build/Everywhere.app"

binaries=()
for arch in $ARCHS; do
    swift build -c "$CONFIG" --triple "$arch-apple-macosx13.0" --scratch-path ".build/$arch"
    binaries+=(".build/$arch/$arch-apple-macosx/$CONFIG/Everywhere")
done

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "${binaries[@]}" -output "$APP/Contents/MacOS/Everywhere"
if [ "$CONFIG" = release ]; then strip -x "$APP/Contents/MacOS/Everywhere"; fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
sed -e "s/__BUNDLE_ID__/$BUNDLE_ID/" -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" \
    Resources/Info.plist > "$APP/Contents/Info.plist"

# Hardened runtime, no entitlements: the app asks for nothing beyond file access.
codesign --force --options runtime --timestamp=none --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP ($VERSION, $(lipo -archs "$APP/Contents/MacOS/Everywhere"))"
