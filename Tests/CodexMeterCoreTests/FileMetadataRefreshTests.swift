import Foundation
import XCTest
@testable import CodexMeterCore

final class FileMetadataRefreshTests: XCTestCase {
    func testReusedURLReadsNewSizeAfterFileReplacement() throws {
        try withFile { url in
            try Data("old".utf8).write(to: url)
            _ = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let provider = FileSystemMetadataProvider()
            XCTAssertEqual(provider.signature(for: url)?.size, 3)
            try Data("new contents".utf8).write(to: url, options: .atomic)
            XCTAssertEqual(provider.signature(for: url)?.size, 12)
        }
    }

    func testSameSizeRewriteSeesNewModificationDate() throws {
        try withFile { url in
            try Data("old".utf8).write(to: url)
            let before = Date(timeIntervalSince1970: 1_700_000_000)
            let after = before.addingTimeInterval(60)
            try FileManager.default.setAttributes([.modificationDate: before], ofItemAtPath: url.path)
            let provider = FileSystemMetadataProvider()
            let first = try XCTUnwrap(provider.signature(for: url))
            try Data("new".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: after], ofItemAtPath: url.path)
            let second = try XCTUnwrap(provider.signature(for: url))
            XCTAssertEqual(first.size, second.size)
            XCTAssertEqual(second.modifiedAt, after)
            XCTAssertNotEqual(first, second)
        }
    }

    func testAppendUpdatesQuotaWithoutRestartingReaderOrChangingURL() throws {
        try withFile { url in
            func line(used: Int, timestamp: String) throws -> Data {
                let object: [String: Any] = ["timestamp": timestamp, "payload": ["rate_limits": ["limit_id": "codex",
                    "plan_type": "prolite", "primary": ["used_percent": used, "window_minutes": 10080, "resets_at": 1900000000],
                    "secondary": NSNull()]]]
                var data = try JSONSerialization.data(withJSONObject: object)
                data.append(0x0A)
                return data
            }
            try line(used: 36, timestamp: "2026-01-01T00:00:00Z").write(to: url)
            _ = try url.resourceValues(forKeys: [.fileSizeKey])
            let reader = SessionLogRecordReader()
            let metadata = FileSystemMetadataProvider()
            let first = SessionLogSource(url: url, signature: try XCTUnwrap(metadata.signature(for: url)))
            XCTAssertEqual(reader.records(for: first).first?.weekly?.usedPercent, 36)
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            try handle.write(contentsOf: line(used: 50, timestamp: "2026-01-02T00:00:00Z"))
            try handle.close()
            let next = SessionLogSource(url: url, signature: try XCTUnwrap(metadata.signature(for: url)))
            XCTAssertEqual(reader.records(for: next).first?.weekly?.usedPercent, 50)
            XCTAssertEqual(reader.metrics.jsonlReadCount, 2)
            _ = reader.records(for: next)
            XCTAssertEqual(reader.metrics.jsonlReadCount, 2)
            XCTAssertEqual(reader.metrics.cacheHitCount, 1)
        }
    }

    private func withFile(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("CodexMeterMetadataTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir.appendingPathComponent("fixture.jsonl"))
    }
}
