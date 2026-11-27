import Foundation
import XCTest
@testable import CodexMeterCore

final class SessionLogParserTests: XCTestCase {
    private let parser = SessionLogParser()
    private let fileModifiedAt = Date(timeIntervalSince1970: 1_700_000_000)

    func testParsesAggregateCodexLimitsAndNumericRepresentations() throws {
        let text = try [
            makeLine(primaryUsed: 12, timestamp: "2025-01-01T10:00:00Z"),
            makeLine(primaryUsed: 34.5, timestamp: "2025-01-01T10:01:00.123Z"),
            makeLine(primaryUsed: "56.25", timestamp: "2025-01-01T10:02:00Z")
        ].joined(separator: "\n")

        let records = parser.records(in: text, fileModifiedAt: fileModifiedAt)

        XCTAssertEqual(records.count, 3)
        XCTAssertEqual(records.compactMap { $0.primary?.usedPercent }.sorted(), [12, 34.5, 56.25])
        XCTAssertTrue(records.allSatisfy { $0.primary?.windowMinutes == 300 })
        XCTAssertTrue(records.allSatisfy { $0.secondary?.windowMinutes == 10_080 })
        XCTAssertTrue(records.allSatisfy { $0.timestamp != nil })
        let timestamps = records.compactMap(\.timestamp).map(\.timeIntervalSince1970).sorted()
        XCTAssertEqual(timestamps.count, 3)
        XCTAssertEqual(timestamps[0], 1_735_725_600, accuracy: 0.001)
        XCTAssertEqual(timestamps[1], 1_735_725_660.123, accuracy: 0.001)
        XCTAssertEqual(timestamps[2], 1_735_725_720, accuracy: 0.001)
    }

    func testRejectsModelSpecificMissingAndMalformedLimits() throws {
        let text = try [
            makeLine(limitID: "codex_bengalfox"),
            makeLine(limitID: nil),
            makeLine(primaryWindowMinutes: 299),
            makeLine(secondaryWindowMinutes: 10_079),
            makeLine(primaryResetsAt: nil),
            "{malformed-json"
        ].joined(separator: "\n")

        XCTAssertTrue(parser.records(in: text, fileModifiedAt: fileModifiedAt).isEmpty)
    }

    func testUsesFileModificationDateWhenTimestampIsMissing() throws {
        let text = try makeLine(timestamp: nil)

        let record = try XCTUnwrap(parser.records(in: text, fileModifiedAt: fileModifiedAt).first)

        XCTAssertNil(record.timestamp)
        XCTAssertEqual(record.sortDate, fileModifiedAt)
    }

    func testUsesFileModificationDateWhenTimestampIsInvalid() throws {
        let text = try makeLine(timestamp: "not-a-timestamp")

        let record = try XCTUnwrap(parser.records(in: text, fileModifiedAt: fileModifiedAt).first)

        XCTAssertNil(record.timestamp)
        XCTAssertEqual(record.dataUpdatedAt, fileModifiedAt)
    }

    private func makeLine(
        limitID: String? = "codex",
        primaryUsed: Any = 12,
        primaryWindowMinutes: Any? = 300,
        secondaryWindowMinutes: Any? = 10_080,
        primaryResetsAt: Any? = 1_900_001_000,
        timestamp: String? = "2025-01-01T10:00:00Z"
    ) throws -> String {
        var primary: [String: Any] = ["used_percent": primaryUsed]
        if let primaryWindowMinutes {
            primary["window_minutes"] = primaryWindowMinutes
        }
        if let primaryResetsAt {
            primary["resets_at"] = primaryResetsAt
        }

        var secondary: [String: Any] = [
            "used_percent": 23,
            "resets_at": 1_900_010_000
        ]
        if let secondaryWindowMinutes {
            secondary["window_minutes"] = secondaryWindowMinutes
        }

        var rateLimits: [String: Any] = [
            "primary": primary,
            "secondary": secondary
        ]
        if let limitID {
            rateLimits["limit_id"] = limitID
        }

        var object: [String: Any] = [
            "payload": ["rate_limits": rateLimits]
        ]
        if let timestamp {
            object["timestamp"] = timestamp
        }

        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }
}
