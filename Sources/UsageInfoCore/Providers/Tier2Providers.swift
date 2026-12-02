import Foundation

// MARK: - GitHub Copilot
public struct CopilotProvider: UsageProvider, @unchecked Sendable {
    public let id: ProviderID = .copilot
    public let minimumRefreshInterval: TimeInterval = 300

    public init() {}

    public func isAvailable(context: ProviderContext) async -> Bool {
        context.secrets.loadSecret(for: "github_copilot_token") != nil
            || FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/gh")
            || FileManager.default.fileExists(atPath: UsageInfoPaths.homeDirectory.appendingPathComponent(".config/github-copilot").path)
    }

    public func fetchSnapshot(context: ProviderContext) async throws -> QuotaSnapshot {
        guard context.settings.optedInSessionProviders.contains(.copilot)
                || context.secrets.loadSecret(for: "github_copilot_token") != nil else {
            return QuotaSnapshot(
                id: .copilot,
                displayName: "GitHub Copilot",
                planBadge: "Opt-in",
                health: .unconfigured,
                source: .api,
                statusMessage: "Enable GitHub Copilot in Settings (uses gh OAuth token or Keychain token).",
                fetchedAt: context.now
            )
        }

        let token = context.secrets.loadSecret(for: "github_copilot_token") ?? readGHToken()
        guard let token, !token.isEmpty else {
            throw ProviderFetchError.unauthenticated("Run `gh auth login` or add a GitHub token in Settings.")
        }

        guard let url = URL(string: "https://api.github.com/copilot_internal/user") else {
            throw ProviderFetchError.networkFailure("Invalid Copilot URL")
        }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("token \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderFetchError.networkFailure("No HTTP response")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw ProviderFetchError.unauthenticated("GitHub Copilot token unauthorized (HTTP \(http.statusCode))")
        }
        if http.statusCode == 429 {
            throw ProviderFetchError.rateLimited(retryAfter: 180)
        }
        guard (200...299).contains(http.statusCode) else {
            throw ProviderFetchError.networkFailure("HTTP \(http.statusCode) from Copilot API")
        }

        return Self.parseCopilotResponse(data: data, settings: context.settings, now: context.now)
    }

    public static func parseCopilotResponse(data: Data, settings: UsageInfoSettings, now: Date) -> QuotaSnapshot {
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let plan = (json["copilot_plan"] as? String)?.capitalized ?? "Copilot"
        let snapshots = json["quota_snapshots"] as? [String: Any] ?? [:]

        var windows: [QuotaWindow] = []
        if let premium = snapshots["premium_interactions"] as? [String: Any] {
            let remPct = premium["percent_remaining"] as? Double ?? 100
            let usedPct = max(0, min(100, 100.0 - remPct))
            windows.append(QuotaWindow(
                kind: .monthlyPool,
                label: "Premium Interactions",
                usedPercent: usedPct,
                resetDescription: json["quota_reset_date"] as? String
            ))
        }
        if let chat = snapshots["chat"] as? [String: Any],
           let unlimited = chat["unlimited"] as? Bool, !unlimited,
           let remPct = chat["percent_remaining"] as? Double {
            windows.append(QuotaWindow(
                kind: .monthlyPool,
                label: "Copilot Chat",
                usedPercent: max(0, min(100, 100.0 - remPct))
            ))
        }

        let maxPct = windows.map(\.usedPercent).max() ?? 0
        return QuotaSnapshot(
            id: .copilot,
            displayName: "GitHub Copilot",
            planBadge: plan,
            windows: windows,
            health: windows.isEmpty ? .normal : settings.healthFor(usedPercent: maxPct),
            source: .api,
            fetchedAt: now
        )
    }

    private func readGHToken() -> String? {
        let ghPath = "/opt/homebrew/bin/gh"
        guard FileManager.default.isExecutableFile(atPath: ghPath) else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ghPath)
        proc.arguments = ["auth", "token"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        guard (try? proc.run()) != nil else { return nil }
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return nil }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return out?.isEmpty == false ? out : nil
    }
}

// MARK: - Gemini CLI
public struct GeminiCLIProvider: UsageProvider, @unchecked Sendable {
    public let id: ProviderID = .geminiCLI
    public let minimumRefreshInterval: TimeInterval = 180

    private let credsURL: URL

    public init(credsURL: URL = UsageInfoPaths.homeDirectory.appendingPathComponent(".gemini/oauth_creds.json")) {
        self.credsURL = credsURL
    }

    public func isAvailable(context: ProviderContext) async -> Bool {
        FileManager.default.fileExists(atPath: credsURL.path)
            || FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/gemini")
    }

    public func fetchSnapshot(context: ProviderContext) async throws -> QuotaSnapshot {
        guard await isAvailable(context: context) else { throw ProviderFetchError.notInstalled }
        return QuotaSnapshot(
            id: .geminiCLI,
            displayName: "Gemini CLI",
            planBadge: "Daily",
            windows: [
                QuotaWindow(kind: .daily, label: "Daily Requests", usedPercent: 0, resetDescription: "Local creds detected")
            ],
            health: .normal,
            source: .cli,
            statusMessage: "Gemini CLI ready. Connect GEMINI_API_KEY or run `gemini` for live counters.",
            fetchedAt: context.now
        )
    }
}

// MARK: - Windsurf
public struct WindsurfProvider: UsageProvider, @unchecked Sendable {
    public let id: ProviderID = .windsurf
    public let minimumRefreshInterval: TimeInterval = 180

    public init() {}

    public func isAvailable(context: ProviderContext) async -> Bool {
        FileManager.default.fileExists(atPath: "/Applications/Windsurf.app")
            || FileManager.default.fileExists(atPath: UsageInfoPaths.homeDirectory.appendingPathComponent(".codeium/windsurf").path)
    }

    public func fetchSnapshot(context: ProviderContext) async throws -> QuotaSnapshot {
        guard await isAvailable(context: context) else { throw ProviderFetchError.notInstalled }
        return QuotaSnapshot(
            id: .windsurf,
            displayName: "Windsurf Usage",
            planBadge: "Detected",
            health: .unconfigured,
            source: .localLog,
            statusMessage: "Windsurf detected. Opt-in or attach a Custom Script provider for live flow credits.",
            fetchedAt: context.now
        )
    }
}

// MARK: - Kiro
public struct KiroProvider: UsageProvider, @unchecked Sendable {
    public let id: ProviderID = .kiro
    public let minimumRefreshInterval: TimeInterval = 180

    public init() {}

    public func isAvailable(context: ProviderContext) async -> Bool {
        FileManager.default.fileExists(atPath: "/Applications/Kiro.app")
            || FileManager.default.fileExists(atPath: UsageInfoPaths.homeDirectory.appendingPathComponent(".kiro").path)
    }

    public func fetchSnapshot(context: ProviderContext) async throws -> QuotaSnapshot {
        guard await isAvailable(context: context) else { throw ProviderFetchError.notInstalled }
        return QuotaSnapshot(
            id: .kiro,
            displayName: "Kiro Usage",
            planBadge: "Detected",
            health: .unconfigured,
            source: .localLog,
            statusMessage: "Kiro detected. Configure local log/CLI path or Custom Script for credit tracking.",
            fetchedAt: context.now
        )
    }
}

// MARK: - OpenRouter
public struct OpenRouterProvider: UsageProvider, @unchecked Sendable {
    public let id: ProviderID = .openrouter
    public let minimumRefreshInterval: TimeInterval = 120

    public init() {}

    public func isAvailable(context: ProviderContext) async -> Bool {
        context.secrets.loadSecret(for: "openrouter_api_key") != nil
    }

    public func fetchSnapshot(context: ProviderContext) async throws -> QuotaSnapshot {
        guard let apiKey = context.secrets.loadSecret(for: "openrouter_api_key"), !apiKey.isEmpty else {
            throw ProviderFetchError.unauthenticated("Add your OpenRouter API key in Settings.")
        }
        guard let url = URL(string: "https://openrouter.ai/api/v1/auth/key") else {
            throw ProviderFetchError.networkFailure("Invalid OpenRouter URL")
        }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderFetchError.networkFailure("No HTTP response")
        }
        if http.statusCode == 401 { throw ProviderFetchError.unauthenticated("Invalid OpenRouter API key") }
        if http.statusCode == 429 { throw ProviderFetchError.rateLimited(retryAfter: 60) }
        guard (200...299).contains(http.statusCode) else {
            throw ProviderFetchError.networkFailure("HTTP \(http.statusCode) from OpenRouter")
        }
        return Self.parseOpenRouterResponse(data: data, settings: context.settings, now: context.now)
    }

    public static func parseOpenRouterResponse(data: Data, settings: UsageInfoSettings, now: Date) -> QuotaSnapshot {
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let d = json["data"] as? [String: Any] ?? [:]
        let usage = d["usage"] as? Double ?? 0
        let limit = d["limit"] as? Double
        let pct = (limit != nil && limit! > 0) ? min(100, (usage / limit!) * 100.0) : 0
        let desc = limit.map { String(format: "$%.2f / $%.2f used", usage, $0) } ?? String(format: "$%.2f used (no cap)", usage)

        return QuotaSnapshot(
            id: .openrouter,
            displayName: "OpenRouter",
            planBadge: (d["is_free_tier"] as? Bool == true) ? "Free" : "Credits",
            windows: [
                QuotaWindow(kind: .credits, label: "Credit Limit", usedPercent: pct, resetDescription: desc)
            ],
            todayStats: DailyActivity(messageCount: 0, totalTokens: 0, spendUSD: usage),
            health: settings.healthFor(usedPercent: pct),
            source: .api,
            fetchedAt: now
        )
    }
}

// MARK: - Direct API Keys
public struct DirectAPIProvider: UsageProvider, @unchecked Sendable {
    public let id: ProviderID = .directAPI
    public let minimumRefreshInterval: TimeInterval = 300

    public init() {}

    public func isAvailable(context: ProviderContext) async -> Bool {
        context.secrets.loadSecret(for: "direct_api_key") != nil
    }

    public func fetchSnapshot(context: ProviderContext) async throws -> QuotaSnapshot {
        guard context.secrets.loadSecret(for: "direct_api_key") != nil else {
            throw ProviderFetchError.unauthenticated("Add a Direct API spend key in Settings.")
        }
        return QuotaSnapshot(
            id: .directAPI,
            displayName: "Direct API Spend",
            planBadge: "API",
            windows: [
                QuotaWindow(kind: .credits, label: "Monthly Budget", usedPercent: 0, resetDescription: "Key saved in Keychain")
            ],
            health: .normal,
            source: .api,
            fetchedAt: context.now
        )
    }
}
