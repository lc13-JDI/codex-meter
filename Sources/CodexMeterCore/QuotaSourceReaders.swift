import Foundation

public struct SessionLogSource: Sendable {
    public let url: URL
    public let signature: FileSignature

    public init(url: URL, signature: FileSignature) {
        self.url = url
        self.signature = signature
    }
}

public final class SessionLogRecordReader: @unchecked Sendable {
    private let tailReader: any FileTailReading
    private let parser: SessionLogParser
    private let cache: ParsedRecordCache
    private let counter = SourceAccessCounter()

    public init(
        tailReader: any FileTailReading = FileTailReader(),
        parser: SessionLogParser = SessionLogParser(),
        cache: ParsedRecordCache = ParsedRecordCache()
    ) {
        self.tailReader = tailReader
        self.parser = parser
        self.cache = cache
    }

    public func records(for source: SessionLogSource, maxBytes: UInt64 = 4 * 1024 * 1024) -> [RateLimitRecord] {
        let sourceSignature = QuotaSourceSignature.file(source.signature)
        if let records = cache.records(for: source.url, kind: .jsonl, signature: sourceSignature) {
            counter.recordCacheHit()
            return records
        }

        counter.recordCacheMiss()
        guard let text = tailReader.readTailText(from: source.url, maxBytes: maxBytes) else {
            return []
        }
        counter.recordJSONLRead(byteCount: text.utf8.count)
        let records = parser.records(in: text, fileModifiedAt: source.signature.modifiedAt)
        cache.store(records, for: source.url, kind: .jsonl, signature: sourceSignature)
        return records
    }

    public func prune(keeping urls: [URL], scanCompleted: Bool = true) {
        guard scanCompleted else { return }
        cache.prune(kind: .jsonl, keeping: urls)
    }

    public func recordEnumeration(fileCount: Int) {
        counter.recordJSONLEnumeration(fileCount: fileCount)
    }

    public var metrics: SourceAccessMetrics {
        counter.snapshot
    }

    public var cachedEntryCount: Int {
        cache.entryCount
    }
}

public final class SQLiteQuotaReader: @unchecked Sendable {
    private let metadata: any FileMetadataProviding
    private let queryRunner: any SQLiteQueryRunning
    private let parser: SQLiteQuotaParser
    private let cache: ParsedRecordCache
    private let counter = SourceAccessCounter()

    public init(
        metadata: any FileMetadataProviding = FileSystemMetadataProvider(),
        queryRunner: any SQLiteQueryRunning = SQLiteProcessQueryRunner(),
        parser: SQLiteQuotaParser = SQLiteQuotaParser(),
        cache: ParsedRecordCache = ParsedRecordCache()
    ) {
        self.metadata = metadata
        self.queryRunner = queryRunner
        self.parser = parser
        self.cache = cache
    }

    public func records(databaseURL: URL, sql: String) -> [RateLimitRecord] {
        guard metadata.fileExists(at: databaseURL) else {
            cache.remove(for: databaseURL, kind: .sqlite)
            return []
        }
        guard let databaseSignature = metadata.signature(for: databaseURL) else {
            return []
        }

        let walURL = URL(fileURLWithPath: databaseURL.path + "-wal")
        let walSignature: FileSignature?
        if metadata.fileExists(at: walURL) {
            guard let signature = metadata.signature(for: walURL) else { return [] }
            walSignature = signature
        } else {
            walSignature = nil
        }

        let signature = QuotaSourceSignature.sqlite(
            SQLiteSourceSignature(database: databaseSignature, wal: walSignature)
        )
        if let records = cache.records(for: databaseURL, kind: .sqlite, signature: signature) {
            counter.recordCacheHit()
            return records
        }

        counter.recordCacheMiss()
        counter.recordSQLiteQuery()
        guard let output = queryRunner.query(databaseURL: databaseURL, sql: sql) else {
            return []
        }
        let records = parser.records(
                from: output,
                sourceModifiedAt: [databaseSignature.modifiedAt, walSignature?.modifiedAt]
                    .compactMap { $0 }
                    .max()
        )
        guard !records.isEmpty else {
            return []
        }
        cache.store(records, for: databaseURL, kind: .sqlite, signature: signature)
        return records
    }

    public var metrics: SourceAccessMetrics {
        counter.snapshot
    }

    public var cachedEntryCount: Int {
        cache.entryCount
    }
}
