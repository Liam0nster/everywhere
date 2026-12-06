#!/bin/bash
# Packages build/Everywhere.app into build/Everywhere-<version>.dmg
# with the usual drag-to-Applications layout.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="$(tr -d '[:space:]' < VERSION)"
APP="build/Everywhere.app"
DMG="build/Everywhere-$VERSION.dmg"
[ -d "$APP" ] || scripts/build-app.sh

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
cp -R "$APP" "$stage/"
ln -s /Applications "$stage/Applications"
rm -f "$DMG"
hdiutil create -volname "Everywhere" -srcfolder "$stage" -fs HFS+ -format UDZO -ov "$DMG" > /dev/null
echo "Built $DMG"
shasum -a 256 "$DMG"
