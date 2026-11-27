import Foundation
import XCTest
@testable import CodexMeterCore

final class RateLimitRecordValidatorTests: XCTestCase {
    private let validator = RateLimitRecordValidator()
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    func testAcceptsInclusiveUpperBoundAndFiniteOutOfRangeUsage() {
        let record = makeRecord(
            primaryUsed: -2.5,
            primaryReset: 1_700_018_600,
            secondaryUsed: 120,
            secondaryReset: 1_700_605_400
        )

        XCTAssertTrue(validator.isValid(record, now: now))
        let snapshot = QuotaSnapshot(record: record, sourceName: "边界", lastRefreshAttemptAt: now)
        XCTAssertEqual(snapshot.remainingPercent, 100)
        XCTAssertEqual(snapshot.weeklyRemainingPercent, 0)
    }

    func testAcceptsPrimaryWindowCrossingMidnight() throws {
        let formatter = ISO8601DateFormatter()
        let lateNight = try XCTUnwrap(formatter.date(from: "2026-07-12T23:30:00Z"))
        let record = makeRecord(
            primaryReset: lateNight.addingTimeInterval(2.5 * 60 * 60).timeIntervalSince1970,
            secondaryReset: lateNight.addingTimeInterval(6 * 24 * 60 * 60).timeIntervalSince1970
        )

        XCTAssertTrue(validator.isValid(record, now: lateNight))
    }

    func testRejectsInvalidIdentityWindowsAndNonFiniteUsage() {
        XCTAssertFalse(validator.isValid(makeRecord(limitID: "codex_model"), now: now))
        XCTAssertFalse(validator.isValid(makeRecord(primaryWindow: 299), now: now))
        XCTAssertFalse(validator.isValid(makeRecord(secondaryWindow: 10_079), now: now))
        XCTAssertFalse(validator.isValid(makeRecord(primaryUsed: .nan), now: now))
        XCTAssertFalse(validator.isValid(makeRecord(secondaryUsed: .infinity), now: now))
    }

    func testRejectsExpiredNegativeFarFutureAndUnitErrors() {
        XCTAssertFalse(validator.isValid(makeRecord(primaryReset: now.timeIntervalSince1970), now: now))
        XCTAssertFalse(validator.isValid(makeRecord(primaryReset: -1), now: now))
        XCTAssertFalse(validator.isValid(makeRecord(primaryReset: 1_900_000_000), now: now))
        XCTAssertFalse(validator.isValid(makeRecord(primaryReset: 1_700_018_601), now: now))
        XCTAssertFalse(validator.isValid(makeRecord(primaryReset: 1_700_018_600_000), now: now))
        XCTAssertFalse(validator.isValid(makeRecord(primaryReset: 1_700_000), now: now))
        XCTAssertFalse(validator.isValid(makeRecord(secondaryReset: 1_700_605_401), now: now))
    }

    private func makeRecord(
        limitID: String = "codex",
        primaryUsed: Double = 20,
        primaryReset: Double = 1_700_010_000,
        primaryWindow: Int = 300,
        secondaryUsed: Double = 30,
        secondaryReset: Double = 1_700_500_000,
        secondaryWindow: Int = 10_080
    ) -> RateLimitRecord {
        RateLimitRecord(
            limitID: limitID,
            timestamp: now,
            fileModifiedAt: now,
            primary: RateLimitWindow(
                usedPercent: primaryUsed,
                resetsAt: primaryReset,
                windowMinutes: primaryWindow
            ),
            secondary: RateLimitWindow(
                usedPercent: secondaryUsed,
                resetsAt: secondaryReset,
                windowMinutes: secondaryWindow
            )
        )
    }
}
