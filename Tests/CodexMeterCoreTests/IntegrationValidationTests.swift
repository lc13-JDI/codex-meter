import Foundation
import XCTest
@testable import CodexMeterCore

final class IntegrationValidationTests: XCTestCase {
    func testSQLiteFailureFallsBackToJSONLSnapshotAndCombinesAccessMetrics() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let sqliteFailure = QuotaRefreshResult(
            snapshot: nil,
            accessMetrics: SourceAccessMetrics(
                cacheHitCount: 0,
                cacheMissCount: 1,
                jsonlReadCount: 0,
                sqliteQueryCount: 1
            )
        )
        let jsonlSnapshot = QuotaSnapshot(
            remainingPercent: 75,
            weeklyRemainingPercent: 60,
            resetDate: Date(timeIntervalSince1970: 1_900_001_000),
            weeklyResetDate: Date(timeIntervalSince1970: 1_900_010_000),
            dataUpdatedAt: now,
            lastRefreshAttemptAt: now,
            lastSuccessfulRefreshAt: now,
            sourceName: "人工 JSONL",
            freshness: .fresh
        )
        let jsonlSuccess = QuotaRefreshResult(
            snapshot: jsonlSnapshot,
            fingerprint: makeFingerprint(source: .jsonl),
            accessMetrics: SourceAccessMetrics(
                cacheHitCount: 0,
                cacheMissCount: 1,
                jsonlEnumeratedFileCount: 1,
                jsonlReadCount: 1,
                jsonlReadByteCount: 236,
                sqliteQueryCount: 0
            )
        )

        let result = sqliteFailure.fallingBack(to: jsonlSuccess)

        XCTAssertEqual(result.snapshot?.sourceName, "人工 JSONL")
        XCTAssertEqual(result.fingerprint?.source, .jsonl)
        XCTAssertTrue(result.accessMetrics.accessedContent)
        XCTAssertEqual(result.accessMetrics.sqliteQueryCount, 1)
        XCTAssertEqual(result.accessMetrics.jsonlReadCount, 1)
        XCTAssertEqual(result.accessMetrics.cacheMissCount, 2)
    }

    func testBothSourceFailuresFallBackToOldSnapshot() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let oldSnapshot = QuotaSnapshot(
            remainingPercent: 75,
            weeklyRemainingPercent: 60,
            resetDate: Date(timeIntervalSince1970: 1_700_018_000),
            weeklyResetDate: Date(timeIntervalSince1970: 1_700_600_000),
            dataUpdatedAt: now.addingTimeInterval(-60),
            lastRefreshAttemptAt: now.addingTimeInterval(-60),
            lastSuccessfulRefreshAt: now.addingTimeInterval(-60),
            sourceName: "旧快照",
            freshness: .fresh
        )
        let sqliteFailure = QuotaRefreshResult(
            snapshot: nil,
            accessMetrics: SourceAccessMetrics(
                cacheHitCount: 0,
                cacheMissCount: 1,
                jsonlReadCount: 0,
                sqliteQueryCount: 1
            )
        )
        let jsonlFailure = QuotaRefreshResult(
            snapshot: nil,
            accessMetrics: SourceAccessMetrics(
                cacheHitCount: 0,
                cacheMissCount: 1,
                jsonlReadCount: 1,
                sqliteQueryCount: 0
            )
        )

        let combined = sqliteFailure.fallingBack(to: jsonlFailure)
        let resolved = SnapshotResolver().resolve(
            previous: oldSnapshot,
            candidate: combined.snapshot,
            attemptedAt: now, consecutiveFailures: 2
        )

        XCTAssertEqual(combined.accessMetrics.sqliteQueryCount, 1)
        XCTAssertEqual(combined.accessMetrics.jsonlReadCount, 1)
        XCTAssertEqual(resolved.freshness, .stale)
        XCTAssertEqual(resolved.remainingPercent, oldSnapshot.remainingPercent)
        XCTAssertEqual(resolved.sourceName, oldSnapshot.sourceName)
    }

    func testColdStartWithoutLogsOrCacheRemainsUnavailable() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let result = SnapshotResolver().resolve(previous: nil, candidate: nil, attemptedAt: now)

        XCTAssertEqual(result.freshness, .unavailable)
        XCTAssertNil(result.dataUpdatedAt)
        XCTAssertEqual(result.lastRefreshAttemptAt, now)
    }

    func testColdStartCacheSurvivesBothSourceFailuresWithOriginalDataTime() throws {
        let suiteName = "CodexMeterIntegrationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let cache = QuotaSnapshotCache(defaults: defaults)
        let successfulAt = Date(timeIntervalSince1970: 1_700_000_100)
        let record = RateLimitRecord(
            limitID: "codex",
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            fileModifiedAt: Date(timeIntervalSince1970: 1_699_999_900),
            primary: RateLimitWindow(usedPercent: 25, resetsAt: 1_700_018_000, windowMinutes: 300),
            secondary: RateLimitWindow(usedPercent: 40, resetsAt: 1_700_600_000, windowMinutes: 10_080)
        )
        cache.save(QuotaSnapshot(record: record, sourceName: "人工测试", lastRefreshAttemptAt: successfulAt))
        let failedAt = Date(timeIntervalSince1970: 1_700_000_200)
        let loaded = try XCTUnwrap(cache.load(at: failedAt))

        let resolved = SnapshotResolver().resolve(previous: loaded, candidate: nil, attemptedAt: failedAt)

        XCTAssertEqual(resolved.freshness, .fresh)
        XCTAssertEqual(resolved.remainingPercent, 75)
        XCTAssertEqual(resolved.dataUpdatedAt, record.dataUpdatedAt)
        XCTAssertEqual(resolved.lastSuccessfulRefreshAt, successfulAt)
        XCTAssertEqual(resolved.lastRefreshAttemptAt, failedAt)
    }

    func testExpiredCachedWindowIsIgnoredAndFailureIsUnavailable() throws {
        let suiteName = "CodexMeterIntegrationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let cache = QuotaSnapshotCache(defaults: defaults)
        let now = Date(timeIntervalSince1970: 1_700_000_200)
        let record = RateLimitRecord(
            limitID: "codex",
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            fileModifiedAt: Date(timeIntervalSince1970: 1_699_999_900),
            primary: RateLimitWindow(usedPercent: 25, resetsAt: 1_700_000_100, windowMinutes: 300),
            secondary: RateLimitWindow(usedPercent: 40, resetsAt: 1_700_600_000, windowMinutes: 10_080)
        )
        cache.save(QuotaSnapshot(record: record, sourceName: "人工测试", lastRefreshAttemptAt: now.addingTimeInterval(-100)))

        let loaded = cache.load(at: now)
        let resolved = SnapshotResolver().resolve(previous: loaded, candidate: nil, attemptedAt: now)

        XCTAssertNil(loaded)
        XCTAssertEqual(resolved.freshness, .unavailable)
        XCTAssertNil(resolved.dataUpdatedAt)
    }

    private func makeFingerprint(source: QuotaSourceIdentity) -> QuotaFingerprint {
        let record = RateLimitRecord(
            limitID: "codex",
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            fileModifiedAt: Date(timeIntervalSince1970: 1_699_999_999),
            primary: RateLimitWindow(usedPercent: 25, resetsAt: 1_700_018_000, windowMinutes: 300),
            secondary: RateLimitWindow(usedPercent: 40, resetsAt: 1_700_600_000, windowMinutes: 10_080)
        )
        return QuotaFingerprint(record: record, source: source)!
    }
}
