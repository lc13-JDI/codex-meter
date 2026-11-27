import XCTest
@testable import CodexMeterCore

final class QuotaVisualLevelTests: XCTestCase {
    func testLowBoundaryAndDefensiveNegativeValue() {
        XCTAssertEqual(QuotaVisualLevel(remainingPercent: -1), .low)
        XCTAssertEqual(QuotaVisualLevel(remainingPercent: 0), .low)
        XCTAssertEqual(QuotaVisualLevel(remainingPercent: 20), .low)
    }

    func testMediumBoundaries() {
        XCTAssertEqual(QuotaVisualLevel(remainingPercent: 21), .medium)
        XCTAssertEqual(QuotaVisualLevel(remainingPercent: 45), .medium)
    }

    func testHighBoundaryAndDefensiveOverflowValue() {
        XCTAssertEqual(QuotaVisualLevel(remainingPercent: 46), .high)
        XCTAssertEqual(QuotaVisualLevel(remainingPercent: 100), .high)
        XCTAssertEqual(QuotaVisualLevel(remainingPercent: 101), .high)
    }
}
