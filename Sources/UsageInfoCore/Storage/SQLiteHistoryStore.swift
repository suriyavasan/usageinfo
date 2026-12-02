import Foundation
import SQLite3

public struct QuotaSamplePoint: Codable, Sendable, Equatable {
    public let provider: ProviderID
    public let timestamp: Date
    public let primaryPercent: Double
    public let secondaryPercent: Double?
    public let todayTokens: Int?
    public let todayMessages: Int?

    public init(
        provider: ProviderID,
        timestamp: Date,
        primaryPercent: Double,
        secondaryPercent: Double? = nil,
        todayTokens: Int? = nil,
        todayMessages: Int? = nil
    ) {
        self.provider = provider
        self.timestamp = timestamp
        self.primaryPercent = primaryPercent
        self.secondaryPercent = secondaryPercent
        self.todayTokens = todayTokens
        self.todayMessages = todayMessages
    }
}

public struct DailyTrendBucket: Codable, Sendable, Equatable {
    public let dayKey: String
    public let peakPrimaryPercent: Double
    public let peakSecondaryPercent: Double?
    public let maxTokens: Int

    public init(dayKey: String, peakPrimaryPercent: Double, peakSecondaryPercent: Double?, maxTokens: Int) {
        self.dayKey = dayKey
        self.peakPrimaryPercent = peakPrimaryPercent
        self.peakSecondaryPercent = peakSecondaryPercent
        self.maxTokens = maxTokens
    }
}

/// Lightweight native SQLite3 persistence for burn-rate samples and 30-day sparklines.
public final class SQLiteHistoryStore: @unchecked Sendable {
    private let dbURL: URL
    private let lock = NSLock()
    private var db: OpaquePointer?

    public init(databaseURL: URL? = nil) {
        let base = UsageInfoPaths.appSupportDirectory
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.dbURL = databaseURL ?? base.appendingPathComponent("history.sqlite")
        openAndMigrate()
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    private func openAndMigrate() {
        lock.lock()
        defer { lock.unlock() }
        guard sqlite3_open(dbURL.path, &db) == SQLITE_OK else { return }

        let sql = """
        PRAGMA journal_mode = WAL;
        CREATE TABLE IF NOT EXISTS quota_samples (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            provider TEXT NOT NULL,
            ts REAL NOT NULL,
            day_key TEXT NOT NULL,
            primary_pct REAL NOT NULL,
            secondary_pct REAL,
            today_tokens INTEGER,
            today_messages INTEGER
        );
        CREATE INDEX IF NOT EXISTS idx_samples_provider_ts ON quota_samples(provider, ts);
        CREATE INDEX IF NOT EXISTS idx_samples_provider_day ON quota_samples(provider, day_key);
        """
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    public func record(snapshot: QuotaSnapshot) {
        guard let primary = snapshot.primaryWindow else { return }
        let sample = QuotaSamplePoint(
            provider: snapshot.id,
            timestamp: snapshot.fetchedAt,
            primaryPercent: primary.usedPercent,
            secondaryPercent: snapshot.secondaryWindow?.usedPercent,
            todayTokens: snapshot.todayStats?.totalTokens,
            todayMessages: snapshot.todayStats?.messageCount
        )
        record(sample: sample)
    }

    public func record(sample: QuotaSamplePoint) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        let sql = """
        INSERT INTO quota_samples (provider, ts, day_key, primary_pct, secondary_pct, today_tokens, today_messages)
        VALUES (?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }

        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let dayKey = Self.dayKeyFormatter.string(from: sample.timestamp)

        sqlite3_bind_text(stmt, 1, sample.provider.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 2, sample.timestamp.timeIntervalSince1970)
        sqlite3_bind_text(stmt, 3, dayKey, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 4, sample.primaryPercent)

        if let sec = sample.secondaryPercent {
            sqlite3_bind_double(stmt, 5, sec)
        } else {
            sqlite3_bind_null(stmt, 5)
        }

        if let tok = sample.todayTokens {
            sqlite3_bind_int64(stmt, 6, Int64(tok))
        } else {
            sqlite3_bind_null(stmt, 6)
        }

        if let msgs = sample.todayMessages {
            sqlite3_bind_int64(stmt, 7, Int64(msgs))
        } else {
            sqlite3_bind_null(stmt, 7)
        }

        sqlite3_step(stmt)
    }

    public func recentSamples(for provider: ProviderID, within seconds: TimeInterval, now: Date = Date()) -> [QuotaSamplePoint] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        let cutoff = now.addingTimeInterval(-seconds).timeIntervalSince1970
        let sql = """
        SELECT ts, primary_pct, secondary_pct, today_tokens, today_messages
        FROM quota_samples
        WHERE provider = ? AND ts >= ?
        ORDER BY ts ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, provider.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 2, cutoff)

        var points: [QuotaSamplePoint] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let ts = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
            let primary = sqlite3_column_double(stmt, 1)
            let secondary = sqlite3_column_type(stmt, 2) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 2)
            let tokens = sqlite3_column_type(stmt, 3) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, 3))
            let msgs = sqlite3_column_type(stmt, 4) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, 4))
            points.append(QuotaSamplePoint(
                provider: provider,
                timestamp: ts,
                primaryPercent: primary,
                secondaryPercent: secondary,
                todayTokens: tokens,
                todayMessages: msgs
            ))
        }
        return points
    }

    public func dailyTrends(for provider: ProviderID, days: Int = 30, now: Date = Date()) -> [DailyTrendBucket] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        let cutoff = now.addingTimeInterval(-Double(days) * 86_400).timeIntervalSince1970
        let sql = """
        SELECT day_key, MAX(primary_pct), MAX(secondary_pct), COALESCE(MAX(today_tokens), 0)
        FROM quota_samples
        WHERE provider = ? AND ts >= ?
        GROUP BY day_key
        ORDER BY day_key ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, provider.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 2, cutoff)

        var buckets: [DailyTrendBucket] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let cStr = sqlite3_column_text(stmt, 0) else { continue }
            let dayKey = String(cString: cStr)
            let p1 = sqlite3_column_double(stmt, 1)
            let p2 = sqlite3_column_type(stmt, 2) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 2)
            let toks = Int(sqlite3_column_int64(stmt, 3))
            buckets.append(DailyTrendBucket(dayKey: dayKey, peakPrimaryPercent: p1, peakSecondaryPercent: p2, maxTokens: toks))
        }
        return buckets
    }

    public func prune(olderThanDays: Int = 45, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        let cutoff = now.addingTimeInterval(-Double(olderThanDays) * 86_400).timeIntervalSince1970
        let sql = "DELETE FROM quota_samples WHERE ts < ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, cutoff)
        sqlite3_step(stmt)
    }

    private static let dayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
}
