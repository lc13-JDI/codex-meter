import Foundation
import XCTest
@testable import CodexMeterCore

final class ParsedRecordCacheTests: XCTestCase {
    func testStandardizedEquivalentPathsShareEntryAndSignatureMismatchInvalidatesIt() {
        let cache = ParsedRecordCache()
        let storedURL = URL(fileURLWithPath: "/tmp/folder/../session.jsonl")
        let lookupURL = URL(fileURLWithPath: "/tmp/session.jsonl")
        let signature = FileSignature(size: 100, modifiedAt: Date(timeIntervalSince1970: 100))
        let record = RateLimitRecord(
            limitID: "codex",
            timestamp: Date(timeIntervalSince1970: 90),
            fileModifiedAt: signature.modifiedAt,
            primary: RateLimitWindow(usedPercent: 20, resetsAt: 1_900_001_000, windowMinutes: 300),
            secondary: RateLimitWindow(usedPercent: 40, resetsAt: 1_900_010_000, windowMinutes: 10_080)
        )
        cache.store([record], for: storedURL, kind: .jsonl, signature: .file(signature))

        XCTAssertEqual(cache.records(for: lookupURL, kind: .jsonl, signature: .file(signature))?.count, 1)

        let changed = FileSignature(size: 101, modifiedAt: signature.modifiedAt)
        XCTAssertNil(cache.records(for: lookupURL, kind: .jsonl, signature: .file(changed)))
        XCTAssertEqual(cache.entryCount, 0)
    }
}

final class SessionLogRecordReaderTests: XCTestCase {
    func testUnchangedSignatureUsesCacheWithoutSecondRead() throws {
        let tailReader = FakeTailReader()
        let url = URL(fileURLWithPath: "/tmp/session.jsonl")
        tailReader.textByPath[url.path] = try makeJSONLine(usedPercent: 20)
        let reader = SessionLogRecordReader(tailReader: tailReader)
        let source = SessionLogSource(url: url, signature: signature(size: 100, modifiedAt: 100))

        XCTAssertEqual(reader.records(for: source).count, 1)
        XCTAssertEqual(reader.records(for: source).count, 1)

        XCTAssertEqual(reader.metrics.jsonlReadCount, 1)
        XCTAssertEqual(reader.metrics.cacheHitCount, 1)
        XCTAssertEqual(reader.metrics.cacheMissCount, 1)
        XCTAssertGreaterThan(reader.metrics.jsonlReadByteCount, 0)
    }

    func testSizeAndModificationChangesInvalidateOnlyChangedFile() throws {
        let tailReader = FakeTailReader()
        let firstURL = URL(fileURLWithPath: "/tmp/first.jsonl")
        let secondURL = URL(fileURLWithPath: "/tmp/second.jsonl")
        tailReader.textByPath[firstURL.path] = try makeJSONLine(usedPercent: 20)
        tailReader.textByPath[secondURL.path] = try makeJSONLine(usedPercent: 30)
        let reader = SessionLogRecordReader(tailReader: tailReader)

        _ = reader.records(for: SessionLogSource(url: firstURL, signature: signature(size: 100, modifiedAt: 100)))
        _ = reader.records(for: SessionLogSource(url: secondURL, signature: signature(size: 100, modifiedAt: 100)))
        _ = reader.records(for: SessionLogSource(url: firstURL, signature: signature(size: 101, modifiedAt: 100)))
        _ = reader.records(for: SessionLogSource(url: secondURL, signature: signature(size: 100, modifiedAt: 100)))
        _ = reader.records(for: SessionLogSource(url: firstURL, signature: signature(size: 101, modifiedAt: 101)))

        XCTAssertEqual(reader.metrics.jsonlReadCount, 4)
        XCTAssertEqual(reader.metrics.cacheHitCount, 1)
    }

    func testSuccessfulEmptyParseIsCachedButReadFailureIsRetried() {
        let tailReader = FakeTailReader()
        let emptyURL = URL(fileURLWithPath: "/tmp/empty.jsonl")
        let failingURL = URL(fileURLWithPath: "/tmp/failing.jsonl")
        tailReader.textByPath[emptyURL.path] = "{\"unrelated\":true}"
        tailReader.failingPaths.insert(failingURL.path)
        let reader = SessionLogRecordReader(tailReader: tailReader)
        let emptySource = SessionLogSource(url: emptyURL, signature: signature(size: 20, modifiedAt: 100))
        let failingSource = SessionLogSource(url: failingURL, signature: signature(size: 20, modifiedAt: 100))

        XCTAssertTrue(reader.records(for: emptySource).isEmpty)
        XCTAssertTrue(reader.records(for: emptySource).isEmpty)
        XCTAssertTrue(reader.records(for: failingSource).isEmpty)
        XCTAssertTrue(reader.records(for: failingSource).isEmpty)

        XCTAssertEqual(reader.metrics.jsonlReadCount, 1)
        XCTAssertEqual(reader.metrics.cacheHitCount, 1)
        XCTAssertEqual(reader.metrics.cacheMissCount, 3)
    }

    func testPruneRemovesDeletedPathsOnlyAfterCompletedScan() throws {
        let tailReader = FakeTailReader()
        let firstURL = URL(fileURLWithPath: "/tmp/first.jsonl")
        let secondURL = URL(fileURLWithPath: "/tmp/second.jsonl")
        tailReader.textByPath[firstURL.path] = try makeJSONLine(usedPercent: 20)
        tailReader.textByPath[secondURL.path] = try makeJSONLine(usedPercent: 30)
        let reader = SessionLogRecordReader(tailReader: tailReader)
        _ = reader.records(for: SessionLogSource(url: firstURL, signature: signature(size: 100, modifiedAt: 100)))
        _ = reader.records(for: SessionLogSource(url: secondURL, signature: signature(size: 100, modifiedAt: 100)))

        reader.prune(keeping: [firstURL], scanCompleted: false)
        XCTAssertEqual(reader.cachedEntryCount, 2)

        reader.prune(keeping: [firstURL], scanCompleted: true)
        XCTAssertEqual(reader.cachedEntryCount, 1)
    }

    func testEnumerationAndMetricDeltasContainOnlyCurrentRefreshWork() throws {
        let tailReader = FakeTailReader()
        let url = URL(fileURLWithPath: "/tmp/metrics.jsonl")
        tailReader.textByPath[url.path] = try makeJSONLine(usedPercent: 20)
        let reader = SessionLogRecordReader(tailReader: tailReader)
        let source = SessionLogSource(url: url, signature: signature(size: 100, modifiedAt: 100))

        reader.recordEnumeration(fileCount: 1)
        _ = reader.records(for: source)
        let first = reader.metrics
        reader.recordEnumeration(fileCount: 1)
        _ = reader.records(for: source)
        let delta = reader.metrics.delta(since: first)

        XCTAssertEqual(delta.jsonlEnumeratedFileCount, 1)
        XCTAssertEqual(delta.cacheHitCount, 1)
        XCTAssertEqual(delta.cacheMissCount, 0)
        XCTAssertEqual(delta.jsonlReadCount, 0)
        XCTAssertEqual(delta.jsonlReadByteCount, 0)
        XCTAssertFalse(reader.metrics.delta(since: first).accessedContent)
    }

    private func signature(size: UInt64, modifiedAt: TimeInterval) -> FileSignature {
        FileSignature(size: size, modifiedAt: Date(timeIntervalSince1970: modifiedAt))
    }

    private func makeJSONLine(usedPercent: Double) throws -> String {
        let object: [String: Any] = [
            "timestamp": "2025-01-01T10:00:00Z",
            "payload": [
                "rate_limits": [
                    "limit_id": "codex",
                    "primary": [
                        "used_percent": usedPercent,
                        "resets_at": 1_900_001_000,
                        "window_minutes": 300
                    ],
                    "secondary": [
                        "used_percent": 40,
                        "resets_at": 1_900_010_000,
                        "window_minutes": 10_080
                    ]
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }
}

final class SQLiteQuotaReaderTests: XCTestCase {
    func testUnchangedCombinedSignatureSkipsSecondQuery() {
        let fixture = makeFixture()

        XCTAssertFalse(fixture.reader.records(databaseURL: fixture.databaseURL, sql: "select").isEmpty)
        XCTAssertFalse(fixture.reader.records(databaseURL: fixture.databaseURL, sql: "select").isEmpty)

        XCTAssertEqual(fixture.reader.metrics.sqliteQueryCount, 1)
        XCTAssertEqual(fixture.reader.metrics.cacheHitCount, 1)
        XCTAssertEqual(fixture.reader.metrics.cacheMissCount, 1)
    }

    func testDatabaseAndWALChangesInvalidateCache() {
        let fixture = makeFixture()
        _ = fixture.reader.records(databaseURL: fixture.databaseURL, sql: "select")

        fixture.metadata.signatures[fixture.databaseURL.path] = signature(size: 101, modifiedAt: 101)
        _ = fixture.reader.records(databaseURL: fixture.databaseURL, sql: "select")

        fixture.metadata.existingPaths.insert(fixture.walURL.path)
        fixture.metadata.signatures[fixture.walURL.path] = signature(size: 10, modifiedAt: 102)
        _ = fixture.reader.records(databaseURL: fixture.databaseURL, sql: "select")

        fixture.metadata.signatures[fixture.walURL.path] = signature(size: 11, modifiedAt: 103)
        _ = fixture.reader.records(databaseURL: fixture.databaseURL, sql: "select")

        fixture.metadata.existingPaths.remove(fixture.walURL.path)
        fixture.metadata.signatures.removeValue(forKey: fixture.walURL.path)
        _ = fixture.reader.records(databaseURL: fixture.databaseURL, sql: "select")

        XCTAssertEqual(fixture.reader.metrics.sqliteQueryCount, 5)
        XCTAssertEqual(fixture.reader.metrics.cacheHitCount, 0)
    }

    func testQueryFailureIsRetriedAndMissingDatabaseClearsCache() {
        let fixture = makeFixture()
        fixture.runner.output = nil

        XCTAssertTrue(fixture.reader.records(databaseURL: fixture.databaseURL, sql: "select").isEmpty)
        XCTAssertTrue(fixture.reader.records(databaseURL: fixture.databaseURL, sql: "select").isEmpty)
        XCTAssertEqual(fixture.reader.metrics.sqliteQueryCount, 2)
        XCTAssertEqual(fixture.reader.cachedEntryCount, 0)

        fixture.runner.output = sqliteOutput
        XCTAssertFalse(fixture.reader.records(databaseURL: fixture.databaseURL, sql: "select").isEmpty)
        XCTAssertEqual(fixture.reader.cachedEntryCount, 1)

        fixture.metadata.existingPaths.remove(fixture.databaseURL.path)
        fixture.metadata.signatures.removeValue(forKey: fixture.databaseURL.path)
        XCTAssertTrue(fixture.reader.records(databaseURL: fixture.databaseURL, sql: "select").isEmpty)
        XCTAssertEqual(fixture.reader.cachedEntryCount, 0)
    }

    private func makeFixture() -> (
        reader: SQLiteQuotaReader,
        metadata: FakeMetadataProvider,
        runner: FakeSQLiteRunner,
        databaseURL: URL,
        walURL: URL
    ) {
        let databaseURL = URL(fileURLWithPath: "/tmp/logs_2.sqlite")
        let walURL = URL(fileURLWithPath: databaseURL.path + "-wal")
        let metadata = FakeMetadataProvider()
        metadata.existingPaths.insert(databaseURL.path)
        metadata.signatures[databaseURL.path] = signature(size: 100, modifiedAt: 100)
        let runner = FakeSQLiteRunner(output: sqliteOutput)
        return (
            SQLiteQuotaReader(metadata: metadata, queryRunner: runner),
            metadata,
            runner,
            databaseURL,
            walURL
        )
    }

    private func signature(size: UInt64, modifiedAt: TimeInterval) -> FileSignature {
        FileSignature(size: size, modifiedAt: Date(timeIntervalSince1970: modifiedAt))
    }

    private var sqliteOutput: String {
        "1700000200\t{\"x-codex-primary-used-percent\": \"12.5\", \"x-codex-secondary-used-percent\": \"34\", \"x-codex-primary-reset-at\": \"1900001000\", \"x-codex-secondary-reset-at\": \"1900010000\", \"x-codex-primary-window-minutes\": \"300\", \"x-codex-secondary-window-minutes\": \"10080\"}"
    }
}

final class SQLiteProcessQueryRunnerTests: XCTestCase {
    func testDrainsLargeOutputWithoutPipeDeadlock() throws {
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexMeterSQLiteRunnerTests.\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: databaseURL) }
        try createSQLiteDatabase(at: databaseURL)

        let sql = """
        with recursive sequence(value) as (
            select 1
            union all
            select value + 1 from sequence where value < 256
        )
        select printf('%01024d', value) from sequence;
        """

        let output = try XCTUnwrap(
            SQLiteProcessQueryRunner().query(databaseURL: databaseURL, sql: sql)
        )

        XCTAssertGreaterThan(output.utf8.count, 200_000)
    }

    private func createSQLiteDatabase(at url: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [url.path, "vacuum;"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }
}

private final class FakeTailReader: FileTailReading, @unchecked Sendable {
    var textByPath: [String: String] = [:]
    var failingPaths = Set<String>()

    func readTailText(from url: URL, maxBytes: UInt64) -> String? {
        guard !failingPaths.contains(url.path) else { return nil }
        return textByPath[url.path]
    }
}

private final class FakeMetadataProvider: FileMetadataProviding, @unchecked Sendable {
    var existingPaths = Set<String>()
    var signatures: [String: FileSignature] = [:]

    func fileExists(at url: URL) -> Bool {
        existingPaths.contains(url.path)
    }

    func signature(for url: URL) -> FileSignature? {
        signatures[url.path]
    }
}

private final class FakeSQLiteRunner: SQLiteQueryRunning, @unchecked Sendable {
    var output: String?

    init(output: String?) {
        self.output = output
    }

    func query(databaseURL: URL, sql: String) -> String? {
        output
    }
}
