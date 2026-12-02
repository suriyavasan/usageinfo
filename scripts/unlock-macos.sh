#!/bin/bash
# Clears macOS Gatekeeper quarantine for unsigned / ad-hoc signed UsageInfo builds.
set -euo pipefail

APP_PATH="${1:-/Applications/UsageInfo.app}"

if [ ! -d "$APP_PATH" ]; then
  echo "❌ UsageInfo.app not found at: $APP_PATH"
  echo "Drag UsageInfo.app into /Applications first, or pass its path:"
  echo "  ./scripts/unlock-macos.sh /path/to/UsageInfo.app"
  exit 1
fi

echo "🔓 Removing macOS quarantine attribute from $APP_PATH..."
xattr -dr com.apple.quarantine "$APP_PATH" 2>/dev/null || xattr -cr "$APP_PATH"
codesign --force --deep --sign - "$APP_PATH" 2>/dev/null || true

echo "✅ Done! Launching UsageInfo..."
open "$APP_PATH"
