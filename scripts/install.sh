#!/bin/bash
# Builds Everywhere from source and copies it to /Applications.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build-app.sh
DEST="${DEST:-/Applications}"
if pgrep -xq Everywhere; then
    echo "Everywhere is running. Quit it and run this again." >&2
    exit 1
fi
rm -rf "$DEST/Everywhere.app"
cp -R build/Everywhere.app "$DEST/"
echo "Installed $DEST/Everywhere.app"
