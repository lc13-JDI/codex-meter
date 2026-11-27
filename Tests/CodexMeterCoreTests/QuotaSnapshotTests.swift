import Foundation
import XCTest
@testable import CodexMeterCore

final class QuotaSnapshotTests: XCTestCase {
    func testRepeatedRefreshChangesAttemptTimeButPreservesDataTime() {
        let record = makeRecord(timestamp: Date(timeIntervalSince1970: 1_700_000_100))
        let firstAttempt = Date(timeIntervalSince1970: 1_700_000_200)
        let secondAttempt = Date(timeIntervalSince1970: 1_700_000_300)

        let first = QuotaSnapshot(
            record: record,
            sourceName: "测试数据",
            lastRefreshAttemptAt: firstAttempt
        )
        let second = QuotaSnapshot(
            record: record,
            sourceName: "测试数据",
            lastRefreshAttemptAt: secondAttempt
        )

        XCTAssertEqual(first.dataUpdatedAt, record.dataUpdatedAt)
        XCTAssertEqual(second.dataUpdatedAt, record.dataUpdatedAt)
        XCTAssertEqual(first.lastRefreshAttemptAt, firstAttempt)
        XCTAssertEqual(second.lastRefreshAttemptAt, secondAttempt)
    }

    func testSnapshotRoundsAndClampsRemainingPercentages() {
        let record = RateLimitRecord(
            limitID: "codex",
            timestamp: Date(timeIntervalSince1970: 1_700_000_100),
            fileModifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
            primary: RateLimitWindow(usedPercent: 101.2, resetsAt: 1_900_001_000, windowMinutes: 300),
            secondary: RateLimitWindow(usedPercent: -2.6, resetsAt: 1_900_010_000, windowMinutes: 10_080)
        )

        let snapshot = QuotaSnapshot(
            record: record,
            sourceName: "测试数据",
            lastRefreshAttemptAt: Date(timeIntervalSince1970: 1_700_000_200)
        )

        XCTAssertEqual(snapshot.remainingPercent, 0)
        XCTAssertEqual(snapshot.weeklyRemainingPercent, 100)
    }

    private func makeRecord(timestamp: Date?) -> RateLimitRecord {
        RateLimitRecord(
            limitID: "codex",
            timestamp: timestamp,
            fileModifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
            primary: RateLimitWindow(usedPercent: 25, resetsAt: 1_900_001_000, windowMinutes: 300),
            secondary: RateLimitWindow(usedPercent: 40, resetsAt: 1_900_010_000, windowMinutes: 10_080)
        )
    }
}

final class QuotaSnapshotCacheTests: XCTestCase {
    func testLoadsLegacyLastUpdatedAsDataUpdatedAt() throws {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        seedSnapshotFields(in: defaults)
        defaults.set(1_700_000_100.0, forKey: "quota.lastUpdated")

        let snapshot = try XCTUnwrap(
            QuotaSnapshotCache(defaults: defaults).load(at: Date(timeIntervalSince1970: 1_700_000_200))
        )

        XCTAssertEqual(snapshot.dataUpdatedAt, Date(timeIntervalSince1970: 1_700_000_100))
        XCTAssertNil(snapshot.lastRefreshAttemptAt)
        XCTAssertEqual(snapshot.freshness, .stale)
    }

    func testNewDataUpdatedAtTakesPrecedenceOverLegacyValue() throws {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        seedSnapshotFields(in: defaults)
        defaults.set(1_700_000_100.0, forKey: "quota.lastUpdated")
        defaults.set(1_700_000_200.0, forKey: "quota.dataUpdatedAt")

        let snapshot = try XCTUnwrap(
            QuotaSnapshotCache(defaults: defaults).load(at: Date(timeIntervalSince1970: 1_700_000_300))
        )

        XCTAssertEqual(snapshot.dataUpdatedAt, Date(timeIntervalSince1970: 1_700_000_200))
    }

    func testRejectsCacheWithoutNewOrLegacyDataDate() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        seedSnapshotFields(in: defaults)

        XCTAssertNil(
            QuotaSnapshotCache(defaults: defaults).load(at: Date(timeIntervalSince1970: 1_700_000_300))
        )
    }

    func testSaveWritesDataTimeWithoutPersistingRefreshAttempt() throws {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let snapshot = QuotaSnapshot(
            record: makeRecord(),
            sourceName: "测试数据",
            lastRefreshAttemptAt: Date(timeIntervalSince1970: 1_700_000_300)
        )
        let cache = QuotaSnapshotCache(defaults: defaults)

        cache.save(snapshot)
        let loaded = try XCTUnwrap(cache.load(at: Date(timeIntervalSince1970: 1_700_000_400)))

        XCTAssertEqual(loaded.dataUpdatedAt, snapshot.dataUpdatedAt)
        XCTAssertNil(loaded.lastRefreshAttemptAt)
        XCTAssertNil(defaults.object(forKey: "quota.lastUpdated"))
        XCTAssertEqual(defaults.integer(forKey: "quota.cacheVersion"), 3)
        XCTAssertEqual(loaded.sourceName, "测试数据")
        XCTAssertEqual(loaded.lastSuccessfulRefreshAt, snapshot.lastSuccessfulRefreshAt)
        XCTAssertEqual(loaded.freshness, .fresh)
    }

    func testExpiredCacheIsRejectedWithoutDeletingStoredKeys() throws {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        seedSnapshotFields(in: defaults)
        defaults.set(1_700_000_250.0, forKey: "quota.resetDate")
        defaults.set(1_700_000_100.0, forKey: "quota.dataUpdatedAt")

        let before = try XCTUnwrap(defaults.persistentDomain(forName: suiteName))
        XCTAssertNil(QuotaSnapshotCache(defaults: defaults).load(at: Date(timeIntervalSince1970: 1_700_000_300)))
        let after = try XCTUnwrap(defaults.persistentDomain(forName: suiteName))

        XCTAssertEqual(before as NSDictionary, after as NSDictionary)
    }

    func testStaleAndExpiredSnapshotsDoNotOverwriteFreshCache() throws {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let cache = QuotaSnapshotCache(defaults: defaults)
        let fresh = QuotaSnapshot(
            record: makeRecord(),
            sourceName: "成功数据",
            lastRefreshAttemptAt: Date(timeIntervalSince1970: 1_700_000_300)
        )
        cache.save(fresh)

        cache.save(copy(fresh, remainingPercent: 5, freshness: .stale))
        cache.save(copy(fresh, remainingPercent: 1, freshness: .expired))

        let loaded = try XCTUnwrap(cache.load(at: Date(timeIntervalSince1970: 1_700_000_400)))
        XCTAssertEqual(loaded.remainingPercent, fresh.remainingPercent)
        XCTAssertEqual(loaded.sourceName, "成功数据")
    }

    func testRejectsUnknownAndCorruptVersion2Caches() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        seedSnapshotFields(in: defaults)
        defaults.set(1_700_000_100.0, forKey: "quota.dataUpdatedAt")
        defaults.set(99, forKey: "quota.cacheVersion")
        let cache = QuotaSnapshotCache(defaults: defaults)

        XCTAssertNil(cache.load(at: Date(timeIntervalSince1970: 1_700_000_300)))

        defaults.set(2, forKey: "quota.cacheVersion")
        XCTAssertNil(cache.load(at: Date(timeIntervalSince1970: 1_700_000_300)))
    }

    func testRejectsFarFutureAndOutOfRangeCacheValues() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        seedSnapshotFields(in: defaults)
        defaults.set(1_700_000_100.0, forKey: "quota.dataUpdatedAt")
        let cache = QuotaSnapshotCache(defaults: defaults)

        defaults.set(1_900_000_000.0, forKey: "quota.resetDate")
        XCTAssertNil(cache.load(at: Date(timeIntervalSince1970: 1_700_000_300)))

        defaults.set(1_700_018_000.0, forKey: "quota.resetDate")
        defaults.set(-1, forKey: "quota.remainingPercent")
        XCTAssertNil(cache.load(at: Date(timeIntervalSince1970: 1_700_000_300)))
    }

    private func makeDefaults() -> (UserDefaults, String) {
        let suiteName = "CodexMeterCoreTests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: suiteName)!, suiteName)
    }

    private func seedSnapshotFields(in defaults: UserDefaults) {
        defaults.set(75, forKey: "quota.remainingPercent")
        defaults.set(60, forKey: "quota.weeklyRemainingPercent")
        defaults.set(1_700_018_000.0, forKey: "quota.resetDate")
        defaults.set(1_700_600_000.0, forKey: "quota.weeklyResetDate")
    }

    private func makeRecord() -> RateLimitRecord {
        RateLimitRecord(
            limitID: "codex",
            timestamp: Date(timeIntervalSince1970: 1_700_000_100),
            fileModifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
            primary: RateLimitWindow(usedPercent: 25, resetsAt: 1_700_018_000, windowMinutes: 300),
            secondary: RateLimitWindow(usedPercent: 40, resetsAt: 1_700_600_000, windowMinutes: 10_080)
        )
    }

    private func copy(
        _ snapshot: QuotaSnapshot,
        remainingPercent: Int,
        freshness: SnapshotFreshness
    ) -> QuotaSnapshot {
        QuotaSnapshot(
            remainingPercent: remainingPercent,
            weeklyRemainingPercent: snapshot.weeklyRemainingPercent,
            resetDate: snapshot.resetDate,
            weeklyResetDate: snapshot.weeklyResetDate,
            dataUpdatedAt: snapshot.dataUpdatedAt,
            lastRefreshAttemptAt: snapshot.lastRefreshAttemptAt,
            lastSuccessfulRefreshAt: snapshot.lastSuccessfulRefreshAt,
            sourceName: snapshot.sourceName,
            freshness: freshness
        )
    }
}
