import Darwin
import Foundation

/// Incrementally indexes local Claude Code, Antigravity, OpenAI/Codex, and Cursor logs into SQLiteAnalyticsStore.
public final class IncrementalLogIndexer: @unchecked Sendable {
    public let store: SQLiteAnalyticsStore
    private let homeURL: URL
    private let lock = NSLock()
    private var isRunning = false

    public init(
        store: SQLiteAnalyticsStore = SQLiteAnalyticsStore(),
        homeURL: URL = UsageInfoPaths.homeDirectory
    ) {
        self.store = store
        self.homeURL = homeURL
    }

    @discardableResult
    public func syncIfNeeded(includeT3AntigravityLogs: Bool = true, maxFileAgeDays: Int = 95) -> Int {
        lock.lock()
        if isRunning {
            lock.unlock()
            return 0
        }
        isRunning = true
        lock.unlock()
        defer {
            lock.lock()
            isRunning = false
            lock.unlock()
        }

        let cutoff = Date().addingTimeInterval(-Double(maxFileAgeDays) * 86_400)
        var reindexedCount = 0

        reindexedCount += syncClaudeFiles(cutoff: cutoff)
        reindexedCount += syncAntigravityFiles(cutoff: cutoff, includeT3: includeT3AntigravityLogs)
        reindexedCount += syncCodexFiles(cutoff: cutoff)
        reindexedCount += syncCursorMetaFiles(cutoff: cutoff)

        return reindexedCount
    }

    // MARK: - Claude Code (~/.claude/projects/*/*.jsonl)

    private func syncClaudeFiles(cutoff: Date) -> Int {
        let projectsDir = homeURL.appendingPathComponent(".claude/projects")
        let files = collectFiles(under: projectsDir, ext: "jsonl", modifiedSince: cutoff)
        var count = 0
        for file in files {
            if store.fileNeedsReindex(path: file.url.path, mtime: file.mtime, size: file.size) {
                let events = Self.parseClaudeFile(url: file.url)
                store.replaceEvents(forFilePath: file.url.path, provider: .claude, mtime: file.mtime, size: file.size, events: events)
                count += 1
            }
        }
        return count
    }

    public static func parseClaudeFile(url: URL) -> [IndexedUsageEvent] {
        let fallbackSession = url.deletingPathExtension().lastPathComponent
        var state = ClaudeParseState(fallbackSessionID: fallbackSession)
        forEachLine(at: url) { _, buf in
            // Skip huge user/progress/tool-output lines in C before allocating Swift strings or JSON objects.
            guard bufferContainsASCII(buf, "\"assistant\""),
                  bufferContainsASCII(buf, "\"usage\""),
                  let base = buf.baseAddress else { return }
            let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: buf.count, deallocator: .none)
            state.processLine(data)
        }
        return Array(state.deduped.values)
    }

    public static func parseClaudeContent(_ text: String, fallbackSessionID: String) -> [IndexedUsageEvent] {
        var state = ClaudeParseState(fallbackSessionID: fallbackSessionID)
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if let data = line.data(using: .utf8) {
                state.processLine(data)
            }
        }
        return Array(state.deduped.values)
    }

    private struct ClaudeParseState {
        let fallbackSessionID: String
        let isoFrac: ISO8601DateFormatter
        let isoPlain: ISO8601DateFormatter
        // Deduplicate streaming chunks by requestId:message.id keeping the latest/largest usage record.
        var deduped: [String: IndexedUsageEvent] = [:]
        var fallbackIdx = 0

        init(fallbackSessionID: String) {
            self.fallbackSessionID = fallbackSessionID
            self.isoFrac = ISO8601DateFormatter()
            self.isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            self.isoPlain = ISO8601DateFormatter()
            self.isoPlain.formatOptions = [.withInternetDateTime]
        }

        mutating func processLine(_ data: Data) {
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (obj["type"] as? String) == "assistant",
                  let msg = obj["message"] as? [String: Any],
                  let usage = msg["usage"] as? [String: Any] else {
                return
            }

            let inp = usage["input_tokens"] as? Int ?? 0
            let cacheWrite = usage["cache_creation_input_tokens"] as? Int ?? 0
            let cacheRead = usage["cache_read_input_tokens"] as? Int ?? 0
            let out = usage["output_tokens"] as? Int ?? 0
            guard inp + cacheWrite + cacheRead + out > 0 else { return }

            let model = (msg["model"] as? String) ?? "claude-sonnet-5-5"
            let sessionID = (obj["sessionId"] as? String) ?? fallbackSessionID
            let tsStr = obj["timestamp"] as? String
            let ts = tsStr.flatMap { isoFrac.date(from: $0) ?? isoPlain.date(from: $0) } ?? Date()

            let dedupKey: String
            if let reqID = obj["requestId"] as? String, let msgID = msg["id"] as? String {
                dedupKey = "\(reqID):\(msgID)"
            } else if let uuid = obj["uuid"] as? String {
                dedupKey = uuid
            } else {
                fallbackIdx += 1
                dedupKey = "\(fallbackSessionID)-\(fallbackIdx)"
            }

            let ev = IndexedUsageEvent(
                dedupKey: dedupKey,
                provider: .claude,
                model: model,
                sessionID: sessionID,
                timestamp: ts,
                inputTokens: inp,
                cacheReadTokens: cacheRead,
                cacheWriteTokens: cacheWrite,
                outputTokens: out
            )

            if let existing = deduped[dedupKey] {
                let newSum = inp + cacheRead + cacheWrite + out
                let oldSum = existing.inputTokens + existing.cacheReadTokens + existing.cacheWriteTokens + existing.outputTokens
                if newSum >= oldSum {
                    deduped[dedupKey] = ev
                }
            } else {
                deduped[dedupKey] = ev
            }
        }
    }

    // MARK: - Antigravity (transcript.jsonl across ~/.gemini & optional ~/.t3)

    private func syncAntigravityFiles(cutoff: Date, includeT3: Bool) -> Int {
        var roots: [URL] = [
            homeURL.appendingPathComponent(".gemini/antigravity/brain"),
            homeURL.appendingPathComponent(".gemini/antigravity-cli/brain")
        ]
        if includeT3 {
            let t3Providers = homeURL.appendingPathComponent(".t3/userdata/providers/antigravity")
            if let hashes = try? FileManager.default.contentsOfDirectory(at: t3Providers, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for h in hashes {
                    let brain = h.appendingPathComponent("antigravity-acp/brain")
                    if FileManager.default.fileExists(atPath: brain.path) {
                        roots.append(brain)
                    }
                }
            }
        }

        let fm = FileManager.default
        var count = 0
        for root in roots {
            // Check <brain>/<convID>/.system_generated/logs/transcript.jsonl directly to avoid walking tasks/ & messages/.
            guard let convDirs = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }

            for convDir in convDirs {
                let transcriptURL = convDir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
                guard let vals = try? transcriptURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                      vals.isRegularFile == true,
                      let mtimeDate = vals.contentModificationDate,
                      mtimeDate >= cutoff else {
                    continue
                }
                let mtime = mtimeDate.timeIntervalSince1970
                let size = Int64(vals.fileSize ?? 0)
                if store.fileNeedsReindex(path: transcriptURL.path, mtime: mtime, size: size) {
                    let events = Self.parseAntigravityFile(url: transcriptURL, conversationID: convDir.lastPathComponent)
                    store.replaceEvents(forFilePath: transcriptURL.path, provider: .antigravity, mtime: mtime, size: size, events: events)
                    count += 1
                }
            }
        }
        return count
    }

    public static func parseAntigravityFile(url: URL, conversationID: String) -> [IndexedUsageEvent] {
        var state = AntigravityParseState(conversationID: conversationID)
        forEachLine(at: url) { idx, buf in
            guard bufferContainsASCII(buf, "_tokens\"") || bufferContainsASCII(buf, "\"model\""),
                  let base = buf.baseAddress else { return }
            let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: buf.count, deallocator: .none)
            state.processLine(data, fallbackIndex: idx)
        }
        return state.events
    }

    public static func parseAntigravityContent(_ text: String, conversationID: String) -> [IndexedUsageEvent] {
        var state = AntigravityParseState(conversationID: conversationID)
        for (idx, line) in text.split(separator: "\n", omittingEmptySubsequences: true).enumerated() {
            if let data = line.data(using: .utf8) {
                state.processLine(data, fallbackIndex: idx)
            }
        }
        return state.events
    }

    private struct AntigravityParseState {
        let conversationID: String
        let isoFrac: ISO8601DateFormatter
        let isoPlain: ISO8601DateFormatter
        var events: [IndexedUsageEvent] = []
        var lastModel = "gemini-4-hydrogen"

        init(conversationID: String) {
            self.conversationID = conversationID
            self.isoFrac = ISO8601DateFormatter()
            self.isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            self.isoPlain = ISO8601DateFormatter()
            self.isoPlain.formatOptions = [.withInternetDateTime]
        }

        mutating func processLine(_ data: Data, fallbackIndex idx: Int) {
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

            if let m = obj["model"] as? String, !m.isEmpty {
                lastModel = m
            }

            let inp = obj["input_tokens"] as? Int ?? 0
            let cacheRead = obj["cache_read_tokens"] as? Int ?? 0
            let out = obj["output_tokens"] as? Int ?? 0
            guard inp + cacheRead + out > 0 else { return }

            let step = obj["step_index"] as? Int ?? idx
            let tsStr = obj["created_at"] as? String
            let ts = tsStr.flatMap { isoFrac.date(from: $0) ?? isoPlain.date(from: $0) } ?? Date()

            events.append(IndexedUsageEvent(
                dedupKey: "\(conversationID):\(step)",
                provider: .antigravity,
                model: lastModel,
                sessionID: conversationID,
                timestamp: ts,
                inputTokens: inp,
                cacheReadTokens: cacheRead,
                cacheWriteTokens: 0,
                outputTokens: out
            ))
        }
    }

    // MARK: - OpenAI / Codex (~/.codex/sessions/**/*.jsonl)

    private func syncCodexFiles(cutoff: Date) -> Int {
        let sessionsDir = homeURL.appendingPathComponent(".codex/sessions")
        let files = collectFiles(under: sessionsDir, ext: "jsonl", modifiedSince: cutoff)
        var count = 0
        for file in files {
            if store.fileNeedsReindex(path: file.url.path, mtime: file.mtime, size: file.size) {
                let events = Self.parseCodexFile(url: file.url)
                store.replaceEvents(forFilePath: file.url.path, provider: .openai, mtime: file.mtime, size: file.size, events: events)
                count += 1
            }
        }
        return count
    }

    public static func parseCodexFile(url: URL) -> [IndexedUsageEvent] {
        let sessionID = url.deletingPathExtension().lastPathComponent
        var state = CodexParseState(sessionID: sessionID, fallbackDate: Date())
        forEachLine(at: url) { idx, buf in
            guard bufferContainsASCII(buf, "token_count") || bufferContainsASCII(buf, "turn_context"),
                  let base = buf.baseAddress else { return }
            let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: buf.count, deallocator: .none)
            state.processLine(data, index: idx)
        }
        return state.events
    }

    public static func parseCodexContent(_ text: String, sessionID: String, fallbackDate: Date) -> [IndexedUsageEvent] {
        var state = CodexParseState(sessionID: sessionID, fallbackDate: fallbackDate)
        for (idx, line) in text.split(separator: "\n", omittingEmptySubsequences: true).enumerated() {
            if let data = line.data(using: .utf8) {
                state.processLine(data, index: idx)
            }
        }
        return state.events
    }

    private struct CodexParseState {
        let sessionID: String
        let fallbackDate: Date
        let isoFrac: ISO8601DateFormatter
        let isoPlain: ISO8601DateFormatter
        var events: [IndexedUsageEvent] = []
        var model = "gpt-5-codex"
        var prevTotalSeen = 0

        init(sessionID: String, fallbackDate: Date) {
            self.sessionID = sessionID
            self.fallbackDate = fallbackDate
            self.isoFrac = ISO8601DateFormatter()
            self.isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            self.isoPlain = ISO8601DateFormatter()
            self.isoPlain.formatOptions = [.withInternetDateTime]
        }

        mutating func processLine(_ data: Data, index idx: Int) {
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = obj["type"] as? String else { return }

            let payload = obj["payload"] as? [String: Any]
            if type == "turn_context", let m = payload?["model"] as? String, !m.isEmpty {
                model = m
            }

            if type == "event_msg",
               (payload?["type"] as? String) == "token_count",
               let info = payload?["info"] as? [String: Any] {
                let totalObj = info["total_token_usage"] as? [String: Any]
                let cumTotal = totalObj?["total_tokens"] as? Int ?? 0

                // Skip duplicate token_count lines that repeat identical cumulative totals
                if cumTotal > 0 && cumTotal <= prevTotalSeen {
                    return
                }
                if cumTotal > 0 { prevTotalSeen = cumTotal }

                guard let last = info["last_token_usage"] as? [String: Any] else { return }
                let inp = last["input_tokens"] as? Int ?? 0
                let cached = last["cached_input_tokens"] as? Int ?? 0
                let out = (last["output_tokens"] as? Int ?? 0) + (last["reasoning_output_tokens"] as? Int ?? 0)
                let uncachedInp = max(0, inp - cached)
                guard inp + out > 0 else { return }

                let tsStr = obj["timestamp"] as? String
                let ts = tsStr.flatMap { isoFrac.date(from: $0) ?? isoPlain.date(from: $0) } ?? fallbackDate

                events.append(IndexedUsageEvent(
                    dedupKey: "\(sessionID):\(idx):\(cumTotal)",
                    provider: .openai,
                    model: model,
                    sessionID: sessionID,
                    timestamp: ts,
                    inputTokens: uncachedInp,
                    cacheReadTokens: cached,
                    cacheWriteTokens: 0,
                    outputTokens: out
                ))
            }
        }
    }

    // MARK: - Cursor (~/.cursor/chats/*/*/meta.json)

    private func syncCursorMetaFiles(cutoff: Date) -> Int {
        let chatsDir = homeURL.appendingPathComponent(".cursor/chats")
        let files = collectFiles(under: chatsDir, exactFilename: "meta.json", modifiedSince: cutoff)
        var count = 0
        for file in files {
            if store.fileNeedsReindex(path: file.url.path, mtime: file.mtime, size: file.size) {
                var events: [IndexedUsageEvent] = []
                if let data = try? Data(contentsOf: file.url),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   (obj["hasConversation"] as? Bool) == true,
                   let createdMs = obj["createdAtMs"] as? Double {
                    let chatID = file.url.deletingLastPathComponent().lastPathComponent
                    events.append(IndexedUsageEvent(
                        dedupKey: "cursor-meta:\(chatID)",
                        provider: .cursor,
                        model: "cursor-auto",
                        sessionID: chatID,
                        timestamp: Date(timeIntervalSince1970: createdMs / 1000.0),
                        inputTokens: 0,
                        cacheReadTokens: 0,
                        cacheWriteTokens: 0,
                        outputTokens: 0
                    ))
                }
                store.replaceEvents(forFilePath: file.url.path, provider: .cursor, mtime: file.mtime, size: file.size, events: events)
                count += 1
            }
        }
        return count
    }

    // MARK: - File Enumeration & Fast C Streaming

    private struct ScannedFile {
        let url: URL
        let mtime: TimeInterval
        let size: Int64
    }

    private func collectFiles(
        under root: URL,
        ext: String? = nil,
        exactFilename: String? = nil,
        modifiedSince cutoff: Date
    ) -> [ScannedFile] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path),
              let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
                options: [.skipsPackageDescendants]
              ) else {
            return []
        }

        var results: [ScannedFile] = []
        for case let url as URL in enumerator {
            if let ext, url.pathExtension != ext { continue }
            if let exactFilename, url.lastPathComponent != exactFilename { continue }
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                  vals.isRegularFile == true,
                  let mtimeDate = vals.contentModificationDate,
                  mtimeDate >= cutoff else {
                continue
            }
            results.append(ScannedFile(
                url: url,
                mtime: mtimeDate.timeIntervalSince1970,
                size: Int64(vals.fileSize ?? 0)
            ))
        }
        return results
    }

    private static func forEachLine(at url: URL, _ body: (Int, UnsafeBufferPointer<UInt8>) -> Void) {
        guard let file = fopen(url.path, "r") else { return }
        defer { fclose(file) }
        var linePtr: UnsafeMutablePointer<CChar>? = nil
        var capacity = 0
        defer { free(linePtr) }
        var index = 0
        while true {
            let len = getline(&linePtr, &capacity, file)
            if len <= 0 { break }
            var trimmedLen = len
            if let ptr = linePtr {
                while trimmedLen > 0 && (ptr[trimmedLen - 1] == 10 || ptr[trimmedLen - 1] == 13) {
                    trimmedLen -= 1
                }
                if trimmedLen > 0 {
                    ptr.withMemoryRebound(to: UInt8.self, capacity: trimmedLen) { u8 in
                        body(index, UnsafeBufferPointer(start: u8, count: trimmedLen))
                    }
                    index += 1
                }
            }
        }
    }

    private static func bufferContainsASCII(_ buffer: UnsafeBufferPointer<UInt8>, _ needle: StaticString) -> Bool {
        guard let base = buffer.baseAddress else { return false }
        let nLen = needle.utf8CodeUnitCount
        guard nLen > 0, buffer.count >= nLen else { return false }
        return needle.withUTF8Buffer { nBuf in
            guard let nBase = nBuf.baseAddress else { return false }
            return memmem(base, buffer.count, nBase, nLen) != nil
        }
    }
}
