import Foundation

public enum MenuBarDisplayMode: String, Codable, CaseIterable, Sendable {
    case singleSmartPill
    case multiProviderPills
}

public enum StatusBarIconMode: String, Codable, CaseIterable, Sendable {
    case singleIcon
    case multipleIcons
}

/// Controls which quota pool drives the macOS Status Bar 3-ring icon & percentage.
public enum StatusBarSource: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case claude = "claude"
    case antigravityClaude = "antigravity_claude"
    case antigravityGemini = "antigravity_gemini"
    case openai = "openai"
    case cursor = "cursor"
    case copilot = "copilot"
    case geminiCLI = "gemini_cli"
    case windsurf = "windsurf"
    case kiro = "kiro"
    case openrouter = "openrouter"
    case directAPI = "direct_api"
    case custom = "custom"
    case autoHighest = "auto_highest"

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .claude: return "Claude Code"
        case .antigravityClaude: return "Antigravity · Claude Models"
        case .antigravityGemini: return "Antigravity · Gemini Models"
        case .openai: return "OpenAI / Codex"
        case .cursor: return "Cursor"
        case .copilot: return "GitHub Copilot"
        case .geminiCLI: return "Gemini CLI"
        case .windsurf: return "Windsurf"
        case .kiro: return "Kiro"
        case .openrouter: return "OpenRouter Credits"
        case .directAPI: return "Direct API Spend"
        case .custom: return "Custom Provider"
        case .autoHighest: return "Auto (Tightest Active Limit)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .claude: return "Claude"
        case .antigravityClaude: return "AGY·C"
        case .antigravityGemini: return "AGY·G"
        case .openai: return "Codex"
        case .cursor: return "Cursor"
        case .copilot: return "GH"
        case .geminiCLI: return "Gemini"
        case .windsurf: return "Windsurf"
        case .kiro: return "Kiro"
        case .openrouter: return "OR"
        case .directAPI: return "API"
        case .custom: return "Custom"
        case .autoHighest: return "Auto"
        }
    }

    public var providerID: ProviderID? {
        switch self {
        case .claude: return .claude
        case .antigravityClaude, .antigravityGemini: return .antigravity
        case .openai: return .openai
        case .cursor: return .cursor
        case .copilot: return .copilot
        case .geminiCLI: return .geminiCLI
        case .windsurf: return .windsurf
        case .kiro: return .kiro
        case .openrouter: return .openrouter
        case .directAPI: return .directAPI
        case .custom: return .custom
        case .autoHighest: return nil
        }
    }

    public static func defaultSource(for provider: ProviderID) -> StatusBarSource {
        switch provider {
        case .claude: return .claude
        case .antigravity: return .antigravityGemini
        case .openai: return .openai
        case .cursor: return .cursor
        case .copilot: return .copilot
        case .geminiCLI: return .geminiCLI
        case .windsurf: return .windsurf
        case .kiro: return .kiro
        case .openrouter: return .openrouter
        case .directAPI: return .directAPI
        case .custom: return .custom
        }
    }

    /// Concrete per-model sources available for multi-limit checklists (excludes `.autoHighest`).
    public static func availableConcreteSources(for enabledProviders: Set<ProviderID>) -> [StatusBarSource] {
        var result: [StatusBarSource] = []
        for id in ProviderID.allCases where enabledProviders.contains(id) {
            if id == .antigravity {
                result.append(.antigravityGemini)
                result.append(.antigravityClaude)
            } else {
                result.append(defaultSource(for: id))
            }
        }
        if result.isEmpty {
            result = [.claude, .antigravityGemini, .antigravityClaude, .openai, .cursor]
        }
        return result
    }

    public static func availableSources(for enabledProviders: Set<ProviderID>) -> [StatusBarSource] {
        availableConcreteSources(for: enabledProviders) + [.autoHighest]
    }
}

public enum DesktopWidgetSize: String, Codable, CaseIterable, Sendable {
    case small
    case medium
    case large
}

public enum ActivityWindowMode: String, Codable, CaseIterable, Sendable {
    case rolling24h
    case calendarToday

    public var label: String {
        switch self {
        case .rolling24h: return "Rolling 24h"
        case .calendarToday: return "Today"
        }
    }
}

/// How quota percentages are phrased across the app: "20% used" vs "80% left".
public enum PercentDisplayMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case used
    case remaining

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .used: return "Used (e.g. 20% used)"
        case .remaining: return "Remaining (e.g. 80% left)"
        }
    }

    /// Converts a used-percent into the value shown for this mode, clamped to 0...100.
    public func displayValue(forUsed used: Double) -> Double {
        let clamped = min(max(used, 0), 100)
        return self == .used ? clamped : 100 - clamped
    }

    /// Short suffix word for this mode ("used" / "left").
    public var suffix: String {
        self == .used ? "used" : "left"
    }

    /// "20%" / "80%" — the bare number in this mode.
    public func format(used: Double) -> String {
        "\(Int(displayValue(forUsed: used).rounded()))%"
    }

    /// "20% used" / "80% left" — the number with an explicit word.
    public func formatWithSuffix(used: Double) -> String {
        "\(format(used: used)) \(suffix)"
    }
}

public enum AnalyticsTimeRange: String, Codable, CaseIterable, Sendable, Identifiable {
    case past24h
    case days7
    case days30
    case days90

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .past24h: return "Past 24h"
        case .days7: return "7 days"
        case .days30: return "30 days"
        case .days90: return "90 days"
        }
    }

    public var compactLabel: String {
        switch self {
        case .past24h: return "24h"
        case .days7: return "7d"
        case .days30: return "30d"
        case .days90: return "90d"
        }
    }

    public var bucketCount: Int {
        switch self {
        case .past24h: return 24
        case .days7: return 7
        case .days30: return 30
        case .days90: return 90
        }
    }
}

public struct UsageInfoSettings: Codable, Sendable, Equatable {
    public var hasCompletedOnboarding: Bool
    public var primaryProvider: ProviderID
    public var statusBarSource: StatusBarSource
    public var statusBarMultiSources: [StatusBarSource]
    public var statusBarIconMode: StatusBarIconMode
    public var showStatusBarLogo: Bool
    public var showStatusBarProviderName: Bool
    public var showMenuBarPercent: Bool
    public var percentDisplayMode: PercentDisplayMode
    public var activityWindowMode: ActivityWindowMode
    public var defaultDashboardRange: AnalyticsTimeRange
    public var includeT3AntigravityLogs: Bool
    public var allowOptionalClaudeKeychainRefresh: Bool
    public var enabledProviders: Set<ProviderID>
    public var optedInSessionProviders: Set<ProviderID>
    public var pinnedMenuBarProvider: ProviderID?
    public var menuBarDisplayMode: MenuBarDisplayMode
    public var compactMode: Bool
    public var refreshIntervalSeconds: TimeInterval
    public var warningThresholdPercent: Double
    public var criticalThresholdPercent: Double
    public var notificationsEnabled: Bool
    public var notifyOnReset: Bool
    public var floatingWidgetEnabled: Bool
    public var floatingWidgetLocked: Bool
    public var floatingWidgetSize: DesktopWidgetSize
    public var floatingWidgetOpacity: Double
    public var customScriptPath: String?
    public var claudeSessionOrgID: String?
    public var antigravityCloudProjectID: String?
    public var openRouterAPIKeyConfigured: Bool
    public var cursorTeamAdminKeyConfigured: Bool
    public var hasMigratedRealtimeClaudeV2: Bool

    public init(
        hasCompletedOnboarding: Bool = false,
        primaryProvider: ProviderID = .claude,
        statusBarSource: StatusBarSource = .claude,
        statusBarMultiSources: [StatusBarSource] = [.claude, .antigravityGemini],
        statusBarIconMode: StatusBarIconMode = .singleIcon,
        showStatusBarLogo: Bool = true,
        showStatusBarProviderName: Bool = false,
        showMenuBarPercent: Bool = true,
        percentDisplayMode: PercentDisplayMode = .used,
        activityWindowMode: ActivityWindowMode = .rolling24h,
        defaultDashboardRange: AnalyticsTimeRange = .days30,
        includeT3AntigravityLogs: Bool = true,
        allowOptionalClaudeKeychainRefresh: Bool = true,
        enabledProviders: Set<ProviderID> = [.claude, .antigravity, .openai, .cursor],
        optedInSessionProviders: Set<ProviderID> = [],
        pinnedMenuBarProvider: ProviderID? = nil,
        menuBarDisplayMode: MenuBarDisplayMode = .singleSmartPill,
        compactMode: Bool = false,
        refreshIntervalSeconds: TimeInterval = 60,
        warningThresholdPercent: Double = 75,
        criticalThresholdPercent: Double = 90,
        notificationsEnabled: Bool = true,
        notifyOnReset: Bool = true,
        floatingWidgetEnabled: Bool = false,
        floatingWidgetLocked: Bool = false,
        floatingWidgetSize: DesktopWidgetSize = .medium,
        floatingWidgetOpacity: Double = 0.94,
        customScriptPath: String? = nil,
        claudeSessionOrgID: String? = nil,
        antigravityCloudProjectID: String? = nil,
        openRouterAPIKeyConfigured: Bool = false,
        cursorTeamAdminKeyConfigured: Bool = false,
        hasMigratedRealtimeClaudeV2: Bool = true
    ) {
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.primaryProvider = primaryProvider
        self.statusBarSource = statusBarSource
        self.statusBarMultiSources = statusBarMultiSources
        self.statusBarIconMode = statusBarIconMode
        self.showStatusBarLogo = showStatusBarLogo
        self.showStatusBarProviderName = showStatusBarProviderName
        self.showMenuBarPercent = showMenuBarPercent
        self.percentDisplayMode = percentDisplayMode
        self.activityWindowMode = activityWindowMode
        self.defaultDashboardRange = defaultDashboardRange
        self.includeT3AntigravityLogs = includeT3AntigravityLogs
        self.allowOptionalClaudeKeychainRefresh = allowOptionalClaudeKeychainRefresh
        self.enabledProviders = enabledProviders
        self.optedInSessionProviders = optedInSessionProviders
        self.pinnedMenuBarProvider = pinnedMenuBarProvider
        self.menuBarDisplayMode = menuBarDisplayMode
        self.compactMode = compactMode
        self.refreshIntervalSeconds = refreshIntervalSeconds
        self.warningThresholdPercent = warningThresholdPercent
        self.criticalThresholdPercent = criticalThresholdPercent
        self.notificationsEnabled = notificationsEnabled
        self.notifyOnReset = notifyOnReset
        self.floatingWidgetEnabled = floatingWidgetEnabled
        self.floatingWidgetLocked = floatingWidgetLocked
        self.floatingWidgetSize = floatingWidgetSize
        self.floatingWidgetOpacity = floatingWidgetOpacity
        self.customScriptPath = customScriptPath
        self.claudeSessionOrgID = claudeSessionOrgID
        self.antigravityCloudProjectID = antigravityCloudProjectID
        self.openRouterAPIKeyConfigured = openRouterAPIKeyConfigured
        self.cursorTeamAdminKeyConfigured = cursorTeamAdminKeyConfigured
        self.hasMigratedRealtimeClaudeV2 = hasMigratedRealtimeClaudeV2
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = UsageInfoSettings()
        self.hasCompletedOnboarding = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? d.hasCompletedOnboarding
        let decodedPrimary = try c.decodeIfPresent(ProviderID.self, forKey: .primaryProvider) ?? d.primaryProvider
        self.primaryProvider = decodedPrimary
        self.statusBarSource = try c.decodeIfPresent(StatusBarSource.self, forKey: .statusBarSource)
            ?? StatusBarSource.defaultSource(for: decodedPrimary)
        self.statusBarMultiSources = try c.decodeIfPresent([StatusBarSource].self, forKey: .statusBarMultiSources)
            ?? d.statusBarMultiSources
        self.statusBarIconMode = try c.decodeIfPresent(StatusBarIconMode.self, forKey: .statusBarIconMode) ?? .singleIcon
        self.showStatusBarLogo = try c.decodeIfPresent(Bool.self, forKey: .showStatusBarLogo) ?? d.showStatusBarLogo
        self.showStatusBarProviderName = try c.decodeIfPresent(Bool.self, forKey: .showStatusBarProviderName) ?? d.showStatusBarProviderName
        self.showMenuBarPercent = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarPercent) ?? d.showMenuBarPercent
        self.percentDisplayMode = try c.decodeIfPresent(PercentDisplayMode.self, forKey: .percentDisplayMode) ?? d.percentDisplayMode
        self.activityWindowMode = try c.decodeIfPresent(ActivityWindowMode.self, forKey: .activityWindowMode) ?? d.activityWindowMode
        self.defaultDashboardRange = try c.decodeIfPresent(AnalyticsTimeRange.self, forKey: .defaultDashboardRange) ?? d.defaultDashboardRange
        self.includeT3AntigravityLogs = try c.decodeIfPresent(Bool.self, forKey: .includeT3AntigravityLogs) ?? d.includeT3AntigravityLogs
        self.allowOptionalClaudeKeychainRefresh = try c.decodeIfPresent(Bool.self, forKey: .allowOptionalClaudeKeychainRefresh) ?? d.allowOptionalClaudeKeychainRefresh
        self.enabledProviders = try c.decodeIfPresent(Set<ProviderID>.self, forKey: .enabledProviders) ?? d.enabledProviders
        self.optedInSessionProviders = try c.decodeIfPresent(Set<ProviderID>.self, forKey: .optedInSessionProviders) ?? d.optedInSessionProviders
        self.pinnedMenuBarProvider = try c.decodeIfPresent(ProviderID.self, forKey: .pinnedMenuBarProvider)
        self.menuBarDisplayMode = try c.decodeIfPresent(MenuBarDisplayMode.self, forKey: .menuBarDisplayMode) ?? d.menuBarDisplayMode
        self.compactMode = try c.decodeIfPresent(Bool.self, forKey: .compactMode) ?? d.compactMode
        self.refreshIntervalSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .refreshIntervalSeconds) ?? d.refreshIntervalSeconds
        self.warningThresholdPercent = try c.decodeIfPresent(Double.self, forKey: .warningThresholdPercent) ?? d.warningThresholdPercent
        self.criticalThresholdPercent = try c.decodeIfPresent(Double.self, forKey: .criticalThresholdPercent) ?? d.criticalThresholdPercent
        self.notificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? d.notificationsEnabled
        self.notifyOnReset = try c.decodeIfPresent(Bool.self, forKey: .notifyOnReset) ?? d.notifyOnReset
        self.floatingWidgetEnabled = try c.decodeIfPresent(Bool.self, forKey: .floatingWidgetEnabled) ?? d.floatingWidgetEnabled
        self.floatingWidgetLocked = try c.decodeIfPresent(Bool.self, forKey: .floatingWidgetLocked) ?? d.floatingWidgetLocked
        self.floatingWidgetSize = try c.decodeIfPresent(DesktopWidgetSize.self, forKey: .floatingWidgetSize) ?? d.floatingWidgetSize
        self.floatingWidgetOpacity = try c.decodeIfPresent(Double.self, forKey: .floatingWidgetOpacity) ?? d.floatingWidgetOpacity
        self.customScriptPath = try c.decodeIfPresent(String.self, forKey: .customScriptPath)
        self.claudeSessionOrgID = try c.decodeIfPresent(String.self, forKey: .claudeSessionOrgID)
        self.antigravityCloudProjectID = try c.decodeIfPresent(String.self, forKey: .antigravityCloudProjectID)
        self.openRouterAPIKeyConfigured = try c.decodeIfPresent(Bool.self, forKey: .openRouterAPIKeyConfigured) ?? d.openRouterAPIKeyConfigured
        self.cursorTeamAdminKeyConfigured = try c.decodeIfPresent(Bool.self, forKey: .cursorTeamAdminKeyConfigured) ?? d.cursorTeamAdminKeyConfigured
        self.hasMigratedRealtimeClaudeV2 = try c.decodeIfPresent(Bool.self, forKey: .hasMigratedRealtimeClaudeV2) ?? false
    }

    public func healthFor(usedPercent: Double) -> ProviderHealth {
        if usedPercent >= criticalThresholdPercent { return .critical }
        if usedPercent >= warningThresholdPercent { return .warning }
        return .normal
    }

    public func isShownInStatusBar(_ source: StatusBarSource) -> Bool {
        switch statusBarIconMode {
        case .singleIcon:
            return statusBarSource == source
        case .multipleIcons:
            return statusBarMultiSources.contains(source)
        }
    }

    public mutating func toggleOrSelectInStatusBar(_ source: StatusBarSource) {
        switch statusBarIconMode {
        case .singleIcon:
            statusBarSource = source
            if let pid = source.providerID {
                primaryProvider = pid
            }
        case .multipleIcons:
            if statusBarMultiSources.contains(source) {
                if statusBarMultiSources.count > 1 {
                    statusBarMultiSources.removeAll { $0 == source }
                }
            } else {
                let order = StatusBarSource.availableConcreteSources(for: enabledProviders)
                var next = statusBarMultiSources + [source]
                next.sort { (order.firstIndex(of: $0) ?? 99) < (order.firstIndex(of: $1) ?? 99) }
                statusBarMultiSources = next
            }
        }
    }
}

public final class SettingsStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()

    public init(directoryURL: URL? = nil) {
        let base = directoryURL ?? UsageInfoPaths.appSupportDirectory
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.fileURL = base.appendingPathComponent("settings.json")
    }

    public func load() -> UsageInfoSettings {
        lock.lock()
        guard let data = try? Data(contentsOf: fileURL),
              var decoded = try? JSONDecoder().decode(UsageInfoSettings.self, from: data) else {
            lock.unlock()
            return UsageInfoSettings()
        }
        var didMigrate = false
        if !decoded.hasMigratedRealtimeClaudeV2 {
            decoded.hasMigratedRealtimeClaudeV2 = true
            decoded.allowOptionalClaudeKeychainRefresh = true
            decoded.refreshIntervalSeconds = min(decoded.refreshIntervalSeconds, 60)
            if decoded.enabledProviders.contains(.claude) {
                if !decoded.statusBarMultiSources.contains(.claude) {
                    decoded.statusBarMultiSources.insert(.claude, at: 0)
                }
                if decoded.statusBarIconMode == .singleIcon && decoded.statusBarSource != .claude {
                    let otherSource = decoded.statusBarSource
                    if otherSource != .autoHighest && !decoded.statusBarMultiSources.contains(otherSource) {
                        decoded.statusBarMultiSources.append(otherSource)
                    }
                    decoded.statusBarIconMode = .multipleIcons
                }
            }
            didMigrate = true
        }
        lock.unlock()
        if didMigrate {
            save(decoded)
        }
        return decoded
    }

    public func save(_ settings: UsageInfoSettings) {
        lock.lock()
        defer { lock.unlock() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(settings) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

public enum UsageInfoPaths {
    public static var homeDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
    }

    public static var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? homeDirectory.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("UsageInfo", isDirectory: true)
    }

    public static var configDirectory: URL {
        homeDirectory.appendingPathComponent(".config/usageinfo", isDirectory: true)
    }

    public static var claudeConfigFile: URL {
        homeDirectory.appendingPathComponent(".claude.json")
    }

    public static var claudeStatusBridgeFile: URL {
        configDirectory.appendingPathComponent("claude-status.json")
    }

    public static var claudeUsageSyncFile: URL {
        configDirectory.appendingPathComponent("claude-usage-sync.json")
    }

    public static var claudeDesktopSupportDirectory: URL {
        homeDirectory.appendingPathComponent("Library/Application Support/Claude", isDirectory: true)
    }

    public static var snapshotCacheFile: URL {
        appSupportDirectory.appendingPathComponent("snapshots-cache.json")
    }

    public static var analyticsDBFile: URL {
        appSupportDirectory.appendingPathComponent("analytics.sqlite")
    }

    public static var customPricingFile: URL {
        configDirectory.appendingPathComponent("pricing.json")
    }

    public static var widgetSnapshotFile: URL {
        appSupportDirectory.appendingPathComponent("widget-snapshot.json")
    }

    public static func appGroupContainerURL(groupID: String = "group.com.usageinfo.shared") -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)
    }
}
