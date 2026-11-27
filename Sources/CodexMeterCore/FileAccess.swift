import Foundation

public protocol FileMetadataProviding: Sendable {
    func fileExists(at url: URL) -> Bool
    func signature(for url: URL) -> FileSignature?
}

public struct FileSystemMetadataProvider: FileMetadataProviding {
    public init() {}

    public func fileExists(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    public func signature(for url: URL) -> FileSignature? {
        // URL.resourceValues caches metadata on reused URL instances. Read stat
        // attributes afresh so appended/replaced logs invalidate parsed records.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber,
              let modifiedAt = attributes[.modificationDate] as? Date else { return nil }
        return FileSignature(size: size.uint64Value, modifiedAt: modifiedAt)
    }
}

public protocol FileTailReading: Sendable {
    func readTailText(from url: URL, maxBytes: UInt64) -> String?
}

public struct FileTailReader: FileTailReading {
    public init() {}

    public func readTailText(from url: URL, maxBytes: UInt64 = 4 * 1024 * 1024) -> String? {
        guard maxBytes > 0, let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }

        do {
            let fileSize = try handle.seekToEnd()
            let offset = fileSize > maxBytes ? fileSize - maxBytes : 0
            try handle.seek(toOffset: offset)
            guard var data = try handle.readToEnd() else { return nil }

            if offset > 0 {
                guard let newline = data.firstIndex(of: 0x0A) else { return "" }
                data = Data(data[data.index(after: newline)...])
            }
            return String(decoding: data, as: UTF8.self)
        } catch {
            return nil
        }
    }
}

public protocol SQLiteQueryRunning: Sendable {
    func query(databaseURL: URL, sql: String) -> String?
}

public struct SQLiteProcessQueryRunner: SQLiteQueryRunning {
    public init() {}

    public func query(databaseURL: URL, sql: String) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = ["-readonly", databaseURL.path, sql]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
