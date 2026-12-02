import Foundation

public enum AnalyticsMetricMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case cost
    case tokens
    case limits
    case settings

    /// Modes shown in the primary segmented control; Settings is accessed via the toolbar gear button or ⌘,.
    public static let primaryModes: [AnalyticsMetricMode] = [.cost, .tokens, .limits]

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .cost: return "Cost"
        case .tokens: return "Tokens"
        case .limits: return "Limits"
        case .settings: return "Settings"
        }
    }
}

public enum PopoverMode: String, Codable, CaseIterable, Sendable {
    case limits
    case usage

    public var label: String {
        switch self {
        case .limits: return "Limits"
        case .usage: return "Usage"
        }
    }
}

public struct AnalyticsTotals: Sendable, Equatable {
    public let processedTokens: Int
    public let cachedInputTokens: Int
    public let uncachedInputTokens: Int
    public let cacheWriteTokens: Int
    public let outputTokens: Int
    public let totalCostUSD: Double
    public let cacheSavingsUSD: Double
    public let sessionCount: Int

    public init(
        processedTokens: Int = 0,
        cachedInputTokens: Int = 0,
        uncachedInputTokens: Int = 0,
        cacheWriteTokens: Int = 0,
        outputTokens: Int = 0,
        totalCostUSD: Double = 0,
        cacheSavingsUSD: Double = 0,
        sessionCount: Int = 0
    ) {
        self.processedTokens = processedTokens
        self.cachedInputTokens = cachedInputTokens
        self.uncachedInputTokens = uncachedInputTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.outputTokens = outputTokens
        self.totalCostUSD = totalCostUSD
        self.cacheSavingsUSD = cacheSavingsUSD
        self.sessionCount = sessionCount
    }
}

public struct CostByTypeBreakdown: Sendable, Equatable {
    public let inputUSD: Double
    public let cacheReadUSD: Double
    public let cacheWriteUSD: Double
    public let outputUSD: Double

    public var totalUSD: Double {
        inputUSD + cacheReadUSD + cacheWriteUSD + outputUSD
    }
}

public struct ProviderAnalyticsShare: Sendable, Equatable, Identifiable {
    public var id: ProviderID { provider }
    public let provider: ProviderID
    public let sessionCount: Int
    public let totalTokens: Int
    public let totalCostUSD: Double
    public let costSharePercent: Double
    public let tokenSharePercent: Double
}

public struct AnalyticsSeriesPoint: Sendable, Equatable, Identifiable {
    public var id: String { "\(provider.rawValue)-\(bucketKey)" }
    public let bucketKey: String
    public let label: String
    public let date: Date
    public let provider: ProviderID
    public let costUSD: Double
    public let tokens: Int
}

public struct ModelBreakdownRow: Sendable, Equatable, Identifiable {
    public var id: String { "\(provider.rawValue):\(model)" }
    public let model: String
    public let provider: ProviderID
    public let costUSD: Double
    public let sharePercent: Double
    public let tokens: Int
}

public struct DayBreakdownRow: Sendable, Equatable, Identifiable {
    public var id: String { dayKey }
    public let dayKey: String
    public let date: Date
    public let sessions: Int
    public let costUSD: Double
    public let cacheSavingsUSD: Double
    public let tokens: Int
}

public struct AnalyticsReport: Sendable, Equatable {
    public let range: AnalyticsTimeRange
    public let totals: AnalyticsTotals
    public let costByType: CostByTypeBreakdown
    public let providerShares: [ProviderAnalyticsShare]
    public let series: [AnalyticsSeriesPoint]
    public let modelBreakdown: [ModelBreakdownRow]
    public let dayBreakdown: [DayBreakdownRow]
    public let indexedFilesCount: Int
    public let queryDurationMs: Double
    public let generatedAt: Date

    public static let empty = AnalyticsReport(
        range: .days30,
        totals: AnalyticsTotals(),
        costByType: CostByTypeBreakdown(inputUSD: 0, cacheReadUSD: 0, cacheWriteUSD: 0, outputUSD: 0),
        providerShares: [],
        series: [],
        modelBreakdown: [],
        dayBreakdown: [],
        indexedFilesCount: 0,
        queryDurationMs: 0,
        generatedAt: Date()
    )
}
