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

/// Rich utilization schema shared by ~/.claude.json, /api/oauth/usage?cedar_ember=1, claude.ai/api/organizations/{id}/usage, and claude-usage-sync.json.
public struct ClaudeCachedUtilizationEntry: Codable, Sendable {
    public struct Utilization: Codable, Sendable {
        public struct Window: Codable, Sendable {
            public let utilization: Double?
            public let resets_at: String?

            public init(utilization: Double?, resets_at: String?) {
                self.utilization = utilization
                self.resets_at = resets_at
            }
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
        public let seven_day_opus: Window?
        public let seven_day_sonnet: Window?
        public let limits: [ScopedLimit]?
        public let seven_day_breakdown: Breakdown?
        public let extra_usage: ExtraUsage?
        public let spend: Spend?

        public init(
            five_hour: Window? = nil,
            seven_day: Window? = nil,
            seven_day_opus: Window? = nil,
            seven_day_sonnet: Window? = nil,
            limits: [ScopedLimit]? = nil,
            seven_day_breakdown: Breakdown? = nil,
            extra_usage: ExtraUsage? = nil,
            spend: Spend? = nil
        ) {
            self.five_hour = five_hour
            self.seven_day = seven_day
            self.seven_day_opus = seven_day_opus
            self.seven_day_sonnet = seven_day_sonnet
            self.limits = limits
            self.seven_day_breakdown = seven_day_breakdown
            self.extra_usage = extra_usage
            self.spend = spend
        }
    }

    public let fetchedAtMs: Double?
    public let utilization: Utilization?

    public init(fetchedAtMs: Double?, utilization: Utilization?) {
        self.fetchedAtMs = fetchedAtMs
        self.utilization = utilization
    }
}

private struct ClaudeDotJSONAccount: Codable {
    let organizationUuid: String?
    let accountUuid: String?
    let userRateLimitTier: String?
    let organizationRateLimitTier: String?
    let seatTier: String?
    let billingType: String?
}

private struct ClaudeDotJSONFile: Codable {
    let cachedUsageUtilization: ClaudeCachedUtilizationEntry?
    let oauthAccount: ClaudeDotJSONAccount?
}

private struct ClaudeDesktopPlanHistoryFile: Codable {
    struct Sample: Codable {
        struct Usage: Codable {
            let fh: Double?
            let sd: Double?
        }
        let t: Double?
        let org: String?
        let u: Usage?
    }
    let samples: [Sample]?
}

public struct ClaudeRemoteUsageResponse: Codable, Sendable {
    public struct Window: Codable, Sendable {
        public let utilization: Double?
        public let resets_at: String?
    }
    public let five_hour: Window?
    public let seven_day: Window?
    public let seven_day_sonnet: Window?
    public let seven_day_opus: Window?
}

public struct ClaudeOrganizationSummary: Codable, Sendable {
    public let uuid: String
    public let name: String?
    public let capabilities: [String]?
}

/// Thread-safe OAuth token + usage coordinator that uses Apple's `/usr/bin/security` CLI (zero Keychain ACL popups),
/// refreshes expired access tokens safely, and rate-limits network calls so rapid FSEvents never trigger HTTP 429s.
actor ClaudeOAuthCoordinator {
    static let shared = ClaudeOAuthCoordinator()

    private static let oauthClientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
    private static let tokenEndpoint = URL(string: "https://platform.claude.com/v1/oauth/token")!
    private static let usageEndpoint = URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1")!

    private var lastUsageFetchAt: Date?
    private var lastCachedUtilization: ClaudeCachedUtilizationEntry?
    private var refreshCooldownUntil: Date?
    private var usageCooldownUntil: Date?
    private var cachedPlanBadge: String?

    struct KeychainOAuthRecord {
        var fullRoot: [String: Any]
        var accessToken: String?
        var refreshToken: String?
        var expiresAtMs: Int64?
        var scopes: [String]
        var subscriptionType: String?
        var rateLimitTier: String?
    }

    func latestPlanBadge() -> String? {
        if let cachedPlanBadge { return cachedPlanBadge }
        if let rec = readKeychainCredentials() {
            let badge = Self.formatPlanBadge(subscriptionType: rec.subscriptionType, rateLimitTier: rec.rateLimitTier)
            cachedPlanBadge = badge
            return badge
        }
        return nil
    }

    func fetchLiveUtilization(
        secrets: SecretStoring,
        credentialsFileURL: URL,
        syncFileURL: URL,
        now: Date
    ) async throws -> (entry: ClaudeCachedUtilizationEntry, planBadge: String?) {
        // Deduplicate rapid back-to-back triggers (e.g. FSEvents bursts within 20s)
        if let lastFetch = lastUsageFetchAt,
           let lastEntry = lastCachedUtilization,
           now.timeIntervalSince(lastFetch) < 20 {
            return (lastEntry, cachedPlanBadge)
        }

        if let cooldown = usageCooldownUntil, now < cooldown {
            throw ProviderFetchError.rateLimited(retryAfter: cooldown.timeIntervalSince(now))
        }

        let (token, record) = try await resolveValidAccessToken(secrets: secrets, credentialsFileURL: credentialsFileURL, now: now)
        if let record {
            cachedPlanBadge = Self.formatPlanBadge(subscriptionType: record.subscriptionType, rateLimitTier: record.rateLimitTier)
        }

        do {
            let util = try await requestUsage(accessToken: token)
            let entry = ClaudeCachedUtilizationEntry(fetchedAtMs: now.timeIntervalSince1970 * 1000.0, utilization: util)
            lastUsageFetchAt = now
            lastCachedUtilization = entry
            Self.persistSyncEntry(entry, to: syncFileURL)
            return (entry, cachedPlanBadge)
        } catch ProviderFetchError.unauthenticated {
            // Access token rejected with 401 — attempt a single refresh if refreshToken is available and not cooling down
            guard let rec = record ?? readKeychainCredentials(),
                  let refreshToken = rec.refreshToken, !refreshToken.isEmpty else {
                throw ProviderFetchError.unauthenticated("Claude OAuth token expired.")
            }
            let refreshedToken = try await refreshAccessToken(record: rec, refreshToken: refreshToken, now: now)
            let util = try await requestUsage(accessToken: refreshedToken)
            let entry = ClaudeCachedUtilizationEntry(fetchedAtMs: now.timeIntervalSince1970 * 1000.0, utilization: util)
            lastUsageFetchAt = now
            lastCachedUtilization = entry
            Self.persistSyncEntry(entry, to: syncFileURL)
            return (entry, cachedPlanBadge)
        } catch ProviderFetchError.rateLimited(let retry) {
            let wait = max(retry ?? 180, 120)
            usageCooldownUntil = now.addingTimeInterval(wait)
            throw ProviderFetchError.rateLimited(retryAfter: wait)
        }
    }

    private func resolveValidAccessToken(
        secrets: SecretStoring,
        credentialsFileURL: URL,
        now: Date
    ) async throws -> (String, KeychainOAuthRecord?) {
        if let stored = secrets.loadSecret(for: "claude_oauth_token"), !stored.isEmpty {
            return (stored, nil)
        }

        if let fileRec = readFileCredentials(url: credentialsFileURL),
           let tok = fileRec.accessToken, !tok.isEmpty {
            let nowMs = Int64(now.timeIntervalSince1970 * 1000)
            if let exp = fileRec.expiresAtMs, exp <= nowMs + 30_000,
               let rt = fileRec.refreshToken, !rt.isEmpty {
                let refreshed = try await refreshAccessToken(record: fileRec, refreshToken: rt, now: now)
                return (refreshed, fileRec)
            }
            return (tok, fileRec)
        }

        guard let rec = readKeychainCredentials() else {
            throw ProviderFetchError.unauthenticated("Claude Code credentials not found.")
        }

        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        if let tok = rec.accessToken, !tok.isEmpty {
            if let exp = rec.expiresAtMs {
                if exp > nowMs + 30_000 {
                    return (tok, rec)
                }
            } else {
                return (tok, rec)
            }
        }

        guard let refreshToken = rec.refreshToken, !refreshToken.isEmpty else {
            throw ProviderFetchError.unauthenticated("Claude OAuth access token expired.")
        }

        let refreshed = try await refreshAccessToken(record: rec, refreshToken: refreshToken, now: now)
        return (refreshed, rec)
    }

    private func refreshAccessToken(record: KeychainOAuthRecord, refreshToken: String, now: Date) async throws -> String {
        if let cooldown = refreshCooldownUntil, now < cooldown {
            throw ProviderFetchError.rateLimited(retryAfter: cooldown.timeIntervalSince(now))
        }

        var bodyObj: [String: Any] = [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": Self.oauthClientID
        ]
        if !record.scopes.isEmpty {
            bodyObj["scope"] = record.scopes.joined(separator: " ")
        }

        var req = URLRequest(url: Self.tokenEndpoint, timeoutInterval: 12)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("claude-code/2.1.326", forHTTPHeaderField: "User-Agent")
        req.httpBody = try JSONSerialization.data(withJSONObject: bodyObj)

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderFetchError.networkFailure("No HTTP response from Claude OAuth refresh")
        }

        if http.statusCode == 429 {
            let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 900
            refreshCooldownUntil = now.addingTimeInterval(max(retry, 600))
            throw ProviderFetchError.rateLimited(retryAfter: retry)
        }

        if http.statusCode == 400 || http.statusCode == 401 || http.statusCode == 403 {
            refreshCooldownUntil = now.addingTimeInterval(900)
            throw ProviderFetchError.unauthenticated("Claude OAuth refresh token needs re-login.")
        }

        guard (200...299).contains(http.statusCode),
              let tokJSON = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newAccessToken = tokJSON["access_token"] as? String, !newAccessToken.isEmpty else {
            refreshCooldownUntil = now.addingTimeInterval(300)
            throw ProviderFetchError.networkFailure("HTTP \(http.statusCode) refreshing Claude OAuth token")
        }

        var updatedRoot = record.fullRoot
        var oauthDict = (updatedRoot["claudeAiOauth"] as? [String: Any]) ?? [:]
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        oauthDict["accessToken"] = newAccessToken
        if let newRefresh = tokJSON["refresh_token"] as? String, !newRefresh.isEmpty {
            oauthDict["refreshToken"] = newRefresh
        }
        if let expiresIn = (tokJSON["expires_in"] as? NSNumber)?.int64Value {
            oauthDict["expiresAt"] = nowMs + expiresIn * 1000
        }
        if let rtExpiresIn = (tokJSON["refresh_token_expires_in"] as? NSNumber)?.int64Value {
            oauthDict["refreshTokenExpiresAt"] = nowMs + rtExpiresIn * 1000
        }
        if let scopeStr = tokJSON["scope"] as? String, !scopeStr.isEmpty {
            oauthDict["scopes"] = scopeStr.split(separator: " ").map(String.init)
        }
        updatedRoot["claudeAiOauth"] = oauthDict
        writeKeychainCredentials(updatedRoot)

        refreshCooldownUntil = nil
        return newAccessToken
    }

    private func requestUsage(accessToken: String) async throws -> ClaudeCachedUtilizationEntry.Utilization {
        var req = URLRequest(url: Self.usageEndpoint, timeoutInterval: 10)
        req.httpMethod = "GET"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("claude-code/2.1.326", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderFetchError.networkFailure("No HTTP response from Anthropic usage API")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw ProviderFetchError.unauthenticated("Claude OAuth token expired.")
        }
        if http.statusCode == 429 {
            let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 180
            throw ProviderFetchError.rateLimited(retryAfter: retry)
        }
        guard (200...299).contains(http.statusCode) else {
            throw ProviderFetchError.networkFailure("HTTP \(http.statusCode) from Anthropic usage API")
        }
        return try JSONDecoder().decode(ClaudeCachedUtilizationEntry.Utilization.self, from: data)
    }

    private func readFileCredentials(url: URL) -> KeychainOAuthRecord? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return parseCredentialsData(data)
    }

    /// Reads `"Claude Code-credentials"` via `/usr/bin/security` so macOS never shows an unsigned-binary Keychain ACL prompt.
    private func readKeychainCredentials() -> KeychainOAuthRecord? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            return parseCredentialsData(data)
        } catch {
            return nil
        }
    }

    private func parseCredentialsData(_ data: Data) -> KeychainOAuthRecord? {
        guard let trimmed = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: trimmed) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any] else {
            return nil
        }
        return KeychainOAuthRecord(
            fullRoot: json,
            accessToken: oauth["accessToken"] as? String,
            refreshToken: oauth["refreshToken"] as? String,
            expiresAtMs: (oauth["expiresAt"] as? NSNumber)?.int64Value,
            scopes: (oauth["scopes"] as? [String]) ?? [],
            subscriptionType: oauth["subscriptionType"] as? String,
            rateLimitTier: oauth["rateLimitTier"] as? String
        )
    }

    /// Updates `"Claude Code-credentials"` via `/usr/bin/security -i` stdin (matching Claude Code CLI's exact ACL-preserving method).
    private func writeKeychainCredentials(_ root: [String: Any]) {
        guard let jsonData = try? JSONSerialization.data(withJSONObject: root),
              let user = ProcessInfo.processInfo.environment["USER"] ?? NSUserName() as String?,
              !user.isEmpty else {
            return
        }
        let hex = jsonData.map { String(format: "%02x", $0) }.joined()
        let cmd = "add-generic-password -U -a \"\(user)\" -s \"Claude Code-credentials\" -X \"\(hex)\"\n"

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = ["-i"]
        let inPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            inPipe.fileHandleForWriting.write(Data(cmd.utf8))
            try? inPipe.fileHandleForWriting.close()
            proc.waitUntilExit()
        } catch {
            return
        }
    }

    static func persistSyncEntry(_ entry: ClaudeCachedUtilizationEntry, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(entry) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func formatPlanBadge(subscriptionType: String?, rateLimitTier: String?) -> String? {
        let tier = (rateLimitTier ?? "").lowercased()
        if tier.contains("max_20x") || tier.contains("20x") { return "Max 20x" }
        if tier.contains("max_5x") || tier.contains("5x") { return "Max 5x" }
        if tier.contains("max") { return "Max" }
        if tier.contains("team") { return "Team" }
        if tier.contains("enterprise") { return "Enterprise" }
        if tier.contains("pro") { return "Pro" }

        switch (subscriptionType ?? "").lowercased() {
        case "max": return "Max"
        case "pro": return "Pro"
        case "team": return "Team"
        case "enterprise": return "Enterprise"
        default: return nil
        }
    }
}

/// Real-Time Zero-Sign-In Claude provider:
/// 1. Live hook/sync cache (`~/.config/usageinfo/claude-usage-sync.json`) & `statusLine` bridge (`claude-status.json`)
/// 2. Isolated `claude.ai` WebKit session (`claude_session_cookie`) when configured
/// 3. Keychain OAuth (`/api/oauth/usage?cedar_ember=1` with automatic `refreshToken` renewal via `/usr/bin/security`)
/// 4. `~/.claude.json -> cachedUsageUtilization` & Claude Desktop `plan-usage-history.json` with automatic window reset rollover
/// 5. Rolling 24h / Calendar Today deduplicated JSONL + Claude Desktop session scanner
public struct ClaudeProvider: UsageProvider, @unchecked Sendable {
    public let id: ProviderID = .claude
    public let minimumRefreshInterval: TimeInterval = 30

    private let bridgeFileURL: URL
    private let usageSyncFileURL: URL
    private let claudeConfigURL: URL
    private let projectsDirectoryURL: URL
    private let credentialsFileURL: URL
    private let claudeDesktopDirURL: URL

    public init(
        bridgeFileURL: URL = UsageInfoPaths.claudeStatusBridgeFile,
        usageSyncFileURL: URL = UsageInfoPaths.claudeUsageSyncFile,
        claudeConfigURL: URL = UsageInfoPaths.claudeConfigFile,
        projectsDirectoryURL: URL = UsageInfoPaths.homeDirectory.appendingPathComponent(".claude/projects"),
        credentialsFileURL: URL = UsageInfoPaths.homeDirectory.appendingPathComponent(".claude/.credentials.json"),
        claudeDesktopDirURL: URL = UsageInfoPaths.claudeDesktopSupportDirectory
    ) {
        self.bridgeFileURL = bridgeFileURL
        self.usageSyncFileURL = usageSyncFileURL
        self.claudeConfigURL = claudeConfigURL
        self.projectsDirectoryURL = projectsDirectoryURL
        self.credentialsFileURL = credentialsFileURL
        self.claudeDesktopDirURL = claudeDesktopDirURL
    }

    public func isAvailable(context: ProviderContext) async -> Bool {
        FileManager.default.fileExists(atPath: claudeConfigURL.path)
            || FileManager.default.fileExists(atPath: bridgeFileURL.path)
            || FileManager.default.fileExists(atPath: usageSyncFileURL.path)
            || FileManager.default.fileExists(atPath: projectsDirectoryURL.path)
            || FileManager.default.fileExists(atPath: "/Applications/Claude.app")
            || context.secrets.loadSecret(for: "claude_session_cookie") != nil
    }

    public func fetchSnapshot(context: ProviderContext) async throws -> QuotaSnapshot {
        let bridgePayload = loadBridgePayload()
        let dotJSON = loadClaudeDotJSON()
        let syncEntry = loadUsageSyncEntry()
        let desktopHistoryEntry = loadDesktopPlanHistory(expectedOrgID: dotJSON?.oauthAccount?.organizationUuid)
        let logSummary = scanLocalProjectLogs(mode: context.settings.activityWindowMode, now: context.now)

        let keychainBadge = await ClaudeOAuthCoordinator.shared.latestPlanBadge()
        let resolvedBadge = keychainBadge
            ?? ClaudeOAuthCoordinator.formatPlanBadge(
                subscriptionType: nil,
                rateLimitTier: dotJSON?.oauthAccount?.userRateLimitTier ?? dotJSON?.oauthAccount?.organizationRateLimitTier
            )

        let bestLocal = Self.selectNewestUtilization(
            candidates: [syncEntry, dotJSON?.cachedUsageUtilization, desktopHistoryEntry],
            enrichFrom: [syncEntry, dotJSON?.cachedUsageUtilization]
        )

        // 1. Ultra-fresh passive statusLine bridge (<= 45 seconds)
        if let bridge = bridgePayload,
           bridge.rate_limits?.five_hour != nil,
           let ts = bridge.updated_at,
           context.now.timeIntervalSince1970 - ts <= 45 {
            return Self.buildSnapshot(
                bridge: bridge,
                cachedUtil: bestLocal,
                remoteUsage: nil,
                logSummary: logSummary,
                settings: context.settings,
                planBadgeOverride: resolvedBadge,
                source: .passiveBridge,
                now: context.now
            )
        }

        // 2. Fresh local sync/hook/cache entry (< 45 seconds old -> instant 0ms return!)
        if let bestLocal, bestLocal.utilization != nil {
            let ageSeconds = bestLocal.fetchedAtMs.map { context.now.timeIntervalSince1970 - ($0 / 1000.0) } ?? .infinity
            if ageSeconds < 45 {
                let src: DataSourceKind = (syncEntry?.fetchedAtMs == bestLocal.fetchedAtMs && syncEntry != nil) ? .passiveBridge : .localCache
                return Self.buildSnapshot(
                    bridge: bridgePayload,
                    cachedUtil: bestLocal,
                    remoteUsage: nil,
                    logSummary: logSummary,
                    settings: context.settings,
                    planBadgeOverride: resolvedBadge,
                    source: src,
                    now: context.now
                )
            }
        }

        // 3. Isolated claude.ai WebKit session cookie (works 24/7 with zero CLI token contention)
        if let cookieHeader = context.secrets.loadSecret(for: "claude_session_cookie"), !cookieHeader.isEmpty {
            do {
                let fallbackOrgID = context.settings.claudeSessionOrgID ?? dotJSON?.oauthAccount?.organizationUuid
                let remoteUtil = try await fetchClaudeWebUtilization(
                    cookieHeader: cookieHeader,
                    cachedOrgID: fallbackOrgID
                )
                let liveEntry = ClaudeCachedUtilizationEntry(
                    fetchedAtMs: context.now.timeIntervalSince1970 * 1000.0,
                    utilization: remoteUtil
                )
                ClaudeOAuthCoordinator.persistSyncEntry(liveEntry, to: usageSyncFileURL)
                let merged = Self.selectNewestUtilization(candidates: [liveEntry], enrichFrom: [liveEntry, bestLocal])
                return Self.buildSnapshot(
                    bridge: bridgePayload,
                    cachedUtil: merged,
                    remoteUsage: nil,
                    logSummary: logSummary,
                    settings: context.settings,
                    planBadgeOverride: resolvedBadge,
                    source: .api,
                    now: context.now
                )
            } catch {
                // Fall through to OAuth / local cache
            }
        }

        // 4. Live Keychain / .credentials.json OAuth endpoint (`/api/oauth/usage?cedar_ember=1`)
        if context.settings.allowOptionalClaudeKeychainRefresh {
            do {
                let (liveEntry, liveBadge) = try await ClaudeOAuthCoordinator.shared.fetchLiveUtilization(
                    secrets: context.secrets,
                    credentialsFileURL: credentialsFileURL,
                    syncFileURL: usageSyncFileURL,
                    now: context.now
                )
                let merged = Self.selectNewestUtilization(candidates: [liveEntry], enrichFrom: [liveEntry, bestLocal])
                return Self.buildSnapshot(
                    bridge: bridgePayload,
                    cachedUtil: merged,
                    remoteUsage: nil,
                    logSummary: logSummary,
                    settings: context.settings,
                    planBadgeOverride: liveBadge ?? resolvedBadge,
                    source: .api,
                    now: context.now
                )
            } catch {
                // Gracefully fall back to newest local cache / statusLine bridge with expired-window rollover!
            }
        }

        // 5. Recent passive statusLine bridge (<= 10 minutes)
        if let bridge = bridgePayload,
           bridge.rate_limits?.five_hour != nil,
           let ts = bridge.updated_at,
           context.now.timeIntervalSince1970 - ts <= 600 {
            return Self.buildSnapshot(
                bridge: bridge,
                cachedUtil: bestLocal,
                remoteUsage: nil,
                logSummary: logSummary,
                settings: context.settings,
                planBadgeOverride: resolvedBadge,
                source: .passiveBridge,
                now: context.now
            )
        }

        // 6. Fallback to best local cache (with automatic 0% rollover for any window whose resetsAt <= now!)
        if let bestLocal, bestLocal.utilization != nil {
            return Self.buildSnapshot(
                bridge: bridgePayload,
                cachedUtil: bestLocal,
                remoteUsage: nil,
                logSummary: logSummary,
                settings: context.settings,
                planBadgeOverride: resolvedBadge,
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
                planBadgeOverride: resolvedBadge,
                source: bridgePayload?.rate_limits != nil ? .passiveBridge : .localLog,
                now: context.now
            )
        }

        if FileManager.default.fileExists(atPath: "/Applications/Claude.app") {
            throw ProviderFetchError.unauthenticated("Run Claude Code once or sign in via Onboarding.")
        }
        throw ProviderFetchError.notInstalled
    }

    public static func selectNewestUtilization(
        candidates: [ClaudeCachedUtilizationEntry?],
        enrichFrom: [ClaudeCachedUtilizationEntry?]
    ) -> ClaudeCachedUtilizationEntry? {
        let valid = candidates.compactMap { entry -> ClaudeCachedUtilizationEntry? in
            guard let entry, entry.utilization != nil else { return nil }
            return entry
        }
        guard let newest = valid.max(by: { ($0.fetchedAtMs ?? 0) < ($1.fetchedAtMs ?? 0) }),
              let nu = newest.utilization else {
            return nil
        }

        let donor = enrichFrom.compactMap { $0?.utilization }.first {
            ($0.limits?.isEmpty == false) || ($0.seven_day_breakdown?.rows?.isEmpty == false)
        }

        let mergedUtil = ClaudeCachedUtilizationEntry.Utilization(
            five_hour: nu.five_hour,
            seven_day: nu.seven_day,
            seven_day_opus: nu.seven_day_opus ?? donor?.seven_day_opus,
            seven_day_sonnet: nu.seven_day_sonnet ?? donor?.seven_day_sonnet,
            limits: (nu.limits?.isEmpty == false) ? nu.limits : donor?.limits,
            seven_day_breakdown: (nu.seven_day_breakdown?.rows?.isEmpty == false) ? nu.seven_day_breakdown : donor?.seven_day_breakdown,
            extra_usage: nu.extra_usage ?? donor?.extra_usage,
            spend: nu.spend ?? donor?.spend
        )
        return ClaudeCachedUtilizationEntry(fetchedAtMs: newest.fetchedAtMs, utilization: mergedUtil)
    }

    public static func buildSnapshot(
        bridge: ClaudeStatusBridgePayload?,
        cachedUtil: ClaudeCachedUtilizationEntry? = nil,
        remoteUsage: ClaudeRemoteUsageResponse?,
        logSummary: ClaudeLogSummary?,
        settings: UsageInfoSettings,
        planBadgeOverride: String? = nil,
        source: DataSourceKind = .localCache,
        now: Date = Date()
    ) -> QuotaSnapshot {
        var windows: [QuotaWindow] = []
        var scopedLimits: [ScopedQuotaWindow] = []
        var surfaceBreakdown: [SurfaceShare] = []
        var extraSpend: SpendSummary?
        var effectiveFetchedAt = now
        var didRollOverExpiredWindow = false

        func makeFiveHourWindow(rawPct: Double, resetDate: Date?) -> QuotaWindow {
            if let resetDate, resetDate <= now {
                didRollOverExpiredWindow = true
                return QuotaWindow(
                    kind: .fiveHour,
                    label: "5-Hour Window",
                    usedPercent: 0,
                    resetsAt: nil,
                    resetDescription: "Ready · 5h timer starts on next prompt"
                )
            }
            return QuotaWindow(
                kind: .fiveHour,
                label: "5-Hour Window",
                usedPercent: rawPct,
                resetsAt: resetDate,
                resetDescription: resetDate.map { QuotaFormatter.formatResetPhrase($0, from: now) } ?? "Ready · 5h timer starts on next prompt"
            )
        }

        func makeWeeklyWindow(rawPct: Double, resetDate: Date?) -> QuotaWindow {
            if let resetDate, resetDate <= now {
                didRollOverExpiredWindow = true
                return QuotaWindow(
                    kind: .weekly,
                    label: "Weekly",
                    usedPercent: 0,
                    resetsAt: nil,
                    resetDescription: "Ready · Weekly window reset"
                )
            }
            return QuotaWindow(
                kind: .weekly,
                label: "Weekly",
                usedPercent: rawPct,
                resetsAt: resetDate,
                resetDescription: resetDate.map { "Resets \(Self.weekdayFormatter.string(from: $0))" }
            )
        }

        if let remoteUsage {
            if let five = remoteUsage.five_hour, let pct = five.utilization {
                windows.append(makeFiveHourWindow(rawPct: pct, resetDate: parseISO8601(five.resets_at)))
            }
            if let week = remoteUsage.seven_day, let pct = week.utilization {
                windows.append(makeWeeklyWindow(rawPct: pct, resetDate: parseISO8601(week.resets_at)))
            }
        } else if let rl = bridge?.rate_limits, (source == .passiveBridge && rl.five_hour != nil) || cachedUtil?.utilization == nil {
            if let ts = bridge?.updated_at {
                effectiveFetchedAt = Date(timeIntervalSince1970: ts)
            }
            if let five = rl.five_hour, let pct = five.used_percentage {
                let resetDate = five.resets_at.map { Date(timeIntervalSince1970: $0) }
                windows.append(makeFiveHourWindow(rawPct: pct, resetDate: resetDate))
            }
            if let week = rl.seven_day, let pct = week.used_percentage {
                let resetDate = week.resets_at.map { Date(timeIntervalSince1970: $0) }
                windows.append(makeWeeklyWindow(rawPct: pct, resetDate: resetDate))
            }
        } else if let util = cachedUtil?.utilization {
            if let ms = cachedUtil?.fetchedAtMs {
                effectiveFetchedAt = Date(timeIntervalSince1970: ms / 1000.0)
            }
            if let five = util.five_hour, let pct = five.utilization {
                windows.append(makeFiveHourWindow(rawPct: pct, resetDate: parseISO8601(five.resets_at)))
            } else {
                // When Anthropic omits five_hour because no active 5h session has started yet, show 0% Ready!
                windows.append(QuotaWindow(
                    kind: .fiveHour,
                    label: "5-Hour Window",
                    usedPercent: 0,
                    resetsAt: nil,
                    resetDescription: "Ready · 5h timer starts on next prompt"
                ))
            }
            if let week = util.seven_day, let pct = week.utilization {
                windows.append(makeWeeklyWindow(rawPct: pct, resetDate: parseISO8601(week.resets_at)))
            }
        }

        // Enrich with scoped model limits & 7-day surface breakdown when present
        if let util = cachedUtil?.utilization {
            if let limits = util.limits, !limits.isEmpty {
                for lim in limits where lim.kind == "weekly_scoped" {
                    guard let pct = lim.percent else { continue }
                    let label = lim.scope?.model?.display_name ?? lim.scope?.surface ?? "Scoped"
                    let resetDate = parseISO8601(lim.resets_at)
                    let effectivePct = (resetDate != nil && resetDate! <= now) ? 0.0 : pct
                    scopedLimits.append(ScopedQuotaWindow(
                        scopeLabel: label,
                        usedPercent: effectivePct,
                        resetsAt: resetDate,
                        resetDescription: resetDate.map { $0 <= now ? "Window reset" : "Resets \(Self.weekdayFormatter.string(from: $0))" }
                    ))
                }
            } else {
                if let opus = util.seven_day_opus, let pct = opus.utilization {
                    let resetDate = parseISO8601(opus.resets_at)
                    scopedLimits.append(ScopedQuotaWindow(
                        scopeLabel: "Opus",
                        usedPercent: (resetDate != nil && resetDate! <= now) ? 0.0 : pct,
                        resetsAt: resetDate,
                        resetDescription: resetDate.map { "Resets \(Self.weekdayFormatter.string(from: $0))" }
                    ))
                }
                if let sonnet = util.seven_day_sonnet, let pct = sonnet.utilization {
                    let resetDate = parseISO8601(sonnet.resets_at)
                    scopedLimits.append(ScopedQuotaWindow(
                        scopeLabel: "Sonnet",
                        usedPercent: (resetDate != nil && resetDate! <= now) ? 0.0 : pct,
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

        // If a local Claude transcript turn or window rollover happened more recently than cachedUtil's timestamp,
        // check whether new prompts happened AFTER the old fetch; if zero prompts happened since the 5h reset,
        // the rolled-over 0% window is 100% current right now!
        let latestPromptAt = logSummary?.latestActivityAt
        if didRollOverExpiredWindow {
            let hadPostFetchPrompt = latestPromptAt.map { $0 > effectiveFetchedAt } ?? false
            if !hadPostFetchPrompt {
                effectiveFetchedAt = now
            }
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
            planBadge: planBadgeOverride ?? inferPlanBadge(bridge: bridge),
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

    // MARK: - Local Cache Readers

    public func loadClaudeDotJSONUtilization() -> ClaudeCachedUtilizationEntry? {
        loadClaudeDotJSON()?.cachedUsageUtilization
    }

    private func loadClaudeDotJSON() -> ClaudeDotJSONFile? {
        guard let data = try? Data(contentsOf: claudeConfigURL) else { return nil }
        return try? JSONDecoder().decode(ClaudeDotJSONFile.self, from: data)
    }

    private func loadUsageSyncEntry() -> ClaudeCachedUtilizationEntry? {
        guard let data = try? Data(contentsOf: usageSyncFileURL) else { return nil }
        return try? JSONDecoder().decode(ClaudeCachedUtilizationEntry.self, from: data)
    }

    private func loadDesktopPlanHistory(expectedOrgID: String?) -> ClaudeCachedUtilizationEntry? {
        let url = claudeDesktopDirURL.appendingPathComponent("plan-usage-history.json")
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(ClaudeDesktopPlanHistoryFile.self, from: data),
              let samples = decoded.samples, !samples.isEmpty else {
            return nil
        }
        let matching = samples.filter { sample in
            guard let expectedOrgID, !expectedOrgID.isEmpty, let sOrg = sample.org else { return true }
            return sOrg == expectedOrgID
        }
        guard let latest = matching.max(by: { ($0.t ?? 0) < ($1.t ?? 0) }),
              let u = latest.u,
              (u.fh != nil || u.sd != nil) else {
            return nil
        }
        let util = ClaudeCachedUtilizationEntry.Utilization(
            five_hour: u.fh.map { .init(utilization: $0, resets_at: nil) },
            seven_day: u.sd.map { .init(utilization: $0, resets_at: nil) }
        )
        return ClaudeCachedUtilizationEntry(fetchedAtMs: latest.t, utilization: util)
    }

    // MARK: - Isolated claude.ai WebKit Session Fetcher

    private func fetchClaudeWebUtilization(cookieHeader: String, cachedOrgID: String?) async throws -> ClaudeCachedUtilizationEntry.Utilization {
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
        return try JSONDecoder().decode(ClaudeCachedUtilizationEntry.Utilization.self, from: data)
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
        public let latestActivityAt: Date?

        public init(activityMessages: Int, activityTokens: Int, latestContext: ContextUsage?, latestActivityAt: Date? = nil) {
            self.activityMessages = activityMessages
            self.activityTokens = activityTokens
            self.latestContext = latestContext
            self.latestActivityAt = latestActivityAt
        }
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

        var jsonlFiles: [(url: URL, mtime: Date, size: Int)] = []
        for dir in projectDirs {
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for file in files where file.pathExtension == "jsonl" {
                let attrs = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                let mtime = attrs?.contentModificationDate ?? .distantPast
                let size = attrs?.fileSize ?? 0
                jsonlFiles.append((file, mtime, size))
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
            guard let parsed = ClaudeLogScanCache.shared.scan(url: item.url, mtime: item.mtime, size: item.size, cutoff: cutoff) else {
                continue
            }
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
            latestContext: latestContext,
            latestActivityAt: latestContextDate == .distantPast ? jsonlFiles.first?.mtime : latestContextDate
        )
    }

    public static func parseClaudeJSONL(
        content: String,
        cutoff: Date
    ) -> (activityMessages: Int, activityTokens: Int, latestContext: ContextUsage?, latestContextDate: Date) {
        var messages = 0
        var latestCtx: ContextUsage?
        var latestDate: Date = .distantPast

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
                        usedTokens: computedContextTokens(contextUsed),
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

    private static func computedContextTokens(_ tokens: Int) -> Int {
        max(0, tokens)
    }

    private static let weekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE h:mm a"
        return f
    }()
}

/// Memoizes parsed `.jsonl` transcript stats by `(mtime, size, cutoffBucket)` so 50MB+ unchanged transcripts cost 0ms on refresh.
final class ClaudeLogScanCache: @unchecked Sendable {
    static let shared = ClaudeLogScanCache()

    struct Entry {
        let mtimeSec: Int64
        let size: Int
        let cutoffBucket: Int64
        let result: (activityMessages: Int, activityTokens: Int, latestContext: ContextUsage?, latestContextDate: Date)
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    func scan(
        url: URL,
        mtime: Date,
        size: Int,
        cutoff: Date
    ) -> (activityMessages: Int, activityTokens: Int, latestContext: ContextUsage?, latestContextDate: Date)? {
        let key = url.path
        let mtimeSec = Int64(mtime.timeIntervalSince1970)
        // Bucket rolling 24h cutoff into 5-minute windows so unchanged transcripts reuse cached parse results
        let cutoffBucket = Int64(cutoff.timeIntervalSince1970 / 300)

        lock.lock()
        if let existing = entries[key],
           existing.mtimeSec == mtimeSec,
           existing.size == size,
           existing.cutoffBucket == cutoffBucket {
            lock.unlock()
            return existing.result
        }
        lock.unlock()

        guard let content = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let parsed = ClaudeProvider.parseClaudeJSONL(content: content, cutoff: cutoff)

        lock.lock()
        if entries.count > 120 {
            entries.removeAll(keepingCapacity: true)
        }
        entries[key] = Entry(mtimeSec: mtimeSec, size: size, cutoffBucket: cutoffBucket, result: parsed)
        lock.unlock()
        return parsed
    }
}

/// Installs both:
/// 1. Terminal `statusLine` bridge (`claude-statusline.sh`, `refreshInterval: 30`) for interactive CLI sessions
/// 2. Non-blocking `"async": true` Claude Code `UserPromptSubmit` & `Stop` hook (`claude-hook-sync.sh`) so Claude Desktop,
///    VS Code, Cursor, and SDK `stream-json` sessions push live `/api/oauth/usage` updates immediately on every turn!
public enum ClaudeStatusBridgeInstaller {
    public static var scriptURL: URL {
        UsageInfoPaths.configDirectory.appendingPathComponent("claude-statusline.sh")
    }

    public static var hookScriptURL: URL {
        UsageInfoPaths.configDirectory.appendingPathComponent("claude-hook-sync.sh")
    }

    public static var claudeSettingsURL: URL {
        UsageInfoPaths.homeDirectory.appendingPathComponent(".claude/settings.json")
    }

    public static func isStatusLineConfigured() -> Bool {
        guard FileManager.default.isExecutableFile(atPath: scriptURL.path),
              let data = try? Data(contentsOf: claudeSettingsURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let statusLine = json["statusLine"] as? [String: Any],
              let cmd = statusLine["command"] as? String else {
            return false
        }
        return cmd.contains("claude-statusline.sh")
    }

    public static func isHookConfigured() -> Bool {
        guard FileManager.default.isExecutableFile(atPath: hookScriptURL.path),
              let data = try? Data(contentsOf: claudeSettingsURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = json["hooks"] as? [String: Any],
              let stopEntries = hooks["Stop"] as? [[String: Any]],
              let postToolEntries = hooks["PostToolUse"] as? [[String: Any]] else {
            return false
        }
        let hasStop = stopEntries.contains { entry in
            guard let inner = entry["hooks"] as? [[String: Any]] else { return false }
            return inner.contains { ($0["command"] as? String)?.contains("claude-hook-sync.sh") == true }
        }
        let hasPostTool = postToolEntries.contains { entry in
            guard let inner = entry["hooks"] as? [[String: Any]] else { return false }
            return inner.contains { ($0["command"] as? String)?.contains("claude-hook-sync.sh") == true }
        }
        return hasStop && hasPostTool
    }

    public static func isInstalled() -> Bool {
        isStatusLineConfigured() && isHookConfigured()
    }

    /// Seamlessly upgrades users who already opted into `claude-statusline.sh` so they also get the async `Stop`/`UserPromptSubmit` hook.
    public static func upgradeIfAlreadyInstalled() {
        if isStatusLineConfigured() && !isHookConfigured() {
            try? install()
        }
    }

    public static func install() throws {
        try FileManager.default.createDirectory(at: UsageInfoPaths.configDirectory, withIntermediateDirectories: true)

        var existingCommand: String?
        var root: [String: Any] = [:]

        let resolvedSettingsURL = claudeSettingsURL.resolvingSymlinksInPath()
        if let data = try? Data(contentsOf: resolvedSettingsURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = json
            if let existing = json["statusLine"] as? [String: Any],
               let cmd = existing["command"] as? String,
               !cmd.contains("claude-statusline.sh") {
                existingCommand = cmd
            }
        }

        let configDir = UsageInfoPaths.configDirectory.path
        let bridgeOut = UsageInfoPaths.claudeStatusBridgeFile.path
        let syncOut = UsageInfoPaths.claudeUsageSyncFile.path

        let wrappedLine = existingCommand.map { cmd in
            let escaped = cmd.replacingOccurrences(of: "'", with: "'\\''")
            return "printf '%s' \"$INPUT\" | /bin/sh -c '\(escaped)' || true"
        } ?? ""

        let statusScript = """
        #!/bin/bash
        export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
        INPUT="$(cat || true)"
        mkdir -p "\(configDir)" 2>/dev/null || true
        if command -v python3 >/dev/null 2>&1; then
          printf '%s' "$INPUT" | python3 -c '
        import json, sys, time, os
        out = sys.argv[1]
        raw = sys.stdin.read()
        try:
            data = json.loads(raw) if raw.strip() else {}
        except Exception:
            data = {}
        data["updated_at"] = time.time()
        tmp = out + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(data, f)
        os.replace(tmp, out)
        ' "\(bridgeOut)" 2>/dev/null || true
        fi
        \(wrappedLine)
        exit 0
        """

        let hookScript = """
        #!/bin/bash
        export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
        cat >/dev/null 2>&1 || true
        SYNC_OUT="\(syncOut)"
        mkdir -p "\(configDir)" 2>/dev/null || true

        # Throttle to at most once every 25 seconds across rapid tool/turn hooks
        if [ -f "$SYNC_OUT" ]; then
          NOW_S="$(date +%s)"
          MTIME_S="$(stat -f %m "$SYNC_OUT" 2>/dev/null || echo 0)"
          if [ $((NOW_S - MTIME_S)) -lt 25 ]; then
            exit 0
          fi
        fi

        TOKEN="${CLAUDE_CODE_OAUTH_TOKEN:-}"
        if [ -z "$TOKEN" ] && command -v python3 >/dev/null 2>&1; then
          RAW_CREDS="$(/usr/bin/security find-generic-password -s "Claude Code-credentials" -w 2>/dev/null || true)"
          if [ -n "$RAW_CREDS" ]; then
            TOKEN="$(printf '%s' "$RAW_CREDS" | python3 -c '
        import json, sys, time
        try:
            d = json.loads(sys.stdin.read())
            o = d.get("claudeAiOauth") or {}
            exp = o.get("expiresAt") or 0
            if exp > time.time() * 1000 + 15000:
                print(o.get("accessToken") or "")
        except Exception:
            pass
        ' 2>/dev/null || true)"
          fi
        fi

        if [ -z "$TOKEN" ]; then
          exit 0
        fi

        RESP="$(curl -fsSL --max-time 6 \
          -H "Authorization: Bearer $TOKEN" \
          -H "anthropic-beta: oauth-2025-04-20" \
          -H "User-Agent: claude-code/2.1.326" \
          -H "Accept: application/json" \
          "https://api.anthropic.com/api/oauth/usage?cedar_ember=1" 2>/dev/null || true)"

        if [ -n "$RESP" ] && command -v python3 >/dev/null 2>&1; then
          printf '%s' "$RESP" | python3 -c '
        import json, sys, time, os
        out = sys.argv[1]
        raw = sys.stdin.read()
        try:
            util = json.loads(raw)
            if isinstance(util, dict) and ("five_hour" in util or "seven_day" in util or "limits" in util):
                payload = {"fetchedAtMs": time.time() * 1000.0, "utilization": util}
                tmp = out + ".tmp"
                with open(tmp, "w", encoding="utf-8") as f:
                    json.dump(payload, f)
                os.replace(tmp, out)
        except Exception:
            pass
        ' "$SYNC_OUT" 2>/dev/null || true
        fi
        exit 0
        """

        try statusScript.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        try hookScript.write(to: hookScriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hookScriptURL.path)

        try FileManager.default.createDirectory(at: resolvedSettingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        root["statusLine"] = [
            "type": "command",
            "command": scriptURL.path,
            "refreshInterval": 30
        ]

        var hooksDict = (root["hooks"] as? [String: Any]) ?? [:]
        let plainHookEntry: [String: Any] = [
            "hooks": [
                [
                    "type": "command",
                    "command": hookScriptURL.path,
                    "async": true
                ]
            ]
        ]
        let wildcardHookEntry: [String: Any] = [
            "matcher": "*",
            "hooks": [
                [
                    "type": "command",
                    "command": hookScriptURL.path,
                    "async": true
                ]
            ]
        ]

        for (eventName, entry) in [
            ("UserPromptSubmit", plainHookEntry),
            ("PostToolUse", wildcardHookEntry),
            ("Stop", plainHookEntry)
        ] {
            var list = (hooksDict[eventName] as? [[String: Any]]) ?? []
            list.removeAll { item in
                guard let inner = item["hooks"] as? [[String: Any]] else { return false }
                return inner.contains { ($0["command"] as? String)?.contains("claude-hook-sync.sh") == true }
            }
            list.append(entry)
            hooksDict[eventName] = list
        }
        root["hooks"] = hooksDict

        let outData = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try outData.write(to: resolvedSettingsURL, options: .atomic)
    }
}
