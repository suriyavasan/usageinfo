import XCTest
@testable import UsageInfoCore

final class EngineResilienceTests: XCTestCase {
    func testAdaptivePollerBackoffAndEmptyWindowCachePreservation() async {
        let poller = AdaptivePoller()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        let cached = QuotaSnapshot(
            id: .antigravity,
            displayName: "Antigravity Usage",
            windows: [QuotaWindow(kind: .fiveHour, label: "5-Hour Window (Gemini)", usedPercent: 55)],
            fetchedAt: t0
        )
        _ = await poller.recordSuccess(cached, now: t0)

        // When IDE closes and returns empty windows, poller preserves cached windows as stale with original fetchedAt!
        let closedEmpty = QuotaSnapshot(
            id: .antigravity,
            displayName: "Antigravity Usage",
            windows: [],
            health: .stale,
            statusMessage: "IDE closed",
            fetchedAt: t0.addingTimeInterval(300)
        )
        let preserved = await poller.recordSuccess(closedEmpty, now: t0.addingTimeInterval(300))
        XCTAssertEqual(preserved.health, .stale)
        XCTAssertEqual(preserved.windows.count, 1)
        XCTAssertEqual(preserved.windows[0].usedPercent, 55, accuracy: 0.01)
        XCTAssertEqual(preserved.fetchedAt, t0)

        // Rate limited -> preserves cached metrics as stale and enforces cooldown
        let stale = await poller.recordFailure(.antigravity, error: ProviderFetchError.rateLimited(retryAfter: 180), now: t0.addingTimeInterval(360))
        XCTAssertEqual(stale.health, .stale)
        XCTAssertEqual(stale.primaryWindow?.usedPercent ?? -1, 55, accuracy: 0.01)

        let pollDuringCooldown = await poller.shouldPoll(.antigravity, now: t0.addingTimeInterval(400), interval: 30)
        XCTAssertFalse(pollDuringCooldown)

        // System sleep suppresses polling
        await poller.setSystemAsleep(true)
        let pollDuringSleep = await poller.shouldPoll(.antigravity, now: t0.addingTimeInterval(800), interval: 30)
        XCTAssertFalse(pollDuringSleep)
    }

    func testVisibilityFilterHidesUnconfiguredSnapshots() {
        let claudeLive = QuotaSnapshot(
            id: .claude,
            displayName: "Claude Usage",
            windows: [QuotaWindow(kind: .fiveHour, label: "5-Hour Window", usedPercent: 20)]
        )
        let cursorEmpty = QuotaSnapshot(
            id: .cursor,
            displayName: "Cursor Usage",
            windows: [],
            health: .unconfigured,
            statusMessage: "Enable Cursor"
        )
        let visible = UsageCoordinator.filterVisibleSnapshots([claudeLive, cursorEmpty])
        XCTAssertEqual(visible.map(\.id), [.claude])
    }

    func testSnapshotCacheStoreRoundTrip() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let cacheFile = tmpDir.appendingPathComponent("cache.json")
        let cache = SnapshotCacheStore(fileURL: cacheFile)

        let live = QuotaSnapshot(
            id: .claude,
            displayName: "Claude Usage",
            planBadge: "Pro",
            windows: [QuotaWindow(kind: .fiveHour, label: "5-Hour Window", usedPercent: 32)],
            fetchedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let empty = QuotaSnapshot(id: .cursor, displayName: "Cursor Usage", windows: [])

        cache.saveAll([.claude: live, .cursor: empty])
        let loaded = cache.loadAll()

        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[.claude]?.windows.first?.usedPercent ?? -1, 32, accuracy: 0.01)
        XCTAssertNil(loaded[.cursor])
    }

    func testActivityRingsClampingAndPanelAnchorGeometry() {
        let clamped = ActivityRingMetrics(outerPercent: -12, middlePercent: 54, innerPercent: 140)
        XCTAssertEqual(clamped.outerPercent, 0)
        XCTAssertEqual(clamped.middlePercent, 54)
        XCTAssertEqual(clamped.innerPercent, 100)

        let snap = QuotaSnapshot(
            id: .claude,
            displayName: "Claude Usage",
            windows: [
                QuotaWindow(kind: .fiveHour, label: "5h", usedPercent: 25),
                QuotaWindow(kind: .weekly, label: "Wk", usedPercent: 60)
            ],
            activeContext: ContextUsage(projectName: "demo", usedTokens: 50_000, usableTokens: 100_000, updatedAt: Date())
        )
        let metrics = ActivityRingMetrics.from(snapshot: snap)
        XCTAssertEqual(metrics.outerPercent, 25, accuracy: 0.01)
        XCTAssertEqual(metrics.middlePercent, 60, accuracy: 0.01)
        XCTAssertEqual(metrics.innerPercent, 50, accuracy: 0.01)

        // Model-scoped limit (Claude "Fable Weekly") takes the inner ring over context.
        let scopedSnap = QuotaSnapshot(
            id: .claude,
            displayName: "Claude Usage",
            windows: snap.windows,
            scopedLimits: [ScopedQuotaWindow(scopeLabel: "Fable", usedPercent: 6)],
            activeContext: snap.activeContext
        )
        XCTAssertEqual(ActivityRingMetrics.from(snapshot: scopedSnap).innerPercent, 6, accuracy: 0.01)

        // Status button near top-right corner of 1440x900 screen -> panel must stay below button and inside right edge!
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 870)
        let btn = CGRect(x: 1380, y: 874, width: 46, height: 24)
        let frame = PanelAnchorGeometry.anchoredFrame(
            buttonScreenFrame: btn,
            contentSize: CGSize(width: 356, height: 420),
            visibleScreenFrame: screen
        )
        XCTAssertLessThanOrEqual(frame.maxX, screen.maxX - 8)
        XCTAssertLessThan(frame.maxY, btn.minY)
        XCTAssertGreaterThanOrEqual(frame.minY, screen.minY + 8)
    }

    func testBurnRateEngineAndNotificationsAndSQLite() throws {
        let engine = BurnRateEngine()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = t0.addingTimeInterval(4 * 3600)
        let samples = [
            QuotaSamplePoint(provider: .claude, timestamp: t0.addingTimeInterval(-1800), primaryPercent: 20),
            QuotaSamplePoint(provider: .claude, timestamp: t0, primaryPercent: 50)
        ]
        let snap = QuotaSnapshot(
            id: .claude,
            displayName: "Claude Usage",
            windows: [QuotaWindow(kind: .fiveHour, label: "5-Hour Window", usedPercent: 50, resetsAt: reset)],
            fetchedAt: t0
        )
        let forecast = engine.forecast(for: snap, samples: samples, now: t0)
        XCTAssertEqual(forecast?.percentPerHour ?? 0, 60.0, accuracy: 0.5)

        let evaluator = NotificationEvaluator()
        let settings = UsageInfoSettings(warningThresholdPercent: 75, criticalThresholdPercent: 90)
        let warn = QuotaSnapshot(id: .claude, displayName: "Claude", windows: [QuotaWindow(id: "5h", kind: .fiveHour, label: "5-Hour", usedPercent: 78)])
        XCTAssertEqual(evaluator.evaluate(snapshot: warn, settings: settings).count, 1)
        XCTAssertEqual(evaluator.evaluate(snapshot: warn, settings: settings).count, 0)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = SQLiteHistoryStore(databaseURL: tmpDir.appendingPathComponent("h.sqlite"))
        store.record(snapshot: snap)
        XCTAssertEqual(store.recentSamples(for: .claude, within: 3600, now: t0.addingTimeInterval(60)).count, 1)
    }
}
