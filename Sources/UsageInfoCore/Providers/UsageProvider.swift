import Foundation

public struct ProviderContext: Sendable {
    public let settings: UsageInfoSettings
    public let secrets: SecretStoring
    public let now: Date

    public init(settings: UsageInfoSettings, secrets: SecretStoring, now: Date = Date()) {
        self.settings = settings
        self.secrets = secrets
        self.now = now
    }
}

public enum ProviderFetchError: Error, LocalizedError, Sendable {
    case notInstalled
    case optInRequired(String)
    case unauthenticated(String)
    case rateLimited(retryAfter: TimeInterval?)
    case networkFailure(String)
    case parseFailure(String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled: return "Provider is not installed on this Mac."
        case .optInRequired(let msg): return msg
        case .unauthenticated(let msg): return msg
        case .rateLimited(let retry):
            if let retry {
                return "Rate limited (retry in \(Int(retry))s)."
            }
            return "Rate limited by upstream endpoint."
        case .networkFailure(let msg): return msg
        case .parseFailure(let msg): return msg
        }
    }
}

public protocol UsageProvider: Sendable {
    var id: ProviderID { get }
    var minimumRefreshInterval: TimeInterval { get }
    func isAvailable(context: ProviderContext) async -> Bool
    func fetchSnapshot(context: ProviderContext) async throws -> QuotaSnapshot
}

public extension UsageProvider {
    var minimumRefreshInterval: TimeInterval { 60 }
}

public final class ProviderRegistry: @unchecked Sendable {
    private let providers: [ProviderID: any UsageProvider]

    public init(providers: [any UsageProvider]) {
        var map: [ProviderID: any UsageProvider] = [:]
        for p in providers {
            map[p.id] = p
        }
        self.providers = map
    }

    public func provider(for id: ProviderID) -> (any UsageProvider)? {
        providers[id]
    }

    public var allProviders: [any UsageProvider] {
        ProviderID.allCases.compactMap { providers[$0] }
    }

    public static func makeDefault() -> ProviderRegistry {
        ProviderRegistry(providers: [
            ClaudeProvider(),
            AntigravityProvider(),
            CodexProvider(),
            CursorProvider(),
            CopilotProvider(),
            GeminiCLIProvider(),
            WindsurfProvider(),
            KiroProvider(),
            OpenRouterProvider(),
            DirectAPIProvider(),
            CustomScriptProvider()
        ])
    }
}
