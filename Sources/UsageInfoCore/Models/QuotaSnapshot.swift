import Foundation

/// Canonical identifiers for built-in and custom AI providers.
public enum ProviderID: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case claude
    case antigravity
    case openai
    case cursor
    case copilot
    case geminiCLI = "gemini_cli"
    case windsurf
    case kiro
    case openrouter
    case directAPI = "direct_api"
    case custom

    public var id: String { rawValue }

    public var shortName: String {
        switch self {
        case .claude: return "Claude"
        case .antigravity: return "Antigravity"
        case .openai: return "OpenAI"
        case .cursor: return "Cursor"
        case .copilot: return "Copilot"
        case .geminiCLI: return "Gemini CLI"
        case .windsurf: return "Windsurf"
        case .kiro: return "Kiro"
        case .openrouter: return "OpenRouter"
        case .directAPI: return "API Keys"
        case .custom: return "Custom"
        }
    }

    public var defaultTitle: String {
        switch self {
        case .claude: return "Claude Code"
        case .antigravity: return "Antigravity"
        case .openai: return "OpenAI / Codex"
        case .cursor: return "Cursor"
        case .copilot: return "GitHub Copilot"
        case .geminiCLI: return "Gemini CLI"
        case .windsurf: return "Windsurf"
        case .kiro: return "Kiro"
        case .openrouter: return "OpenRouter Credits"
        case .directAPI: return "Direct API Spend"
        case .custom: return "Custom Provider"
        }
    }

    public var isTier1: Bool {
        switch self {
        case .claude, .antigravity, .openai, .cursor: return true
        default: return false
        }
    }
}

public enum WindowKind: String, Codable, Sendable, Hashable {
    case fiveHour
    case weekly
    case monthlyPool
    case daily
    case credits
    case custom
}

public enum ProviderHealth: String, Codable, Sendable, Hashable {
    case normal
    case warning
    case critical
    case stale
    case error
    case unconfigured
}

public enum DataSourceKind: String, Codable, Sendable, Hashable {
    case passiveBridge
    case localCache
    case localLog
    case loopback
    case cli
    case api
    case customScript

    public var badgeLabel: String {
        switch self {
        case .passiveBridge: return "statusLine"
        case .localCache: return "Claude Cache"
        case .localLog: return "Local Logs"
        case .loopback: return "Loopback"
        case .cli: return "CLI"
        case .api: return "API"
        case .customScript: return "Script"
        }
    }
}

public struct QuotaWindow: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let kind: WindowKind
    public let label: String
    public let usedPercent: Double
    public let resetsAt: Date?
    public let resetDescription: String?
    public let detailText: String?

    public init(
        id: String? = nil,
        kind: WindowKind,
        label: String,
        usedPercent: Double,
        resetsAt: Date? = nil,
        resetDescription: String? = nil,
        detailText: String? = nil
    ) {
        self.id = id ?? "\(kind.rawValue)-\(label)"
        self.kind = kind
        self.label = label
        self.usedPercent = min(max(usedPercent, 0), 100)
        self.resetsAt = resetsAt
        self.resetDescription = resetDescription
        self.detailText = detailText
    }
}

/// Named group of quota windows rendered as its own container (e.g. Antigravity's "Claude Models" and "Gemini Models").
public struct QuotaWindowGroup: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let windows: [QuotaWindow]

    public init(id: String, title: String, windows: [QuotaWindow]) {
        self.id = id
        self.title = title
        self.windows = windows
    }
}

/// Model-scoped weekly/session sub-limits (e.g. Claude "Fable 6%", "Sonnet").
public struct ScopedQuotaWindow: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let scopeLabel: String
    public let usedPercent: Double
    public let resetsAt: Date?
    public let resetDescription: String?

    public init(
        id: String? = nil,
        scopeLabel: String,
        usedPercent: Double,
        resetsAt: Date? = nil,
        resetDescription: String? = nil
    ) {
        self.id = id ?? scopeLabel
        self.scopeLabel = scopeLabel
        self.usedPercent = min(max(usedPercent, 0), 100)
        self.resetsAt = resetsAt
        self.resetDescription = resetDescription
    }
}

/// 7-day usage breakdown by product surface (e.g. Claude Code 80%, Cowork 19%, Chats 1%).
public struct SurfaceShare: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let displayName: String
    public let sharePercent: Double
    public let limitPercent: Double

    public init(id: String, displayName: String, sharePercent: Double, limitPercent: Double = 0) {
        self.id = id
        self.displayName = displayName
        self.sharePercent = min(max(sharePercent, 0), 100)
        self.limitPercent = min(max(limitPercent, 0), 100)
    }
}

public struct SpendSummary: Codable, Sendable, Hashable {
    public let enabled: Bool
    public let usedUSD: Double
    public let limitUSD: Double?

    public init(enabled: Bool, usedUSD: Double, limitUSD: Double? = nil) {
        self.enabled = enabled
        self.usedUSD = max(0, usedUSD)
        self.limitUSD = limitUSD
    }
}

public struct ContextUsage: Codable, Sendable, Hashable {
    public let projectName: String
    public let modelName: String?
    public let usedTokens: Int
    public let usableTokens: Int
    public let updatedAt: Date

    public init(
        projectName: String,
        modelName: String? = nil,
        usedTokens: Int,
        usableTokens: Int,
        updatedAt: Date
    ) {
        self.projectName = projectName
        self.modelName = modelName
        self.usedTokens = max(0, usedTokens)
        self.usableTokens = max(1, usableTokens)
        self.updatedAt = updatedAt
    }

    public var remainingTokens: Int {
        max(0, usableTokens - usedTokens)
    }

    public var usedPercent: Double {
        min(100, (Double(usedTokens) / Double(usableTokens)) * 100.0)
    }
}

public struct DailyActivity: Codable, Sendable, Hashable {
    public let messageCount: Int
    public let totalTokens: Int
    public let spendUSD: Double?

    public init(messageCount: Int, totalTokens: Int, spendUSD: Double? = nil) {
        self.messageCount = max(0, messageCount)
        self.totalTokens = max(0, totalTokens)
        self.spendUSD = spendUSD
    }
}

public struct BurnRateForecast: Codable, Sendable, Hashable {
    public let percentPerHour: Double
    public let estimatedTimeToLimitSeconds: TimeInterval?
    public let summary: String

    public init(percentPerHour: Double, estimatedTimeToLimitSeconds: TimeInterval?, summary: String) {
        self.percentPerHour = percentPerHour
        self.estimatedTimeToLimitSeconds = estimatedTimeToLimitSeconds
        self.summary = summary
    }
}

public struct QuotaSnapshot: Codable, Sendable, Hashable, Identifiable {
    public let id: ProviderID
    public let displayName: String
    public let planBadge: String?
    public let windows: [QuotaWindow]
    public let windowGroups: [QuotaWindowGroup]
    public let scopedLimits: [ScopedQuotaWindow]
    public let surfaceBreakdown: [SurfaceShare]
    public let extraSpend: SpendSummary?
    public let activeContext: ContextUsage?
    public let todayStats: DailyActivity?
    public let forecast: BurnRateForecast?
    public let health: ProviderHealth
    public let source: DataSourceKind
    public let statusMessage: String?
    public let fetchedAt: Date

    public init(
        id: ProviderID,
        displayName: String,
        planBadge: String? = nil,
        windows: [QuotaWindow] = [],
        windowGroups: [QuotaWindowGroup] = [],
        scopedLimits: [ScopedQuotaWindow] = [],
        surfaceBreakdown: [SurfaceShare] = [],
        extraSpend: SpendSummary? = nil,
        activeContext: ContextUsage? = nil,
        todayStats: DailyActivity? = nil,
        forecast: BurnRateForecast? = nil,
        health: ProviderHealth = .normal,
        source: DataSourceKind = .localLog,
        statusMessage: String? = nil,
        fetchedAt: Date = Date()
    ) {
        self.id = id
        self.displayName = displayName
        self.planBadge = planBadge
        self.windows = windows
        self.windowGroups = windowGroups
        self.scopedLimits = scopedLimits
        self.surfaceBreakdown = surfaceBreakdown
        self.extraSpend = extraSpend
        self.activeContext = activeContext
        self.todayStats = todayStats
        self.forecast = forecast
        self.health = health
        self.source = source
        self.statusMessage = statusMessage
        self.fetchedAt = fetchedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(ProviderID.self, forKey: .id)
        self.displayName = try c.decode(String.self, forKey: .displayName)
        self.planBadge = try c.decodeIfPresent(String.self, forKey: .planBadge)
        self.windows = try c.decodeIfPresent([QuotaWindow].self, forKey: .windows) ?? []
        self.windowGroups = try c.decodeIfPresent([QuotaWindowGroup].self, forKey: .windowGroups) ?? []
        self.scopedLimits = try c.decodeIfPresent([ScopedQuotaWindow].self, forKey: .scopedLimits) ?? []
        self.surfaceBreakdown = try c.decodeIfPresent([SurfaceShare].self, forKey: .surfaceBreakdown) ?? []
        self.extraSpend = try c.decodeIfPresent(SpendSummary.self, forKey: .extraSpend)
        self.activeContext = try c.decodeIfPresent(ContextUsage.self, forKey: .activeContext)
        self.todayStats = try c.decodeIfPresent(DailyActivity.self, forKey: .todayStats)
        self.forecast = try c.decodeIfPresent(BurnRateForecast.self, forKey: .forecast)
        self.health = try c.decodeIfPresent(ProviderHealth.self, forKey: .health) ?? .normal
        self.source = try c.decodeIfPresent(DataSourceKind.self, forKey: .source) ?? .localLog
        self.statusMessage = try c.decodeIfPresent(String.self, forKey: .statusMessage)
        self.fetchedAt = try c.decodeIfPresent(Date.self, forKey: .fetchedAt) ?? Date()
    }

    public var primaryWindow: QuotaWindow? {
        windows.first(where: { $0.kind == .fiveHour }) ?? windows.first
    }

    public var secondaryWindow: QuotaWindow? {
        if let weekly = windows.first(where: { $0.kind == .weekly }) {
            return weekly
        }
        return windows.dropFirst().first
    }

    public var highestUsedPercent: Double {
        windows.map(\.usedPercent).max() ?? 0
    }

    public func withForecast(_ forecast: BurnRateForecast?) -> QuotaSnapshot {
        QuotaSnapshot(
            id: id,
            displayName: displayName,
            planBadge: planBadge,
            windows: windows,
            windowGroups: windowGroups,
            scopedLimits: scopedLimits,
            surfaceBreakdown: surfaceBreakdown,
            extraSpend: extraSpend,
            activeContext: activeContext,
            todayStats: todayStats,
            forecast: forecast,
            health: health,
            source: source,
            statusMessage: statusMessage,
            fetchedAt: fetchedAt
        )
    }

    public func markedStale(message: String? = nil) -> QuotaSnapshot {
        QuotaSnapshot(
            id: id,
            displayName: displayName,
            planBadge: planBadge,
            windows: windows,
            windowGroups: windowGroups,
            scopedLimits: scopedLimits,
            surfaceBreakdown: surfaceBreakdown,
            extraSpend: extraSpend,
            activeContext: activeContext,
            todayStats: todayStats,
            forecast: forecast,
            health: .stale,
            source: source,
            statusMessage: message ?? statusMessage,
            fetchedAt: fetchedAt // Truthfully preserve original fetch timestamp!
        )
    }
}

public enum QuotaFormatter {
    public static func formatTokens(_ count: Int) -> String {
        if count >= 1_000_000_000 {
            return String(format: "%.2fB", Double(count) / 1_000_000_000.0)
        } else if count >= 1_000_000 {
            return String(format: "%.2fM", Double(count) / 1_000_000.0)
        } else if count >= 1_000 {
            let k = Double(count) / 1_000.0
            return k >= 100 ? String(format: "%.0fK", k) : String(format: "%.1fK", k).replacingOccurrences(of: ".0K", with: "K")
        }
        return "\(count)"
    }

    public static func formatUSD(_ amount: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = "USD"
        formatter.currencySymbol = "$"
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSNumber(value: amount)) ?? String(format: "$%.2f", amount)
    }

    public static func formatDurationUntil(_ date: Date, from now: Date = Date()) -> String {
        let diff = Int(date.timeIntervalSince(now))
        if diff <= 0 { return "now" }
        let hours = diff / 3600
        let minutes = (diff % 3600) / 60
        if hours >= 24 {
            let days = hours / 24
            let remH = hours % 24
            return remH > 0 ? "\(days)d \(remH)h" : "\(days)d"
        }
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        return "\(max(1, minutes))m"
    }

    public static func formatResetPhrase(_ date: Date, from now: Date = Date()) -> String {
        let diff = Int(date.timeIntervalSince(now))
        if diff < -60 { return "Window reset" }
        if diff <= 0 { return "Resets soon" }
        return "Resets in \(formatDurationUntil(date, from: now))"
    }

    public static func formatRelativeAge(_ date: Date, from now: Date = Date()) -> String {
        let diff = max(0, Int(now.timeIntervalSince(date)))
        if diff < 5 { return "just now" }
        if diff < 60 { return "\(diff)s ago" }
        let mins = diff / 60
        if mins < 60 { return "\(mins)m ago" }
        let hrs = mins / 60
        if hrs < 24 { return "\(hrs)h ago" }
        return "\(hrs / 24)d ago"
    }
}
