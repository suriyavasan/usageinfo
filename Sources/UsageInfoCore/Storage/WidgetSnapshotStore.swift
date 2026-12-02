import Foundation

public struct WidgetSnapshotPayload: Codable, Sendable {
    public let generatedAt: Date
    public let providers: [QuotaSnapshot]
    /// Optional so payloads written by older builds still decode (treated as `.used`).
    public let percentDisplayMode: PercentDisplayMode?

    public init(generatedAt: Date = Date(), providers: [QuotaSnapshot], percentDisplayMode: PercentDisplayMode = .used) {
        self.generatedAt = generatedAt
        self.providers = providers
        self.percentDisplayMode = percentDisplayMode
    }
}

/// Writes atomic JSON snapshots for both the Floating Desktop Widget and an optional signed WidgetKit Extension.
public final class WidgetSnapshotStore: @unchecked Sendable {
    private let localURL: URL
    private let sharedGroupURL: URL?

    public init(
        localURL: URL = UsageInfoPaths.widgetSnapshotFile,
        sharedGroupURL: URL? = UsageInfoPaths.appGroupContainerURL()?.appendingPathComponent("widget-snapshot.json")
    ) {
        self.localURL = localURL
        self.sharedGroupURL = sharedGroupURL
    }

    public func write(snapshots: [QuotaSnapshot], percentDisplayMode: PercentDisplayMode = .used) {
        let payload = WidgetSnapshotPayload(generatedAt: Date(), providers: snapshots, percentDisplayMode: percentDisplayMode)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload) else { return }

        writeAtomic(data: data, to: localURL)
        if let sharedGroupURL {
            writeAtomic(data: data, to: sharedGroupURL)
        }
    }

    public func readLatest() -> WidgetSnapshotPayload? {
        let urls = [sharedGroupURL, localURL].compactMap { $0 }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        for url in urls {
            if let data = try? Data(contentsOf: url),
               let payload = try? decoder.decode(WidgetSnapshotPayload.self, from: data) {
                return payload
            }
        }
        return nil
    }

    private func writeAtomic(data: Data, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
