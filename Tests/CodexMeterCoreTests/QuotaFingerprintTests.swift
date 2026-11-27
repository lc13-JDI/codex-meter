import Foundation
import XCTest
@testable import CodexMeterCore

final class QuotaFingerprintTests: XCTestCase {
    func testEquivalentRecordsProduceEquivalentFingerprint() throws {
        let first = try XCTUnwrap(QuotaFingerprint(record: makeRecord(), source: .sqlite))
        let second = try XCTUnwrap(QuotaFingerprint(record: makeRecord(), source: .sqlite))

        XCTAssertEqual(first, second)
    }

    func testEveryStructuredFieldParticipatesInEquality() throws {
        let baseline = try XCTUnwrap(QuotaFingerprint(record: makeRecord(), source: .sqlite))
        let variants = [
            QuotaFingerprint(record: makeRecord(timestamp: 1_700_000_001), source: .sqlite),
            QuotaFingerprint(record: makeRecord(primaryUsed: 26), source: .sqlite),
            QuotaFingerprint(record: makeRecord(primaryReset: 1_700_018_001), source: .sqlite),
            QuotaFingerprint(record: makeRecord(primaryWindow: 301), source: .sqlite),
            QuotaFingerprint(record: makeRecord(secondaryUsed: 41), source: .sqlite),
            QuotaFingerprint(record: makeRecord(secondaryReset: 1_700_600_001), source: .sqlite),
            QuotaFingerprint(record: makeRecord(secondaryWindow: 10_081), source: .sqlite),
            QuotaFingerprint(record: makeRecord(), source: .jsonl)
        ]

        for variant in variants {
            XCTAssertNotEqual(baseline, try XCTUnwrap(variant))
        }
    }

    func testMissingWindowLengthCannotProduceFingerprint() {
        XCTAssertNil(QuotaFingerprint(record: makeRecord(primaryWindow: nil), source: .sqlite))
        XCTAssertNil(QuotaFingerprint(record: makeRecord(secondaryWindow: nil), source: .jsonl))
    }

    private func makeRecord(
        timestamp: TimeInterval = 1_700_000_000,
        primaryUsed: Double = 25,
        primaryReset: Double = 1_700_018_000,
        primaryWindow: Int? = 300,
        secondaryUsed: Double = 40,
        secondaryReset: Double = 1_700_600_000,
        secondaryWindow: Int? = 10_080
    ) -> RateLimitRecord {
        RateLimitRecord(
            limitID: "codex",
            timestamp: Date(timeIntervalSince1970: timestamp),
            fileModifiedAt: Date(timeIntervalSince1970: timestamp - 1),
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
