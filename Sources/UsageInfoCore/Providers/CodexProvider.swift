import Foundation

public struct CodexAuthFile: Codable, Sendable {
    public struct Tokens: Codable, Sendable {
        public let access_token: String?
        public let account_id: String?
    }
    public let auth_mode: String?
    public let tokens: Tokens?
}

public struct CodexWhamUsageResponse: Codable, Sendable {
    public struct Window: Codable, Sendable {
        public let used_percent: Double?
        public let limit_window_seconds: Int?
        public let reset_after_seconds: Int?
        public let reset_at: TimeInterval?
    }
    public struct RateLimit: Codable, Sendable {
        public let primary_window: Window?
        public let secondary_window: Window?
    }
    public let plan_type: String?
    public let rate_limit: RateLimit?
}

/// Zero-terminal OpenAI / ChatGPT provider:
/// 1. Isolated in-app ChatGPT WebKit session (avoids rotating refresh_token conflicts with Codex CLI)
/// 2. Read-only fallback to ~/.codex/auth.json
/// 3. Rolling 24h / Calendar Today scanner on ~/.codex/sessions/**/*.jsonl
public struct CodexProvider: UsageProvider, @unchecked Sendable {
    public let id: ProviderID = .openai
    public let minimumRefreshInterval: TimeInterval = 180

    private let authFileURL: URL
    private let sessionsDirURL: URL

    public init(
        authFileURL: URL = UsageInfoPaths.homeDirectory.appendingPathComponent(".codex/auth.json"),
        sessionsDirURL: URL = UsageInfoPaths.homeDirectory.appendingPathComponent(".codex/sessions")
    ) {
        self.authFileURL = authFileURL
        self.sessionsDirURL = sessionsDirURL
    }

    public func isAvailable(context: ProviderContext) async -> Bool {
        context.secrets.loadSecret(for: "openai_access_token") != nil
            || context.secrets.loadSecret(for: "openai_session_cookie") != nil
            || FileManager.default.fileExists(atPath: authFileURL.path)
            || FileManager.default.fileExists(atPath: sessionsDirURL.path)
            || FileManager.default.fileExists(atPath: "/Applications/ChatGPT.app")
    }

    public func fetchSnapshot(context: ProviderContext) async throws -> QuotaSnapshot {
        let logSummary = scanLocalSessions(mode: context.settings.activityWindowMode, now: context.now)

        // 1. Prefer isolated UsageInfo ChatGPT WebKit session (token or cookie) -> zero CLI token races
        let isolatedToken = context.secrets.loadSecret(for: "openai_access_token")
        let isolatedCookie = context.secrets.loadSecret(for: "openai_session_cookie")
        let isolatedAcct = context.secrets.loadSecret(for: "openai_account_id")

        if isolatedToken != nil || isolatedCookie != nil {
            do {
                let wham = try await fetchWhamUsage(
                    accessToken: isolatedToken,
                    cookieHeader: isolatedCookie,
                    accountID: isolatedAcct
                )
                return Self.buildSnapshot(
                    wham: wham,
                    logSummary: logSummary,
                    settings: context.settings,
                    now: context.now
                )
            } catch ProviderFetchError.rateLimited(let retry) {
                throw ProviderFetchError.rateLimited(retryAfter: retry)
            } catch {
                // Fall through if session expired
                if isolatedToken != nil {
                    throw error
                }
            }
        }

        // 2. Read-only ~/.codex/auth.json fallback
        let auth = loadAuthFile()
        if let token = auth?.tokens?.access_token, !token.isEmpty {
            do {
                let wham = try await fetchWhamUsage(
                    accessToken: token,
                    cookieHeader: nil,
                    accountID: auth?.tokens?.account_id
                )
                return Self.buildSnapshot(
                    wham: wham,
                    logSummary: logSummary,
                    settings: context.settings,
                    now: context.now
                )
            } catch {
                if let logSummary, logSummary.primaryPercent != nil {
                    return Self.buildSnapshot(
                        wham: nil,
                        logSummary: logSummary,
                        settings: context.settings,
                        overrideMessage: "Connect OpenAI in Onboarding for automatic updates.",
                        forceStale: true,
                        now: context.now
                    )
                }
                throw ProviderFetchError.unauthenticated("Connect OpenAI / ChatGPT in Onboarding for live limits.")
            }
        }

        if let logSummary, logSummary.primaryPercent != nil || logSummary.latestContext != nil {
            return Self.buildSnapshot(
                wham: nil,
                logSummary: logSummary,
                settings: context.settings,
                overrideMessage: nil,
                forceStale: false,
                now: context.now
            )
        }

        if FileManager.default.fileExists(atPath: "/Applications/ChatGPT.app") {
            throw ProviderFetchError.unauthenticated("Connect OpenAI / ChatGPT in Onboarding for live limits.")
        }
        throw ProviderFetchError.notInstalled
    }

    public static func buildSnapshot(
        wham: CodexWhamUsageResponse?,
        logSummary: CodexLogSummary?,
        settings: UsageInfoSettings,
        overrideMessage: String? = nil,
        forceStale: Bool = false,
        now: Date = Date()
    ) -> QuotaSnapshot {
        var windows: [QuotaWindow] = []

        if let rl = wham?.rate_limit {
            if let primary = rl.primary_window, let pct = primary.used_percent {
                let resetDate = resolveResetDate(resetAt: primary.reset_at, resetAfter: primary.reset_after_seconds, now: now)
                let label = (primary.limit_window_seconds ?? 18_000) <= 21_600 ? "5-Hour Window" : "Primary Window"
                windows.append(QuotaWindow(
                    kind: .fiveHour,
                    label: label,
                    usedPercent: pct,
                    resetsAt: resetDate,
                    resetDescription: resetDate.map { QuotaFormatter.formatResetPhrase($0, from: now) }
                ))
            }
            if let sec = rl.secondary_window, let pct = sec.used_percent {
                let resetDate = resolveResetDate(resetAt: sec.reset_at, resetAfter: sec.reset_after_seconds, now: now)
                windows.append(QuotaWindow(
                    kind: .weekly,
                    label: "Weekly",
                    usedPercent: pct,
                    resetsAt: resetDate,
                    resetDescription: resetDate.map { "Resets \(Self.weekdayFormatter.string(from: $0))" }
                ))
            }
        } else if let logSummary {
            if let p = logSummary.primaryPercent {
                let isFiveHour = (logSummary.primaryWindowMinutes ?? 300) <= 360
                let resetDesc = logSummary.primaryResetsAt.map {
                    isFiveHour
                        ? QuotaFormatter.formatResetPhrase($0, from: now)
                        : "Resets \(Self.weekdayFormatter.string(from: $0))"
                }
                windows.append(QuotaWindow(
                    kind: isFiveHour ? .fiveHour : .monthlyPool,
                    label: isFiveHour ? "5-Hour Window" : "Cycle Quota",
                    usedPercent: p,
                    resetsAt: logSummary.primaryResetsAt,
                    resetDescription: resetDesc
                ))
            }
            if let s = logSummary.secondaryPercent {
                windows.append(QuotaWindow(
                    kind: .weekly,
                    label: "Weekly",
                    usedPercent: s,
                    resetsAt: logSummary.secondaryResetsAt,
                    resetDescription: logSummary.secondaryResetsAt.map { "Resets \(Self.weekdayFormatter.string(from: $0))" }
                ))
            }
        }

        let maxUsed = windows.map(\.usedPercent).max() ?? 0
        let health: ProviderHealth
        if forceStale {
            health = .stale
        } else if windows.isEmpty && logSummary?.latestContext == nil {
            health = .unconfigured
        } else {
            health = settings.healthFor(usedPercent: maxUsed)
        }

        let planBadge = wham?.plan_type?.capitalized ?? "Plus"
        let todayStats = logSummary.map {
            DailyActivity(messageCount: $0.activityMessages, totalTokens: $0.activityTokens)
        }

        return QuotaSnapshot(
            id: .openai,
            displayName: "OpenAI / ChatGPT",
            planBadge: planBadge,
            windows: windows,
            activeContext: logSummary?.latestContext,
            todayStats: todayStats,
            health: health,
            source: wham != nil ? .api : .localLog,
            statusMessage: overrideMessage,
            fetchedAt: now
        )
    }

    private static func resolveResetDate(resetAt: TimeInterval?, resetAfter: Int?, now: Date) -> Date? {
        if let resetAt { return Date(timeIntervalSince1970: resetAt) }
        if let resetAfter { return now.addingTimeInterval(TimeInterval(resetAfter)) }
        return nil
    }

    private func loadAuthFile() -> CodexAuthFile? {
        guard let data = try? Data(contentsOf: authFileURL) else { return nil }
        return try? JSONDecoder().decode(CodexAuthFile.self, from: data)
    }

    private func fetchWhamUsage(accessToken: String?, cookieHeader: String?, accountID: String?) async throws -> CodexWhamUsageResponse {
        guard let url = URL(string: "https://chatgpt.com/backend-api/wham/usage") else {
            throw ProviderFetchError.networkFailure("Invalid OpenAI endpoint URL")
        }
        var request = URLRequest(url: url, timeoutInterval: 10)
        if let accessToken, !accessToken.isEmpty {
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        }
        if let cookieHeader, !cookieHeader.isEmpty {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("UsageInfo/2.0", forHTTPHeaderField: "User-Agent")
        if let accountID, !accountID.isEmpty {
            request.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderFetchError.networkFailure("No HTTP response")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw ProviderFetchError.unauthenticated("ChatGPT session expired (HTTP \(http.statusCode))")
        }
        if http.statusCode == 429 {
            let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 240
            throw ProviderFetchError.rateLimited(retryAfter: retry)
        }
        guard (200...299).contains(http.statusCode) else {
            throw ProviderFetchError.networkFailure("HTTP \(http.statusCode) from wham/usage")
        }
        return try JSONDecoder().decode(CodexWhamUsageResponse.self, from: data)
    }

    public struct CodexLogSummary: Sendable {
        public let primaryPercent: Double?
        public let primaryWindowMinutes: Int?
        public let primaryResetsAt: Date?
        public let secondaryPercent: Double?
        public let secondaryResetsAt: Date?
        public let activityMessages: Int
        public let activityTokens: Int
        public let latestContext: ContextUsage?
    }

    private func scanLocalSessions(mode: ActivityWindowMode, now: Date) -> CodexLogSummary? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: sessionsDirURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        var files: [(url: URL, mtime: Date)] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            files.append((url, vals?.contentModificationDate ?? .distantPast))
        }
        guard !files.isEmpty else { return nil }
        files.sort { $0.mtime > $1.mtime }

        let cutoff: Date = mode == .rolling24h
            ? now.addingTimeInterval(-86_400)
            : Calendar.current.startOfDay(for: now)

        let candidates = files.filter { $0.mtime >= cutoff }
        let filesToScan = candidates.isEmpty ? [files[0]] : Array(candidates.prefix(20))

        var totalMessages = 0
        var totalTokens = 0
        var latestSummary: CodexLogSummary?

        for (idx, item) in filesToScan.enumerated() {
            guard let content = try? String(contentsOf: item.url, encoding: .utf8) else { continue }
            let parsed = Self.parseCodexSessionJSONL(content: content, fileMtime: item.mtime, isWithinWindow: item.mtime >= cutoff)
            totalMessages += parsed.activityMessages
            totalTokens += parsed.activityTokens
            if idx == 0 {
                latestSummary = parsed
            }
        }

        if let latest = latestSummary {
            return CodexLogSummary(
                primaryPercent: latest.primaryPercent,
                primaryWindowMinutes: latest.primaryWindowMinutes,
                primaryResetsAt: latest.primaryResetsAt,
                secondaryPercent: latest.secondaryPercent,
                secondaryResetsAt: latest.secondaryResetsAt,
                activityMessages: totalMessages,
                activityTokens: totalTokens,
                latestContext: latest.latestContext
            )
        }
        return nil
    }

    public static func parseCodexSessionJSONL(content: String, fileMtime: Date, isWithinWindow: Bool) -> CodexLogSummary {
        var primaryPct: Double?
        var primaryMins: Int?
        var primaryReset: Date?
        var secondaryPct: Double?
        var secondaryReset: Date?
        var messages = 0
        var maxSessionTokens = 0
        var latestCtx: ContextUsage?
        var projectName = "codex"

        for line in content.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = obj["type"] as? String else {
                continue
            }

            let payload = obj["payload"] as? [String: Any]
            if type == "session_meta", let cwd = payload?["cwd"] as? String {
                let name = URL(fileURLWithPath: cwd).lastPathComponent
                if !name.isEmpty { projectName = name }
            }

            if type == "response_item",
               let pType = payload?["type"] as? String, pType == "message",
               let role = payload?["role"] as? String, role == "user", isWithinWindow {
                messages += 1
            }

            if type == "event_msg",
               let pType = payload?["type"] as? String, pType == "token_count" {
                if let rl = payload?["rate_limits"] as? [String: Any] {
                    if let p = rl["primary"] as? [String: Any] {
                        primaryPct = p["used_percent"] as? Double
                        primaryMins = p["window_minutes"] as? Int
                        if let r = p["resets_at"] as? TimeInterval {
                            primaryReset = Date(timeIntervalSince1970: r)
                        }
                    }
                    if let s = rl["secondary"] as? [String: Any] {
                        secondaryPct = s["used_percent"] as? Double
                        if let r = s["resets_at"] as? TimeInterval {
                            secondaryReset = Date(timeIntervalSince1970: r)
                        }
                    }
                }
                if let info = payload?["info"] as? [String: Any] {
                    if let total = info["total_token_usage"] as? [String: Any],
                       let t = total["total_tokens"] as? Int, isWithinWindow {
                        maxSessionTokens = max(maxSessionTokens, t)
                    }
                    if let last = info["last_token_usage"] as? [String: Any] {
                        let used = (last["input_tokens"] as? Int ?? 0) + (last["cached_input_tokens"] as? Int ?? 0)
                        let window = info["model_context_window"] as? Int ?? 192_000
                        if used > 0 {
                            latestCtx = ContextUsage(
                                projectName: projectName,
                                modelName: nil,
                                usedTokens: used,
                                usableTokens: window,
                                updatedAt: fileMtime
                            )
                        }
                    }
                }
            }
        }

        return CodexLogSummary(
            primaryPercent: primaryPct,
            primaryWindowMinutes: primaryMins,
            primaryResetsAt: primaryReset,
            secondaryPercent: secondaryPct,
            secondaryResetsAt: secondaryReset,
            activityMessages: messages,
            activityTokens: maxSessionTokens,
            latestContext: latestCtx
        )
    }

    private static let weekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE h:mm a"
        return f
    }()
}
