import Foundation
import Combine

/// Main observable coordinator driving zero-sign-in limits, incremental SQLite analytics, cache, alerts, and widgets.
@MainActor
public final class UsageCoordinator: ObservableObject {
    @Published public private(set) var snapshots: [ProviderID: QuotaSnapshot] = [:]
    @Published public private(set) var detectedProviders: [DetectedProvider] = []
    @Published public private(set) var settings: UsageInfoSettings
    @Published public private(set) var selectedProvider: ProviderID? = nil
    @Published public var popoverMode: PopoverMode = .limits
    @Published public var compactAnalyticsRange: AnalyticsTimeRange = .past24h
    @Published public private(set) var compactUsageReport: AnalyticsReport = .empty
    @Published public var dashboardRange: AnalyticsTimeRange = .days30
    @Published public var dashboardMetricMode: AnalyticsMetricMode = .cost
    @Published public var dashboardProviderFilter: Set<ProviderID>? = nil
    @Published public private(set) var dashboardReport: AnalyticsReport = .empty
    @Published public private(set) var isIndexingAnalytics: Bool = false
    @Published public private(set) var isRefreshing: Bool = false
    @Published public private(set) var lastUpdatedAt: Date?

    public let registry: ProviderRegistry
    public let settingsStore: SettingsStore
    public let snapshotCacheStore: SnapshotCacheStore
    public let secrets: SecretStoring
    public let historyStore: SQLiteHistoryStore
    public let analyticsStore: SQLiteAnalyticsStore
    public let logIndexer: IncrementalLogIndexer
    public let analyticsEngine: AnalyticsQueryEngine
    public let widgetStore: WidgetSnapshotStore
    public let autoDetector: AutoDetector
    private let poller: AdaptivePoller
    private let burnEngine: BurnRateEngine
    private let alertEvaluator: NotificationEvaluator
    private let notifier: NotificationDelivering

    private var timerTask: Task<Void, Never>?
    private var activityWatcher: LocalActivityWatcher?
    private var inFlightProviders: Set<ProviderID> = []
    private var pendingForceProviders: Set<ProviderID> = []
    private var pendingForcedRefreshAll: Bool = false

    public init(
        registry: ProviderRegistry = .makeDefault(),
        settingsStore: SettingsStore = SettingsStore(),
        snapshotCacheStore: SnapshotCacheStore = SnapshotCacheStore(),
        secrets: SecretStoring = KeychainVault(),
        historyStore: SQLiteHistoryStore = SQLiteHistoryStore(),
        analyticsStore: SQLiteAnalyticsStore = SQLiteAnalyticsStore(),
        widgetStore: WidgetSnapshotStore = WidgetSnapshotStore(),
        autoDetector: AutoDetector = AutoDetector(),
        notifier: NotificationDelivering = MacOSNotificationDeliverer()
    ) {
        self.registry = registry
        self.settingsStore = settingsStore
        self.snapshotCacheStore = snapshotCacheStore
        self.secrets = secrets
        self.historyStore = historyStore
        self.analyticsStore = analyticsStore
        self.logIndexer = IncrementalLogIndexer(store: analyticsStore)
        self.analyticsEngine = AnalyticsQueryEngine(store: analyticsStore)
        self.widgetStore = widgetStore
        self.autoDetector = autoDetector

        let loadedSettings = settingsStore.load()
        let cached = snapshotCacheStore.loadAll()
        self.settings = loadedSettings
        self.dashboardRange = loadedSettings.defaultDashboardRange
        self.snapshots = cached
        self.poller = AdaptivePoller(initialCache: cached)
        self.burnEngine = BurnRateEngine()
        self.alertEvaluator = NotificationEvaluator()
        self.notifier = notifier
        self.detectedProviders = autoDetector.scanAll()
        // Always default popover selection to All (nil) so opening shows all connected providers.
        self.selectedProvider = nil
    }

    public func start() {
        ClaudeStatusBridgeInstaller.upgradeIfAlreadyInstalled()
        startActivityWatcher()
        Task {
            await notifier.requestAuthorizationIfNeeded()
            await refreshAll(force: true)
            await refreshAnalytics(syncDisk: true)
        }
        startTimerLoop()
    }

    public func stop() {
        timerTask?.cancel()
        timerTask = nil
        activityWatcher?.stop()
        activityWatcher = nil
    }

    public func setSystemAsleep(_ asleep: Bool) {
        Task {
            await poller.setSystemAsleep(asleep)
            if !asleep {
                await refreshAll(force: true)
                await refreshAnalytics(syncDisk: true)
                // Second pass 2.5s after wake once Wi-Fi / DNS finishes reconnecting
                try? await Task.sleep(for: .milliseconds(2500))
                await refreshAll(force: true)
            }
        }
    }

    private func startActivityWatcher() {
        activityWatcher?.stop()
        let watcher = LocalActivityWatcher { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch event {
                case .claudeFastBridge:
                    await self.refreshProvider(.claude, force: true)
                case .claudeTranscript:
                    await self.refreshProvider(.claude, force: true)
                    await self.refreshAnalytics(syncDisk: true)
                case .codexTranscript:
                    await self.refreshProvider(.openai, force: true)
                    await self.refreshAnalytics(syncDisk: true)
                }
            }
        }
        watcher.start()
        self.activityWatcher = watcher
    }

    public func selectProvider(_ id: ProviderID?) {
        selectedProvider = id
    }

    public func updateSettings(_ mutate: (inout UsageInfoSettings) -> Void) {
        var next = settings
        mutate(&next)
        settings = next
        settingsStore.save(next)
        startTimerLoop()
        Task {
            await refreshAll(force: true)
            await refreshAnalytics(syncDisk: true)
        }
    }

    public func rescanInstalledProviders() {
        detectedProviders = autoDetector.scanAll()
    }

    public func orderedEnabledProviders() -> [ProviderID] {
        ProviderID.allCases.filter { settings.enabledProviders.contains($0) }
    }

    public func orderedSnapshots() -> [QuotaSnapshot] {
        orderedEnabledProviders().compactMap { snapshots[$0] }
    }

    /// Strict visibility filter: shows ONLY installed/enabled providers that have live or cached quota/context data.
    public func visibleConnectedSnapshots() -> [QuotaSnapshot] {
        Self.filterVisibleSnapshots(orderedSnapshots())
    }

    nonisolated public static func filterVisibleSnapshots(_ snapshots: [QuotaSnapshot]) -> [QuotaSnapshot] {
        snapshots.filter { snap in
            !snap.windows.isEmpty || snap.activeContext != nil
        }
    }

    public func unconnectedInstalledProviders() -> [DetectedProvider] {
        detectedProviders.filter { det in
            guard det.isInstalled else { return false }
            let snap = snapshots[det.id]
            return snap == nil || (snap!.windows.isEmpty && snap!.activeContext == nil)
        }
    }

    public struct StatusBarResolvedDisplay: Sendable, Equatable {
        public let source: StatusBarSource
        public let title: String
        public let shortLabel: String
        public let usedPercent: Double?
        public let metrics: ActivityRingMetrics
        public let snapshot: QuotaSnapshot?
    }

    /// Resolves the exact 3-ring metrics and percentage for the user's chosen `settings.statusBarSource`.
    public func resolvedStatusBarDisplay() -> StatusBarResolvedDisplay {
        Self.resolveStatusBarDisplay(
            source: settings.statusBarSource,
            snapshots: snapshots,
            visibleSnapshots: visibleConnectedSnapshots()
        )
    }

    /// Resolves all checked status bar sources when `statusBarIconMode == .multipleIcons`.
    public func resolvedMultiStatusBarDisplays() -> [StatusBarResolvedDisplay] {
        let visible = visibleConnectedSnapshots()
        let allowed = Set(StatusBarSource.availableConcreteSources(for: settings.enabledProviders))
        let chosen = settings.statusBarMultiSources.filter { allowed.contains($0) }
        let sources = chosen.isEmpty ? [settings.statusBarSource] : chosen

        return sources.compactMap { src in
            if let pid = src.providerID, let snap = snapshots[pid], (!snap.windows.isEmpty || snap.activeContext != nil) {
                return Self.resolveStatusBarDisplay(source: src, snapshots: snapshots, visibleSnapshots: visible)
            }
            return nil
        }
    }

    nonisolated public static func resolveStatusBarDisplay(
        source: StatusBarSource,
        snapshots: [ProviderID: QuotaSnapshot],
        visibleSnapshots: [QuotaSnapshot]
    ) -> StatusBarResolvedDisplay {
        switch source {
        case .antigravityClaude, .antigravityGemini:
            let wantClaude = (source == .antigravityClaude)
            if let snap = snapshots[.antigravity], (!snap.windows.isEmpty || !snap.windowGroups.isEmpty) {
                let targetGroup = snap.windowGroups.first { $0.id.contains(wantClaude ? "claude" : "gemini") }
                let otherGroup = snap.windowGroups.first { $0.id.contains(wantClaude ? "gemini" : "claude") }
                let five = targetGroup?.windows.first(where: { $0.kind == .fiveHour })
                    ?? snap.windows.first(where: { $0.id.contains(wantClaude ? "claude" : "gemini") && $0.kind == .fiveHour })
                    ?? snap.primaryWindow
                let weekly = targetGroup?.windows.first(where: { $0.kind == .weekly })
                    ?? snap.windows.first(where: { $0.id.contains(wantClaude ? "claude" : "gemini") && $0.kind == .weekly })
                let otherFive = otherGroup?.windows.first(where: { $0.kind == .fiveHour })
                let metrics = ActivityRingMetrics(
                    outerPercent: five?.usedPercent ?? 0,
                    middlePercent: weekly?.usedPercent ?? 0,
                    innerPercent: otherFive?.usedPercent ?? 0
                )
                return StatusBarResolvedDisplay(
                    source: source,
                    title: source.displayTitle,
                    shortLabel: source.shortLabel,
                    usedPercent: five?.usedPercent,
                    metrics: metrics,
                    snapshot: snap
                )
            }

        case .autoHighest:
            if let tightest = visibleSnapshots.max(by: { $0.highestUsedPercent < $1.highestUsedPercent }) {
                let maxWin = tightest.windows.max(by: { $0.usedPercent < $1.usedPercent }) ?? tightest.primaryWindow
                return StatusBarResolvedDisplay(
                    source: .autoHighest,
                    title: tightest.displayName,
                    shortLabel: tightest.id.shortName,
                    usedPercent: maxWin?.usedPercent,
                    metrics: ActivityRingMetrics.from(snapshot: tightest),
                    snapshot: tightest
                )
            }

        default:
            if let id = source.providerID,
               let snap = snapshots[id],
               (!snap.windows.isEmpty || snap.activeContext != nil) {
                return StatusBarResolvedDisplay(
                    source: source,
                    title: snap.displayName,
                    shortLabel: source.shortLabel,
                    usedPercent: snap.primaryWindow?.usedPercent,
                    metrics: ActivityRingMetrics.from(snapshot: snap),
                    snapshot: snap
                )
            }
        }

        // Fallback if the selected provider isn't currently connected/installed yet
        if let first = visibleSnapshots.first {
            return StatusBarResolvedDisplay(
                source: source,
                title: first.displayName,
                shortLabel: first.id.shortName,
                usedPercent: first.primaryWindow?.usedPercent,
                metrics: ActivityRingMetrics.from(snapshot: first),
                snapshot: first
            )
        }

        return StatusBarResolvedDisplay(
            source: source,
            title: source.displayTitle,
            shortLabel: source.shortLabel,
            usedPercent: nil,
            metrics: ActivityRingMetrics(outerPercent: 0, middlePercent: 0, innerPercent: 0),
            snapshot: nil
        )
    }

    /// Snapshot driving compact single-source widgets.
    public func menuBarPrimarySnapshot() -> QuotaSnapshot? {
        resolvedStatusBarDisplay().snapshot
    }

    public func trendBuckets(for id: ProviderID, days: Int = 7) -> [DailyTrendBucket] {
        historyStore.dailyTrends(for: id, days: days)
    }

    public func setCompactRange(_ range: AnalyticsTimeRange) {
        compactAnalyticsRange = range
        Task { await refreshAnalytics(syncDisk: false) }
    }

    public func setDashboardRange(_ range: AnalyticsTimeRange) {
        dashboardRange = range
        Task { await refreshAnalytics(syncDisk: false) }
    }

    public func setDashboardProviderFilter(_ filter: Set<ProviderID>?) {
        dashboardProviderFilter = filter
        Task { await refreshAnalytics(syncDisk: false) }
    }

    public func refreshAnalytics(syncDisk: Bool = true) async {
        isIndexingAnalytics = true
        let indexer = logIndexer
        let engine = analyticsEngine
        let includeT3 = settings.includeT3AntigravityLogs
        let cRange = compactAnalyticsRange
        let dRange = dashboardRange
        let dFilter = dashboardProviderFilter

        let (compactRep, dashRep) = await Task.detached(priority: .utility) {
            if syncDisk {
                _ = indexer.syncIfNeeded(includeT3AntigravityLogs: includeT3)
            }
            let now = Date()
            let c = engine.buildReport(range: cRange, providers: nil, now: now)
            let d = engine.buildReport(range: dRange, providers: dFilter, now: now)
            return (c, d)
        }.value

        compactUsageReport = compactRep
        dashboardReport = dashRep
        isIndexingAnalytics = false
    }

    @discardableResult
    public func testAndConnect(provider id: ProviderID) async -> QuotaSnapshot {
        guard let provider = registry.provider(for: id) else {
            return QuotaSnapshot(id: id, displayName: id.defaultTitle, health: .error)
        }
        var next = settings
        next.enabledProviders.insert(id)
        settings = next
        settingsStore.save(next)

        let now = Date()
        let ctx = ProviderContext(settings: next, secrets: secrets, now: now)
        do {
            let snap = try await provider.fetchSnapshot(context: ctx)
            let recorded = await poller.recordSuccess(snap, now: now)
            snapshots[id] = recorded
            snapshotCacheStore.saveAll(snapshots)
            widgetStore.write(snapshots: visibleConnectedSnapshots(), percentDisplayMode: settings.percentDisplayMode)
            return recorded
        } catch {
            let failed = await poller.recordFailure(id, error: error, now: now)
            snapshots[id] = failed
            return failed
        }
    }

    public func refreshProvider(_ id: ProviderID, force: Bool = true) async {
        guard settings.enabledProviders.contains(id),
              let provider = registry.provider(for: id) else {
            return
        }
        if inFlightProviders.contains(id) {
            if force {
                pendingForceProviders.insert(id)
            }
            return
        }
        inFlightProviders.insert(id)

        let now = Date()
        let currentSettings = settings
        let interval = max(currentSettings.refreshIntervalSeconds, provider.minimumRefreshInterval)
        let shouldRun = await poller.shouldPoll(id, now: now, interval: interval, force: force)
        guard shouldRun else {
            inFlightProviders.remove(id)
            return
        }

        let ctx = ProviderContext(settings: currentSettings, secrets: secrets, now: now)
        let snap: QuotaSnapshot
        do {
            let fetched = try await provider.fetchSnapshot(context: ctx)
            snap = await poller.recordSuccess(fetched, now: now)
        } catch {
            snap = await poller.recordFailure(id, error: error, now: now)
        }

        historyStore.record(snapshot: snap)
        let samples = historyStore.recentSamples(for: id, within: 5400, now: now)
        let forecast = burnEngine.forecast(for: snap, samples: samples, now: now)
        let enriched = snap.withForecast(forecast)

        var updated = snapshots
        updated[id] = enriched
        snapshots = updated
        lastUpdatedAt = now
        snapshotCacheStore.saveAll(updated)
        widgetStore.write(
            snapshots: Self.filterVisibleSnapshots(orderedEnabledProviders().compactMap { updated[$0] }),
            percentDisplayMode: settings.percentDisplayMode
        )

        let events = alertEvaluator.evaluate(snapshot: enriched, settings: currentSettings)
        for ev in events {
            await notifier.deliver(ev)
        }

        inFlightProviders.remove(id)
        if pendingForceProviders.remove(id) != nil {
            await refreshProvider(id, force: true)
        }
    }

    public func refreshAll(force: Bool = false) async {
        if isRefreshing {
            if force {
                pendingForcedRefreshAll = true
            }
            return
        }
        isRefreshing = true

        let now = Date()
        let activeIDs = orderedEnabledProviders()
        let currentSettings = settings
        let ctx = ProviderContext(settings: currentSettings, secrets: secrets, now: now)

        var updatedSnapshots = snapshots

        await withTaskGroup(of: (ProviderID, QuotaSnapshot?).self) { group in
            for id in activeIDs {
                guard let provider = registry.provider(for: id) else { continue }
                let interval = max(currentSettings.refreshIntervalSeconds, provider.minimumRefreshInterval)

                group.addTask {
                    let shouldRun = await self.poller.shouldPoll(id, now: now, interval: interval, force: force)
                    guard shouldRun else { return (id, nil) }

                    do {
                        let snap = try await provider.fetchSnapshot(context: ctx)
                        let recorded = await self.poller.recordSuccess(snap, now: now)
                        return (id, recorded)
                    } catch {
                        let fallback = await self.poller.recordFailure(id, error: error, now: now)
                        return (id, fallback)
                    }
                }
            }

            for await (id, maybeSnap) in group {
                guard let snap = maybeSnap else { continue }
                historyStore.record(snapshot: snap)
                let samples = historyStore.recentSamples(for: id, within: 5400, now: now)
                let forecast = burnEngine.forecast(for: snap, samples: samples, now: now)
                let enriched = snap.withForecast(forecast)
                updatedSnapshots[id] = enriched

                let events = alertEvaluator.evaluate(snapshot: enriched, settings: currentSettings)
                for ev in events {
                    await notifier.deliver(ev)
                }
            }
        }

        for key in updatedSnapshots.keys where !currentSettings.enabledProviders.contains(key) {
            updatedSnapshots.removeValue(forKey: key)
        }

        snapshots = updatedSnapshots
        lastUpdatedAt = now
        snapshotCacheStore.saveAll(updatedSnapshots)
        widgetStore.write(snapshots: Self.filterVisibleSnapshots(orderedEnabledProviders().compactMap { updatedSnapshots[$0] }), percentDisplayMode: settings.percentDisplayMode)

        isRefreshing = false
        if pendingForcedRefreshAll {
            pendingForcedRefreshAll = false
            await refreshAll(force: true)
        }
    }

    private func startTimerLoop() {
        timerTask?.cancel()
        let interval = max(25, settings.refreshIntervalSeconds)
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(min(30, interval)))
                if Task.isCancelled { break }
                await self?.refreshAll(force: false)
                await self?.refreshAnalytics(syncDisk: true)
            }
        }
    }
}
