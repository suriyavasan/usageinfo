import Foundation

/// Computes burn rate (% per hour) and estimated time until a rolling quota hits 100%.
public struct BurnRateEngine: Sendable {
    public init() {}

    public func forecast(
        for snapshot: QuotaSnapshot,
        samples: [QuotaSamplePoint],
        now: Date = Date()
    ) -> BurnRateForecast? {
        guard let primary = snapshot.primaryWindow else { return nil }
        let remaining = max(0, 100.0 - primary.usedPercent)
        if remaining <= 0.1 {
            return BurnRateForecast(percentPerHour: 0, estimatedTimeToLimitSeconds: 0, summary: "Limit reached")
        }

        // Look back up to 90 minutes for active slope, ignoring window resets where percentage dropped sharply.
        let recent = samples.filter { now.timeIntervalSince($0.timestamp) <= 5400 }
        guard recent.count >= 2 else { return nil }

        // Find last contiguous monotonic segment (since last reset).
        var segmentStart = recent.count - 1
        while segmentStart > 0 {
            if recent[segmentStart].primaryPercent + 3.0 < recent[segmentStart - 1].primaryPercent {
                break
            }
            segmentStart -= 1
        }
        let segment = Array(recent[segmentStart...])
        guard let first = segment.first, let last = segment.last else { return nil }

        let dtHours = last.timestamp.timeIntervalSince(first.timestamp) / 3600.0
        let deltaPct = last.primaryPercent - first.primaryPercent
        guard dtHours >= (2.0 / 60.0), deltaPct > 0.2 else { return nil }

        let pctPerHour = deltaPct / dtHours
        let hoursToLimit = remaining / pctPerHour
        let secondsToLimit = hoursToLimit * 3600.0

        // Only surface warning runway if hitting 100% before window reset (or within 12h for cycle pools).
        if let resetDate = primary.resetsAt, now.addingTimeInterval(secondsToLimit) > resetDate {
            return BurnRateForecast(
                percentPerHour: pctPerHour,
                estimatedTimeToLimitSeconds: secondsToLimit,
                summary: String(format: "Pace %.1f%%/hr · safe before reset", pctPerHour)
            )
        }

        let formatted = formatRunway(secondsToLimit)
        return BurnRateForecast(
            percentPerHour: pctPerHour,
            estimatedTimeToLimitSeconds: secondsToLimit,
            summary: "At current pace, limit hits in ~\(formatted)"
        )
    }

    private func formatRunway(_ seconds: TimeInterval) -> String {
        let mins = max(1, Int(seconds / 60))
        if mins < 60 { return "\(mins)m" }
        let h = mins / 60
        let m = mins % 60
        return m > 0 ? "\(h)h \(m)m" : "\(h)h"
    }
}
