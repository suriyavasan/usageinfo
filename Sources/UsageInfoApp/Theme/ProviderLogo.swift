import AppKit
import SwiftUI
import UsageInfoCore

/// Crisp vector provider & model logos rendered identically in both the macOS Status Bar (`NSImage`) and SwiftUI views.
enum ProviderLogoDrawer {
    static func draw(source: StatusBarSource, in rect: NSRect, color: NSColor) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }

        switch source {
        case .claude:
            drawClaudeStarburst(in: rect, color: color)

        case .antigravityGemini:
            // Antigravity arched delta wing + subtle Gemini 4-point star badge
            let mainRect = NSRect(x: rect.minX, y: rect.minY, width: rect.width * 0.86, height: rect.height * 0.88)
            drawAntigravityWing(in: mainRect, color: color)
            let badgeRect = NSRect(
                x: rect.maxX - rect.width * 0.36,
                y: rect.maxY - rect.height * 0.36,
                width: rect.width * 0.36,
                height: rect.height * 0.36
            )
            drawGeminiSparkle(in: badgeRect, color: color)

        case .antigravityClaude:
            // Antigravity arched delta wing + mini Claude starburst badge
            let mainRect = NSRect(x: rect.minX, y: rect.minY, width: rect.width * 0.84, height: rect.height * 0.86)
            drawAntigravityWing(in: mainRect, color: color)
            let badgeRect = NSRect(
                x: rect.maxX - rect.width * 0.38,
                y: rect.maxY - rect.height * 0.38,
                width: rect.width * 0.38,
                height: rect.height * 0.38
            )
            drawClaudeStarburst(in: badgeRect, color: color, rays: 8)

        case .cursor:
            drawCursorCube(in: rect, color: color)

        case .openai:
            drawOpenAIBlossom(in: rect, color: color)

        case .geminiCLI:
            drawGeminiSparkle(in: rect, color: color)

        default:
            drawGenericRingDot(in: rect, color: color)
        }
    }

    /// 12-spoke Claude sunburst icon.
    private static func drawClaudeStarburst(in rect: NSRect, color: NSColor, rays: Int = 12) {
        let cx = rect.midX
        let cy = rect.midY
        let r = min(rect.width, rect.height) * 0.46
        let inner = r * 0.24

        let path = NSBezierPath()
        path.lineCapStyle = .round
        path.lineWidth = max(1.15, min(rect.width, rect.height) * 0.105)

        for i in 0..<rays {
            let angle = (CGFloat(i) / CGFloat(rays)) * (.pi * 2.0) + (.pi / 12.0)
            let outerLen = (i % 2 == 0) ? r : (r * 0.84)
            let p1 = NSPoint(x: cx + cos(angle) * inner, y: cy + sin(angle) * inner)
            let p2 = NSPoint(x: cx + cos(angle) * outerLen, y: cy + sin(angle) * outerLen)
            path.move(to: p1)
            path.line(to: p2)
        }
        color.setStroke()
        path.stroke()

        let coreR = r * 0.20
        let core = NSBezierPath(ovalIn: NSRect(x: cx - coreR, y: cy - coreR, width: coreR * 2, height: coreR * 2))
        color.setFill()
        core.fill()
    }

    /// Antigravity arched `A`-wing chevron mark.
    private static func drawAntigravityWing(in rect: NSRect, color: NSColor) {
        let w = rect.width
        let h = rect.height
        let ox = rect.minX
        let oy = rect.minY

        // Note: AppKit flipped=false -> y=0 is bottom, y=h is top
        let path = NSBezierPath()
        path.move(to: NSPoint(x: ox + w * 0.50, y: oy + h * 0.94)) // apex
        path.curve(
            to: NSPoint(x: ox + w * 0.90, y: oy + h * 0.10),
            controlPoint1: NSPoint(x: ox + w * 0.66, y: oy + h * 0.62),
            controlPoint2: NSPoint(x: ox + w * 0.78, y: oy + h * 0.30)
        )
        path.line(to: NSPoint(x: ox + w * 0.72, y: oy + h * 0.10))
        // Smooth inner arch cutout
        path.curve(
            to: NSPoint(x: ox + w * 0.28, y: oy + h * 0.10),
            controlPoint1: NSPoint(x: ox + w * 0.61, y: oy + h * 0.52),
            controlPoint2: NSPoint(x: ox + w * 0.39, y: oy + h * 0.52)
        )
        path.line(to: NSPoint(x: ox + w * 0.10, y: oy + h * 0.10))
        path.curve(
            to: NSPoint(x: ox + w * 0.50, y: oy + h * 0.94),
            controlPoint1: NSPoint(x: ox + w * 0.22, y: oy + h * 0.30),
            controlPoint2: NSPoint(x: ox + w * 0.34, y: oy + h * 0.62)
        )
        path.close()
        color.setFill()
        path.fill()
    }

    /// 4-point concave Gemini sparkle star.
    private static func drawGeminiSparkle(in rect: NSRect, color: NSColor) {
        let cx = rect.midX
        let cy = rect.midY
        let rx = rect.width * 0.48
        let ry = rect.height * 0.48
        let c = min(rx, ry) * 0.20

        let path = NSBezierPath()
        path.move(to: NSPoint(x: cx, y: cy + ry))
        path.curve(to: NSPoint(x: cx + rx, y: cy), controlPoint1: NSPoint(x: cx + c, y: cy + c), controlPoint2: NSPoint(x: cx + c, y: cy + c))
        path.curve(to: NSPoint(x: cx, y: cy - ry), controlPoint1: NSPoint(x: cx + c, y: cy - c), controlPoint2: NSPoint(x: cx + c, y: cy - c))
        path.curve(to: NSPoint(x: cx - rx, y: cy), controlPoint1: NSPoint(x: cx - c, y: cy - c), controlPoint2: NSPoint(x: cx - c, y: cy - c))
        path.curve(to: NSPoint(x: cx, y: cy + ry), controlPoint1: NSPoint(x: cx - c, y: cy + c), controlPoint2: NSPoint(x: cx - c, y: cy + c))
        path.close()
        color.setFill()
        path.fill()
    }

    /// Cursor isometric 3D cube mark (filled left/top plane + crisp hexagon outline).
    private static func drawCursorCube(in rect: NSRect, color: NSColor) {
        let cx = rect.midX
        let cy = rect.midY
        let r = min(rect.width, rect.height) * 0.45
        let dx = r * 0.866

        let top = NSPoint(x: cx, y: cy + r)
        let topRight = NSPoint(x: cx + dx, y: cy + r * 0.5)
        let botRight = NSPoint(x: cx + dx, y: cy - r * 0.5)
        let bot = NSPoint(x: cx, y: cy - r)
        let botLeft = NSPoint(x: cx - dx, y: cy - r * 0.5)
        let topLeft = NSPoint(x: cx - dx, y: cy + r * 0.5)
        let center = NSPoint(x: cx, y: cy)

        // Outer hexagon stroke
        let hex = NSBezierPath()
        hex.move(to: top)
        hex.line(to: topRight)
        hex.line(to: botRight)
        hex.line(to: bot)
        hex.line(to: botLeft)
        hex.line(to: topLeft)
        hex.close()
        hex.lineWidth = max(1.15, min(rect.width, rect.height) * 0.09)
        hex.lineJoinStyle = .round
        color.setStroke()
        hex.stroke()

        // Filled left facet (matches Cursor menu bar cube)
        let leftFace = NSBezierPath()
        leftFace.move(to: top)
        leftFace.line(to: center)
        leftFace.line(to: bot)
        leftFace.line(to: botLeft)
        leftFace.line(to: topLeft)
        leftFace.close()
        color.setFill()
        leftFace.fill()

        // Right-top inner edge
        let edge = NSBezierPath()
        edge.move(to: center)
        edge.line(to: topRight)
        edge.lineWidth = hex.lineWidth
        edge.lineCapStyle = .round
        color.setStroke()
        edge.stroke()
    }

    /// OpenAI 6-petal geometric knot.
    private static func drawOpenAIBlossom(in rect: NSRect, color: NSColor) {
        let cx = rect.midX
        let cy = rect.midY
        let r = min(rect.width, rect.height) * 0.25
        let orbit = min(rect.width, rect.height) * 0.17
        let lw = max(1.1, min(rect.width, rect.height) * 0.09)

        color.setStroke()
        for i in 0..<6 {
            let a = (CGFloat(i) / 6.0) * (.pi * 2.0)
            let px = cx + cos(a) * orbit
            let py = cy + sin(a) * orbit
            let loop = NSBezierPath(ovalIn: NSRect(x: px - r, y: py - r, width: r * 2, height: r * 2))
            loop.lineWidth = lw
            loop.stroke()
        }
    }

    private static func drawGenericRingDot(in rect: NSRect, color: NSColor) {
        let inset = rect.insetBy(dx: rect.width * 0.14, dy: rect.height * 0.14)
        let ring = NSBezierPath(ovalIn: inset)
        ring.lineWidth = max(1.2, rect.width * 0.11)
        color.setStroke()
        ring.stroke()
    }
}

/// SwiftUI wrapper rendering the exact same vector logo via `NSImage` at native Retina scale.
struct ProviderLogoView: View {
    let source: StatusBarSource
    var size: CGFloat = 15
    var tint: Color = UsageTheme.ink

    var body: some View {
        Image(nsImage: renderedImage)
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .foregroundStyle(tint)
    }

    private var renderedImage: NSImage {
        let nsSize = NSSize(width: size, height: size)
        let img = NSImage(size: nsSize, flipped: false) { rect in
            ProviderLogoDrawer.draw(source: source, in: rect.insetBy(dx: 0.5, dy: 0.5), color: .black)
            return true
        }
        img.isTemplate = true
        return img
    }
}

/// Compact inline text button on popover cards allowing 1-click pinning/toggling in the macOS Status Bar.
struct StatusBarPinButton: View {
    let isActive: Bool
    let isMultiMode: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Circle()
                    .fill(isActive ? UsageTheme.blue : UsageTheme.inkMuted.opacity(0.45))
                    .frame(width: 5.5, height: 5.5)
                Text(labelText)
                    .font(.system(size: 10.5, weight: isActive ? .semibold : .medium))
            }
            .foregroundStyle(isActive ? UsageTheme.blue : (isHovered ? UsageTheme.ink : UsageTheme.inkMuted))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: UsageTheme.Radius.badge, style: .continuous)
                    .fill(isActive ? UsageTheme.blue.opacity(0.13) : (isHovered ? UsageTheme.segmentSelectedFill : .clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: UsageTheme.Radius.badge, style: .continuous)
                    .strokeBorder(isActive ? UsageTheme.blue.opacity(0.30) : (isHovered ? UsageTheme.cardStroke : .clear), lineWidth: 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: UsageTheme.Radius.badge, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(isActive
              ? (isMultiMode ? "Shown in top status bar (click to hide)" : "Currently shown in top status bar")
              : "Show this limit in the top macOS status bar")
    }

    private var labelText: String {
        if isActive {
            return "In Status Bar"
        }
        return isMultiMode ? "+ Show in Bar" : "Show in Bar"
    }
}
