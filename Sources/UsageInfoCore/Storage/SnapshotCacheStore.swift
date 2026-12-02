import Foundation

/// Persists the last-known-good QuotaSnapshot per provider on disk so restarts, sleep, or closed IDEs keep showing real cached usage + refresh timestamps.
public final class SnapshotCacheStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL = UsageInfoPaths.snapshotCacheFile) {
        self.fileURL = fileURL
    }

    public func loadAll() -> [ProviderID: QuotaSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([String: QuotaSnapshot].self, from: data) else {
            return [:]
        }
        var result: [ProviderID: QuotaSnapshot] = [:]
        for (k, v) in decoded {
            if let id = ProviderID(rawValue: k) {
                result[id] = v
            }
        }
        return result
    }

    public func saveAll(_ snapshots: [ProviderID: QuotaSnapshot]) {
        lock.lock()
        defer { lock.unlock() }

        var payload: [String: QuotaSnapshot] = [:]
        for (id, snap) in snapshots where !snap.windows.isEmpty || snap.activeContext != nil {
            payload[id.rawValue] = snap
        }

        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
