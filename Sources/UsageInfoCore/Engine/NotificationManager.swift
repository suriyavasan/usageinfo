import Foundation
import UserNotifications

public enum AlertEvent: Sendable, Equatable {
    case thresholdCrossed(provider: ProviderID, windowLabel: String, level: ProviderHealth, percent: Int)
    case windowReset(provider: ProviderID, windowLabel: String)
}

public protocol NotificationDelivering: Sendable {
    func requestAuthorizationIfNeeded() async
    func deliver(_ event: AlertEvent) async
}

/// Evaluates threshold crossings and window resets with one-alert-per-window deduplication.
public final class NotificationEvaluator: @unchecked Sendable {
    private let lock = NSLock()
    private var lastAlertLevel: [String: ProviderHealth] = [:]
    private var lastPercent: [String: Double] = [:]

    public init() {}

    public func evaluate(snapshot: QuotaSnapshot, settings: UsageInfoSettings) -> [AlertEvent] {
        guard settings.notificationsEnabled else { return [] }
        lock.lock()
        defer { lock.unlock() }

        var events: [AlertEvent] = []
        for window in snapshot.windows {
            let key = "\(snapshot.id.rawValue):\(window.id)"
            let prevPct = lastPercent[key]
            let prevLevel = lastAlertLevel[key] ?? .normal
            let currentLevel = settings.healthFor(usedPercent: window.usedPercent)

            if settings.notifyOnReset, let prevPct, prevPct >= 25.0, window.usedPercent <= 5.0 {
                events.append(.windowReset(provider: snapshot.id, windowLabel: window.label))
                lastAlertLevel[key] = .normal
            } else if levelRank(currentLevel) > levelRank(prevLevel) {
                events.append(.thresholdCrossed(
                    provider: snapshot.id,
                    windowLabel: window.label,
                    level: currentLevel,
                    percent: Int(window.usedPercent.rounded())
                ))
                lastAlertLevel[key] = currentLevel
            } else if currentLevel == .normal {
                lastAlertLevel[key] = .normal
            }

            lastPercent[key] = window.usedPercent
        }
        return events
    }

    private func levelRank(_ level: ProviderHealth) -> Int {
        switch level {
        case .critical: return 2
        case .warning: return 1
        default: return 0
        }
    }
}

public final class MacOSNotificationDeliverer: NotificationDelivering, @unchecked Sendable {
    private let isBundleAvailable: Bool

    public init() {
        self.isBundleAvailable = Bundle.main.bundleURL.pathExtension == "app"
    }

    public func requestAuthorizationIfNeeded() async {
        guard isBundleAvailable else { return }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    public func deliver(_ event: AlertEvent) async {
        guard isBundleAvailable else { return }
        let content = UNMutableNotificationContent()
        switch event {
        case .thresholdCrossed(let provider, let windowLabel, let level, let percent):
            content.title = "\(provider.shortName) \(level == .critical ? "Almost Hit" : "High Usage")"
            content.body = "\(windowLabel) is at \(percent)%."
            content.sound = .default
        case .windowReset(let provider, let windowLabel):
            content.title = "\(provider.shortName) Quota Reset"
            content.body = "\(windowLabel) has reset and is ready for heavy runs."
            content.sound = .default
        }
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(req)
    }
}
