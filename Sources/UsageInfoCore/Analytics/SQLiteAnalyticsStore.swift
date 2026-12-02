import Foundation
import SQLite3

public struct IndexedUsageEvent: Sendable, Equatable {
    public let dedupKey: String
    public let provider: ProviderID
    public let model: String
    public let sessionID: String
    public let timestamp: Date
    public let inputTokens: Int
    public let cacheReadTokens: Int
    public let cacheWriteTokens: Int
    public let outputTokens: Int

    public init(
        dedupKey: String,
        provider: ProviderID,
        model: String,
        sessionID: String,
        timestamp: Date,
        inputTokens: Int,
        cacheReadTokens: Int,
        cacheWriteTokens: Int,
        outputTokens: Int
    ) {
        self.dedupKey = dedupKey
        self.provider = provider
        self.model = model
        self.sessionID = sessionID
        self.timestamp = timestamp
        self.inputTokens = max(0, inputTokens)
        self.cacheReadTokens = max(0, cacheReadTokens)
        self.cacheWriteTokens = max(0, cacheWriteTokens)
        self.outputTokens = max(0, outputTokens)
    }
}

public struct RawUsageAggregateRow: Sendable, Equatable {
    public let provider: ProviderID
    public let model: String
    public let dayKey: String
    public let hourEpoch: Int64
    public let sessionID: String
    public let inputTokens: Int
    public let cacheReadTokens: Int
    public let cacheWriteTokens: Int
    public let outputTokens: Int
}

/// Incremental SQLite3 store indexing local AI session logs across 24h / 7d / 30d / 90d+.
public final class SQLiteAnalyticsStore: @unchecked Sendable {
    private let dbURL: URL
    private let lock = NSLock()
    private var db: OpaquePointer?

    public init(databaseURL: URL = UsageInfoPaths.analyticsDBFile) {
        self.dbURL = databaseURL
        try? FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        openAndMigrate()
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    private func openAndMigrate() {
        lock.lock()
        defer { lock.unlock() }
        guard sqlite3_open(dbURL.path, &db) == SQLITE_OK else { return }

        let sql = """
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        CREATE TABLE IF NOT EXISTS indexed_files (
            path TEXT PRIMARY KEY,
            provider TEXT NOT NULL,
            mtime REAL NOT NULL,
            size INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS usage_events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            file_path TEXT NOT NULL,
            dedup_key TEXT NOT NULL,
            provider TEXT NOT NULL,
            model TEXT NOT NULL,
            session_id TEXT NOT NULL,
            ts REAL NOT NULL,
            day_key TEXT NOT NULL,
            hour_epoch INTEGER NOT NULL,
            input_tokens INTEGER NOT NULL,
            cache_read_tokens INTEGER NOT NULL,
            cache_write_tokens INTEGER NOT NULL,
            output_tokens INTEGER NOT NULL,
            UNIQUE(provider, dedup_key)
        );
        CREATE INDEX IF NOT EXISTS idx_events_ts ON usage_events(ts);
        CREATE INDEX IF NOT EXISTS idx_events_provider_ts ON usage_events(provider, ts);
        CREATE INDEX IF NOT EXISTS idx_events_file ON usage_events(file_path);
        """
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    public func fileNeedsReindex(path: String, mtime: TimeInterval, size: Int64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return false }

        let sql = "SELECT mtime, size FROM indexed_files WHERE path = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return true }
        defer { sqlite3_finalize(stmt) }

        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, path, -1, SQLITE_TRANSIENT)

        guard sqlite3_step(stmt) == SQLITE_ROW else { return true }
        let storedMtime = sqlite3_column_double(stmt, 0)
        let storedSize = sqlite3_column_int64(stmt, 1)
        return abs(storedMtime - mtime) > 0.001 || storedSize != size
    }

    public func replaceEvents(
        forFilePath path: String,
        provider: ProviderID,
        mtime: TimeInterval,
        size: Int64,
        events: [IndexedUsageEvent]
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_exec(db, "BEGIN IMMEDIATE TRANSACTION;", nil, nil, nil)

        var delStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM usage_events WHERE file_path = ?;", -1, &delStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(delStmt, 1, path, -1, SQLITE_TRANSIENT)
            sqlite3_step(delStmt)
            sqlite3_finalize(delStmt)
        }

        let insertSQL = """
        INSERT OR IGNORE INTO usage_events (
            file_path, dedup_key, provider, model, session_id, ts, day_key, hour_epoch,
            input_tokens, cache_read_tokens, cache_write_tokens, output_tokens
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var insStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, insertSQL, -1, &insStmt, nil) == SQLITE_OK {
            for ev in events {
                let ts = ev.timestamp.timeIntervalSince1970
                let dayKey = Self.dayKeyFormatter.string(from: ev.timestamp)
                let hourEpoch = Int64(floor(ts / 3600.0) * 3600.0)

                sqlite3_reset(insStmt)
                sqlite3_clear_bindings(insStmt)
                sqlite3_bind_text(insStmt, 1, path, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(insStmt, 2, ev.dedupKey, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(insStmt, 3, ev.provider.rawValue, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(insStmt, 4, ev.model, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(insStmt, 5, ev.sessionID, -1, SQLITE_TRANSIENT)
                sqlite3_bind_double(insStmt, 6, ts)
                sqlite3_bind_text(insStmt, 7, dayKey, -1, SQLITE_TRANSIENT)
                sqlite3_bind_int64(insStmt, 8, hourEpoch)
                sqlite3_bind_int64(insStmt, 9, Int64(ev.inputTokens))
                sqlite3_bind_int64(insStmt, 10, Int64(ev.cacheReadTokens))
                sqlite3_bind_int64(insStmt, 11, Int64(ev.cacheWriteTokens))
                sqlite3_bind_int64(insStmt, 12, Int64(ev.outputTokens))
                sqlite3_step(insStmt)
            }
            sqlite3_finalize(insStmt)
        }

        let fileSQL = """
        INSERT INTO indexed_files (path, provider, mtime, size)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(path) DO UPDATE SET
            provider = excluded.provider,
            mtime = excluded.mtime,
            size = excluded.size;
        """
        var fStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, fileSQL, -1, &fStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(fStmt, 1, path, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(fStmt, 2, provider.rawValue, -1, SQLITE_TRANSIENT)
            sqlite3_bind_double(fStmt, 3, mtime)
            sqlite3_bind_int64(fStmt, 4, size)
            sqlite3_step(fStmt)
            sqlite3_finalize(fStmt)
        }

        sqlite3_exec(db, "COMMIT;", nil, nil, nil)
    }

    public func indexedFilesCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return 0 }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM indexed_files;", -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    public func queryRows(since cutoff: Date, providers: Set<ProviderID>? = nil) -> [RawUsageAggregateRow] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var sql = """
        SELECT provider, model, day_key, hour_epoch, session_id,
               SUM(input_tokens), SUM(cache_read_tokens), SUM(cache_write_tokens), SUM(output_tokens)
        FROM usage_events
        WHERE ts >= ?
        """
        let providerList = providers.map { Array($0) } ?? []
        if !providerList.isEmpty {
            let placeholders = Array(repeating: "?", count: providerList.count).joined(separator: ",")
            sql += " AND provider IN (\(placeholders))"
        }
        sql += " GROUP BY provider, model, day_key, hour_epoch, session_id;"

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, cutoff.timeIntervalSince1970)
        for (idx, p) in providerList.enumerated() {
            sqlite3_bind_text(stmt, Int32(idx + 2), p.rawValue, -1, SQLITE_TRANSIENT)
        }

        var rows: [RawUsageAggregateRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let pStr = sqlite3_column_text(stmt, 0),
                  let mStr = sqlite3_column_text(stmt, 1),
                  let dStr = sqlite3_column_text(stmt, 2),
                  let sStr = sqlite3_column_text(stmt, 4),
                  let provider = ProviderID(rawValue: String(cString: pStr)) else { continue }
            rows.append(RawUsageAggregateRow(
                provider: provider,
                model: String(cString: mStr),
                dayKey: String(cString: dStr),
                hourEpoch: sqlite3_column_int64(stmt, 3),
                sessionID: String(cString: sStr),
                inputTokens: Int(sqlite3_column_int64(stmt, 5)),
                cacheReadTokens: Int(sqlite3_column_int64(stmt, 6)),
                cacheWriteTokens: Int(sqlite3_column_int64(stmt, 7)),
                outputTokens: Int(sqlite3_column_int64(stmt, 8))
            ))
        }
        return rows
    }

    public static let dayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
}
