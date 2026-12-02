#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/UsageInfo.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"
VERSION="${USAGEINFO_VERSION:-1.0.0}"

echo "Building UsageInfo v$VERSION (release)..."
cd "$ROOT_DIR"
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
APP_BIN="$BIN_DIR/UsageInfoApp"
CLI_BIN="$BIN_DIR/usageinfo"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$APP_BIN" "$MACOS_DIR/UsageInfo"
chmod +x "$MACOS_DIR/UsageInfo"

# Bundle CLI inside UsageInfo.app/Contents/Resources/usageinfo (for Homebrew cask `binary` stanza) and build/usageinfo
cp "$CLI_BIN" "$RESOURCES_DIR/usageinfo"
chmod +x "$RESOURCES_DIR/usageinfo"
cp "$CLI_BIN" "$BUILD_DIR/usageinfo"
chmod +x "$BUILD_DIR/usageinfo"

# Generate native Retina AppIcon.icns using AppKit + iconutil
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

swift - "$ICONSET_DIR" <<'SWIFT'
import AppKit

let outDir = URL(fileURLWithPath: CommandLine.arguments[1])
let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (name, px) in specs {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { continue }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    let pad = s * 0.055
    let cardRect = NSRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let cr = s * 0.225

    // Dark Liquid Glass squircle base
    let bgPath = NSBezierPath(roundedRect: cardRect, xRadius: cr, yRadius: cr)
    let grad = NSGradient(colors: [
        NSColor(srgbRed: 0.11, green: 0.13, blue: 0.18, alpha: 1.0),
        NSColor(srgbRed: 0.04, green: 0.05, blue: 0.08, alpha: 1.0)
    ])
    grad?.draw(in: bgPath, angle: -45)

    NSColor.white.withAlphaComponent(0.18).setStroke()
    bgPath.lineWidth = max(1.0, s * 0.01)
    bgPath.stroke()

    let center = NSPoint(x: s / 2, y: s / 2)
    let rings: [(r: CGFloat, w: CGFloat, sweep: CGFloat, color: NSColor)] = [
        (s * 0.315, s * 0.072, 275, .systemGreen),
        (s * 0.212, s * 0.064, 230, .systemOrange),
        (s * 0.118, s * 0.058, 250, .systemCyan)
    ]

    for ring in rings {
        let track = NSBezierPath()
        track.lineWidth = ring.w
        track.appendArc(withCenter: center, radius: ring.r, startAngle: 0, endAngle: 360)
        NSColor.white.withAlphaComponent(0.10).setStroke()
        track.stroke()

        let arc = NSBezierPath()
        arc.lineWidth = ring.w
        arc.lineCapStyle = .round
        arc.appendArc(withCenter: center, radius: ring.r, startAngle: 90, endAngle: 90 - ring.sweep, clockwise: true)
        ring.color.setStroke()
        arc.stroke()
    }

    NSGraphicsContext.restoreGraphicsState()
    if let png = rep.representation(using: .png, properties: [:]) {
        try? png.write(to: outDir.appendingPathComponent(name))
    }
}
SWIFT

iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"
rm -rf "$ICONSET_DIR"

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>UsageInfo</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.usageinfo.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>UsageInfo</string>
    <key>CFBundleDisplayName</key>
    <string>UsageInfo</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

# Ad-hoc sign locally so macOS launch checks work cleanly without a paid Apple Developer ID.
codesign --force --deep --sign - "$APP_BUNDLE"

echo "Built bundle: $APP_BUNDLE"
echo "Built CLI:    $BUILD_DIR/usageinfo"
echo ""
echo "To install:"
echo "  cp -rf \"$APP_BUNDLE\" /Applications/"
echo "  xattr -dr com.apple.quarantine /Applications/UsageInfo.app 2>/dev/null || true"
echo "  open /Applications/UsageInfo.app"
