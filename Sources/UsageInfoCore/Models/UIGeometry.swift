import Foundation
import CoreGraphics

/// Normalized 3-ring percentages (Outer = 5-Hour / Primary, Middle = Weekly / Secondary, Inner = 3rd Pool / Scoped Limit / Context).
public struct ActivityRingMetrics: Sendable, Equatable {
    public let outerPercent: Double
    public let middlePercent: Double
    public let innerPercent: Double

    public init(outerPercent: Double, middlePercent: Double, innerPercent: Double) {
        self.outerPercent = min(max(outerPercent, 0), 100)
        self.middlePercent = min(max(middlePercent, 0), 100)
        self.innerPercent = min(max(innerPercent, 0), 100)
    }

    public static func from(snapshot: QuotaSnapshot?) -> ActivityRingMetrics {
        guard let snapshot else {
            return ActivityRingMetrics(outerPercent: 0, middlePercent: 0, innerPercent: 0)
        }
        let outer = snapshot.primaryWindow?.usedPercent ?? 0
        let middle = snapshot.secondaryWindow?.usedPercent ?? 0
        let inner: Double
        if snapshot.windows.count >= 3 {
            inner = snapshot.windows[2].usedPercent
        } else if let scoped = snapshot.scopedLimits.first {
            // e.g. Claude "Fable Weekly" model-scoped limit
            inner = scoped.usedPercent
        } else if let ctx = snapshot.activeContext {
            inner = ctx.usedPercent
        } else {
            inner = 0
        }
        return ActivityRingMetrics(outerPercent: outer, middlePercent: middle, innerPercent: inner)
    }
}

public enum PanelAnchorGeometry {
    /// Computes an anchored panel frame strictly below the status bar button and clamped inside visible screen bounds.
    public static func anchoredFrame(
        buttonScreenFrame: CGRect,
        contentSize: CGSize,
        visibleScreenFrame: CGRect,
        gap: CGFloat = 6
    ) -> CGRect {
        let width = max(320, contentSize.width)
        let height = max(120, min(contentSize.height, visibleScreenFrame.height - 24))

        var x = buttonScreenFrame.midX - (width / 2.0)
        x = max(visibleScreenFrame.minX + 8, min(x, visibleScreenFrame.maxX - width - 8))

        let y = max(visibleScreenFrame.minY + 8, buttonScreenFrame.minY - gap - height)
        return CGRect(x: round(x), y: round(y), width: round(width), height: round(height))
    }
}
