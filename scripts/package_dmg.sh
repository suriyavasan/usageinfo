#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${USAGEINFO_VERSION:-1.0.0}"

USAGEINFO_VERSION="$VERSION" "$ROOT_DIR/scripts/build.sh"

DMG_PATH="$ROOT_DIR/build/UsageInfo-${VERSION}-arm64.dmg"
ZIP_PATH="$ROOT_DIR/build/UsageInfo-${VERSION}-arm64.zip"
SUMS_PATH="$ROOT_DIR/build/SHA256SUMS.txt"
STAGE_DIR="$ROOT_DIR/build/dmg-stage"

rm -rf "$STAGE_DIR" "$DMG_PATH" "$ZIP_PATH" "$SUMS_PATH"
mkdir -p "$STAGE_DIR"
cp -R "$ROOT_DIR/build/UsageInfo.app" "$STAGE_DIR/"
cp "$ROOT_DIR/scripts/unlock-macos.sh" "$STAGE_DIR/Unlock Gatekeeper (Run Once).command"
chmod +x "$STAGE_DIR/Unlock Gatekeeper (Run Once).command"
ln -s /Applications "$STAGE_DIR/Applications"

hdiutil create -volname "UsageInfo" -srcfolder "$STAGE_DIR" -ov -format UDZO "$DMG_PATH"
rm -rf "$STAGE_DIR"

ditto -c -k --sequesterRsrc --keepParent "$ROOT_DIR/build/UsageInfo.app" "$ZIP_PATH"

(
  cd "$ROOT_DIR/build"
  shasum -a 256 "$(basename "$DMG_PATH")" "$(basename "$ZIP_PATH")" > "$SUMS_PATH"
)

echo "Created DMG:  $DMG_PATH"
echo "Created ZIP:  $ZIP_PATH"
cat "$SUMS_PATH"
