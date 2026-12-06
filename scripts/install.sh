#!/bin/bash
# One line installer for MacSweep. Downloads the latest release into /Applications and opens it.
set -euo pipefail
URL="https://github.com/MaxTeslaSpaces/MacSweep/releases/latest/download/MacSweep.zip"
TMP="$(mktemp -d)"
echo "Downloading MacSweep..."
curl -fsSL "$URL" -o "$TMP/MacSweep.zip"
ditto -x -k "$TMP/MacSweep.zip" "$TMP"
osascript -e 'quit app "MacSweep"' 2>/dev/null || true
rm -rf /Applications/MacSweep.app
mv "$TMP/MacSweep.app" /Applications/
xattr -dr com.apple.quarantine /Applications/MacSweep.app 2>/dev/null || true
rm -rf "$TMP"
echo "MacSweep is installed in Applications. Opening it now."
open /Applications/MacSweep.app
