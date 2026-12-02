import Darwin
import Foundation

public struct AntigravityDaemonInfo: Codable, Sendable {
    public let pid: Int?
    public let httpsPort: Int?
    public let httpPort: Int?
    public let lsVersion: String?
    public let csrfToken: String?
}

/// Response from `LanguageServerService/RetrieveUserQuotaSummary` (and CloudCode `v1internal:retrieveUserQuotaSummary`).
/// Contains exact 5-hour + weekly buckets for both Claude/Partner models and Gemini models.
public struct AntigravityQuotaSummaryResponse: Codable, Sendable {
    public struct Bucket: Codable, Sendable {
        public let bucketId: String?
        public let displayName: String?
        public let description: String?
        public let window: String?
        public let remainingFraction: Double?
        public let resetTime: String?
    }

    public struct Group: Codable, Sendable {
        public let displayName: String?
        public let description: String?
        public let buckets: [Bucket]?
    }

    public struct Inner: Codable, Sendable {
        public let groups: [Group]?
        public let buckets: [Bucket]?
        public let description: String?
    }

    public let response: Inner?
    public let groups: [Group]?
    public let buckets: [Bucket]?

    public var resolvedGroups: [Group] {
        response?.groups ?? groups ?? []
    }
}

public struct AntigravityUserStatusResponse: Codable, Sendable {
    public struct UserStatus: Codable, Sendable {
        public struct PlanStatus: Codable, Sendable {
            public struct PlanInfo: Codable, Sendable {
                public let planName: String?
                public let monthlyPromptCredits: Int?
                public let monthlyFlowCredits: Int?
            }
            public let planInfo: PlanInfo?
            public let availablePromptCredits: Int?
            public let availableFlowCredits: Int?
        }

        public struct CascadeModelConfigData: Codable, Sendable {
            public struct ClientModelConfig: Codable, Sendable {
                public struct QuotaInfo: Codable, Sendable {
                    public let remainingFraction: Double?
                    public let resetTime: String?
                }
                public let label: String?
                public let quotaInfo: QuotaInfo?
            }
            public let clientModelConfigs: [ClientModelConfig]?
        }

        public let planStatus: PlanStatus?
        public let cascadeModelConfigData: CascadeModelConfigData?
    }

    public let userStatus: UserStatus?
}

public struct CloudCodeFetchModelsResponse: Codable, Sendable {
    public struct ModelEntry: Codable, Sendable {
        public struct QuotaInfo: Codable, Sendable {
            public let remainingFraction: Double?
            public let resetTime: String?
        }
        public let displayName: String?
        public let quotaInfo: QuotaInfo?
    }
    public let models: [String: ModelEntry]?
}

/// Zero-terminal Antigravity provider:
/// 1. Local language server loopback (`RetrieveUserQuotaSummary` + `GetUserStatus` for plan tier) when Antigravity is running
/// 2. Cloud OAuth fallback (`v1internal:retrieveUserQuotaSummary` / `v1internal:fetchAvailableModels`) when closed
public struct AntigravityProvider: UsageProvider, @unchecked Sendable {
    public let id: ProviderID = .antigravity
    public let minimumRefreshInterval: TimeInterval = 45

    /// Stable window IDs for history & notification dedupe.
    public static let claudeFiveHourWindowID = "fiveHour-claude"
    public static let claudeWeeklyWindowID = "weekly-claude"
    public static let geminiFiveHourWindowID = "fiveHour-gemini"
    public static let geminiWeeklyWindowID = "weekly-gemini"

    private static let weekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE h:mm a"
        return f
    }()

    private let daemonDirectories: [URL]
    private let geminiOAuthFileURL: URL

    public init(
        daemonDirectories: [URL] = [
            UsageInfoPaths.homeDirectory.appendingPathComponent(".gemini/antigravity/daemon"),
            UsageInfoPaths.homeDirectory.appendingPathComponent(".gemini/antigravity-cli/daemon")
        ],
        cliHistoryURL: URL = UsageInfoPaths.homeDirectory.appendingPathComponent(".gemini/antigravity-cli/history.jsonl"),
        geminiOAuthFileURL: URL = UsageInfoPaths.homeDirectory.appendingPathComponent(".gemini/oauth_creds.json")
    ) {
        self.daemonDirectories = daemonDirectories
        self.geminiOAuthFileURL = geminiOAuthFileURL
    }

    public func isAvailable(context: ProviderContext) async -> Bool {
        !loadDaemons().isEmpty
            || context.secrets.loadSecret(for: "antigravity_google_refresh_token") != nil
            || FileManager.default.fileExists(atPath: "/Applications/Antigravity.app")
            || FileManager.default.fileExists(atPath: UsageInfoPaths.homeDirectory.appendingPathComponent(".gemini/antigravity").path)
    }

    public func fetchSnapshot(context: ProviderContext) async throws -> QuotaSnapshot {
        let daemons = loadDaemons()

        // 1. Local loopback when Antigravity is open (prefer RetrieveUserQuotaSummary for 5h + Weekly per model group)
        for daemon in daemons {
            guard let port = daemon.httpPort, let csrf = daemon.csrfToken else { continue }
            let userStatus = try? await queryLocalUserStatus(port: port, csrfToken: csrf)
            let planName = userStatus?.userStatus?.planStatus?.planInfo?.planName ?? "Pro"

            if let quotaSummary = try? await queryLocalQuotaSummary(port: port, csrfToken: csrf),
               !quotaSummary.resolvedGroups.isEmpty {
                return Self.buildSnapshotFromQuotaSummary(
                    summary: quotaSummary,
                    planName: planName,
                    settings: context.settings,
                    source: .loopback,
                    now: context.now
                )
            }

            if let userStatus {
                return Self.buildSnapshot(
                    response: userStatus,
                    settings: context.settings,
                    now: context.now
                )
            }
        }

        // 2. Cloud OAuth fallback when Antigravity.app is closed
        if let refreshToken = loadGoogleRefreshToken(secrets: context.secrets) {
            let accessToken = refreshToken.hasPrefix("ya29.")
                ? refreshToken
                : try await exchangeGoogleRefreshToken(refreshToken)

            if let cloudSummary = try? await fetchCloudQuotaSummary(
                accessToken: accessToken,
                projectID: context.settings.antigravityCloudProjectID
            ), !cloudSummary.resolvedGroups.isEmpty {
                return Self.buildSnapshotFromQuotaSummary(
                    summary: cloudSummary,
                    planName: "Pro",
                    settings: context.settings,
                    source: .api,
                    now: context.now
                )
            }

            let cloudModels = try await fetchCloudAvailableModels(
                accessToken: accessToken,
                projectID: context.settings.antigravityCloudProjectID
            )
            return Self.buildCloudSnapshot(
                response: cloudModels,
                settings: context.settings,
                now: context.now
            )
        }

        // Return empty windows so AdaptivePoller retains last-known-good disk cache as stale!
        if FileManager.default.fileExists(atPath: "/Applications/Antigravity.app")
            || FileManager.default.fileExists(atPath: UsageInfoPaths.homeDirectory.appendingPathComponent(".gemini/antigravity").path) {
            return QuotaSnapshot(
                id: .antigravity,
                displayName: "Antigravity Usage",
                planBadge: "Pro",
                health: .stale,
                source: .loopback,
                statusMessage: "Connect Google OAuth in Onboarding for updates when Antigravity is closed.",
                fetchedAt: context.now
            )
        }

        throw ProviderFetchError.notInstalled
    }

    // MARK: - Snapshot Builders (Two Clean Containers: Claude Models & Gemini Models)

    public static func buildSnapshotFromQuotaSummary(
        summary: AntigravityQuotaSummaryResponse,
        planName: String = "Pro",
        settings: UsageInfoSettings,
        source: DataSourceKind = .loopback,
        now: Date = Date()
    ) -> QuotaSnapshot {
        var claudeGroupWindows: [QuotaWindow] = []
        var geminiGroupWindows: [QuotaWindow] = []

        for group in summary.resolvedGroups {
            let name = (group.displayName ?? "").lowercased()
            let isGemini = name.contains("gemini")
            let buckets = group.buckets ?? []

            let fiveHourBucket = buckets.first {
                let w = ($0.window ?? $0.bucketId ?? "").lowercased()
                return w.contains("5h") || w.contains("five")
            }
            let weeklyBucket = buckets.first {
                let w = ($0.window ?? $0.bucketId ?? "").lowercased()
                return w.contains("week") || w.contains("7d")
            }

            if isGemini {
                if let b = fiveHourBucket, let rem = b.remainingFraction {
                    geminiGroupWindows.append(makeFiveHourWindow(
                        id: geminiFiveHourWindowID,
                        label: "5-Hour Window",
                        remainingFraction: rem,
                        resetTime: b.resetTime,
                        now: now
                    ))
                }
                if let b = weeklyBucket, let rem = b.remainingFraction {
                    geminiGroupWindows.append(makeWeeklyWindow(
                        id: geminiWeeklyWindowID,
                        label: "Weekly",
                        remainingFraction: rem,
                        resetTime: b.resetTime,
                        now: now
                    ))
                }
            } else {
                if let b = fiveHourBucket, let rem = b.remainingFraction {
                    claudeGroupWindows.append(makeFiveHourWindow(
                        id: claudeFiveHourWindowID,
                        label: "5-Hour Window",
                        remainingFraction: rem,
                        resetTime: b.resetTime,
                        now: now
                    ))
                }
                if let b = weeklyBucket, let rem = b.remainingFraction {
                    claudeGroupWindows.append(makeWeeklyWindow(
                        id: claudeWeeklyWindowID,
                        label: "Weekly",
                        remainingFraction: rem,
                        resetTime: b.resetTime,
                        now: now
                    ))
                }
            }
        }

        // Gemini Models is Antigravity's primary model family (drives top tray icon & rings), followed by Claude Models.
        var groups: [QuotaWindowGroup] = []
        if !geminiGroupWindows.isEmpty {
            groups.append(QuotaWindowGroup(id: "gemini-models", title: "Gemini Models", windows: geminiGroupWindows))
        }
        if !claudeGroupWindows.isEmpty {
            groups.append(QuotaWindowGroup(id: "claude-models", title: "Claude Models", windows: claudeGroupWindows))
        }

        let flatWindows = flattenGroupWindows(groups)
        let maxPct = flatWindows.map(\.usedPercent).max() ?? 0

        return QuotaSnapshot(
            id: .antigravity,
            displayName: "Antigravity Usage",
            planBadge: planName,
            windows: flatWindows,
            windowGroups: groups,
            health: flatWindows.isEmpty ? .unconfigured : settings.healthFor(usedPercent: maxPct),
            source: source,
            fetchedAt: now
        )
    }

    public static func buildSnapshot(
        response: AntigravityUserStatusResponse,
        activityMessages: Int = 0,
        settings: UsageInfoSettings,
        now: Date = Date()
    ) -> QuotaSnapshot {
        let us = response.userStatus
        let planName = us?.planStatus?.planInfo?.planName ?? "Pro"
        let configs = us?.cascadeModelConfigData?.clientModelConfigs ?? []

        let quotas: [ModelQuota] = configs.compactMap { cfg in
            guard let label = cfg.label, let rem = cfg.quotaInfo?.remainingFraction else { return nil }
            return ModelQuota(name: label, remainingFraction: rem, resetsAt: parseISO8601(cfg.quotaInfo?.resetTime))
        }
        let groups = fallbackGroupsFromModelQuotas(quotas, now: now)
        let flatWindows = flattenGroupWindows(groups)
        let maxPct = flatWindows.map(\.usedPercent).max() ?? 0

        return QuotaSnapshot(
            id: .antigravity,
            displayName: "Antigravity Usage",
            planBadge: planName,
            windows: flatWindows,
            windowGroups: groups,
            health: flatWindows.isEmpty ? .unconfigured : settings.healthFor(usedPercent: maxPct),
            source: .loopback,
            fetchedAt: now
        )
    }

    public static func buildCloudSnapshot(
        response: CloudCodeFetchModelsResponse,
        activityMessages: Int = 0,
        settings: UsageInfoSettings,
        now: Date = Date()
    ) -> QuotaSnapshot {
        let quotas: [ModelQuota] = (response.models ?? [:]).compactMap { key, model in
            guard let rem = model.quotaInfo?.remainingFraction else { return nil }
            let name = "\(model.displayName ?? key) \(key)"
            return ModelQuota(name: name, remainingFraction: rem, resetsAt: parseISO8601(model.quotaInfo?.resetTime))
        }
        let groups = fallbackGroupsFromModelQuotas(quotas, now: now)
        let flatWindows = flattenGroupWindows(groups)
        let maxPct = flatWindows.map(\.usedPercent).max() ?? 0

        return QuotaSnapshot(
            id: .antigravity,
            displayName: "Antigravity Usage",
            planBadge: "Pro",
            windows: flatWindows,
            windowGroups: groups,
            health: flatWindows.isEmpty ? .unconfigured : settings.healthFor(usedPercent: maxPct),
            source: .api,
            fetchedAt: now
        )
    }

    // MARK: - Window Helpers

    struct ModelQuota {
        let name: String
        let remainingFraction: Double
        let resetsAt: Date?
    }

    enum ModelPool { case gemini, claude }

    static func pool(for name: String) -> ModelPool {
        let lowered = name.lowercased()
        if lowered.contains("gemini") || lowered.contains("orchestrator") {
            return .gemini
        }
        return .claude
    }

    private static func makeFiveHourWindow(
        id: String,
        label: String,
        remainingFraction: Double,
        resetTime: String?,
        now: Date
    ) -> QuotaWindow {
        let usedPct = (1.0 - min(max(remainingFraction, 0), 1)) * 100.0
        let resetDate = parseISO8601(resetTime)
        let desc: String?
        if usedPct == 0 {
            desc = "Ready · 5h timer starts on next prompt"
        } else {
            desc = resetDate.map { QuotaFormatter.formatResetPhrase($0, from: now) }
        }
        return QuotaWindow(
            id: id,
            kind: .fiveHour,
            label: label,
            usedPercent: usedPct,
            resetsAt: resetDate,
            resetDescription: desc
        )
    }

    private static func makeWeeklyWindow(
        id: String,
        label: String,
        remainingFraction: Double,
        resetTime: String?,
        now: Date
    ) -> QuotaWindow {
        let usedPct = (1.0 - min(max(remainingFraction, 0), 1)) * 100.0
        let resetDate = parseISO8601(resetTime)
        let desc = resetDate.map { "Resets \(weekdayFormatter.string(from: $0))" } ?? "Weekly tier quota"
        return QuotaWindow(
            id: id,
            kind: .weekly,
            label: label,
            usedPercent: usedPct,
            resetsAt: resetDate,
            resetDescription: desc
        )
    }

    private static func fallbackGroupsFromModelQuotas(_ quotas: [ModelQuota], now: Date) -> [QuotaWindowGroup] {
        var tightest: [ModelPool: ModelQuota] = [:]
        for quota in quotas {
            let pool = pool(for: quota.name)
            if let current = tightest[pool], current.remainingFraction <= quota.remainingFraction { continue }
            tightest[pool] = quota
        }

        var groups: [QuotaWindowGroup] = []
        if let gemini = tightest[.gemini] {
            let used = (1.0 - min(max(gemini.remainingFraction, 0), 1)) * 100.0
            groups.append(QuotaWindowGroup(
                id: "gemini-models",
                title: "Gemini Models",
                windows: [
                    QuotaWindow(
                        id: geminiFiveHourWindowID,
                        kind: .fiveHour,
                        label: "5-Hour Window",
                        usedPercent: used,
                        resetsAt: gemini.resetsAt,
                        resetDescription: used == 0
                            ? "Ready · 5h timer starts on next prompt"
                            : gemini.resetsAt.map { QuotaFormatter.formatResetPhrase($0, from: now) }
                    )
                ]
            ))
        }
        if let claude = tightest[.claude] {
            let used = (1.0 - min(max(claude.remainingFraction, 0), 1)) * 100.0
            groups.append(QuotaWindowGroup(
                id: "claude-models",
                title: "Claude Models",
                windows: [
                    QuotaWindow(
                        id: claudeFiveHourWindowID,
                        kind: .fiveHour,
                        label: "5-Hour Window",
                        usedPercent: used,
                        resetsAt: claude.resetsAt,
                        resetDescription: used == 0
                            ? "Ready · 5h timer starts on next prompt"
                            : claude.resetsAt.map { QuotaFormatter.formatResetPhrase($0, from: now) }
                    )
                ]
            ))
        }
        return groups
    }

    private static func flattenGroupWindows(_ groups: [QuotaWindowGroup]) -> [QuotaWindow] {
        var flat: [QuotaWindow] = []
        for group in groups {
            let shortPrefix = group.id.contains("claude") ? "Claude" : "Gemini"
            for win in group.windows {
                let flatLabel = win.kind == .fiveHour ? "\(shortPrefix) · 5-Hour" : "\(shortPrefix) · Weekly"
                flat.append(QuotaWindow(
                    id: win.id,
                    kind: win.kind,
                    label: flatLabel,
                    usedPercent: win.usedPercent,
                    resetsAt: win.resetsAt,
                    resetDescription: win.resetDescription,
                    detailText: win.detailText
                ))
            }
        }
        return flat
    }

    // MARK: - Local & Cloud Networking

    private func loadDaemons() -> [AntigravityDaemonInfo] {
        struct Candidate {
            let info: AntigravityDaemonInfo
            let isLivePID: Bool
            let isAppHub: Bool
            let mtime: TimeInterval
        }

        var candidates: [Candidate] = []
        for dir in daemonDirectories {
            let isAppHub = dir.path.contains(".gemini/antigravity/daemon")
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey]
            ) else { continue }

            for file in files where file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file),
                      let info = try? JSONDecoder().decode(AntigravityDaemonInfo.self, from: data) else { continue }
                let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? 0
                let alive: Bool = {
                    guard let pid = info.pid, pid > 0 else { return false }
                    return kill(pid_t(pid), 0) == 0
                }()
                candidates.append(Candidate(info: info, isLivePID: alive, isAppHub: isAppHub, mtime: mtime))
            }
        }

        return candidates
            .sorted { a, b in
                if a.isLivePID != b.isLivePID { return a.isLivePID && !b.isLivePID }
                if a.isAppHub != b.isAppHub { return a.isAppHub && !b.isAppHub }
                return a.mtime > b.mtime
            }
            .map(\.info)
    }

    private func queryLocalQuotaSummary(port: Int, csrfToken: String) async throws -> AntigravityQuotaSummaryResponse {
        guard let url = URL(string: "http://127.0.0.1:\(port)/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary") else {
            throw ProviderFetchError.networkFailure("Invalid Antigravity loopback URL")
        }
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")
        request.httpBody = Data("{}".utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ProviderFetchError.networkFailure("Antigravity RetrieveUserQuotaSummary unreachable")
        }
        return try JSONDecoder().decode(AntigravityQuotaSummaryResponse.self, from: data)
    }

    private func queryLocalUserStatus(port: Int, csrfToken: String) async throws -> AntigravityUserStatusResponse {
        guard let url = URL(string: "http://127.0.0.1:\(port)/exa.language_server_pb.LanguageServerService/GetUserStatus") else {
            throw ProviderFetchError.networkFailure("Invalid Antigravity loopback URL")
        }
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")
        request.httpBody = Data("{\"metadata\":{\"ideName\":\"antigravity\",\"extensionName\":\"antigravity\",\"locale\":\"en\"}}".utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ProviderFetchError.networkFailure("Antigravity local server unreachable")
        }
        return try JSONDecoder().decode(AntigravityUserStatusResponse.self, from: data)
    }

    private func loadGoogleRefreshToken(secrets: SecretStoring) -> String? {
        if let token = secrets.loadSecret(for: "antigravity_google_refresh_token"), !token.isEmpty {
            return token
        }
        if let data = try? Data(contentsOf: geminiOAuthFileURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let refresh = json["refresh_token"] as? String, !refresh.isEmpty {
            return refresh
        }
        return nil
    }

    private func fetchCloudQuotaSummary(accessToken: String, projectID: String?) async throws -> AntigravityQuotaSummaryResponse {
        guard let url = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary") else {
            throw ProviderFetchError.networkFailure("Invalid CloudCode URL")
        }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("antigravity", forHTTPHeaderField: "User-Agent")
        let bodyObj: [String: String] = projectID.map { ["project": $0] } ?? [:]
        req.httpBody = try JSONSerialization.data(withJSONObject: bodyObj)

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ProviderFetchError.networkFailure("CloudCode retrieveUserQuotaSummary unavailable")
        }
        return try JSONDecoder().decode(AntigravityQuotaSummaryResponse.self, from: data)
    }

    private func fetchCloudAvailableModels(accessToken: String, projectID: String?) async throws -> CloudCodeFetchModelsResponse {
        guard let url = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:fetchAvailableModels") else {
            throw ProviderFetchError.networkFailure("Invalid CloudCode URL")
        }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("antigravity", forHTTPHeaderField: "User-Agent")
        let bodyObj: [String: String] = projectID.map { ["project": $0] } ?? [:]
        req.httpBody = try JSONSerialization.data(withJSONObject: bodyObj)

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderFetchError.networkFailure("No HTTP response from CloudCode")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw ProviderFetchError.unauthenticated("Antigravity Google OAuth expired")
        }
        if http.statusCode == 429 {
            throw ProviderFetchError.rateLimited(retryAfter: 180)
        }
        guard (200...299).contains(http.statusCode) else {
            throw ProviderFetchError.networkFailure("HTTP \(http.statusCode) from CloudCode")
        }
        return try JSONDecoder().decode(CloudCodeFetchModelsResponse.self, from: data)
    }

    private func exchangeGoogleRefreshToken(_ refreshToken: String) async throws -> String {
        guard let url = URL(string: "https://oauth2.googleapis.com/token") else {
            throw ProviderFetchError.networkFailure("Invalid Google OAuth URL")
        }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let clientID = "1071006060591-tmhssin2h21lcre235vtolojh4g403ep.apps.googleusercontent.com"
        let body = "client_id=\(clientID)&refresh_token=\(refreshToken)&grant_type=refresh_token"
        req.httpBody = Data(body.utf8)

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["access_token"] as? String else {
            throw ProviderFetchError.unauthenticated("Google OAuth token refresh failed")
        }
        return token
    }

    private static func parseISO8601(_ str: String?) -> Date? {
        guard let str else { return nil }
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = frac.date(from: str) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: str)
    }
}
