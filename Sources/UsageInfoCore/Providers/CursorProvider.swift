import Foundation
import SQLite3

public struct CursorPeriodUsageResponse: Codable, Sendable {
    public struct PlanUsage: Codable, Sendable {
        public let autoPercentUsed: Double?
        public let apiPercentUsed: Double?
        public let totalPercentUsed: Double?
    }

    public struct SpendLimitUsage: Codable, Sendable {
        public let individualLimit: Int?
        public let overallLimit: Int?
        public let overallRemaining: Int?
    }

    public let billingCycleStart: String?
    public let billingCycleEnd: String?
    public let planUsage: PlanUsage?
    public let spendLimitUsage: SpendLimitUsage?
    public let displayMessage: String?
}

/// Tracks Cursor IDE cycle credit pools (1-click opt-in local state.vscdb token or Team Admin API).
public struct CursorProvider: UsageProvider, @unchecked Sendable {
    public let id: ProviderID = .cursor
    public let minimumRefreshInterval: TimeInterval = 180

    private let stateDBURL: URL

    public init(
        stateDBURL: URL = UsageInfoPaths.homeDirectory.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
    ) {
        self.stateDBURL = stateDBURL
    }

    public func isAvailable(context: ProviderContext) async -> Bool {
        FileManager.default.fileExists(atPath: "/Applications/Cursor.app")
            || FileManager.default.fileExists(atPath: stateDBURL.path)
            || context.secrets.loadSecret(for: "cursor_team_api_key") != nil
    }

    public func fetchSnapshot(context: ProviderContext) async throws -> QuotaSnapshot {
        let installed = await isAvailable(context: context)
        guard installed else { throw ProviderFetchError.notInstalled }

        if let teamKey = context.secrets.loadSecret(for: "cursor_team_api_key"), !teamKey.isEmpty {
            return try await fetchTeamSpend(apiKey: teamKey, settings: context.settings, now: context.now)
        }

        guard context.settings.optedInSessionProviders.contains(.cursor) else {
            throw ProviderFetchError.optInRequired("Click Connect in Onboarding to read Cursor cycle pools.")
        }

        let auth = readLocalCursorAuth()
        guard let token = auth.accessToken, !token.isEmpty else {
            throw ProviderFetchError.unauthenticated("Sign into Cursor IDE to track cycle usage.")
        }

        let usage = try await fetchCurrentPeriodUsage(accessToken: token)
        return Self.buildSnapshot(
            response: usage,
            membershipType: auth.membershipType,
            settings: context.settings,
            now: context.now
        )
    }

    public static func buildSnapshot(
        response: CursorPeriodUsageResponse,
        membershipType: String?,
        settings: UsageInfoSettings,
        now: Date = Date()
    ) -> QuotaSnapshot {
        let endDate = response.billingCycleEnd.flatMap(Double.init).map { Date(timeIntervalSince1970: $0 / 1000.0) }
        let resetDesc = endDate.map { "Cycle resets in \(QuotaFormatter.formatDurationUntil($0, from: now))" }

        var windows: [QuotaWindow] = []
        let totalPct = response.planUsage?.totalPercentUsed ?? response.planUsage?.autoPercentUsed ?? 0
        windows.append(QuotaWindow(
            kind: .monthlyPool,
            label: "Included Cycle Pool",
            usedPercent: totalPct,
            resetsAt: endDate,
            resetDescription: resetDesc,
            detailText: response.displayMessage
        ))

        if let apiPct = response.planUsage?.apiPercentUsed {
            windows.append(QuotaWindow(
                kind: .monthlyPool,
                label: "Frontier API Pool",
                usedPercent: apiPct,
                resetsAt: endDate,
                resetDescription: endDate.map { "Cycle ends \(Self.dateFormatter.string(from: $0))" }
            ))
        }

        if let spend = response.spendLimitUsage,
           let limit = spend.overallLimit, limit > 0,
           let rem = spend.overallRemaining {
            let used = max(0, limit - rem)
            let pct = (Double(used) / Double(limit)) * 100.0
            windows.append(QuotaWindow(
                kind: .credits,
                label: "On-Demand Cap",
                usedPercent: pct,
                resetDescription: String(format: "$%.2f / $%.2f used", Double(used) / 100.0, Double(limit) / 100.0)
            ))
        }

        let badge = (membershipType ?? "Pro").capitalized
        let maxPct = windows.map(\.usedPercent).max() ?? 0

        return QuotaSnapshot(
            id: .cursor,
            displayName: "Cursor Usage",
            planBadge: badge,
            windows: windows,
            health: settings.healthFor(usedPercent: maxPct),
            source: .api,
            fetchedAt: now
        )
    }

    private func readLocalCursorAuth() -> (accessToken: String?, membershipType: String?) {
        guard FileManager.default.fileExists(atPath: stateDBURL.path) else { return (nil, nil) }
        var db: OpaquePointer?
        guard sqlite3_open_v2(stateDBURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            return (nil, nil)
        }
        defer { sqlite3_close(db) }

        func readKey(_ key: String) -> String? {
            let sql = "SELECT value FROM ItemTable WHERE key = ? LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT)
            guard sqlite3_step(stmt) == SQLITE_ROW, let cStr = sqlite3_column_text(stmt, 0) else { return nil }
            return String(cString: cStr)
        }

        return (readKey("cursorAuth/accessToken"), readKey("cursorAuth/stripeMembershipType"))
    }

    private func fetchCurrentPeriodUsage(accessToken: String) async throws -> CursorPeriodUsageResponse {
        guard let url = URL(string: "https://api2.cursor.sh/aiserver.v1.DashboardService/GetCurrentPeriodUsage") else {
            throw ProviderFetchError.networkFailure("Invalid Cursor endpoint")
        }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.httpBody = Data("{}".utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderFetchError.networkFailure("No HTTP response")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw ProviderFetchError.unauthenticated("Cursor session expired")
        }
        if http.statusCode == 429 {
            throw ProviderFetchError.rateLimited(retryAfter: 180)
        }
        guard (200...299).contains(http.statusCode) else {
            throw ProviderFetchError.networkFailure("HTTP \(http.statusCode) from Cursor API")
        }
        return try JSONDecoder().decode(CursorPeriodUsageResponse.self, from: data)
    }

    private func fetchTeamSpend(apiKey: String, settings: UsageInfoSettings, now: Date) async throws -> QuotaSnapshot {
        guard let url = URL(string: "https://api.cursor.com/teams/spend") else {
            throw ProviderFetchError.networkFailure("Invalid Cursor Team endpoint")
        }
        let creds = Data("\(apiKey):".utf8).base64EncodedString()
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("Basic \(creds)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ProviderFetchError.networkFailure("Failed to query Cursor Team API")
        }

        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let members = json["teamMemberSpend"] as? [[String: Any]] ?? []
        let totalCents = members.reduce(0) { $0 + ($1["spendCents"] as? Int ?? 0) }
        let limitDollars = members.compactMap { $0["hardLimitOverrideDollars"] as? Double }.reduce(0, +)
        let usedPct = limitDollars > 0 ? min(100, (Double(totalCents) / 100.0 / limitDollars) * 100.0) : 0

        let window = QuotaWindow(
            kind: .monthlyPool,
            label: "Team Monthly Spend",
            usedPercent: usedPct,
            resetDescription: String(format: "$%.2f spent across %d members", Double(totalCents) / 100.0, members.count)
        )
        return QuotaSnapshot(
            id: .cursor,
            displayName: "Cursor Team",
            planBadge: "Team API",
            windows: [window],
            health: settings.healthFor(usedPercent: usedPct),
            source: .api,
            fetchedAt: now
        )
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d"
        return f
    }()
}
