#!/bin/bash
# One-line installer for UsageInfo (macOS 14+ Apple Silicon)
# Usage: curl -fsSL https://raw.githubusercontent.com/suriyavasan/usageinfo/main/scripts/install.sh | bash
set -euo pipefail

REPO="suriyavasan/usageinfo"
APP_DEST="/Applications/UsageInfo.app"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "⬇️  Fetching latest UsageInfo release from GitHub ($REPO)..."
ZIP_URL="$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" \
  | grep -Eo 'https://github.com/[^"]+UsageInfo-[^"]+-arm64\.zip' \
  | head -n 1)"

if [ -z "$ZIP_URL" ]; then
  echo "❌ Could not find latest release zip URL."
  exit 1
fi

curl -fL "$ZIP_URL" -o "$TMP_DIR/UsageInfo.zip"
ditto -x -k "$TMP_DIR/UsageInfo.zip" "$TMP_DIR"

pkill -9 -x UsageInfo 2>/dev/null || true
rm -rf "$APP_DEST"
cp -R "$TMP_DIR/UsageInfo.app" "$APP_DEST"

echo "🔓 Clearing macOS Gatekeeper quarantine (unsigned open-source build)..."
xattr -dr com.apple.quarantine "$APP_DEST" 2>/dev/null || xattr -cr "$APP_DEST"

# Symlink CLI if /opt/homebrew/bin or /usr/local/bin is writable
for BIN_DIR in /opt/homebrew/bin /usr/local/bin; do
  if [ -d "$BIN_DIR" ] && [ -w "$BIN_DIR" ]; then
    ln -sf "$APP_DEST/Contents/Resources/usageinfo" "$BIN_DIR/usageinfo"
    echo "🔗 Linked CLI: $BIN_DIR/usageinfo"
    break
  fi
done

echo "🚀 Launching UsageInfo..."
open "$APP_DEST"
echo "✅ UsageInfo installed at $APP_DEST!"
