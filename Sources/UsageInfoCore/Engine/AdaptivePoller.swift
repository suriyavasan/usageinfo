import Foundation

public struct ProviderPollState: Sendable, Equatable {
    public var consecutiveFailures: Int = 0
    public var cooldownUntil: Date?
    public var lastAttemptAt: Date?
    public var lastSuccessAt: Date?
    public var cachedSnapshot: QuotaSnapshot?

    public init(
        consecutiveFailures: Int = 0,
        cooldownUntil: Date? = nil,
        lastAttemptAt: Date? = nil,
        lastSuccessAt: Date? = nil,
        cachedSnapshot: QuotaSnapshot? = nil
    ) {
        self.consecutiveFailures = consecutiveFailures
        self.cooldownUntil = cooldownUntil
        self.lastAttemptAt = lastAttemptAt
        self.lastSuccessAt = lastSuccessAt
        self.cachedSnapshot = cachedSnapshot
    }
}

/// Coordinates per-provider polling cadence, sleep pauses, persistent cache hydration, and exponential backoff on HTTP 429.
public actor AdaptivePoller {
    private var states: [ProviderID: ProviderPollState] = [:]
    private var isSystemAsleep: Bool = false

    public init(initialCache: [ProviderID: QuotaSnapshot] = [:]) {
        for (id, snap) in initialCache {
            states[id] = ProviderPollState(lastSuccessAt: snap.fetchedAt, cachedSnapshot: snap)
        }
    }

    public func setSystemAsleep(_ asleep: Bool) {
        isSystemAsleep = asleep
    }

    public func state(for id: ProviderID) -> ProviderPollState {
        states[id] ?? ProviderPollState()
    }

    public func shouldPoll(_ id: ProviderID, now: Date = Date(), interval: TimeInterval, force: Bool = false) -> Bool {
        if isSystemAsleep && !force {
            return false
        }
        let st = states[id] ?? ProviderPollState()
        if !force {
            if let cooldown = st.cooldownUntil, now < cooldown {
                return false
            }
            if let last = st.lastAttemptAt, now.timeIntervalSince(last) < interval {
                return false
            }
        }
        return true
    }

    public func recordSuccess(_ snapshot: QuotaSnapshot, now: Date = Date()) -> QuotaSnapshot {
        var st = states[snapshot.id] ?? ProviderPollState()
        // If a provider returns empty windows (e.g. local daemon closed), retain cached windows as stale with original fetchedAt!
        if snapshot.windows.isEmpty,
           let cached = st.cachedSnapshot,
           !cached.windows.isEmpty {
            st.lastAttemptAt = now
            states[snapshot.id] = st
            return QuotaSnapshot(
                id: cached.id,
                displayName: cached.displayName,
                planBadge: cached.planBadge,
                windows: cached.windows,
                windowGroups: cached.windowGroups,
                scopedLimits: cached.scopedLimits,
                surfaceBreakdown: cached.surfaceBreakdown,
                extraSpend: cached.extraSpend,
                activeContext: snapshot.activeContext ?? cached.activeContext,
                todayStats: snapshot.todayStats ?? cached.todayStats,
                forecast: cached.forecast,
                health: .stale,
                source: cached.source,
                statusMessage: snapshot.statusMessage ?? "Showing cached limits",
                fetchedAt: cached.fetchedAt
            )
        }

        st.consecutiveFailures = 0
        st.cooldownUntil = nil
        st.lastAttemptAt = now
        st.lastSuccessAt = snapshot.fetchedAt // Truthfully track the data's own fetch timestamp
        if !snapshot.windows.isEmpty || snapshot.activeContext != nil {
            st.cachedSnapshot = snapshot
        }
        states[snapshot.id] = st
        return snapshot
    }

    public func recordFailure(_ id: ProviderID, error: Error, now: Date = Date()) -> QuotaSnapshot {
        var st = states[id] ?? ProviderPollState()
        st.consecutiveFailures += 1
        st.lastAttemptAt = now

        let backoffSeconds: TimeInterval
        if case ProviderFetchError.rateLimited(let retryAfter) = error {
            let exp = min(1800.0, 240.0 * pow(2.0, Double(max(0, st.consecutiveFailures - 1))))
            backoffSeconds = max(retryAfter ?? 0, exp)
        } else {
            backoffSeconds = min(900.0, 30.0 * pow(2.0, Double(max(0, st.consecutiveFailures - 1))))
        }
        st.cooldownUntil = now.addingTimeInterval(backoffSeconds)
        states[id] = st

        if let cached = st.cachedSnapshot {
            return cached.markedStale(message: error.localizedDescription)
        }

        let health: ProviderHealth
        switch error {
        case ProviderFetchError.optInRequired, ProviderFetchError.unauthenticated:
            health = .unconfigured
        default:
            health = .error
        }

        return QuotaSnapshot(
            id: id,
            displayName: id.defaultTitle,
            health: health,
            source: .localLog,
            statusMessage: error.localizedDescription,
            fetchedAt: now
        )
    }
}
