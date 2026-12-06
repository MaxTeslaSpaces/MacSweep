#!/bin/bash
# Builds MacSweep.app (Apple Silicon + Intel) into build/, signs it and zips it.
# Signing: uses the identity in $SIGN_IDENTITY (SHA1 of the MacSweep certificate) if set, otherwise ad hoc.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-$(cat VERSION)}"
BUILD="${BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"
APP=build/MacSweep.app

rm -rf build && mkdir -p build
swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/MacSweep"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MacSweep"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" packaging/Info.plist > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# App icon
ICONSET=build/AppIcon.iconset
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s packaging/icon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) packaging/icon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

if [ -n "${SIGN_IDENTITY:-}" ]; then
  codesign --force --deep --options runtime --timestamp=none \
    --sign "$SIGN_IDENTITY" ${SIGN_KEYCHAIN:+--keychain "$SIGN_KEYCHAIN"} \
    --identifier com.maxteslaspaces.macsweep "$APP"
else
  codesign --force --deep --sign - --identifier com.maxteslaspaces.macsweep "$APP"
fi
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -d -r- "$APP" 2>&1 | tail -1

ditto -c -k --keepParent "$APP" build/MacSweep.zip
echo "Built $APP version $VERSION ($BUILD)"
