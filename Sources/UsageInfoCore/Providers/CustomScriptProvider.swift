import Foundation

public struct CustomProviderScriptOutput: Codable, Sendable {
    public struct Window: Codable, Sendable {
        public let kind: String?
        public let label: String
        public let usedPercent: Double
        public let resetDescription: String?
        public let resetsAtEpoch: TimeInterval?
    }

    public struct Context: Codable, Sendable {
        public let projectName: String
        public let modelName: String?
        public let usedTokens: Int
        public let usableTokens: Int
    }

    public struct Today: Codable, Sendable {
        public let messages: Int
        public let tokens: Int
        public let spendUSD: Double?
    }

    public let displayName: String?
    public let planBadge: String?
    public let windows: [Window]
    public let context: Context?
    public let today: Today?
}

/// Runs a user-defined executable script that outputs UsageInfo JSON to stdout.
public struct CustomScriptProvider: UsageProvider, @unchecked Sendable {
    public let id: ProviderID = .custom
    public let minimumRefreshInterval: TimeInterval = 60

    public init() {}

    public func isAvailable(context: ProviderContext) async -> Bool {
        guard let path = context.settings.customScriptPath, !path.isEmpty else { return false }
        return FileManager.default.isExecutableFile(atPath: path)
    }

    public func fetchSnapshot(context: ProviderContext) async throws -> QuotaSnapshot {
        guard let path = context.settings.customScriptPath, !path.isEmpty else {
            throw ProviderFetchError.unauthenticated("Configure a custom script path in Settings.")
        }
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw ProviderFetchError.parseFailure("Custom script is not executable: \(path)")
        }

        let data = try await runScript(at: path, timeout: 5.0)
        return try Self.decode(data: data, settings: context.settings, now: context.now)
    }

    public static func decode(data: Data, settings: UsageInfoSettings, now: Date = Date()) throws -> QuotaSnapshot {
        let payload = try JSONDecoder().decode(CustomProviderScriptOutput.self, from: data)
        let windows = payload.windows.map { w in
            QuotaWindow(
                kind: WindowKind(rawValue: w.kind ?? "custom") ?? .custom,
                label: w.label,
                usedPercent: w.usedPercent,
                resetsAt: w.resetsAtEpoch.map { Date(timeIntervalSince1970: $0) },
                resetDescription: w.resetDescription
            )
        }
        let ctx = payload.context.map {
            ContextUsage(
                projectName: $0.projectName,
                modelName: $0.modelName,
                usedTokens: $0.usedTokens,
                usableTokens: $0.usableTokens,
                updatedAt: now
            )
        }
        let today = payload.today.map {
            DailyActivity(messageCount: $0.messages, totalTokens: $0.tokens, spendUSD: $0.spendUSD)
        }
        let maxPct = windows.map(\.usedPercent).max() ?? 0
        return QuotaSnapshot(
            id: .custom,
            displayName: payload.displayName ?? "Custom Provider",
            planBadge: payload.planBadge ?? "Script",
            windows: windows,
            activeContext: ctx,
            todayStats: today,
            health: settings.healthFor(usedPercent: maxPct),
            source: .customScript,
            fetchedAt: now
        )
    }

    private func runScript(at path: String, timeout: TimeInterval) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: path)
            let stdout = Pipe()
            let stderr = Pipe()
            proc.standardOutput = stdout
            proc.standardError = stderr

            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler {
                if proc.isRunning {
                    proc.terminate()
                }
            }
            timer.resume()

            proc.terminationHandler = { process in
                timer.cancel()
                let outData = stdout.fileHandleForReading.readDataToEndOfFile()
                if process.terminationStatus == 0 {
                    continuation.resume(returning: outData)
                } else {
                    let errStr = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                    continuation.resume(throwing: ProviderFetchError.parseFailure("Script exited \(process.terminationStatus): \(errStr)"))
                }
            }

            do {
                try proc.run()
            } catch {
                timer.cancel()
                continuation.resume(throwing: error)
            }
        }
    }
}
