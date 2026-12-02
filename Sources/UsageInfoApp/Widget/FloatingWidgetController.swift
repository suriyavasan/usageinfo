import AppKit
import SwiftUI
import UsageInfoCore

/// Liquid Glass desktop widget window.
/// Insets `NSGlassEffectView` inside a clear `hasShadow = false` `NSPanel` so the rounded glass shadow never clips at the 4 corners.
@MainActor
final class FloatingWidgetController: NSObject {
    private static let shadowBleed: CGFloat = 28

    private var panel: NSPanel?
    private var hostingView: NSHostingView<FloatingDesktopWidgetView>?
    private var currentWidgetSize: DesktopWidgetSize?
    private weak var coordinator: UsageCoordinator?
    private let positionKey = "usageinfo.floatingWidget.origin"

    init(coordinator: UsageCoordinator) {
        self.coordinator = coordinator
        super.init()
    }

    func sync(with settings: UsageInfoSettings) {
        if settings.floatingWidgetEnabled {
            show(settings: settings)
        } else {
            hide()
        }
    }

    func show(settings: UsageInfoSettings) {
        guard let coordinator else { return }
        let cardSize = Self.frameSize(for: settings.floatingWidgetSize)
        let bleed = Self.shadowBleed
        let windowSize = NSSize(width: cardSize.width + bleed * 2, height: cardSize.height + bleed * 2)
        let cardRect = NSRect(x: bleed, y: bleed, width: cardSize.width, height: cardSize.height)

        if panel != nil && currentWidgetSize != settings.floatingWidgetSize {
            panel?.orderOut(nil)
            panel = nil
            hostingView = nil
        }

        if panel == nil {
            currentWidgetSize = settings.floatingWidgetSize
            let cardOrigin = initialCardOrigin(for: cardSize)
            let windowOrigin = NSPoint(x: cardOrigin.x - bleed, y: cardOrigin.y - bleed)
            let windowRect = NSRect(origin: windowOrigin, size: windowSize)

            let p = NSPanel(
                contentRect: windowRect,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            p.isMovableByWindowBackground = true
            p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)

            let clearRoot = NSView(frame: NSRect(origin: .zero, size: windowSize))
            clearRoot.autoresizesSubviews = false

            let hosting = NSHostingView(
                rootView: FloatingDesktopWidgetView(coordinator: coordinator, frameSize: cardSize)
            )
            hosting.frame = NSRect(origin: .zero, size: cardSize)
            hosting.autoresizingMask = [.width, .height]
            self.hostingView = hosting

            var attachedGlass = false
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                let glass = NSGlassEffectView(frame: cardRect)
                glass.cornerRadius = UsageTheme.Radius.window
                glass.contentView = hosting
                clearRoot.addSubview(glass)
                attachedGlass = true
            }
            #else
            if #available(macOS 26.0, *), let glassType = NSClassFromString("NSGlassEffectView") as? NSView.Type {
                let glass = glassType.init(frame: cardRect)
                glass.setValue(UsageTheme.Radius.window, forKey: "cornerRadius")
                glass.setValue(hosting, forKey: "contentView")
                clearRoot.addSubview(glass)
                attachedGlass = true
            }
            #endif

            if !attachedGlass {
                let shadowWrapper = NSView(frame: cardRect)
                shadowWrapper.wantsLayer = true
                shadowWrapper.layer?.shadowColor = NSColor.black.cgColor
                shadowWrapper.layer?.shadowOpacity = 0.28
                shadowWrapper.layer?.shadowRadius = 14
                shadowWrapper.layer?.shadowOffset = CGSize(width: 0, height: -6)

                let fx = NSVisualEffectView(frame: NSRect(origin: .zero, size: cardSize))
                fx.material = .hudWindow
                fx.state = .active
                fx.blendingMode = .behindWindow
                fx.wantsLayer = true
                fx.layer?.cornerRadius = UsageTheme.Radius.window
                fx.layer?.cornerCurve = .continuous
                fx.layer?.masksToBounds = true
                fx.addSubview(hosting)

                shadowWrapper.addSubview(fx)
                clearRoot.addSubview(shadowWrapper)
            }

            p.contentView = clearRoot

            NotificationCenter.default.addObserver(
                self,
                selector: #selector(windowDidMove(_:)),
                name: NSWindow.didMoveNotification,
                object: p
            )
            self.panel = p
        }

        if let panel {
            panel.alphaValue = CGFloat(min(max(settings.floatingWidgetOpacity, 0.35), 1.0))
            panel.ignoresMouseEvents = settings.floatingWidgetLocked
            panel.isMovableByWindowBackground = !settings.floatingWidgetLocked
            panel.orderFront(nil)
        }
    }

    func hide() {
        panel?.orderOut(nil)
    }

    static func frameSize(for size: DesktopWidgetSize) -> NSSize {
        switch size {
        case .small: return NSSize(width: 210, height: 180)
        case .medium: return NSSize(width: 376, height: 208)
        case .large: return NSSize(width: 376, height: 312)
        }
    }

    private func initialCardOrigin(for size: NSSize) -> NSPoint {
        if let saved = UserDefaults.standard.string(forKey: positionKey) {
            let parts = saved.split(separator: ",").compactMap { Double($0) }
            if parts.count == 2 {
                return clampedCardOrigin(NSPoint(x: parts[0], y: parts[1]), for: size)
            }
        }
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        return NSPoint(
            x: screenFrame.maxX - size.width - 28,
            y: screenFrame.maxY - size.height - 28
        )
    }

    private func clampedCardOrigin(_ origin: NSPoint, for size: NSSize) -> NSPoint {
        let screens = NSScreen.screens
        let candidateRect = NSRect(origin: origin, size: size)
        if let matching = screens.first(where: { $0.visibleFrame.intersects(candidateRect.insetBy(dx: 24, dy: 24)) }) {
            let vf = matching.visibleFrame
            return NSPoint(
                x: min(max(origin.x, vf.minX + 8), vf.maxX - size.width - 8),
                y: min(max(origin.y, vf.minY + 8), vf.maxY - size.height - 8)
            )
        }
        let vf = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        return NSPoint(
            x: vf.maxX - size.width - 28,
            y: vf.maxY - size.height - 28
        )
    }

    @objc private func windowDidMove(_ notification: Notification) {
        guard let panel else { return }
        let bleed = Self.shadowBleed
        let cardOrigin = NSPoint(x: panel.frame.origin.x + bleed, y: panel.frame.origin.y + bleed)
        UserDefaults.standard.set("\(cardOrigin.x),\(cardOrigin.y)", forKey: positionKey)
    }
}

struct FloatingDesktopWidgetView: View {
    @ObservedObject var coordinator: UsageCoordinator
    let frameSize: NSSize

    var body: some View {
        let size = coordinator.settings.floatingWidgetSize
        Group {
            switch size {
            case .small:
                smallWidget
            case .medium:
                mediumWidget
            case .large:
                largeWidget
            }
        }
        .padding(16)
        .frame(width: frameSize.width, height: frameSize.height, alignment: .topLeading)
        .foregroundStyle(UsageTheme.ink)
    }

    private var smallWidget: some View {
        let snap = coordinator.menuBarPrimarySnapshot()
        let pct = snap?.primaryWindow?.usedPercent ?? 0
        let mode = coordinator.settings.percentDisplayMode
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(snap?.id.shortName.uppercased() ?? "USAGE")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(UsageTheme.inkMuted)
                Spacer()
                ActivityRingsView(metrics: ActivityRingMetrics.from(snapshot: snap), settings: coordinator.settings, size: 22)
            }
            Text(mode.formatWithSuffix(used: pct))
                .font(.system(size: 26, weight: .bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(snap?.primaryWindow?.label ?? "5-Hour Window")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(UsageTheme.inkMuted)
                .lineLimit(1)
            UsageProgressBar(
                percent: mode.displayValue(forUsed: pct),
                color: UsageTheme.barColor(for: pct, settings: coordinator.settings),
                height: 7
            )
            Spacer(minLength: 0)
            if let snap {
                Text("Updated \(QuotaFormatter.formatRelativeAge(snap.fetchedAt))")
                    .font(.system(size: 10.5))
                    .foregroundStyle(UsageTheme.inkMuted)
                    .lineLimit(1)
            }
        }
    }

    private var mediumWidget: some View {
        let snaps = Array(coordinator.visibleConnectedSnapshots().prefix(4))
        let mode = coordinator.settings.percentDisplayMode
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("UsageInfo")
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                PlanPillBadge(text: "\(snaps.count) Active", tint: UsageTheme.green)
            }

            if snaps.isEmpty {
                Text("Complete Setup to display live plans.")
                    .font(.system(size: 12))
                    .foregroundStyle(UsageTheme.inkMuted)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(snaps) { snap in
                        let p1 = snap.primaryWindow?.usedPercent ?? 0
                        let p2 = snap.secondaryWindow?.usedPercent
                        SurfaceCard(padding: 10, cornerRadius: UsageTheme.Radius.control) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(snap.id.shortName)
                                        .font(.system(size: 12, weight: .semibold))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(p2 != nil ? "\(mode.format(used: p1)) · \(mode.format(used: p2!))" : mode.formatWithSuffix(used: p1))
                                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                                }
                                UsageProgressBar(
                                    percent: mode.displayValue(forUsed: p1),
                                    color: UsageTheme.barColor(for: p1, settings: coordinator.settings),
                                    height: 6
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    private var largeWidget: some View {
        let snaps = Array(coordinator.visibleConnectedSnapshots().prefix(4))
        let mode = coordinator.settings.percentDisplayMode
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("AI Plan Limits")
                    .font(.system(size: 13.5, weight: .bold))
                Spacer()
                if let updated = coordinator.lastUpdatedAt {
                    Text("Updated \(QuotaFormatter.formatRelativeAge(updated))")
                        .font(.system(size: 10.5))
                        .foregroundStyle(UsageTheme.inkMuted)
                }
            }

            ForEach(snaps) { snap in
                let p1 = snap.primaryWindow?.usedPercent ?? 0
                let resetStr: String = {
                    if let r = snap.primaryWindow?.resetsAt {
                        return QuotaFormatter.formatResetPhrase(r)
                    }
                    return snap.primaryWindow?.resetDescription ?? ""
                }()
                SurfaceCard(padding: 10, cornerRadius: UsageTheme.Radius.control) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(snap.displayName)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                            Spacer()
                            Text(resetStr)
                                .font(.system(size: 10.5))
                                .foregroundStyle(UsageTheme.inkMuted)
                                .lineLimit(1)
                            Text(mode.formatWithSuffix(used: p1))
                                .font(.system(size: 12, weight: .bold).monospacedDigit())
                        }
                        UsageProgressBar(
                            percent: mode.displayValue(forUsed: p1),
                            color: UsageTheme.barColor(for: p1, settings: coordinator.settings),
                            height: 6
                        )
                    }
                }
            }
        }
    }
}
