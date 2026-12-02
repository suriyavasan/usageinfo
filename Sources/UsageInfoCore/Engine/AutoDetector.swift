import Foundation

public struct DetectedProvider: Sendable, Equatable, Identifiable {
    public let id: ProviderID
    public let isInstalled: Bool
    public let evidence: [String]
    public let requiresOptIn: Bool

    public init(id: ProviderID, isInstalled: Bool, evidence: [String], requiresOptIn: Bool) {
        self.id = id
        self.isInstalled = isInstalled
        self.evidence = evidence
        self.requiresOptIn = requiresOptIn
    }
}

/// Passively discovers installed AI apps, CLIs, and local data directories on macOS.
public struct AutoDetector: Sendable {
    private let homeURL: URL
    private let applicationsURL: URL
    private let searchPathEntries: [String]

    public init(
        homeURL: URL = UsageInfoPaths.homeDirectory,
        applicationsURL: URL = URL(fileURLWithPath: "/Applications"),
        searchPathEntries: [String]? = nil
    ) {
        self.homeURL = homeURL
        self.applicationsURL = applicationsURL
        if let searchPathEntries {
            self.searchPathEntries = searchPathEntries
        } else {
            let envPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
            let defaults = [
                "/opt/homebrew/bin",
                "/usr/local/bin",
                homeURL.appendingPathComponent(".local/bin").path
            ]
            self.searchPathEntries = Array(Set(envPath.split(separator: ":").map(String.init) + defaults))
        }
    }

    public func scanAll() -> [DetectedProvider] {
        [
            detectClaude(),
            detectAntigravity(),
            detectOpenAI(),
            detectCursor(),
            detectCopilot(),
            detectGeminiCLI(),
            detectWindsurf(),
            detectKiro()
        ]
    }

    public func detectClaude() -> DetectedProvider {
        var evidence: [String] = []
        if appExists("Claude.app") { evidence.append("/Applications/Claude.app") }
        if binaryExists("claude") { evidence.append("claude CLI") }
        if dirExists(".claude") { evidence.append("~/.claude") }
        return DetectedProvider(id: .claude, isInstalled: !evidence.isEmpty, evidence: evidence, requiresOptIn: false)
    }

    public func detectAntigravity() -> DetectedProvider {
        var evidence: [String] = []
        if appExists("Antigravity.app") { evidence.append("/Applications/Antigravity.app") }
        if binaryExists("agy") { evidence.append("agy CLI") }
        if dirExists(".gemini/antigravity") { evidence.append("~/.gemini/antigravity") }
        return DetectedProvider(id: .antigravity, isInstalled: !evidence.isEmpty, evidence: evidence, requiresOptIn: false)
    }

    public func detectOpenAI() -> DetectedProvider {
        var evidence: [String] = []
        if appExists("ChatGPT.app") { evidence.append("/Applications/ChatGPT.app") }
        if binaryExists("codex") { evidence.append("codex CLI") }
        if dirExists(".codex") { evidence.append("~/.codex") }
        return DetectedProvider(id: .openai, isInstalled: !evidence.isEmpty, evidence: evidence, requiresOptIn: false)
    }

    public func detectCursor() -> DetectedProvider {
        var evidence: [String] = []
        if appExists("Cursor.app") { evidence.append("/Applications/Cursor.app") }
        if binaryExists("cursor") { evidence.append("cursor CLI") }
        if fileExists("Library/Application Support/Cursor/User/globalStorage/state.vscdb") {
            evidence.append("Cursor state.vscdb")
        }
        return DetectedProvider(id: .cursor, isInstalled: !evidence.isEmpty, evidence: evidence, requiresOptIn: true)
    }

    public func detectCopilot() -> DetectedProvider {
        var evidence: [String] = []
        if binaryExists("gh") { evidence.append("gh CLI") }
        if dirExists(".config/github-copilot") { evidence.append("~/.config/github-copilot") }
        return DetectedProvider(id: .copilot, isInstalled: !evidence.isEmpty, evidence: evidence, requiresOptIn: true)
    }

    public func detectGeminiCLI() -> DetectedProvider {
        var evidence: [String] = []
        if binaryExists("gemini") { evidence.append("gemini CLI") }
        if fileExists(".gemini/oauth_creds.json") { evidence.append("~/.gemini/oauth_creds.json") }
        return DetectedProvider(id: .geminiCLI, isInstalled: !evidence.isEmpty, evidence: evidence, requiresOptIn: false)
    }

    public func detectWindsurf() -> DetectedProvider {
        var evidence: [String] = []
        if appExists("Windsurf.app") { evidence.append("/Applications/Windsurf.app") }
        if dirExists(".codeium/windsurf") { evidence.append("~/.codeium/windsurf") }
        return DetectedProvider(id: .windsurf, isInstalled: !evidence.isEmpty, evidence: evidence, requiresOptIn: true)
    }

    public func detectKiro() -> DetectedProvider {
        var evidence: [String] = []
        if appExists("Kiro.app") { evidence.append("/Applications/Kiro.app") }
        if binaryExists("kiro") { evidence.append("kiro CLI") }
        if dirExists(".kiro") { evidence.append("~/.kiro") }
        return DetectedProvider(id: .kiro, isInstalled: !evidence.isEmpty, evidence: evidence, requiresOptIn: false)
    }

    private func appExists(_ appName: String) -> Bool {
        FileManager.default.fileExists(atPath: applicationsURL.appendingPathComponent(appName).path)
    }

    private func dirExists(_ relPath: String) -> Bool {
        var isDir: ObjCBool = false
        let path = homeURL.appendingPathComponent(relPath).path
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    private func fileExists(_ relPath: String) -> Bool {
        FileManager.default.fileExists(atPath: homeURL.appendingPathComponent(relPath).path)
    }

    private func binaryExists(_ name: String) -> Bool {
        for dir in searchPathEntries {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(name).path
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return true
            }
        }
        return false
    }
}
