import Foundation
import UsageInfoCore

@main
enum UsageInfoCLIMain {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())

        if args.contains("--help") || args.contains("-h") {
            printHelp()
            return
        }

        if args.contains("--bridge-claude") {
            do {
                try ClaudeStatusBridgeInstaller.install()
                print("Installed Claude statusLine bridge at \(ClaudeStatusBridgeInstaller.scriptURL.path)")
            } catch {
                fputs("Failed to install bridge: \(error.localizedDescription)\n", stderr)
                Foundation.exit(1)
            }
            return
        }

        if args.contains("--providers") {
            let detected = AutoDetector().scanAll()
            for item in detected {
                let mark = item.isInstalled ? "[installed]" : "[not found]"
                let ev = item.evidence.isEmpty ? "" : " (\(item.evidence.joined(separator: ", ")))"
                print("\(mark) \(item.id.defaultTitle)\(ev)")
            }
            return
        }

        if args.first == "analytics" || args.contains("--analytics") {
            runAnalyticsCommand(args: args)
            return
        }

        let jsonMode = args.contains("--json")
        let watchMode = args.contains("--watch")

        let settings = SettingsStore().load()
        let registry = ProviderRegistry.makeDefault()
        let secrets = KeychainVault()
        let history = SQLiteHistoryStore()
        let burnEngine = BurnRateEngine()

        repeat {
            let now = Date()
            let ctx = ProviderContext(settings: settings, secrets: secrets, now: now)
            var results: [QuotaSnapshot] = []

            for id in ProviderID.allCases where settings.enabledProviders.contains(id) {
                guard let provider = registry.provider(for: id) else { continue }
                do {
                    let snap = try await provider.fetchSnapshot(context: ctx)
                    history.record(snapshot: snap)
                    let samples = history.recentSamples(for: id, within: 5400, now: now)
                    results.append(snap.withForecast(burnEngine.forecast(for: snap, samples: samples, now: now)))
                } catch {
                    results.append(QuotaSnapshot(
                        id: id,
                        displayName: id.defaultTitle,
                        health: .error,
                        source: .localLog,
                        statusMessage: error.localizedDescription,
                        fetchedAt: now
                    ))
                }
            }

            if jsonMode {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(results), let text = String(data: data, encoding: .utf8) {
                    print(text)
                }
            } else {
                renderTable(results, watchMode: watchMode, mode: settings.percentDisplayMode)
            }

            if watchMode {
                try? await Task.sleep(for: .seconds(15))
            }
        } while watchMode
    }

    private static func runAnalyticsCommand(args: [String]) {
        let rangeArg = valueAfter("--range", in: args) ?? "30d"
        let range: AnalyticsTimeRange
        switch rangeArg {
        case "24h", "past24h": range = .past24h
        case "7d", "days7": range = .days7
        case "90d", "days90": range = .days90
        default: range = .days30
        }

        let settings = SettingsStore().load()
        let indexer = IncrementalLogIndexer()
        let syncStart = CFAbsoluteTimeGetCurrent()
        let reindexed = indexer.syncIfNeeded(includeT3AntigravityLogs: settings.includeT3AntigravityLogs)
        let syncMs = (CFAbsoluteTimeGetCurrent() - syncStart) * 1000.0

        let engine = AnalyticsQueryEngine(store: indexer.store)
        let report = engine.buildReport(range: range)

        if args.contains("--json") {
            let payload: [String: Any] = [
                "range": range.rawValue,
                "reindexedFiles": reindexed,
                "indexedFilesTotal": report.indexedFilesCount,
                "syncDurationMs": round(syncMs * 10) / 10,
                "queryDurationMs": round(report.queryDurationMs * 10) / 10,
                "sessions": report.totals.sessionCount,
                "totalCostUSD": round(report.totals.totalCostUSD * 100) / 100,
                "cacheSavingsUSD": round(report.totals.cacheSavingsUSD * 100) / 100,
                "processedTokens": report.totals.processedTokens,
                "cachedInputTokens": report.totals.cachedInputTokens,
                "uncachedInputTokens": report.totals.uncachedInputTokens,
                "outputTokens": report.totals.outputTokens,
                "providers": report.providerShares.map { [
                    "id": $0.provider.rawValue,
                    "sessions": $0.sessionCount,
                    "tokens": $0.totalTokens,
                    "costUSD": round($0.totalCostUSD * 100) / 100,
                    "sharePercent": round($0.costSharePercent * 10) / 10
                ] },
                "topModels": report.modelBreakdown.prefix(8).map { [
                    "model": $0.model,
                    "provider": $0.provider.rawValue,
                    "tokens": $0.tokens,
                    "costUSD": round($0.costUSD * 100) / 100,
                    "sharePercent": round($0.sharePercent * 10) / 10
                ] }
            ]
            if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
               let text = String(data: data, encoding: .utf8) {
                print(text)
            }
            return
        }

        print("UsageInfo Analytics · \(range.label) (sync \(String(format: "%.1f", syncMs))ms, query \(String(format: "%.1f", report.queryDurationMs))ms, \(report.indexedFilesCount) files)")
        print(String(repeating: "─", count: 70))
        print("API Estimate: \(QuotaFormatter.formatUSD(report.totals.totalCostUSD)) · \(report.totals.sessionCount) sessions · \(QuotaFormatter.formatTokens(report.totals.processedTokens)) tokens")
        print("Cache Savings: \(QuotaFormatter.formatUSD(report.totals.cacheSavingsUSD)) · Cached: \(QuotaFormatter.formatTokens(report.totals.cachedInputTokens)) · Uncached: \(QuotaFormatter.formatTokens(report.totals.uncachedInputTokens)) · Output: \(QuotaFormatter.formatTokens(report.totals.outputTokens))")
        print("")
        print("Providers:")
        for p in report.providerShares {
            print("  • \(p.provider.defaultTitle): \(QuotaFormatter.formatUSD(p.totalCostUSD)) (\(String(format: "%.1f%%", p.costSharePercent))) · \(p.sessionCount) sessions · \(QuotaFormatter.formatTokens(p.totalTokens))")
        }
        print("")
        print("Top Models:")
        for m in report.modelBreakdown.prefix(6) {
            print("  • \(m.model): \(QuotaFormatter.formatUSD(m.costUSD)) (\(String(format: "%.1f%%", m.sharePercent))) · \(QuotaFormatter.formatTokens(m.tokens))")
        }
    }

    private static func valueAfter(_ flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    private static func renderTable(_ snapshots: [QuotaSnapshot], watchMode: Bool, mode: PercentDisplayMode) {
        if watchMode {
            print("\u{001B}[2J\u{001B}[H", terminator: "")
        }
        print("UsageInfo · \(DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium))")
        print(String(repeating: "─", count: 64))
        for snap in snapshots {
            let badge = snap.planBadge.map { "[\($0)]" } ?? ""
            print("\(snap.displayName) \(badge) (\(snap.source.badgeLabel) · \(QuotaFormatter.formatRelativeAge(snap.fetchedAt)))")
            if !snap.windowGroups.isEmpty {
                for group in snap.windowGroups {
                    print("  [\(group.title)]")
                    for w in group.windows {
                        let pct = String(format: "%3.0f%% %@", mode.displayValue(forUsed: w.usedPercent), mode.suffix)
                        let reset = w.resetDescription.map { " · \($0)" } ?? ""
                        print("    • \(w.label): \(pct)\(reset)")
                    }
                }
            } else if snap.windows.isEmpty {
                print("  • \(snap.statusMessage ?? "No active windows")")
            } else {
                for w in snap.windows {
                    let pct = String(format: "%3.0f%% %@", mode.displayValue(forUsed: w.usedPercent), mode.suffix)
                    let reset = w.resetDescription.map { " · \($0)" } ?? ""
                    print("  • \(w.label): \(pct)\(reset)")
                }
            }
            if !snap.scopedLimits.isEmpty {
                let scoped = snap.scopedLimits.map { "\($0.scopeLabel) \(mode.formatWithSuffix(used: $0.usedPercent))" }.joined(separator: ", ")
                print("  • Scoped Weekly: \(scoped)")
            }
            if !snap.surfaceBreakdown.isEmpty {
                let surf = snap.surfaceBreakdown.map { "\($0.displayName) \(Int($0.sharePercent.rounded()))%" }.joined(separator: " · ")
                print("  • 7d Surface Split: \(surf)")
            }
            if let ctx = snap.activeContext {
                print("  • Context (\(ctx.projectName)): \(QuotaFormatter.formatTokens(ctx.remainingTokens)) left (\(Int(ctx.usedPercent.rounded()))% used)")
            }
            if let today = snap.todayStats {
                print("  • Activity: \(today.messageCount) msgs, \(QuotaFormatter.formatTokens(today.totalTokens)) tokens")
            }
            print("")
        }
    }

    private static func printHelp() {
        print("""
        usageinfo — AI Plan Limits & Usage Analytics CLI

        Usage:
          usageinfo                      Print current limits summary for enabled providers
          usageinfo limits --json        Output structured QuotaSnapshot JSON
          usageinfo analytics [--range 24h|7d|30d|90d] [--json]
                                         Print aggregated Cost, Cache Savings & Token analytics
          usageinfo --watch              Refresh terminal limits every 15 seconds
          usageinfo --providers          List detected AI apps and CLIs on this Mac
          usageinfo --bridge-claude      Install passive Claude Code statusLine booster
        """)
    }
}
