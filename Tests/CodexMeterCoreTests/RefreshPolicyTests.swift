import Foundation
import XCTest
@testable import CodexMeterCore

final class RefreshPolicyTests: XCTestCase {
    private let policy = RefreshPolicy()
    private let now = Date(timeIntervalSince1970: 1_700_001_000)

    func testEveryAutomaticCheckUsesFiveMinutesRegardlessOfActivityOrFailure() {
        for snapshot in [makeSnapshot(dataUpdatedAt: now),
                         copy(makeSnapshot(dataUpdatedAt: now.addingTimeInterval(-10_000)), freshness: .stale),
                         QuotaSnapshot.unavailable()] {
            for failures in 0...6 {
                for changed in [false, true] {
                    XCTAssertEqual(policy.nextInterval(snapshot: snapshot, quotaChanged: changed,
                                                       consecutiveFailures: failures, now: now), 300)
                }
            }
        }
    }

    func testVoiceReusesRecentFreshSnapshotOnly() {
        let recent = makeSnapshot(
            dataUpdatedAt: now.addingTimeInterval(-1_000),
            lastRefreshAttemptAt: now.addingTimeInterval(-300)
        )
        let old = makeSnapshot(
            dataUpdatedAt: now.addingTimeInterval(-1_000),
            lastRefreshAttemptAt: now.addingTimeInterval(-301)
        )
        let stale = copy(recent, freshness: .stale)

        XCTAssertFalse(policy.shouldRefreshForVoice(snapshot: recent, now: now))
        XCTAssertTrue(policy.shouldRefreshForVoice(snapshot: old, now: now))
        XCTAssertTrue(policy.shouldRefreshForVoice(snapshot: stale, now: now))
        XCTAssertTrue(policy.shouldRefreshForVoice(snapshot: .unavailable(), now: now))
    }

    func testMetricsReportContentAccessIndependentlyFromCacheHits() {
        XCTAssertFalse(SourceAccessMetrics(cacheHitCount: 2, jsonlReadCount: 0, sqliteQueryCount: 0).accessedContent)
        XCTAssertTrue(SourceAccessMetrics(cacheHitCount: 0, jsonlReadCount: 1, sqliteQueryCount: 0).accessedContent)
        XCTAssertTrue(SourceAccessMetrics(cacheHitCount: 0, jsonlReadCount: 0, sqliteQueryCount: 1).accessedContent)
    }

    func testRefreshResultMetricsCanBeCombinedAcrossFallbackProviders() {
        let sqlite = SourceAccessMetrics(
            cacheHitCount: 0,
            cacheMissCount: 1,
            jsonlReadCount: 0,
            sqliteQueryCount: 1
        )
        let jsonl = SourceAccessMetrics(
            cacheHitCount: 2,
            cacheMissCount: 1,
            jsonlEnumeratedFileCount: 3,
            jsonlReadCount: 1,
            jsonlReadByteCount: 512,
            sqliteQueryCount: 0
        )

        let combined = sqlite.adding(jsonl)

        XCTAssertEqual(combined.cacheHitCount, 2)
        XCTAssertEqual(combined.cacheMissCount, 2)
        XCTAssertEqual(combined.jsonlEnumeratedFileCount, 3)
        XCTAssertEqual(combined.jsonlReadCount, 1)
        XCTAssertEqual(combined.jsonlReadByteCount, 512)
        XCTAssertEqual(combined.sqliteQueryCount, 1)
    }

    private func makeSnapshot(
        dataUpdatedAt: Date,
        lastRefreshAttemptAt: Date? = nil
    ) -> QuotaSnapshot {
        QuotaSnapshot(
            remainingPercent: 75,
            weeklyRemainingPercent: 60,
            resetDate: now.addingTimeInterval(10_000),
            weeklyResetDate: now.addingTimeInterval(20_000),
            dataUpdatedAt: dataUpdatedAt,
            lastRefreshAttemptAt: lastRefreshAttemptAt ?? now,
            lastSuccessfulRefreshAt: lastRefreshAttemptAt ?? now,
            sourceName: "测试来源",
            freshness: .fresh
        )
    }

    private func copy(_ snapshot: QuotaSnapshot, freshness: SnapshotFreshness) -> QuotaSnapshot {
        QuotaSnapshot(
            remainingPercent: snapshot.remainingPercent,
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

final class RefreshRequestGateTests: XCTestCase {
    func testRunningRequestCoalescesEveryTrigger() {
        var gate = RefreshRequestGate()
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        XCTAssertTrue(gate.request(.manual, at: now))
        XCTAssertFalse(gate.request(.scheduled, at: now))
        XCTAssertFalse(gate.request(.manual, at: now))
        XCTAssertFalse(gate.request(.wake, at: now))
        XCTAssertFalse(gate.request(.voice, at: now))

        gate.finish()
        XCTAssertTrue(gate.request(.manual, at: now.addingTimeInterval(1)))
    }

    func testWakeRequestsAreDebouncedForFiveSeconds() {
        var gate = RefreshRequestGate()
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        XCTAssertTrue(gate.request(.wake, at: now))
        gate.finish()
        XCTAssertFalse(gate.request(.wake, at: now.addingTimeInterval(4.999)))
        XCTAssertTrue(gate.request(.wake, at: now.addingTimeInterval(5)))
    }

    func testWakeCoalescedIntoRunningTaskStillStartsDebounceWindow() {
        var gate = RefreshRequestGate()
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        XCTAssertTrue(gate.request(.scheduled, at: now))
        XCTAssertFalse(gate.request(.wake, at: now.addingTimeInterval(1)))
        gate.finish()
        XCTAssertFalse(gate.request(.wake, at: now.addingTimeInterval(2)))
        XCTAssertTrue(gate.request(.wake, at: now.addingTimeInterval(6)))
    }
}
