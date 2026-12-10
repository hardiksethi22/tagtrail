#!/bin/bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$ROOT"

ARCH="$(uname -m)"
APP="$ROOT/dist/TagTrail-$ARCH/TagTrail.app"
if [[ ! -d "$APP" ]]; then
    echo "error: packaged app not found at $APP; run make package first." >&2
    exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
PREFIX="TagTrail-${VERSION}-macos-${ARCH}"
OUT_DIR="$ROOT/dist"
ZIP_PATH="$OUT_DIR/${PREFIX}.zip"
DMG_PATH="$OUT_DIR/${PREFIX}.dmg"
STAGE_DIR="$ROOT/.build/dmg-stage-$ARCH"

rm -f "$ZIP_PATH" "$DMG_PATH" "$OUT_DIR/SHA256SUMS.txt"
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"

ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP_PATH"

cp -R "$APP" "$STAGE_DIR/TagTrail.app"
ln -s /Applications "$STAGE_DIR/Applications"
hdiutil create \
    -volname "TagTrail $VERSION" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH" >/dev/null
rm -rf "$STAGE_DIR"

(
    cd "$OUT_DIR"
    shasum -a 256 "${PREFIX}.dmg" "${PREFIX}.zip" > SHA256SUMS.txt
)

echo "Built release assets:"
echo "  $DMG_PATH"
echo "  $ZIP_PATH"
echo "  $OUT_DIR/SHA256SUMS.txt"
