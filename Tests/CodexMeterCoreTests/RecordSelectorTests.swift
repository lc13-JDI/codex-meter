import Foundation
import XCTest
@testable import CodexMeterCore

final class RecordSelectorTests: XCTestCase {
    private let selector = RecordSelector()
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    func testNewestObservationCanCorrectHighUsageWithinCurrentWindow() throws {
        let reset = 1_700_001_000.0
        let records = [
            makeRecord(usedPercent: 20, resetAt: reset, timestamp: 1_700_000_200),
            makeRecord(usedPercent: 70, resetAt: reset, timestamp: 1_700_000_100)
        ]

        let selected = try XCTUnwrap(selector.bestCurrentRecord(from: records, now: now))

        XCTAssertEqual(selected.primary?.usedPercent, 20)
    }

    func testUsesNewestRecordToBreakUsedPercentTie() throws {
        let reset = 1_700_001_000.0
        let records = [
            makeRecord(usedPercent: 70, resetAt: reset, timestamp: 1_700_000_100),
            makeRecord(usedPercent: 70, resetAt: reset, timestamp: 1_700_000_200)
        ]

        let selected = try XCTUnwrap(selector.bestCurrentRecord(from: records, now: now))

        XCTAssertEqual(selected.sortDate, Date(timeIntervalSince1970: 1_700_000_200))
    }

    func testNewerWindowIsNotOverriddenByOlderHighUsageWindow() throws {
        let records = [
            makeRecord(usedPercent: 95, resetAt: 1_700_001_000, timestamp: 1_700_000_200),
            makeRecord(usedPercent: 10, resetAt: 1_700_002_000, timestamp: 1_700_000_300)
        ]

        let selected = try XCTUnwrap(selector.bestCurrentRecord(from: records, now: now))

        XCTAssertEqual(selected.primary?.resetsAt, 1_700_002_000)
        XCTAssertEqual(selected.primary?.usedPercent, 10)
    }

    func testRejectsRecordsWithExpiredPrimaryOrSecondaryWindow() {
        let records = [
            makeRecord(usedPercent: 30, resetAt: 1_699_999_999, timestamp: 1_699_999_900),
            makeRecord(
                usedPercent: 40,
                resetAt: 1_700_001_000,
                secondaryResetAt: 1_699_999_999,
                timestamp: 1_700_000_100
            )
        ]

        XCTAssertNil(selector.bestCurrentRecord(from: records, now: now))
    }

    func testInvalidNewestRecordDoesNotHideOlderValidRecord() throws {
        let valid = makeRecord(
            usedPercent: 55,
            resetAt: 1_700_010_000,
            timestamp: 1_700_000_100
        )
        let invalidFuture = makeRecord(
            usedPercent: 1,
            resetAt: 1_900_000_000,
            timestamp: 1_700_000_200
        )

        let selected = try XCTUnwrap(
            selector.bestCurrentRecord(from: [invalidFuture, valid], now: now)
        )

        XCTAssertEqual(selected.primary?.usedPercent, 55)
        XCTAssertEqual(selected.primary?.resetsAt, 1_700_010_000)
    }

    private func makeRecord(
        usedPercent: Double,
        resetAt: Double,
        secondaryResetAt: Double = 1_700_010_000,
        timestamp: TimeInterval
    ) -> RateLimitRecord {
        RateLimitRecord(
            limitID: "codex",
            timestamp: Date(timeIntervalSince1970: timestamp),
            fileModifiedAt: Date(timeIntervalSince1970: timestamp - 10),
            primary: RateLimitWindow(
                usedPercent: usedPercent,
                resetsAt: resetAt,
                windowMinutes: 300
            ),
            secondary: RateLimitWindow(
                usedPercent: 25,
                resetsAt: secondaryResetAt,
                windowMinutes: 10_080
            )
        )
    }
}
