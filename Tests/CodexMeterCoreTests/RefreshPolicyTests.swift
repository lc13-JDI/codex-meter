import Foundation
import XCTest
@testable import CodexMeterCore

final class RefreshPolicyTests: XCTestCase {
    func testMissingLegacyAndInvalidQueryIntervalsUseFiveMinutes() throws {
        let suite = "QueryIntervalTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(QueryInterval.load(from: defaults), .fiveMinutes)
        defaults.set(1, forKey: "voiceBroadcast.intervalMinutes")
        XCTAssertEqual(QueryInterval.load(from: defaults), .fiveMinutes)
        for invalid in [0, 2, 10.5, true, "1", "unknown"] as [Any] {
            defaults.set(invalid, forKey: "quota.queryIntervalMinutes")
            XCTAssertEqual(QueryInterval.load(from: defaults), .fiveMinutes, "Stored value: \(invalid)")
        }
    }

    func testAllQueryIntervalsSurviveReload() throws {
        let suite = "QueryIntervalTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        for interval in QueryInterval.allCases {
            interval.save(to: defaults)
            let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
            XCTAssertEqual(QueryInterval.load(from: reopened), interval)
        }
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
}

final class RefreshRequestGateTests: XCTestCase {
    func testRunningRequestCoalescesEveryTrigger() {
        var gate = RefreshRequestGate()
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        XCTAssertTrue(gate.request(.manual, at: now))
        XCTAssertFalse(gate.request(.scheduled, at: now))
        XCTAssertFalse(gate.request(.manual, at: now))
        XCTAssertFalse(gate.request(.wake, at: now))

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
