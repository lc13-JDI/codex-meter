import Foundation
import XCTest
@testable import CodexMeterCore

final class FileTailReaderTests: XCTestCase {
    func testNonzeroOffsetDropsTruncatedFirstLine() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexMeterTailTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("session.jsonl")
        let firstLine = "this-line-must-be-discarded"
        let secondLine = "{\"complete\":true}"
        let text = "\(firstLine)\n\(secondLine)\n"
        try Data(text.utf8).write(to: fileURL)
        let maxBytes = UInt64(text.utf8.count - 5)

        let tail = try XCTUnwrap(FileTailReader().readTailText(from: fileURL, maxBytes: maxBytes))

        XCTAssertEqual(tail, "\(secondLine)\n")
        XCTAssertFalse(tail.contains(firstLine))
    }

    func testFullFileReadKeepsFirstCompleteLine() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexMeterTailTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("session.jsonl")
        let text = "first\nsecond\n"
        try Data(text.utf8).write(to: fileURL)

        XCTAssertEqual(FileTailReader().readTailText(from: fileURL, maxBytes: 1024), text)
    }
}
