import XCTest
@testable import UsageInfoCore

final class ProviderParserTests: XCTestCase {
    private let settings = UsageInfoSettings()
    private let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

    func testClaudeBridgeAndRemoteUsageParsing() throws {
        let bridgeJSON = """
        {
          "model": { "id": "claude-opus-5-5", "display_name": "Claude Opus 5.5" },
          "workspace": { "current_dir": "/Users/dev/usageinfo", "project_dir": "/Users/dev/usageinfo" },
          "rate_limits": {
            "five_hour": { "used_percentage": 20.0, "resets_at": 1800017640 },
            "seven_day": { "used_percentage": 51.0, "resets_at": 1800259140 }
          },
          "context_window": {
            "context_window_size": 200000,
            "current_usage": {
              "input_tokens": 12000,
              "cache_creation_input_tokens": 15000,
              "cache_read_input_tokens": 40000,
              "output_tokens": 3000
            }
          },
          "updated_at": 1799999900
        }
        """.data(using: .utf8)!

        let bridge = try JSONDecoder().decode(ClaudeStatusBridgePayload.self, from: bridgeJSON)
        let logSummary = ClaudeProvider.ClaudeLogSummary(activityMessages: 6, activityTokens: 753_200, latestContext: nil)
        let snap = ClaudeProvider.buildSnapshot(bridge: bridge, remoteUsage: nil, logSummary: logSummary, settings: settings, now: fixedNow)

        XCTAssertEqual(snap.id, .claude)
        XCTAssertEqual(snap.windows.count, 2)
        XCTAssertEqual(snap.windows[0].usedPercent, 20.0, accuracy: 0.01)
        XCTAssertEqual(snap.windows[1].usedPercent, 51.0, accuracy: 0.01)
        XCTAssertEqual(snap.activeContext?.usedTokens, 67_000)
        XCTAssertEqual(snap.todayStats?.messageCount, 6)

        // Zero-terminal claude.ai / OAuth usage endpoint response overrides bridge
        let remoteJSON = """
        {
          "five_hour": { "utilization": 34.5, "resets_at": "2027-01-15T12:00:00Z" },
          "seven_day": { "utilization": 62.0, "resets_at": "2027-01-20T00:00:00Z" }
        }
        """.data(using: .utf8)!
        let remote = try JSONDecoder().decode(ClaudeRemoteUsageResponse.self, from: remoteJSON)
        let remoteSnap = ClaudeProvider.buildSnapshot(bridge: nil, remoteUsage: remote, logSummary: logSummary, settings: settings, source: .api, now: fixedNow)
        XCTAssertEqual(remoteSnap.windows[0].usedPercent, 34.5, accuracy: 0.01)
        XCTAssertEqual(remoteSnap.windows[1].usedPercent, 62.0, accuracy: 0.01)
        XCTAssertEqual(remoteSnap.source, .api)
    }

    func testClaudeRolling24hJSONLAndDynamicContext() {
        let iso = ISO8601DateFormatter()
        // 2 hours ago (yesterday if near midnight, still within rolling 24h)
        let twoHoursAgo = iso.string(from: fixedNow.addingTimeInterval(-7200))
        let thirtyHoursAgo = iso.string(from: fixedNow.addingTimeInterval(-30 * 3600))
        let jsonl = """
        {"type":"user","timestamp":"\(thirtyHoursAgo)","cwd":"/Users/dev/old"}
        {"type":"user","timestamp":"\(twoHoursAgo)","cwd":"/Users/dev/usagebar"}
        {"type":"assistant","timestamp":"\(twoHoursAgo)","cwd":"/Users/dev/usagebar","message":{"model":"claude-sonnet-5-5","usage":{"input_tokens":500,"cache_creation_input_tokens":1500,"cache_read_input_tokens":190000,"output_tokens":1200}}}
        """

        let cutoff24h = fixedNow.addingTimeInterval(-86_400)
        let parsed = ClaudeProvider.parseClaudeJSONL(content: jsonl, cutoff: cutoff24h)
        XCTAssertEqual(parsed.activityMessages, 1) // 30h ago excluded, 2h ago included
        XCTAssertEqual(parsed.activityTokens, 193_200)
        XCTAssertEqual(parsed.latestContext?.projectName, "usagebar")
        // Used > 185K promotes usable window to 1M instead of false 0 left
        XCTAssertEqual(parsed.latestContext?.usableTokens, 1_000_000)
    }

    func testCodexWhamAndSessionJSONLParsing() throws {
        let whamJSON = """
        {
          "plan_type": "plus",
          "rate_limit": {
            "primary_window": { "used_percent": 28.0, "limit_window_seconds": 18000, "reset_after_seconds": 13500 },
            "secondary_window": { "used_percent": 46.0, "limit_window_seconds": 604800, "reset_after_seconds": 259200 }
          }
        }
        """.data(using: .utf8)!

        let wham = try JSONDecoder().decode(CodexWhamUsageResponse.self, from: whamJSON)
        let snap = CodexProvider.buildSnapshot(wham: wham, logSummary: nil, settings: settings, now: fixedNow)

        XCTAssertEqual(snap.planBadge, "Plus")
        XCTAssertEqual(snap.windows.count, 2)
        XCTAssertEqual(snap.windows[0].usedPercent, 28.0, accuracy: 0.01)

        let sessionJSONL = """
        {"type":"session_meta","payload":{"cwd":"/tmp/demo-app"}}
        {"type":"response_item","payload":{"type":"message","role":"user"}}
        {"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":78.0,"window_minutes":43200,"resets_at":1800500000}},"info":{"total_token_usage":{"total_tokens":120000},"last_token_usage":{"input_tokens":4000,"cached_input_tokens":2000},"model_context_window":192000}}}
        """
        let logSummary = CodexProvider.parseCodexSessionJSONL(content: sessionJSONL, fileMtime: fixedNow, isWithinWindow: true)
        XCTAssertEqual(logSummary.primaryPercent ?? -1, 78.0, accuracy: 0.01)
        XCTAssertEqual(logSummary.activityMessages, 1)
        XCTAssertEqual(logSummary.activityTokens, 120_000)
    }

    func testAntigravityLoopbackAndCloudFallbackParsing() throws {
        // 1. Primary RetrieveUserQuotaSummary (two containers: Claude Models 5h+Weekly, Gemini Models 5h+Weekly, no Prompt Credits)
        let summaryJSON = """
        {
          "response": {
            "groups": [
              {
                "displayName": "Gemini Models",
                "buckets": [
                  { "bucketId": "gemini-weekly", "window": "weekly", "remainingFraction": 0.88, "resetTime": "2026-12-08T06:26:48Z" },
                  { "bucketId": "gemini-5h", "window": "5h", "remainingFraction": 0.54, "resetTime": "2026-12-01T11:26:48Z" }
                ]
              },
              {
                "displayName": "Claude and GPT models",
                "buckets": [
                  { "bucketId": "3p-weekly", "window": "weekly", "remainingFraction": 0.50, "resetTime": "2026-12-08T07:36:30Z" },
                  { "bucketId": "3p-5h", "window": "5h", "remainingFraction": 0.0, "resetTime": "2026-12-01T12:36:30Z" }
                ]
              }
            ]
          }
        }
        """.data(using: .utf8)!

        let summary = try JSONDecoder().decode(AntigravityQuotaSummaryResponse.self, from: summaryJSON)
        let summarySnap = AntigravityProvider.buildSnapshotFromQuotaSummary(
            summary: summary,
            planName: "Pro",
            settings: settings,
            now: fixedNow
        )
        XCTAssertEqual(summarySnap.windowGroups.count, 2)
        // Gemini Models is primary for Antigravity (drives top tray icon & primaryWindow)
        XCTAssertEqual(summarySnap.windowGroups[0].title, "Gemini Models")
        XCTAssertEqual(summarySnap.windowGroups[0].windows.map(\.kind), [.fiveHour, .weekly])
        XCTAssertEqual(summarySnap.windowGroups[0].windows[0].usedPercent, 46.0, accuracy: 0.1)
        XCTAssertEqual(summarySnap.windowGroups[0].windows[1].usedPercent, 12.0, accuracy: 0.1)
        XCTAssertEqual(summarySnap.primaryWindow?.id, AntigravityProvider.geminiFiveHourWindowID)
        XCTAssertEqual(summarySnap.secondaryWindow?.id, AntigravityProvider.geminiWeeklyWindowID)

        XCTAssertEqual(summarySnap.windowGroups[1].title, "Claude Models")
        XCTAssertEqual(summarySnap.windowGroups[1].windows.map(\.kind), [.fiveHour, .weekly])
        XCTAssertEqual(summarySnap.windowGroups[1].windows[0].usedPercent, 100.0, accuracy: 0.1)
        XCTAssertEqual(summarySnap.windowGroups[1].windows[1].usedPercent, 50.0, accuracy: 0.1)
        XCTAssertFalse(summarySnap.windows.contains { $0.kind == .credits })

        // 2. Fallback GetUserStatus (two containers without Prompt Credits)
        let loopbackJSON = """
        {
          "userStatus": {
            "planStatus": {
              "planInfo": { "planName": "Pro", "monthlyPromptCredits": 50000, "monthlyFlowCredits": 150000 },
              "availablePromptCredits": 25000,
              "availableFlowCredits": 100000
            },
            "cascadeModelConfigData": {
              "clientModelConfigs": [
                { "label": "Gemini 4 Neon (High)", "quotaInfo": { "remainingFraction": 0.48, "resetTime": "2026-12-01T04:00:00Z" } },
                { "label": "Claude Opus 5.5 (High)", "quotaInfo": { "remainingFraction": 0.85, "resetTime": "2026-12-01T05:00:00Z" } }
              ]
            }
          }
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(AntigravityUserStatusResponse.self, from: loopbackJSON)
        let snap = AntigravityProvider.buildSnapshot(response: decoded, settings: settings, now: fixedNow)
        XCTAssertEqual(snap.windowGroups.count, 2)
        XCTAssertEqual(snap.windowGroups[0].title, "Gemini Models")
        XCTAssertEqual(snap.windowGroups[1].title, "Claude Models")
        XCTAssertEqual(snap.windows.count, 2)
        XCTAssertEqual(snap.windows[0].id, AntigravityProvider.geminiFiveHourWindowID)
        XCTAssertEqual(snap.windows[0].usedPercent, 52.0, accuracy: 0.1)
        XCTAssertEqual(snap.windows[1].id, AntigravityProvider.claudeFiveHourWindowID)
        XCTAssertEqual(snap.windows[1].usedPercent, 15.0, accuracy: 0.1)

        // 3. Cloud OAuth fallback when Antigravity.app is closed
        let cloudJSON = """
        {
          "models": {
            "gemini-4-neon": { "displayName": "Gemini 4 Neon", "quotaInfo": { "remainingFraction": 0.40, "resetTime": "2026-12-01T04:00:00Z" } },
            "claude-opus-5-5": { "displayName": "Claude Opus 5.5", "quotaInfo": { "remainingFraction": 0.90, "resetTime": "2026-12-01T05:00:00Z" } }
          }
        }
        """.data(using: .utf8)!
        let cloud = try JSONDecoder().decode(CloudCodeFetchModelsResponse.self, from: cloudJSON)
        let cloudSnap = AntigravityProvider.buildCloudSnapshot(response: cloud, settings: settings, now: fixedNow)
        XCTAssertEqual(cloudSnap.source, .api)
        XCTAssertEqual(cloudSnap.windowGroups.map(\.title), ["Gemini Models", "Claude Models"])
        XCTAssertEqual(cloudSnap.windows[0].usedPercent, 60.0, accuracy: 0.1)
        XCTAssertEqual(cloudSnap.windows[1].usedPercent, 10.0, accuracy: 0.1)
    }

    func testCursorAndOpenRouterAndCustomScriptParsing() throws {
        let cursorJSON = """
        {
          "billingCycleStart": "1794491833790",
          "billingCycleEnd": "1802000000000",
          "planUsage": { "autoPercentUsed": 42.0, "apiPercentUsed": 61.0, "totalPercentUsed": 45.0 },
          "spendLimitUsage": { "overallLimit": 2000, "overallRemaining": 1500 }
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(CursorPeriodUsageResponse.self, from: cursorJSON)
        let snap = CursorProvider.buildSnapshot(response: decoded, membershipType: "pro", settings: settings, now: fixedNow)
        XCTAssertEqual(snap.windows.count, 3)
        XCTAssertEqual(snap.windows[0].usedPercent, 45.0, accuracy: 0.01)

        let orData = """
        { "data": { "usage": 7.5, "limit": 25.0, "is_free_tier": false } }
        """.data(using: .utf8)!
        let orSnap = OpenRouterProvider.parseOpenRouterResponse(data: orData, settings: settings, now: fixedNow)
        XCTAssertEqual(orSnap.windows.first?.usedPercent ?? -1, 30.0, accuracy: 0.01)

        let customData = """
        {
          "displayName": "Local VLLM",
          "planBadge": "Cluster",
          "windows": [{ "kind": "fiveHour", "label": "5-Hour Window", "usedPercent": 88.0, "resetDescription": "Resets in 1h" }],
          "today": { "messages": 12, "tokens": 90000 }
        }
        """.data(using: .utf8)!
        let customSnap = try CustomScriptProvider.decode(data: customData, settings: settings, now: fixedNow)
        XCTAssertEqual(customSnap.displayName, "Local VLLM")
    }
}
