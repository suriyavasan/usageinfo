import Foundation
import Security

public struct ClaudeStatusBridgePayload: Codable, Sendable {
    public struct RateLimits: Codable, Sendable {
        public struct Window: Codable, Sendable {
            public let used_percentage: Double?
            public let resets_at: TimeInterval?
        }
        public let five_hour: Window?
        public let seven_day: Window?
    }

    public struct ModelInfo: Codable, Sendable {
        public let id: String?
        public let display_name: String?
    }

    public struct WorkspaceInfo: Codable, Sendable {
        public let current_dir: String?
        public let project_dir: String?
    }

    public struct ContextWindowInfo: Codable, Sendable {
        public struct CurrentUsage: Codable, Sendable {
            public let input_tokens: Int?
            public let cache_creation_input_tokens: Int?
            public let cache_read_input_tokens: Int?
            public let output_tokens: Int?
        }
        public let context_window_size: Int?
        public let current_usage: CurrentUsage?
        public let used_percentage: Double?
    }

    public let model: ModelInfo?
    public let workspace: WorkspaceInfo?
    public let cwd: String?
    public let rate_limits: RateLimits?
    public let context_window: ContextWindowInfo?
    public let updated_at: TimeInterval?
}

/// ~/.claude.json -> cachedUsageUtilization schema (zero sign-in, zero Keychain prompt).
public struct ClaudeCachedUtilizationEntry: Codable, Sendable {
    public struct Utilization: Codable, Sendable {
        public struct Window: Codable, Sendable {
            public let utilization: Double?
            public let resets_at: String?
        }

        public struct ScopedLimit: Codable, Sendable {
            public struct Scope: Codable, Sendable {
                public struct Model: Codable, Sendable {
                    public let id: String?
                    public let display_name: String?
                }
                public let model: Model?
                public let surface: String?
            }
            public let kind: String?
            public let group: String?
            public let percent: Double?
            public let severity: String?
            public let resets_at: String?
            public let scope: Scope?
            public let is_active: Bool?
        }

        public struct Breakdown: Codable, Sendable {
            public struct Row: Codable, Sendable {
                public let key: String?
                public let display_name: String?
                public let percent: Double?
                public let percent_of_limit: Double?
            }
            public let as_of: String?
            public let rows: [Row]?
        }

        public struct ExtraUsage: Codable, Sendable {
            public let is_enabled: Bool?
            public let monthly_limit: Double?
            public let used_credits: Double?
        }

        public struct Spend: Codable, Sendable {
            public struct Amount: Codable, Sendable {
                public let amount_minor: Int?
                public let exponent: Int?
            }
            public let used: Amount?
            public let enabled: Bool?
        }

        public let five_hour: Window?
        public let seven_day: Window?
        public let limits: [ScopedLimit]?
        public let seven_day_breakdown: Breakdown?
        public let extra_usage: ExtraUsage?
        public let spend: Spend?
    }

    public let fetchedAtMs: Double?
    public let utilization: Utilization?
}

private struct ClaudeDotJSONFile: Codable {
    let cachedUsageUtilization: ClaudeCachedUtilizationEntry?
}

public struct ClaudeRemoteUsageResponse: Codable, Sendable {
    public struct Window: Codable, Sendable {
        public let utilization: Double?
        public let resets_at: String?
    }
    public let five_hour: Window?
    public let seven_day: Window?
    public let seven_day_sonnet: Window?
}

public struct ClaudeOrganizationSummary: Codable, Sendable {
    public let uuid: String
    public let name: String?
    public let capabilities: [String]?
}

/// Zero-Sign-In Claude provider matching T3 Code's local-first limits discovery:
/// 1. Fresh passive statusLine bridge (when actively running Claude Code)
/// 2. ~/.claude.json -> cachedUsageUtilization (0 logins, 0 Keychain popups, preserves exact fetchedAtMs!)
/// 3. Optional Keychain OAuth ('Claude Code-credentials' -> /api/oauth/usage, safe 4-min cooldown)
/// 4. Optional isolated claude.ai WebKit session
/// 5. Rolling 24h / Calendar Today deduplicated JSONL scanner
public struct ClaudeProvider: UsageProvider, @unchecked Sendable {
    public let id: ProviderID = .claude
    public let minimumRefreshInterval: TimeInterval = 60

    private let bridgeFileURL: URL
    private let claudeConfigURL: URL
    private let projectsDirectoryURL: URL
    private let credentialsFileURL: URL

    public init(
        bridgeFileURL: URL = UsageInfoPaths.claudeStatusBridgeFile,
        claudeConfigURL: URL = UsageInfoPaths.claudeConfigFile,
        projectsDirectoryURL: URL = UsageInfoPaths.homeDirectory.appendingPathComponent(".claude/projects"),
        credentialsFileURL: URL = UsageInfoPaths.homeDirectory.appendingPathComponent(".claude/.credentials.json")
    ) {
        self.bridgeFileURL = bridgeFileURL
        self.claudeConfigURL = claudeConfigURL
        self.projectsDirectoryURL = projectsDirectoryURL
        self.credentialsFileURL = credentialsFileURL
    }

    public func isAvailable(context: ProviderContext) async -> Bool {
        FileManager.default.fileExists(atPath: claudeConfigURL.path)
            || FileManager.default.fileExists(atPath: bridgeFileURL.path)
            || FileManager.default.fileExists(atPath: projectsDirectoryURL.path)
            || FileManager.default.fileExists(atPath: "/Applications/Claude.app")
            || context.secrets.loadSecret(for: "claude_session_cookie") != nil
    }

    public func fetchSnapshot(context: ProviderContext) async throws -> QuotaSnapshot {
        let bridgePayload = loadBridgePayload()
        let cachedUtil = loadClaudeDotJSONUtilization()
        let logSummary = scanLocalProjectLogs(mode: context.settings.activityWindowMode, now: context.now)

        // 1. Fresh passive statusLine bridge (<= 10 minutes)
        if let bridge = bridgePayload,
           bridge.rate_limits?.five_hour != nil,
           let ts = bridge.updated_at,
           context.now.timeIntervalSince1970 - ts <= 600 {
            return Self.buildSnapshot(
                bridge: bridge,
                cachedUtil: cachedUtil,
                remoteUsage: nil,
                logSummary: logSummary,
                settings: context.settings,
                source: .passiveBridge,
                now: context.now
            )
        }

        // 2. ~/.claude.json cachedUsageUtilization (zero sign-in!)
        if let cachedUtil, cachedUtil.utilization != nil {
            let ageSeconds = cachedUtil.fetchedAtMs.map { context.now.timeIntervalSince1970 - ($0 / 1000.0) } ?? .infinity
            // If fresh (< 5 min) or user prefers passive mode, return immediately with zero network/Keychain calls!
            if ageSeconds < 300 || !context.settings.allowOptionalClaudeKeychainRefresh {
                if context.secrets.loadSecret(for: "claude_session_cookie") == nil {
                    return Self.buildSnapshot(
                        bridge: bridgePayload,
                        cachedUtil: cachedUtil,
                        remoteUsage: nil,
                        logSummary: logSummary,
                        settings: context.settings,
                        source: .localCache,
                        now: context.now
                    )
                }
            }
        }

        // 3. Optional isolated claude.ai WebKit session cookie
        if let cookieHeader = context.secrets.loadSecret(for: "claude_session_cookie"), !cookieHeader.isEmpty {
            do {
                let remote = try await fetchClaudeWebUsage(
                    cookieHeader: cookieHeader,
                    cachedOrgID: context.settings.claudeSessionOrgID
                )
                return Self.buildSnapshot(
                    bridge: bridgePayload,
                    cachedUtil: cachedUtil,
                    remoteUsage: remote,
                    logSummary: logSummary,
                    settings: context.settings,
                    source: .api,
                    now: context.now
                )
            } catch {
                // Fall back cleanly to ~/.claude.json cachedUtilization if present
                if let cachedUtil, cachedUtil.utilization != nil {
                    return Self.buildSnapshot(
                        bridge: bridgePayload,
                        cachedUtil: cachedUtil,
                        remoteUsage: nil,
                        logSummary: logSummary,
                        settings: context.settings,
                        source: .localCache,
                        now: context.now
                    ).markedStale(message: error.localizedDescription)
                }
                throw error
            }
        }

        // 4. Optional user-approved Keychain / .credentials.json OAuth endpoint
        if context.settings.allowOptionalClaudeKeychainRefresh,
           let oauthToken = loadOptionalOAuthToken(secrets: context.secrets) {
            do {
                let remote = try await fetchAnthropicOAuthUsage(accessToken: oauthToken)
                return Self.buildSnapshot(
                    bridge: bridgePayload,
                    cachedUtil: cachedUtil,
                    remoteUsage: remote,
                    logSummary: logSummary,
                    settings: context.settings,
                    source: .api,
                    now: context.now
                )
            } catch {
                if let cachedUtil, cachedUtil.utilization != nil {
                    return Self.buildSnapshot(
                        bridge: bridgePayload,
                        cachedUtil: cachedUtil,
                        remoteUsage: nil,
                        logSummary: logSummary,
                        settings: context.settings,
                        source: .localCache,
                        now: context.now
                    ).markedStale(message: error.localizedDescription)
                }
                throw error
            }
        }

        // 5. Fallback to ~/.claude.json cachedUtil (even if >5m old) or bridge/logs
        if let cachedUtil, cachedUtil.utilization != nil {
            return Self.buildSnapshot(
                bridge: bridgePayload,
                cachedUtil: cachedUtil,
                remoteUsage: nil,
                logSummary: logSummary,
                settings: context.settings,
                source: .localCache,
                now: context.now
            )
        }

        if bridgePayload != nil || logSummary != nil {
            return Self.buildSnapshot(
                bridge: bridgePayload,
                cachedUtil: nil,
                remoteUsage: nil,
                logSummary: logSummary,
                settings: context.settings,
                source: bridgePayload?.rate_limits != nil ? .passiveBridge : .localLog,
                now: context.now
            )
        }

        if FileManager.default.fileExists(atPath: "/Applications/Claude.app") {
            throw ProviderFetchError.unauthenticated("Run Claude Code once or sign in via Onboarding.")
        }
        throw ProviderFetchError.notInstalled
    }

    public static func buildSnapshot(
        bridge: ClaudeStatusBridgePayload?,
        cachedUtil: ClaudeCachedUtilizationEntry? = nil,
        remoteUsage: ClaudeRemoteUsageResponse?,
        logSummary: ClaudeLogSummary?,
        settings: UsageInfoSettings,
        source: DataSourceKind = .localCache,
        now: Date = Date()
    ) -> QuotaSnapshot {
        var windows: [QuotaWindow] = []
        var scopedLimits: [ScopedQuotaWindow] = []
        var surfaceBreakdown: [SurfaceShare] = []
        var extraSpend: SpendSummary?
        var effectiveFetchedAt = now

        if let remoteUsage {
            if let five = remoteUsage.five_hour, let pct = five.utilization {
                let resetDate = parseISO8601(five.resets_at)
                windows.append(QuotaWindow(
                    kind: .fiveHour,
                    label: "5-Hour Window",
                    usedPercent: pct,
                    resetsAt: resetDate,
                    resetDescription: resetDate.map { QuotaFormatter.formatResetPhrase($0, from: now) }
                ))
            }
            if let week = remoteUsage.seven_day, let pct = week.utilization {
                let resetDate = parseISO8601(week.resets_at)
                windows.append(QuotaWindow(
                    kind: .weekly,
                    label: "Weekly",
                    usedPercent: pct,
                    resetsAt: resetDate,
                    resetDescription: resetDate.map { "Resets \(Self.weekdayFormatter.string(from: $0))" }
                ))
            }
        } else if let rl = bridge?.rate_limits, (source == .passiveBridge || cachedUtil?.utilization == nil) {
            if let ts = bridge?.updated_at {
                effectiveFetchedAt = Date(timeIntervalSince1970: ts)
            }
            if let five = rl.five_hour, let pct = five.used_percentage {
                let resetDate = five.resets_at.map { Date(timeIntervalSince1970: $0) }
                windows.append(QuotaWindow(
                    kind: .fiveHour,
                    label: "5-Hour Window",
                    usedPercent: pct,
                    resetsAt: resetDate,
                    resetDescription: resetDate.map { QuotaFormatter.formatResetPhrase($0, from: now) }
                ))
            }
            if let week = rl.seven_day, let pct = week.used_percentage {
                let resetDate = week.resets_at.map { Date(timeIntervalSince1970: $0) }
                windows.append(QuotaWindow(
                    kind: .weekly,
                    label: "Weekly",
                    usedPercent: pct,
                    resetsAt: resetDate,
                    resetDescription: resetDate.map { "Resets \(Self.weekdayFormatter.string(from: $0))" }
                ))
            }
        } else if let util = cachedUtil?.utilization {
            if let ms = cachedUtil?.fetchedAtMs {
                effectiveFetchedAt = Date(timeIntervalSince1970: ms / 1000.0)
            }
            if let five = util.five_hour, let pct = five.utilization {
                let resetDate = parseISO8601(five.resets_at)
                windows.append(QuotaWindow(
                    kind: .fiveHour,
                    label: "5-Hour Window",
                    usedPercent: pct,
                    resetsAt: resetDate,
                    resetDescription: resetDate.map { QuotaFormatter.formatResetPhrase($0, from: now) }
                ))
            }
            if let week = util.seven_day, let pct = week.utilization {
                let resetDate = parseISO8601(week.resets_at)
                windows.append(QuotaWindow(
                    kind: .weekly,
                    label: "Weekly",
                    usedPercent: pct,
                    resetsAt: resetDate,
                    resetDescription: resetDate.map { "Resets \(Self.weekdayFormatter.string(from: $0))" }
                ))
            }
        }

        // Always enrich with scoped model limits & 7-day surface breakdown from ~/.claude.json when present!
        if let util = cachedUtil?.utilization {
            if let limits = util.limits {
                for lim in limits where lim.kind == "weekly_scoped" {
                    guard let pct = lim.percent else { continue }
                    let label = lim.scope?.model?.display_name ?? lim.scope?.surface ?? "Scoped"
                    let resetDate = parseISO8601(lim.resets_at)
                    scopedLimits.append(ScopedQuotaWindow(
                        scopeLabel: label,
                        usedPercent: pct,
                        resetsAt: resetDate,
                        resetDescription: resetDate.map { "Resets \(Self.weekdayFormatter.string(from: $0))" }
                    ))
                }
            }
            if let rows = util.seven_day_breakdown?.rows {
                for row in rows where (row.percent ?? 0) > 0 {
                    surfaceBreakdown.append(SurfaceShare(
                        id: row.key ?? UUID().uuidString,
                        displayName: row.display_name ?? row.key ?? "Other",
                        sharePercent: row.percent ?? 0,
                        limitPercent: row.percent_of_limit ?? 0
                    ))
                }
            }
            if let sp = util.spend {
                let minor = Double(sp.used?.amount_minor ?? 0)
                let exp = Double(sp.used?.exponent ?? 2)
                let usd = minor / pow(10.0, exp)
                extraSpend = SpendSummary(enabled: sp.enabled ?? false, usedUSD: usd, limitUSD: util.extra_usage?.monthly_limit)
            }
        }

        let activeContext: ContextUsage?
        if let cw = bridge?.context_window,
           let size = cw.context_window_size, size > 0 {
            let cu = cw.current_usage
            let used = (cu?.input_tokens ?? 0)
                + (cu?.cache_creation_input_tokens ?? 0)
                + (cu?.cache_read_input_tokens ?? 0)
            let projectDir = bridge?.workspace?.project_dir ?? bridge?.workspace?.current_dir ?? bridge?.cwd ?? "claude"
            let projectName = URL(fileURLWithPath: projectDir).lastPathComponent
            let updatedAt = bridge?.updated_at.map { Date(timeIntervalSince1970: $0) } ?? now
            let computedUsed = used > 0 ? used : Int((cw.used_percentage ?? 0) / 100.0 * Double(size))
            activeContext = ContextUsage(
                projectName: projectName.isEmpty ? "claude" : projectName,
                modelName: bridge?.model?.display_name ?? bridge?.model?.id,
                usedTokens: computedUsed,
                usableTokens: Self.usableWindowTokens(reportedSize: size, usedTokens: computedUsed),
                updatedAt: updatedAt
            )
        } else {
            activeContext = logSummary?.latestContext
        }

        let todayStats: DailyActivity? = logSummary.map {
            DailyActivity(messageCount: $0.activityMessages, totalTokens: $0.activityTokens)
        }

        let maxUsed = windows.map(\.usedPercent).max() ?? 0
        var health: ProviderHealth = windows.isEmpty ? .unconfigured : settings.healthFor(usedPercent: maxUsed)
        if !windows.isEmpty && now.timeIntervalSince(effectiveFetchedAt) > 3600 && source == .localCache {
            health = .stale
        }

        return QuotaSnapshot(
            id: .claude,
            displayName: "Claude Code",
            planBadge: inferPlanBadge(bridge: bridge),
            windows: windows,
            scopedLimits: scopedLimits,
            surfaceBreakdown: surfaceBreakdown,
            extraSpend: extraSpend,
            activeContext: activeContext,
            todayStats: todayStats,
            health: health,
            source: source,
            statusMessage: windows.isEmpty ? "Connect Claude in Onboarding or run Claude Code once." : nil,
            fetchedAt: effectiveFetchedAt
        )
    }

    // MARK: - Local ~/.claude.json Reader

    public func loadClaudeDotJSONUtilization() -> ClaudeCachedUtilizationEntry? {
        guard let data = try? Data(contentsOf: claudeConfigURL),
              let decoded = try? JSONDecoder().decode(ClaudeDotJSONFile.self, from: data) else {
            return nil
        }
        return decoded.cachedUsageUtilization
    }

    // MARK: - Remote Fetchers

    private func fetchClaudeWebUsage(cookieHeader: String, cachedOrgID: String?) async throws -> ClaudeRemoteUsageResponse {
        let orgID: String
        if let cachedOrgID, !cachedOrgID.isEmpty {
            orgID = cachedOrgID
        } else {
            orgID = try await fetchPrimaryOrganizationID(cookieHeader: cookieHeader)
        }

        guard let url = URL(string: "https://claude.ai/api/organizations/\(orgID)/usage") else {
            throw ProviderFetchError.networkFailure("Invalid claude.ai usage URL")
        }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderFetchError.networkFailure("No HTTP response from claude.ai")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw ProviderFetchError.unauthenticated("Claude web session expired.")
        }
        if http.statusCode == 429 {
            let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 240
            throw ProviderFetchError.rateLimited(retryAfter: retry)
        }
        guard (200...299).contains(http.statusCode) else {
            throw ProviderFetchError.networkFailure("HTTP \(http.statusCode) from claude.ai")
        }
        return try JSONDecoder().decode(ClaudeRemoteUsageResponse.self, from: data)
    }

    private func fetchPrimaryOrganizationID(cookieHeader: String) async throws -> String {
        guard let url = URL(string: "https://claude.ai/api/organizations") else {
            throw ProviderFetchError.networkFailure("Invalid claude.ai orgs URL")
        }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderFetchError.networkFailure("No HTTP response")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw ProviderFetchError.unauthenticated("Claude web session expired.")
        }
        guard (200...299).contains(http.statusCode) else {
            throw ProviderFetchError.networkFailure("HTTP \(http.statusCode) from claude.ai")
        }
        let orgs = try JSONDecoder().decode([ClaudeOrganizationSummary].self, from: data)
        guard let first = orgs.first(where: { $0.capabilities?.contains("chat") ?? true }) ?? orgs.first else {
            throw ProviderFetchError.parseFailure("No Claude organization found.")
        }
        return first.uuid
    }

    private func fetchAnthropicOAuthUsage(accessToken: String) async throws -> ClaudeRemoteUsageResponse {
        guard let url = URL(string: "https://api.anthropic.com/api/oauth/usage") else {
            throw ProviderFetchError.networkFailure("Invalid Anthropic OAuth URL")
        }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "GET"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("claude-code/2.1.326", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderFetchError.networkFailure("No HTTP response")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw ProviderFetchError.unauthenticated("Claude OAuth token expired.")
        }
        if http.statusCode == 429 {
            let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 240
            throw ProviderFetchError.rateLimited(retryAfter: retry)
        }
        guard (200...299).contains(http.statusCode) else {
            throw ProviderFetchError.networkFailure("HTTP \(http.statusCode) from Anthropic usage API")
        }
        return try JSONDecoder().decode(ClaudeRemoteUsageResponse.self, from: data)
    }

    private func loadOptionalOAuthToken(secrets: SecretStoring) -> String? {
        if let stored = secrets.loadSecret(for: "claude_oauth_token"), !stored.isEmpty {
            return stored
        }
        if let data = try? Data(contentsOf: credentialsFileURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let oauth = json["claudeAiOauth"] as? [String: Any],
           let token = oauth["accessToken"] as? String, !token.isEmpty {
            return token
        }
        // Only query macOS Keychain when user explicitly enabled allowOptionalClaudeKeychainRefresh
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Claude Code-credentials",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty else {
            return nil
        }
        return token
    }

    // MARK: - Helpers & Deduplicated Local JSONL Scanner

    private static func parseISO8601(_ str: String?) -> Date? {
        guard let str else { return nil }
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = frac.date(from: str) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: str)
    }

    private static func inferPlanBadge(bridge: ClaudeStatusBridgePayload?) -> String {
        if let name = bridge?.model?.display_name, name.localizedCaseInsensitiveContains("Opus") {
            return "Pro / Max"
        }
        return "Pro"
    }

    private static func usableWindowTokens(reportedSize: Int, usedTokens: Int) -> Int {
        if reportedSize >= 900_000 || usedTokens > 185_000 { return 1_000_000 }
        if reportedSize >= 200_000 { return usedTokens > 155_000 ? 200_000 : 155_000 }
        return reportedSize
    }

    private func loadBridgePayload() -> ClaudeStatusBridgePayload? {
        guard let data = try? Data(contentsOf: bridgeFileURL) else { return nil }
        return try? JSONDecoder().decode(ClaudeStatusBridgePayload.self, from: data)
    }

    public struct ClaudeLogSummary: Sendable {
        public let activityMessages: Int
        public let activityTokens: Int
        public let latestContext: ContextUsage?
    }

    private func scanLocalProjectLogs(mode: ActivityWindowMode, now: Date) -> ClaudeLogSummary? {
        let fm = FileManager.default
        guard let projectDirs = try? fm.contentsOfDirectory(
            at: projectsDirectoryURL,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let cutoff: Date = mode == .rolling24h
            ? now.addingTimeInterval(-86_400)
            : Calendar.current.startOfDay(for: now)

        var jsonlFiles: [(url: URL, mtime: Date)] = []
        for dir in projectDirs {
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for file in files where file.pathExtension == "jsonl" {
                let attrs = try? file.resourceValues(forKeys: [.contentModificationDateKey])
                let mtime = attrs?.contentModificationDate ?? .distantPast
                jsonlFiles.append((file, mtime))
            }
        }

        guard !jsonlFiles.isEmpty else { return nil }
        jsonlFiles.sort { $0.mtime > $1.mtime }

        let candidates = jsonlFiles.filter { $0.mtime >= cutoff }
        let filesToScan = candidates.isEmpty ? [jsonlFiles[0]] : candidates

        var totalMessages = 0
        var totalTokens = 0
        var latestContext: ContextUsage?
        var latestContextDate: Date = .distantPast

        for (index, item) in filesToScan.prefix(30).enumerated() {
            guard let content = try? String(contentsOf: item.url, encoding: .utf8) else { continue }
            let parsed = Self.parseClaudeJSONL(content: content, cutoff: cutoff)
            totalMessages += parsed.activityMessages
            totalTokens += parsed.activityTokens
            if (index == 0 || parsed.latestContextDate > latestContextDate), let ctx = parsed.latestContext {
                latestContext = ctx
                latestContextDate = parsed.latestContextDate
            }
        }

        return ClaudeLogSummary(
            activityMessages: totalMessages,
            activityTokens: totalTokens,
            latestContext: latestContext
        )
    }

    public static func parseClaudeJSONL(
        content: String,
        cutoff: Date
    ) -> (activityMessages: Int, activityTokens: Int, latestContext: ContextUsage?, latestContextDate: Date) {
        var messages = 0
        var latestCtx: ContextUsage?
        var latestDate: Date = .distantPast

        // Deduplicate streaming chunks sharing requestId:message.id
        struct DedupEntry {
            let total: Int
            let contextUsed: Int
        }
        var dedupedByKey: [String: DedupEntry] = [:]
        var fallbackCounter = 0

        let isoWithFrac = ISO8601DateFormatter()
        isoWithFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]

        for line in content.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }

            let tsString = obj["timestamp"] as? String
            let entryDate = tsString.flatMap { isoWithFrac.date(from: $0) ?? isoPlain.date(from: $0) }
            let withinWindow = (entryDate ?? .distantPast) >= cutoff

            let type = obj["type"] as? String
            if type == "user" && withinWindow {
                messages += 1
            }

            if type == "assistant",
               let msg = obj["message"] as? [String: Any],
               let usage = msg["usage"] as? [String: Any] {
                let inp = usage["input_tokens"] as? Int ?? 0
                let cacheCreate = usage["cache_creation_input_tokens"] as? Int ?? 0
                let cacheRead = usage["cache_read_input_tokens"] as? Int ?? 0
                let out = usage["output_tokens"] as? Int ?? 0

                let total = inp + cacheCreate + cacheRead + out
                let contextUsed = inp + cacheCreate + cacheRead

                if withinWindow {
                    let reqID = obj["requestId"] as? String
                    let msgID = msg["id"] as? String
                    let key: String
                    if let reqID, let msgID {
                        key = "\(reqID):\(msgID)"
                    } else if let uuid = obj["uuid"] as? String {
                        key = uuid
                    } else {
                        fallbackCounter += 1
                        key = "line-\(fallbackCounter)"
                    }
                    if let prev = dedupedByKey[key] {
                        if total >= prev.total {
                            dedupedByKey[key] = DedupEntry(total: total, contextUsed: contextUsed)
                        }
                    } else {
                        dedupedByKey[key] = DedupEntry(total: total, contextUsed: contextUsed)
                    }
                }

                let entryTime = entryDate ?? Date()
                if contextUsed > 0 && entryTime >= latestDate {
                    let cwd = obj["cwd"] as? String ?? "claude"
                    let project = URL(fileURLWithPath: cwd).lastPathComponent
                    let model = msg["model"] as? String
                    let usable = usableWindowTokens(reportedSize: 200_000, usedTokens: contextUsed)
                    latestCtx = ContextUsage(
                        projectName: project.isEmpty ? "claude" : project,
                        modelName: model,
                        usedTokens: contextUsed,
                        usableTokens: usable,
                        updatedAt: entryTime
                    )
                    latestDate = entryTime
                }
            }
        }

        let totalTokens = dedupedByKey.values.reduce(0) { $0 + $1.total }
        return (messages, totalTokens, latestCtx, latestDate)
    }

    private static let weekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE h:mm a"
        return f
    }()
}

/// Optional zero-latency passive statusLine booster for Claude Code CLI users.
public enum ClaudeStatusBridgeInstaller {
    public static var scriptURL: URL {
        UsageInfoPaths.configDirectory.appendingPathComponent("claude-statusline.sh")
    }

    public static var claudeSettingsURL: URL {
        UsageInfoPaths.homeDirectory.appendingPathComponent(".claude/settings.json")
    }

    public static func isInstalled() -> Bool {
        guard FileManager.default.isExecutableFile(atPath: scriptURL.path),
              let data = try? Data(contentsOf: claudeSettingsURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let statusLine = json["statusLine"] as? [String: Any],
              let cmd = statusLine["command"] as? String else {
            return false
        }
        return cmd.contains("claude-statusline.sh")
    }

    public static func install() throws {
        try FileManager.default.createDirectory(at: UsageInfoPaths.configDirectory, withIntermediateDirectories: true)

        var existingCommand: String?
        var root: [String: Any] = [:]

        if let data = try? Data(contentsOf: claudeSettingsURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = json
            if let existing = json["statusLine"] as? [String: Any],
               let cmd = existing["command"] as? String,
               !cmd.contains("claude-statusline.sh") {
                existingCommand = cmd
            }
        }

        let bridgeOut = UsageInfoPaths.claudeStatusBridgeFile.path
        let wrappedLine = existingCommand.map { cmd in
            let escaped = cmd.replacingOccurrences(of: "'", with: "'\\''")
            return "printf '%s' \"$INPUT\" | /bin/sh -c '\(escaped)' || true"
        } ?? ""

        let script = """
        #!/bin/bash
        set -euo pipefail
        INPUT="$(cat)"
        mkdir -p "\(UsageInfoPaths.configDirectory.path)"
        python3 - "$INPUT" "\(bridgeOut)" <<'PY'
        import json, sys, time, os
        raw = sys.argv[1]
        out = sys.argv[2]
        try:
            data = json.loads(raw) if raw.strip() else {}
        except Exception:
            data = {}
        data["updated_at"] = time.time()
        tmp = out + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(data, f)
        os.replace(tmp, out)
        PY
        \(wrappedLine)
        """

        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        try FileManager.default.createDirectory(at: claudeSettingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        root["statusLine"] = [
            "type": "command",
            "command": scriptURL.path
        ]
        let outData = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try outData.write(to: claudeSettingsURL, options: .atomic)
    }
}
