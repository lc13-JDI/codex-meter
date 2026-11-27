import Foundation

public struct FileSignature: Equatable, Sendable {
    public let size: UInt64
    public let modifiedAt: Date

    public init(size: UInt64, modifiedAt: Date) {
        self.size = size
        self.modifiedAt = modifiedAt
    }
}

public struct SQLiteSourceSignature: Equatable, Sendable {
    public let database: FileSignature
    public let wal: FileSignature?

    public init(database: FileSignature, wal: FileSignature?) {
        self.database = database
        self.wal = wal
    }
}

public enum QuotaSourceSignature: Equatable, Sendable {
    case file(FileSignature)
    case sqlite(SQLiteSourceSignature)
}

public enum QuotaSourceKind: String, Sendable {
    case jsonl
    case sqlite
}

public struct SourceAccessMetrics: Equatable, Sendable {
    public let cacheHitCount: Int
    public let cacheMissCount: Int
    public let jsonlEnumeratedFileCount: Int
    public let jsonlReadCount: Int
    public let jsonlReadByteCount: Int
    public let sqliteQueryCount: Int

    public init(
        cacheHitCount: Int,
        cacheMissCount: Int = 0,
        jsonlEnumeratedFileCount: Int = 0,
        jsonlReadCount: Int,
        jsonlReadByteCount: Int = 0,
        sqliteQueryCount: Int
    ) {
        self.cacheHitCount = cacheHitCount
        self.cacheMissCount = cacheMissCount
        self.jsonlEnumeratedFileCount = jsonlEnumeratedFileCount
        self.jsonlReadCount = jsonlReadCount
        self.jsonlReadByteCount = jsonlReadByteCount
        self.sqliteQueryCount = sqliteQueryCount
    }

    public static let zero = SourceAccessMetrics(
        cacheHitCount: 0,
        jsonlReadCount: 0,
        sqliteQueryCount: 0
    )

    public var accessedContent: Bool {
        jsonlReadCount > 0 || sqliteQueryCount > 0
    }

    public func delta(since previous: SourceAccessMetrics) -> SourceAccessMetrics {
        SourceAccessMetrics(
            cacheHitCount: max(0, cacheHitCount - previous.cacheHitCount),
            cacheMissCount: max(0, cacheMissCount - previous.cacheMissCount),
            jsonlEnumeratedFileCount: max(0, jsonlEnumeratedFileCount - previous.jsonlEnumeratedFileCount),
            jsonlReadCount: max(0, jsonlReadCount - previous.jsonlReadCount),
            jsonlReadByteCount: max(0, jsonlReadByteCount - previous.jsonlReadByteCount),
            sqliteQueryCount: max(0, sqliteQueryCount - previous.sqliteQueryCount)
        )
    }

    public func adding(_ other: SourceAccessMetrics) -> SourceAccessMetrics {
        SourceAccessMetrics(
            cacheHitCount: cacheHitCount + other.cacheHitCount,
            cacheMissCount: cacheMissCount + other.cacheMissCount,
            jsonlEnumeratedFileCount: jsonlEnumeratedFileCount + other.jsonlEnumeratedFileCount,
            jsonlReadCount: jsonlReadCount + other.jsonlReadCount,
            jsonlReadByteCount: jsonlReadByteCount + other.jsonlReadByteCount,
            sqliteQueryCount: sqliteQueryCount + other.sqliteQueryCount
        )
    }
}

public final class ParsedRecordCache: @unchecked Sendable {
    private struct Key: Hashable {
        let kind: String
        let path: String
    }

    private struct Entry {
        let signature: QuotaSourceSignature
        let records: [RateLimitRecord]
    }

    private let lock = NSLock()
    private var entries: [Key: Entry] = [:]

    public init() {}

    public func records(
        for url: URL,
        kind: QuotaSourceKind,
        signature: QuotaSourceSignature
    ) -> [RateLimitRecord]? {
        let key = Key(kind: kind.rawValue, path: Self.normalizedPath(for: url))
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[key] else { return nil }
        guard entry.signature == signature else {
            entries.removeValue(forKey: key)
            return nil
        }
        return entry.records
    }

    public func store(
        _ records: [RateLimitRecord],
        for url: URL,
        kind: QuotaSourceKind,
        signature: QuotaSourceSignature
    ) {
        let key = Key(kind: kind.rawValue, path: Self.normalizedPath(for: url))
        lock.lock()
        entries[key] = Entry(signature: signature, records: records)
        lock.unlock()
    }

    public func remove(for url: URL, kind: QuotaSourceKind) {
        let key = Key(kind: kind.rawValue, path: Self.normalizedPath(for: url))
        lock.lock()
        entries.removeValue(forKey: key)
        lock.unlock()
    }

    public func prune(kind: QuotaSourceKind, keeping urls: [URL]) {
        let paths = Set(urls.map(Self.normalizedPath(for:)))
        lock.lock()
        entries = entries.filter { key, _ in
            key.kind != kind.rawValue || paths.contains(key.path)
        }
        lock.unlock()
    }

    public var entryCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    public static func normalizedPath(for url: URL) -> String {
        url.standardizedFileURL.path
    }
}

final class SourceAccessCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var cacheHits = 0
    private var cacheMisses = 0
    private var jsonlEnumeratedFiles = 0
    private var jsonlReads = 0
    private var jsonlReadBytes = 0
    private var sqliteQueries = 0

    func recordCacheHit() {
        lock.lock()
        cacheHits += 1
        lock.unlock()
    }

    func recordCacheMiss() {
        lock.lock()
        cacheMisses += 1
        lock.unlock()
    }

    func recordJSONLEnumeration(fileCount: Int) {
        lock.lock()
        jsonlEnumeratedFiles += max(0, fileCount)
        lock.unlock()
    }

    func recordJSONLRead(byteCount: Int) {
        lock.lock()
        jsonlReads += 1
        jsonlReadBytes += max(0, byteCount)
        lock.unlock()
    }

    func recordSQLiteQuery() {
        lock.lock()
        sqliteQueries += 1
        lock.unlock()
    }

    var snapshot: SourceAccessMetrics {
        lock.lock()
        defer { lock.unlock() }
        return SourceAccessMetrics(
            cacheHitCount: cacheHits,
            cacheMissCount: cacheMisses,
            jsonlEnumeratedFileCount: jsonlEnumeratedFiles,
            jsonlReadCount: jsonlReads,
            jsonlReadByteCount: jsonlReadBytes,
            sqliteQueryCount: sqliteQueries
        )
    }
}
