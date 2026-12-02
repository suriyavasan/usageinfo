import SwiftUI
import AppKit
import UsageInfoCore

/// Unified macOS 26 Liquid Glass Design System.
/// Enforces a strict concentric corner-radius scale, 8pt spacing rhythm, and consistent controls across all windows.
enum UsageTheme {
    // MARK: - Strict Concentric Corner Radius Scale
    enum Radius {
        /// Outer window / panel / desktop widget shell (20pt continuous)
        static let window: CGFloat = 20
        /// Primary grouped content cards inside a 16-18pt padded shell (14pt continuous)
        static let card: CGFloat = 14
        /// Interactive control containers, buttons, inner stat tiles (10pt continuous)
        static let control: CGFloat = 10
        /// Inner active pill inside a 3pt-padded 10pt segmented control (10 - 3 = 7pt concentric)
        static let segment: CGFloat = 7
        /// Compact status & plan badges (6pt continuous)
        static let badge: CGFloat = 6
    }

    // MARK: - Spacing Scale
    enum Spacing {
        static let popoverPaddingH: CGFloat = 16
        static let popoverPaddingV: CGFloat = 16
        static let cardPadding: CGFloat = 14
        static let cardGap: CGFloat = 10
        static let sectionGap: CGFloat = 14
        static let dashboardPadding: CGFloat = 22
        static let dashboardCardPadding: CGFloat = 18
        static let dashboardGap: CGFloat = 16
    }

    // MARK: - Semantic Colors
    static let ink = Color.primary
    static let inkMuted = Color.secondary
    static let separator = Color(nsColor: .separatorColor).opacity(0.55)
    static let track = Color.primary.opacity(0.11)
    static let cardFill = Color.primary.opacity(0.05)
    static let cardElevatedFill = Color.primary.opacity(0.08)
    static let cardStroke = Color.primary.opacity(0.10)
    static let controlTrack = Color.primary.opacity(0.065)
    static let segmentSelectedFill = Color.primary.opacity(0.15)

    static let green = Color(nsColor: .systemGreen)
    static let orange = Color(nsColor: .systemOrange)
    static let red = Color(nsColor: .systemRed)
    static let blue = Color(nsColor: .systemBlue)
    static let cyan = Color(nsColor: .systemCyan)
    static let indigo = Color(nsColor: .systemIndigo)

    static func barColor(for percent: Double, settings: UsageInfoSettings) -> Color {
        if percent >= settings.criticalThresholdPercent { return red }
        if percent >= settings.warningThresholdPercent { return orange }
        return green
    }

    static func nsRingColor(for percent: Double, defaultColor: NSColor, settings: UsageInfoSettings) -> NSColor {
        if percent >= settings.criticalThresholdPercent { return .systemRed }
        if percent >= settings.warningThresholdPercent { return .systemOrange }
        return defaultColor
    }

    static func providerColor(_ provider: ProviderID) -> Color {
        switch provider {
        case .claude: return orange
        case .antigravity: return indigo
        case .openai: return green
        case .cursor: return cyan
        case .copilot: return Color(nsColor: .systemPurple)
        case .geminiCLI: return blue
        default: return blue
        }
    }
}

// MARK: - Shared Surface Card

struct SurfaceCard<Content: View>: View {
    var padding: CGFloat = UsageTheme.Spacing.cardPadding
    var cornerRadius: CGFloat = UsageTheme.Radius.card
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(UsageTheme.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(UsageTheme.cardStroke, lineWidth: 1)
            )
    }
}

// MARK: - Unified Concentric Segmented Control

struct GlassSegmentedItem<Value: Hashable>: Identifiable {
    let id: Value
    let title: String
    var badge: String? = nil

    init(_ id: Value, _ title: String, badge: String? = nil) {
        self.id = id
        self.title = title
        self.badge = badge
    }
}

struct GlassSegmentedControl<Value: Hashable>: View {
    let items: [GlassSegmentedItem<Value>]
    let selection: Value
    var accentFill: Bool = false
    var fontSize: CGFloat = 12
    var horizontalPadding: CGFloat = 11
    var verticalPadding: CGFloat = 5
    let onSelect: (Value) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let isSelected = item.id == selection
                Button {
                    onSelect(item.id)
                } label: {
                    HStack(spacing: 4) {
                        Text(item.title)
                            .font(.system(size: fontSize, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                        if let badge = item.badge {
                            Text(badge)
                                .font(.system(size: fontSize - 2, weight: .bold))
                                .opacity(0.85)
                        }
                    }
                    .foregroundStyle(foreground(isSelected: isSelected))
                    .padding(.horizontal, horizontalPadding)
                    .padding(.vertical, verticalPadding)
                    .background(
                        RoundedRectangle(cornerRadius: UsageTheme.Radius.segment, style: .continuous)
                            .fill(backgroundFill(isSelected: isSelected))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: UsageTheme.Radius.segment, style: .continuous)
                            .strokeBorder(borderColor(isSelected: isSelected), lineWidth: 0.8)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: UsageTheme.Radius.segment, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: UsageTheme.Radius.control, style: .continuous)
                .fill(UsageTheme.controlTrack)
        )
        .overlay(
            RoundedRectangle(cornerRadius: UsageTheme.Radius.control, style: .continuous)
                .strokeBorder(UsageTheme.cardStroke, lineWidth: 1)
        )
    }

    private func foreground(isSelected: Bool) -> Color {
        guard isSelected else { return UsageTheme.inkMuted }
        return accentFill ? Color.white : UsageTheme.ink
    }

    private func backgroundFill(isSelected: Bool) -> Color {
        guard isSelected else { return .clear }
        return accentFill ? UsageTheme.blue : UsageTheme.segmentSelectedFill
    }

    private func borderColor(isSelected: Bool) -> Color {
        guard isSelected else { return .clear }
        return accentFill ? Color.white.opacity(0.18) : UsageTheme.cardStroke
    }
}

// MARK: - Subtle Interactive Footer / Toolbar Button

struct GhostActionButton: View {
    let title: String?
    let systemImage: String
    var isActive: Bool = false
    var helpText: String? = nil
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isActive ? UsageTheme.blue : UsageTheme.inkMuted)
                if let title {
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isActive ? UsageTheme.ink : UsageTheme.inkMuted)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, title == nil ? 7 : 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: UsageTheme.Radius.segment, style: .continuous)
                    .fill(isHovered ? UsageTheme.segmentSelectedFill : (isActive ? UsageTheme.cardFill : .clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: UsageTheme.Radius.segment, style: .continuous)
                    .strokeBorder(isActive ? UsageTheme.blue.opacity(0.35) : .clear, lineWidth: 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: UsageTheme.Radius.segment, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .help(helpText ?? (title ?? ""))
    }
}

// MARK: - watchOS 3-Ring Activity View

struct ActivityRingsView: View {
    let metrics: ActivityRingMetrics
    let settings: UsageInfoSettings
    var size: CGFloat = 24

    var body: some View {
        ZStack {
            ringLayer(
                percent: metrics.outerPercent,
                color: UsageTheme.barColor(for: metrics.outerPercent, settings: settings),
                diameter: size * 0.88,
                lineWidth: max(1.8, size * 0.115)
            )
            ringLayer(
                percent: metrics.middlePercent,
                color: metrics.middlePercent >= settings.criticalThresholdPercent ? UsageTheme.red : UsageTheme.orange,
                diameter: size * 0.58,
                lineWidth: max(1.6, size * 0.105)
            )
            ringLayer(
                percent: metrics.innerPercent,
                color: UsageTheme.cyan,
                diameter: size * 0.30,
                lineWidth: max(1.5, size * 0.095)
            )
        }
        .frame(width: size, height: size)
    }

    private func ringLayer(percent: Double, color: Color, diameter: CGFloat, lineWidth: CGFloat) -> some View {
        let trimEnd = max(0.02, min(1.0, percent / 100.0))
        return ZStack {
            Circle()
                .stroke(UsageTheme.track, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: trimEnd)
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.25), value: trimEnd)
        }
        .frame(width: diameter, height: diameter)
    }
}

// MARK: - Progress & Proportional Multi-Segment Bars

struct UsageProgressBar: View {
    let percent: Double
    let color: Color
    var height: CGFloat = 7

    var body: some View {
        GeometryReader { geo in
            let clamped = min(max(percent, 0), 100)
            let fillWidth = max(clamped > 0 ? height : 0, geo.size.width * (clamped / 100.0))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(UsageTheme.track)
                    .frame(height: height)
                if clamped > 0 {
                    Capsule()
                        .fill(color)
                        .frame(width: min(geo.size.width, fillWidth), height: height)
                        .animation(.easeOut(duration: 0.25), value: clamped)
                }
            }
        }
        .frame(height: height)
    }
}

/// Multi-segment horizontal bar that accounts for inter-segment spacing so it never overflows its container width.
struct ProportionalSegmentsBar: View {
    struct Segment: Identifiable {
        let id: String
        let value: Double
        let color: Color
    }

    let segments: [Segment]
    var height: CGFloat = 6
    var spacing: CGFloat = 3

    var body: some View {
        let active = segments.filter { $0.value > 0 }
        GeometryReader { geo in
            if active.isEmpty || geo.size.width <= 0 {
                Capsule()
                    .fill(UsageTheme.track)
                    .frame(width: max(0, geo.size.width), height: height)
            } else {
                let widths = computedWidths(for: active, totalWidth: geo.size.width)
                HStack(spacing: spacing) {
                    ForEach(Array(active.enumerated()), id: \.element.id) { idx, seg in
                        Capsule()
                            .fill(seg.color)
                            .frame(width: widths[idx], height: height)
                    }
                }
            }
        }
        .frame(height: height)
    }

    private func computedWidths(for active: [Segment], totalWidth: CGFloat) -> [CGFloat] {
        let gaps = CGFloat(max(0, active.count - 1)) * spacing
        let available = max(0, totalWidth - gaps)
        guard available > 0 else { return Array(repeating: 0, count: active.count) }

        let sum = max(0.0001, active.reduce(0) { $0 + $1.value })
        let minSegWidth = min(5.0, available / CGFloat(active.count))
        var raw = active.map { max(minSegWidth, available * CGFloat($0.value / sum)) }
        let rawSum = raw.reduce(0, +)

        if rawSum > available && rawSum > 0 {
            let excess = rawSum - available
            let reducibleIndices = raw.indices.filter { raw[$0] > minSegWidth }
            let reducibleTotal = reducibleIndices.reduce(CGFloat(0)) { $0 + (raw[$1] - minSegWidth) }
            if reducibleTotal > 0 {
                for idx in reducibleIndices {
                    let share = (raw[idx] - minSegWidth) / reducibleTotal
                    raw[idx] = max(minSegWidth, raw[idx] - excess * share)
                }
            } else {
                let scale = available / rawSum
                raw = raw.map { $0 * scale }
            }
        }
        return raw
    }
}

// MARK: - Consistent Rounded Badge & Sparkline

struct PlanPillBadge: View {
    let text: String
    var tint: Color = UsageTheme.inkMuted

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: UsageTheme.Radius.badge, style: .continuous)
                    .fill(tint.opacity(0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: UsageTheme.Radius.badge, style: .continuous)
                    .strokeBorder(tint.opacity(0.24), lineWidth: 0.8)
            )
    }
}

struct SparklineView: View {
    let buckets: [DailyTrendBucket]
    let barColor: Color

    var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(buckets.suffix(14).enumerated()), id: \.offset) { _, bucket in
                let ratio = max(0.08, min(1.0, bucket.peakPrimaryPercent / 100.0))
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(barColor.opacity(0.85))
                    .frame(width: 6, height: max(3, 22 * ratio))
                    .help("\(bucket.dayKey): \(Int(bucket.peakPrimaryPercent.rounded()))% peak")
            }
        }
        .frame(height: 24, alignment: .bottom)
    }
}
