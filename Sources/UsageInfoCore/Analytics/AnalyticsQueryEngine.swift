import Foundation

/// Queries SQLiteAnalyticsStore + ModelPricingCatalog to produce 24h / 7d / 30d / 90d AnalyticsReports.
public struct AnalyticsQueryEngine: @unchecked Sendable {
    public let store: SQLiteAnalyticsStore
    public let pricing: ModelPricingCatalog

    public init(
        store: SQLiteAnalyticsStore = SQLiteAnalyticsStore(),
        pricing: ModelPricingCatalog = ModelPricingCatalog()
    ) {
        self.store = store
        self.pricing = pricing
    }

    public func buildReport(
        range: AnalyticsTimeRange,
        providers: Set<ProviderID>? = nil,
        now: Date = Date()
    ) -> AnalyticsReport {
        let startClock = CFAbsoluteTimeGetCurrent()
        let cutoff = rangeStartDate(for: range, now: now)
        let rows = store.queryRows(since: cutoff, providers: providers)

        var uncachedInput = 0
        var cachedInput = 0
        var cacheWrite = 0
        var output = 0

        var inputUSD = 0.0
        var cacheReadUSD = 0.0
        var cacheWriteUSD = 0.0
        var outputUSD = 0.0
        var cacheSavingsUSD = 0.0

        var allSessions = Set<String>()
        var providerSessions: [ProviderID: Set<String>] = [:]
        var providerTokens: [ProviderID: Int] = [:]
        var providerCost: [ProviderID: Double] = [:]

        struct ModelAgg {
            let provider: ProviderID
            var cost: Double = 0
            var tokens: Int = 0
        }
        var modelMap: [String: ModelAgg] = [:]

        struct DayAgg {
            var sessions = Set<String>()
            var cost: Double = 0
            var savings: Double = 0
            var tokens: Int = 0
        }
        var dayMap: [String: DayAgg] = [:]

        // Series accumulator: (provider, bucketKey) -> (cost, tokens)
        var seriesMap: [String: (cost: Double, tokens: Int)] = [:]

        for row in rows {
            let c = pricing.cost(
                model: row.model,
                provider: row.provider,
                inputTokens: row.inputTokens,
                cacheReadTokens: row.cacheReadTokens,
                cacheWriteTokens: row.cacheWriteTokens,
                outputTokens: row.outputTokens
            )
            let rowTokens = row.inputTokens + row.cacheReadTokens + row.cacheWriteTokens + row.outputTokens

            uncachedInput += row.inputTokens
            cachedInput += row.cacheReadTokens
            cacheWrite += row.cacheWriteTokens
            output += row.outputTokens

            inputUSD += c.inputUSD
            cacheReadUSD += c.cacheReadUSD
            cacheWriteUSD += c.cacheWriteUSD
            outputUSD += c.outputUSD
            cacheSavingsUSD += c.cacheSavingsUSD

            let sessKey = "\(row.provider.rawValue):\(row.sessionID)"
            allSessions.insert(sessKey)
            providerSessions[row.provider, default: []].insert(row.sessionID)
            providerTokens[row.provider, default: 0] += rowTokens
            providerCost[row.provider, default: 0] += c.totalUSD

            let mKey = "\(row.provider.rawValue):\(row.model)"
            var mAgg = modelMap[mKey] ?? ModelAgg(provider: row.provider)
            mAgg.cost += c.totalUSD
            mAgg.tokens += rowTokens
            modelMap[mKey] = mAgg

            var dAgg = dayMap[row.dayKey] ?? DayAgg()
            dAgg.sessions.insert(sessKey)
            dAgg.cost += c.totalUSD
            dAgg.savings += c.cacheSavingsUSD
            dAgg.tokens += rowTokens
            dayMap[row.dayKey] = dAgg

            let bKey = range == .past24h ? String(row.hourEpoch) : row.dayKey
            let sKey = "\(row.provider.rawValue)|\(bKey)"
            let prev = seriesMap[sKey] ?? (0, 0)
            seriesMap[sKey] = (prev.cost + c.totalUSD, prev.tokens + rowTokens)
        }

        let processed = uncachedInput + cachedInput + cacheWrite + output
        let totalCost = inputUSD + cacheReadUSD + cacheWriteUSD + outputUSD

        let totals = AnalyticsTotals(
            processedTokens: processed,
            cachedInputTokens: cachedInput,
            uncachedInputTokens: uncachedInput,
            cacheWriteTokens: cacheWrite,
            outputTokens: output,
            totalCostUSD: totalCost,
            cacheSavingsUSD: cacheSavingsUSD,
            sessionCount: allSessions.count
        )

        let costByType = CostByTypeBreakdown(
            inputUSD: inputUSD,
            cacheReadUSD: cacheReadUSD,
            cacheWriteUSD: cacheWriteUSD,
            outputUSD: outputUSD
        )

        let activeProviders = Set(providerTokens.keys).union(providerSessions.keys)
            .sorted { (providerCost[$0] ?? 0) > (providerCost[$1] ?? 0) }

        let shares = activeProviders.map { p in
            let pCost = providerCost[p] ?? 0
            let pTok = providerTokens[p] ?? 0
            return ProviderAnalyticsShare(
                provider: p,
                sessionCount: providerSessions[p]?.count ?? 0,
                totalTokens: pTok,
                totalCostUSD: pCost,
                costSharePercent: totalCost > 0 ? (pCost / totalCost) * 100.0 : 0,
                tokenSharePercent: processed > 0 ? (Double(pTok) / Double(processed)) * 100.0 : 0
            )
        }

        let buckets = makeContiguousBuckets(range: range, now: now)
        var series: [AnalyticsSeriesPoint] = []
        let chartProviders = activeProviders.isEmpty ? [.claude, .antigravity] : activeProviders
        for p in chartProviders {
            for b in buckets {
                let val = seriesMap["\(p.rawValue)|\(b.key)"] ?? (0, 0)
                series.append(AnalyticsSeriesPoint(
                    bucketKey: b.key,
                    label: b.label,
                    date: b.date,
                    provider: p,
                    costUSD: val.cost,
                    tokens: val.tokens
                ))
            }
        }

        let modelRows: [ModelBreakdownRow] = modelMap.compactMap { key, agg in
            let modelName = String(key.split(separator: ":", maxSplits: 1).last ?? "")
            guard agg.tokens > 0 || agg.cost > 0 else { return nil }
            let share = totalCost > 0 ? (agg.cost / totalCost) * 100.0 : (processed > 0 ? (Double(agg.tokens) / Double(processed)) * 100.0 : 0)
            return ModelBreakdownRow(
                model: modelName,
                provider: agg.provider,
                costUSD: agg.cost,
                sharePercent: share,
                tokens: agg.tokens
            )
        }.sorted {
            if abs($0.costUSD - $1.costUSD) > 0.0001 { return $0.costUSD > $1.costUSD }
            return $0.tokens > $1.tokens
        }

        let dayRows: [DayBreakdownRow] = dayMap.compactMap { dayKey, agg in
            guard let date = SQLiteAnalyticsStore.dayKeyFormatter.date(from: dayKey) else { return nil }
            return DayBreakdownRow(
                dayKey: dayKey,
                date: date,
                sessions: agg.sessions.count,
                costUSD: agg.cost,
                cacheSavingsUSD: agg.savings,
                tokens: agg.tokens
            )
        }.sorted { $0.dayKey > $1.dayKey }

        let elapsedMs = (CFAbsoluteTimeGetCurrent() - startClock) * 1000.0
        return AnalyticsReport(
            range: range,
            totals: totals,
            costByType: costByType,
            providerShares: shares,
            series: series,
            modelBreakdown: modelRows,
            dayBreakdown: dayRows,
            indexedFilesCount: store.indexedFilesCount(),
            queryDurationMs: elapsedMs,
            generatedAt: now
        )
    }

    private func rangeStartDate(for range: AnalyticsTimeRange, now: Date) -> Date {
        switch range {
        case .past24h:
            return now.addingTimeInterval(-24 * 3600)
        case .days7:
            return Calendar.current.startOfDay(for: now.addingTimeInterval(-6 * 86_400))
        case .days30:
            return Calendar.current.startOfDay(for: now.addingTimeInterval(-29 * 86_400))
        case .days90:
            return Calendar.current.startOfDay(for: now.addingTimeInterval(-89 * 86_400))
        }
    }

    private struct TimeBucket {
        let key: String
        let label: String
        let date: Date
    }

    private func makeContiguousBuckets(range: AnalyticsTimeRange, now: Date) -> [TimeBucket] {
        let cal = Calendar.current
        if range == .past24h {
            let currentHourStart = floor(now.timeIntervalSince1970 / 3600.0) * 3600.0
            let hourFmt = DateFormatter()
            hourFmt.dateFormat = "ha"
            return (0..<24).reversed().map { offset in
                let epoch = Int64(currentHourStart - Double(offset) * 3600.0)
                let date = Date(timeIntervalSince1970: Double(epoch))
                return TimeBucket(key: String(epoch), label: hourFmt.string(from: date), date: date)
            }
        }

        let days = range.bucketCount
        let todayStart = cal.startOfDay(for: now)
        let labelFmt = DateFormatter()
        labelFmt.dateFormat = "MMM d"

        return (0..<days).reversed().map { offset in
            let date = cal.date(byAdding: .day, value: -offset, to: todayStart) ?? todayStart
            let key = SQLiteAnalyticsStore.dayKeyFormatter.string(from: date)
            return TimeBucket(key: key, label: labelFmt.string(from: date), date: date)
        }
    }
}
