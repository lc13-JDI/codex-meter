import Foundation
import XCTest
@testable import CodexMeterCore

final class SQLiteQuotaParserTests: XCTestCase {
    private let parser = SQLiteQuotaParser()
    private let sourceModifiedAt = Date(timeIntervalSince1970: 1_700_000_100)

    func testUsesSQLiteTimestampAsDataTime() throws {
        let record = try XCTUnwrap(
            parser.records(from: "1700000200\t\(headerBody)", sourceModifiedAt: sourceModifiedAt).first
        )

        XCTAssertEqual(record.timestamp, Date(timeIntervalSince1970: 1_700_000_200))
        XCTAssertEqual(record.dataUpdatedAt, Date(timeIntervalSince1970: 1_700_000_200))
    }

    func testInvalidSQLiteTimestampFallsBackToSourceModificationDate() throws {
        let record = try XCTUnwrap(
            parser.records(from: "invalid\t\(headerBody)", sourceModifiedAt: sourceModifiedAt).first
        )

        XCTAssertNil(record.timestamp)
        XCTAssertEqual(record.dataUpdatedAt, sourceModifiedAt)
    }

    func testRejectsInvalidTimestampWithoutSourceModificationDate() {
        XCTAssertTrue(parser.records(from: "invalid\t\(headerBody)", sourceModifiedAt: nil).isEmpty)
    }

    func testParsesNumericTypesAndSkipsCorruptBatchRows() {
        let numericBody = """
        {  "x-codex-primary-used-percent" : 12, "x-codex-secondary-used-percent": 34.5, "x-codex-primary-reset-at": 1900001000, "x-codex-secondary-reset-at": 1900010000.0, "x-codex-primary-window-minutes": 300.0, "x-codex-secondary-window-minutes": 10080 }
        """
        let missingFieldBody = """
        {"x-codex-primary-used-percent": 12}
        """
        let output = [
            "malformed row",
            "1700000200\t{not-json}",
            "1700000201\t\(missingFieldBody)",
            "1700000202\t\(numericBody)",
            "1700000203\t\(headerBody)"
        ].joined(separator: "\n")

        let records = parser.records(from: output, sourceModifiedAt: sourceModifiedAt)

        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records[0].primary?.usedPercent, 12)
        XCTAssertEqual(records[0].secondary?.usedPercent, 34.5)
        XCTAssertTrue(records.allSatisfy { $0.limitID == "codex" })
    }

    func testParsesHeadersEmbeddedInRealHTTPClientDebugText() throws {
        let body = """
        response complete: headers={"content-type": "application/json", "x-codex-primary-used-percent": "47", "x-codex-secondary-used-percent": 38.5, "x-codex-primary-window-minutes": 300, "x-codex-secondary-window-minutes": "10080", "x-codex-primary-reset-at": 1783843057, "x-codex-secondary-reset-at": "1784363762"}, status=200
        """

        let record = try XCTUnwrap(
            parser.records(from: "1783828689\t\(body)", sourceModifiedAt: sourceModifiedAt).first
        )

        XCTAssertEqual(record.primary?.usedPercent, 47)
        XCTAssertEqual(record.secondary?.usedPercent, 38.5)
        XCTAssertEqual(record.primary?.windowMinutes, 300)
        XCTAssertEqual(record.secondary?.windowMinutes, 10_080)
    }

    func testRejectsNonFinitePercentAndFractionalWindow() {
        let nonFinite = headerBody.replacingOccurrences(of: "\"12.5\"", with: "\"NaN\"")
        let fractionalWindow = headerBody.replacingOccurrences(of: "\"300\"", with: "300.5")
        let output = "1700000200\t\(nonFinite)\n1700000201\t\(fractionalWindow)"

        XCTAssertTrue(parser.records(from: output, sourceModifiedAt: sourceModifiedAt).isEmpty)
    }

    private var headerBody: String {
        """
        {"x-codex-primary-used-percent": "12.5", "x-codex-secondary-used-percent": "34", "x-codex-primary-reset-at": "1900001000", "x-codex-secondary-reset-at": "1900010000", "x-codex-primary-window-minutes": "300", "x-codex-secondary-window-minutes": "10080"}
        """
    }
}

final class SQLiteQuotaQueryTests: XCTestCase {
    func testQueryTargetsOnlyHTTPClientLogsWithoutMatchingItsOwnText() {
        let query = SQLiteQuotaQuery.recentAggregateHeaders

        XCTAssertTrue(query.contains("codex_http_client::default_client"))
        XCTAssertTrue(query.contains("codex_client::default_client"))
        XCTAssertTrue(query.contains("limit 100"))
        XCTAssertFalse(query.contains("x-codex-primary-used-percent"))
        XCTAssertFalse(query.localizedCaseInsensitiveContains("like"))
    }
}
