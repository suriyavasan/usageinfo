import XCTest
@testable import UsageInfoCore

final class AnalyticsAndZeroSignInTests: XCTestCase {
    func testClaudeCachedUsageUtilizationParsingPreservesFetchedAtAndScopes() throws {
        let json = """
        {
          "fetchedAtMs": 1796070585145,
          "utilization": {
            "five_hour": { "utilization": 2, "resets_at": "2026-11-30T21:39:59.984632+00:00" },
            "seven_day": { "utilization": 14, "resets_at": "2026-12-05T07:59:59.984651+00:00" },
            "limits": [
              {
                "kind": "weekly_scoped",
                "percent": 6,
                "resets_at": "2026-12-05T07:59:59.984779+00:00",
                "scope": { "model": { "display_name": "Fable" } }
              }
            ],
            "seven_day_breakdown": {
              "rows": [
                { "key": "claude_code", "display_name": "Claude Code", "percent": 80, "percent_of_limit": 11 },
                { "key": "cowork", "display_name": "Cowork", "percent": 19, "percent_of_limit": 3 },
                { "key": "chat", "display_name": "Chats", "percent": 1, "percent_of_limit": 0 }
              ]
            },
            "spend": { "used": { "amount_minor": 250, "exponent": 2 }, "enabled": true }
          }
        }
        """.data(using: .utf8)!

        let cached = try JSONDecoder().decode(ClaudeCachedUtilizationEntry.self, from: json)
        let now = Date(timeIntervalSince1970: 1_796_070_700)
        let snap = ClaudeProvider.buildSnapshot(
            bridge: nil,
            cachedUtil: cached,
            remoteUsage: nil,
            logSummary: nil,
            settings: UsageInfoSettings(),
            source: .localCache,
            now: now
        )

        XCTAssertEqual(snap.windows.count, 2)
        XCTAssertEqual(snap.windows[0].usedPercent, 2.0, accuracy: 0.01)
        XCTAssertEqual(snap.windows[1].usedPercent, 14.0, accuracy: 0.01)
        XCTAssertEqual(snap.scopedLimits.first?.scopeLabel, "Fable")
        XCTAssertEqual(snap.scopedLimits.first?.usedPercent ?? -1, 6.0, accuracy: 0.01)
        XCTAssertEqual(snap.surfaceBreakdown.count, 3)
        XCTAssertEqual(snap.surfaceBreakdown.first?.displayName, "Claude Code")
        XCTAssertEqual(snap.extraSpend?.usedUSD ?? -1, 2.50, accuracy: 0.01)
        // Must preserve upstream fetchedAtMs rather than faking current timestamp
        XCTAssertEqual(snap.fetchedAt.timeIntervalSince1970, 1_796_070_585.145, accuracy: 0.01)
    }

    func testClaudeJSONLStreamingChunkDeduplication() {
        let jsonl = """
        {"type":"assistant","requestId":"req_1","sessionId":"s1","timestamp":"2026-11-30T10:00:01Z","message":{"id":"msg_1","model":"claude-opus-5-5","usage":{"input_tokens":100,"cache_creation_input_tokens":200,"cache_read_input_tokens":5000,"output_tokens":50}}}
        {"type":"assistant","requestId":"req_1","sessionId":"s1","timestamp":"2026-11-30T10:00:02Z","message":{"id":"msg_1","model":"claude-opus-5-5","usage":{"input_tokens":100,"cache_creation_input_tokens":200,"cache_read_input_tokens":5000,"output_tokens":120}}}
        """
        let events = IncrementalLogIndexer.parseClaudeContent(jsonl, fallbackSessionID: "s1")
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].outputTokens, 120)
        XCTAssertEqual(events[0].cacheReadTokens, 5000)
    }

    func testCodexAndAntigravityParsing() {
        let agy = """
        {"step_index":1,"created_at":"2026-11-30T16:44:17Z","model":"gemini-3.8-flash-high","input_tokens":10000,"cache_read_tokens":5000,"output_tokens":500}
        {"step_index":2,"created_at":"2026-11-30T16:45:00Z","input_tokens":2000,"cache_read_tokens":8000,"output_tokens":200}
        """
        let agyEvents = IncrementalLogIndexer.parseAntigravityContent(agy, conversationID: "conv-1")
        XCTAssertEqual(agyEvents.count, 2)
        XCTAssertEqual(agyEvents[1].model, "gemini-3.8-flash-high")

        let codex = """
        {"type":"turn_context","payload":{"model":"gpt-5-codex"}}
        {"type":"event_msg","timestamp":"2026-11-30T12:00:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":1000},"last_token_usage":{"input_tokens":800,"cached_input_tokens":300,"output_tokens":200}}}}
        {"type":"event_msg","timestamp":"2026-11-30T12:00:01Z","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":1000},"last_token_usage":{"input_tokens":800,"cached_input_tokens":300,"output_tokens":200}}}}
        """
        let codexEvents = IncrementalLogIndexer.parseCodexContent(codex, sessionID: "c1", fallbackDate: Date())
        XCTAssertEqual(codexEvents.count, 1)
        XCTAssertEqual(codexEvents[0].inputTokens, 500) // uncached = 800 - 300
        XCTAssertEqual(codexEvents[0].cacheReadTokens, 300)
    }

    func testPricingAndAnalyticsQueryEngineAcrossRanges() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = SQLiteAnalyticsStore(databaseURL: tmpDir.appendingPathComponent("analytics.sqlite"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let ev1 = IndexedUsageEvent(
            dedupKey: "k1",
            provider: .claude,
            model: "claude-opus-5-5",
            sessionID: "sess-a",
            timestamp: now.addingTimeInterval(-3600),
            inputTokens: 1_000_000,
            cacheReadTokens: 1_000_000,
            cacheWriteTokens: 0,
            outputTokens: 500_000
        )
        let ev2 = IndexedUsageEvent(
            dedupKey: "k2",
            provider: .antigravity,
            model: "gemini-3.8-flash-high",
            sessionID: "sess-b",
            timestamp: now.addingTimeInterval(-10 * 86_400),
            inputTokens: 1_000_000,
            cacheReadTokens: 0,
            cacheWriteTokens: 0,
            outputTokens: 1_000_000
        )
        store.replaceEvents(forFilePath: "/tmp/a.jsonl", provider: .claude, mtime: 100, size: 100, events: [ev1])
        store.replaceEvents(forFilePath: "/tmp/b.jsonl", provider: .antigravity, mtime: 100, size: 100, events: [ev2])

        let engine = AnalyticsQueryEngine(store: store, pricing: ModelPricingCatalog(overrides: [:]))

        // 24h includes only ev1
        let r24 = engine.buildReport(range: .past24h, now: now)
        XCTAssertEqual(r24.totals.sessionCount, 1)
        XCTAssertEqual(r24.series.count, 24) // 24 hourly buckets for 1 active provider
        // Opus 5.5: $4 input + $0.20 cacheRead + $10 output = $14.20; savings = $4.00 - $0.20 = $3.80
        XCTAssertEqual(r24.totals.totalCostUSD, 14.20, accuracy: 0.01)
        XCTAssertEqual(r24.totals.cacheSavingsUSD, 3.80, accuracy: 0.01)

        // 30d includes ev1 + ev2
        let r30 = engine.buildReport(range: .days30, now: now)
        XCTAssertEqual(r30.totals.sessionCount, 2)
        XCTAssertEqual(r30.providerShares.count, 2)
        XCTAssertEqual(r30.series.count, 60) // 30 days x 2 providers
        XCTAssertEqual(r30.modelBreakdown.first?.model, "claude-opus-5-5")
    }

    func testResetPhraseFormattingAvoidsResetsInNow() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(QuotaFormatter.formatResetPhrase(now, from: now), "Resets soon")
        XCTAssertEqual(QuotaFormatter.formatResetPhrase(now.addingTimeInterval(-30), from: now), "Resets soon")
        XCTAssertEqual(QuotaFormatter.formatResetPhrase(now.addingTimeInterval(-300), from: now), "Window reset")
        XCTAssertEqual(QuotaFormatter.formatResetPhrase(now.addingTimeInterval(1500), from: now), "Resets in 25m")
    }

    func testStatusBarSourceResolutionSwitchesProvidersAndModelGroups() throws {
        let claudeSnap = QuotaSnapshot(
            id: .claude,
            displayName: "Claude Code",
            windows: [
                QuotaWindow(kind: .fiveHour, label: "5-Hour Window", usedPercent: 12),
                QuotaWindow(kind: .weekly, label: "Weekly", usedPercent: 34)
            ]
        )
        let agySnap = QuotaSnapshot(
            id: .antigravity,
            displayName: "Antigravity Usage",
            windows: [
                QuotaWindow(id: "fiveHour-claude", kind: .fiveHour, label: "Claude · 5-Hour", usedPercent: 95),
                QuotaWindow(id: "weekly-claude", kind: .weekly, label: "Claude · Weekly", usedPercent: 50),
                QuotaWindow(id: "fiveHour-gemini", kind: .fiveHour, label: "Gemini · 5-Hour", usedPercent: 40),
                QuotaWindow(id: "weekly-gemini", kind: .weekly, label: "Gemini · Weekly", usedPercent: 10)
            ],
            windowGroups: [
                QuotaWindowGroup(id: "claude-models", title: "Claude Models", windows: [
                    QuotaWindow(id: "fiveHour-claude", kind: .fiveHour, label: "5-Hour Window", usedPercent: 95),
                    QuotaWindow(id: "weekly-claude", kind: .weekly, label: "Weekly", usedPercent: 50)
                ]),
                QuotaWindowGroup(id: "gemini-models", title: "Gemini Models", windows: [
                    QuotaWindow(id: "fiveHour-gemini", kind: .fiveHour, label: "5-Hour Window", usedPercent: 40),
                    QuotaWindow(id: "weekly-gemini", kind: .weekly, label: "Weekly", usedPercent: 10)
                ])
            ]
        )
        let map: [ProviderID: QuotaSnapshot] = [.claude: claudeSnap, .antigravity: agySnap]
        let visible = [claudeSnap, agySnap]

        let rClaude = UsageCoordinator.resolveStatusBarDisplay(source: .claude, snapshots: map, visibleSnapshots: visible)
        XCTAssertEqual(rClaude.usedPercent ?? -1, 12, accuracy: 0.01)

        let rAgyClaude = UsageCoordinator.resolveStatusBarDisplay(source: .antigravityClaude, snapshots: map, visibleSnapshots: visible)
        XCTAssertEqual(rAgyClaude.usedPercent ?? -1, 95, accuracy: 0.01)
        XCTAssertEqual(rAgyClaude.metrics.middlePercent, 50, accuracy: 0.01)

        let rAgyGemini = UsageCoordinator.resolveStatusBarDisplay(source: .antigravityGemini, snapshots: map, visibleSnapshots: visible)
        XCTAssertEqual(rAgyGemini.usedPercent ?? -1, 40, accuracy: 0.01)
        XCTAssertEqual(rAgyGemini.metrics.middlePercent, 10, accuracy: 0.01)

        let rAuto = UsageCoordinator.resolveStatusBarDisplay(source: .autoHighest, snapshots: map, visibleSnapshots: visible)
        XCTAssertEqual(rAuto.usedPercent ?? -1, 95, accuracy: 0.01)

        // Legacy settings with multiProviderPills migrate cleanly to singleIcon + matching statusBarSource
        let legacyData = Data(#"{"primaryProvider":"claude","menuBarDisplayMode":"multiProviderPills"}"#.utf8)
        let decoded = try JSONDecoder().decode(UsageInfoSettings.self, from: legacyData)
        XCTAssertEqual(decoded.statusBarIconMode, .singleIcon)
        XCTAssertEqual(decoded.statusBarSource, .claude)

        // Multi-limit toggle preserves canonical order and keeps at least 1 active limit
        var multiSettings = UsageInfoSettings(statusBarMultiSources: [.claude], statusBarIconMode: .multipleIcons)
        multiSettings.toggleOrSelectInStatusBar(.cursor)
        multiSettings.toggleOrSelectInStatusBar(.antigravityGemini)
        XCTAssertEqual(multiSettings.statusBarMultiSources, [.claude, .antigravityGemini, .cursor])
        multiSettings.toggleOrSelectInStatusBar(.claude)
        multiSettings.toggleOrSelectInStatusBar(.cursor)
        XCTAssertEqual(multiSettings.statusBarMultiSources, [.antigravityGemini])
        // Last remaining item is protected from accidental removal
        multiSettings.toggleOrSelectInStatusBar(.antigravityGemini)
        XCTAssertEqual(multiSettings.statusBarMultiSources, [.antigravityGemini])
    }
}
