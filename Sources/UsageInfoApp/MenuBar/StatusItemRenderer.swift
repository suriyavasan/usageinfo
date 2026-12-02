import AppKit
import UsageInfoCore

/// Renders the macOS Status Bar item in either Single Limit mode (3-Ring + Logo + %)
/// or Multiple Model Limits mode (composite Retina strip of `[Logo %  │  Logo %]`).
@MainActor
final class StatusItemController: NSObject {
    private var primaryItem: NSStatusItem?
    private let onActivate: (NSStatusBarButton, ProviderID?) -> Void
    private let onBuildContextMenu: (() -> NSMenu)?

    init(
        onActivate: @escaping (NSStatusBarButton, ProviderID?) -> Void,
        onBuildContextMenu: (() -> NSMenu)? = nil
    ) {
        self.onActivate = onActivate
        self.onBuildContextMenu = onBuildContextMenu
        super.init()
    }

    func update(coordinator: UsageCoordinator) {
        let settings = coordinator.settings
        let item = ensurePrimaryItem()
        guard let button = item.button else { return }

        switch settings.statusBarIconMode {
        case .singleIcon:
            let resolved = coordinator.resolvedStatusBarDisplay()
            let pctText = settings.showMenuBarPercent
                ? resolved.usedPercent.map { settings.percentDisplayMode.format(used: $0) }
                : nil
            let prefix = settings.showStatusBarProviderName ? resolved.shortLabel : nil
            let combinedText = [prefix, pctText].compactMap { $0 }.joined(separator: " ")

            button.image = drawSingleStatusImage(
                resolved: resolved,
                text: combinedText.isEmpty ? nil : combinedText,
                settings: settings
            )
            button.imagePosition = .imageOnly
            button.attributedTitle = NSAttributedString(string: "")
            let pctTooltip = resolved.usedPercent.map { settings.percentDisplayMode.formatWithSuffix(used: $0) } ?? "Ready"
            button.toolTip = "\(resolved.title): \(pctTooltip) — Click to view all providers, Right-click for Quick Menu"

        case .multipleIcons:
            let items = coordinator.resolvedMultiStatusBarDisplays()
            if items.isEmpty {
                let fallback = coordinator.resolvedStatusBarDisplay()
                button.image = drawSingleStatusImage(resolved: fallback, text: nil, settings: settings)
                button.imagePosition = .imageOnly
                button.attributedTitle = NSAttributedString(string: "")
                button.toolTip = "UsageInfo — Click to view providers"
            } else {
                button.image = drawMultiLimitsStripImage(items: items, settings: settings)
                button.imagePosition = .imageOnly
                button.attributedTitle = NSAttributedString(string: "")
                let summary = items.map { entry in
                    let p = entry.usedPercent.map { settings.percentDisplayMode.formatWithSuffix(used: $0) } ?? "—"
                    return "\(entry.title): \(p)"
                }.joined(separator: " · ")
                button.toolTip = summary
            }
        }
    }

    private func ensurePrimaryItem() -> NSStatusItem {
        if let primaryItem { return primaryItem }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(handlePrimaryClick(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        primaryItem = item
        return item
    }

    // MARK: - Single Mode Image (3-Ring + Optional Provider Logo + Optional %)

    private func drawSingleStatusImage(
        resolved: UsageCoordinator.StatusBarResolvedDisplay,
        text: String?,
        settings: UsageInfoSettings
    ) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let ringWidth: CGFloat = 18
        let logoSize: CGFloat = settings.showStatusBarLogo ? 13.5 : 0
        let logoGap: CGFloat = settings.showStatusBarLogo ? 4.5 : 0

        let textSize: NSSize
        if let text, !text.isEmpty {
            textSize = (text as NSString).size(withAttributes: [.font: font])
        } else {
            textSize = .zero
        }
        let textGap: CGFloat = textSize.width > 0 ? 4.5 : 0
        let totalWidth = ceil(ringWidth + logoGap + logoSize + textGap + textSize.width + 2)
        let height: CGFloat = 18

        let image = NSImage(size: NSSize(width: totalWidth, height: height), flipped: false) { _ in
            var cursorX: CGFloat = 1
            // 1. 3-Ring Activity Icon
            self.drawWatchOSRings(
                in: NSRect(x: cursorX, y: 0, width: ringWidth, height: height),
                metrics: resolved.metrics,
                settings: settings
            )
            cursorX += ringWidth

            // 2. Optional Provider Vector Logo
            if settings.showStatusBarLogo {
                cursorX += logoGap
                let logoRect = NSRect(x: cursorX, y: (height - logoSize) / 2.0, width: logoSize, height: logoSize)
                ProviderLogoDrawer.draw(source: resolved.source, in: logoRect, color: .labelColor)
                cursorX += logoSize
            }

            // 3. Optional Percentage / Short Label
            if let text, !text.isEmpty {
                cursorX += textGap
                let tint = UsageTheme.nsRingColor(
                    for: resolved.usedPercent ?? resolved.metrics.outerPercent,
                    defaultColor: .labelColor,
                    settings: settings
                )
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: tint
                ]
                let textY = (height - textSize.height) / 2.0
                (text as NSString).draw(at: NSPoint(x: cursorX, y: textY), withAttributes: attrs)
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    // MARK: - Multi-Model Strip Image (`[Logo 95%  │  Logo 48%  │  Logo 100%]`)

    private func drawMultiLimitsStripImage(
        items: [UsageCoordinator.StatusBarResolvedDisplay],
        settings: UsageInfoSettings
    ) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let logoSize: CGFloat = 14
        let iconTextGap: CGFloat = 4
        let itemSpacing: CGFloat = 13 // 6pt + 1pt divider + 6pt
        let height: CGFloat = 18

        let formattedTexts: [String] = items.map { entry in
            entry.usedPercent.map { settings.percentDisplayMode.format(used: $0) } ?? "—"
        }
        let textSizes: [NSSize] = formattedTexts.map {
            ($0 as NSString).size(withAttributes: [.font: font])
        }

        var totalWidth: CGFloat = 2
        for i in items.indices {
            totalWidth += logoSize + iconTextGap + ceil(textSizes[i].width)
            if i < items.count - 1 {
                totalWidth += itemSpacing
            }
        }

        let image = NSImage(size: NSSize(width: ceil(totalWidth), height: height), flipped: false) { _ in
            var x: CGFloat = 1
            for i in items.indices {
                let entry = items[i]
                let used = entry.usedPercent ?? 0
                let tint = UsageTheme.nsRingColor(for: used, defaultColor: .labelColor, settings: settings)

                // Provider / Model Vector Logo
                let logoRect = NSRect(x: x, y: (height - logoSize) / 2.0, width: logoSize, height: logoSize)
                ProviderLogoDrawer.draw(source: entry.source, in: logoRect, color: .labelColor)
                x += logoSize + iconTextGap

                // Percentage Text
                let txt = formattedTexts[i]
                let tSize = textSizes[i]
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: tint
                ]
                (txt as NSString).draw(at: NSPoint(x: x, y: (height - tSize.height) / 2.0), withAttributes: attrs)
                x += ceil(tSize.width)

                // Subtle vertical separator between model limits
                if i < items.count - 1 {
                    let divX = round(x + itemSpacing / 2.0) + 0.5
                    let div = NSBezierPath()
                    div.lineWidth = 1.0
                    div.move(to: NSPoint(x: divX, y: 3.5))
                    div.line(to: NSPoint(x: divX, y: height - 3.5))
                    NSColor.labelColor.withAlphaComponent(0.20).setStroke()
                    div.stroke()
                    x += itemSpacing
                }
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    /// Draws 3 crisp concentric activity rings at native Retina scale.
    private func drawWatchOSRings(in rect: NSRect, metrics: ActivityRingMetrics, settings: UsageInfoSettings) {
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let rings: [(radius: CGFloat, width: CGFloat, pct: Double, color: NSColor)] = [
            (7.3, 2.0, metrics.outerPercent, UsageTheme.nsRingColor(for: metrics.outerPercent, defaultColor: .systemGreen, settings: settings)),
            (4.8, 1.85, metrics.middlePercent, metrics.middlePercent >= settings.criticalThresholdPercent ? .systemRed : .systemOrange),
            (2.4, 1.7, metrics.innerPercent, .systemCyan)
        ]

        for r in rings {
            let track = NSBezierPath()
            track.lineWidth = r.width
            track.appendArc(withCenter: center, radius: r.radius, startAngle: 0, endAngle: 360)
            NSColor.labelColor.withAlphaComponent(0.20).setStroke()
            track.stroke()

            let clamped = min(max(r.pct, 0), 100)
            if clamped > 0 {
                let sweep = max(12.0, (clamped / 100.0) * 360.0)
                let arc = NSBezierPath()
                arc.lineWidth = r.width
                arc.lineCapStyle = .round
                arc.appendArc(withCenter: center, radius: r.radius, startAngle: 90, endAngle: 90 - sweep, clockwise: true)
                r.color.setStroke()
                arc.stroke()
            }
        }
    }

    private func showContextMenuIfRightClick(on sender: NSStatusBarButton) -> Bool {
        guard let event = NSApp.currentEvent,
              event.type == .rightMouseUp || (event.type == .leftMouseUp && event.modifierFlags.contains(.control)),
              let menu = onBuildContextMenu?() else {
            return false
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
        return true
    }

    @objc private func handlePrimaryClick(_ sender: NSStatusBarButton) {
        if showContextMenuIfRightClick(on: sender) { return }
        onActivate(sender, nil)
    }
}
