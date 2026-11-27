import Foundation

public struct SQLiteQuotaParser: Sendable {
    public init() {}

    public func records(from output: String, sourceModifiedAt: Date?) -> [RateLimitRecord] {
        output.split(whereSeparator: \Character.isNewline).compactMap {
            record(from: String($0), sourceModifiedAt: sourceModifiedAt)
        }
    }

    private func record(from line: String, sourceModifiedAt: Date?) -> RateLimitRecord? {
        let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let body = String(parts[1])
        let primary = Self.window("primary", in: body)
        let secondary = Self.window("secondary", in: body)
        guard !Self.hasMalformedWindow("primary", in: body, parsed: primary),
              !Self.hasMalformedWindow("secondary", in: body, parsed: secondary) else { return nil }

        let timestamp = TimeInterval(parts[0]).flatMap {
            $0.isFinite ? Date(timeIntervalSince1970: $0) : nil
        }
        guard let fallbackDate = sourceModifiedAt ?? timestamp else {
            return nil
        }

        let record = RateLimitRecord(
            limitID: "codex", timestamp: timestamp, fileModifiedAt: fallbackDate,
            primary: primary, secondary: secondary
        )
        return record.hasSupportedLayout ? record : nil
    }

    private static func window(_ slot: String, in text: String) -> RateLimitWindow? {
        guard let used = headerDouble("x-codex-\(slot)-used-percent", in: text),
              let reset = headerDouble("x-codex-\(slot)-reset-at", in: text),
              let minutes = headerInt("x-codex-\(slot)-window-minutes", in: text) else { return nil }
        return RateLimitWindow(usedPercent: used, resetsAt: reset, windowMinutes: minutes)
    }

    private static func hasMalformedWindow(_ slot: String, in text: String, parsed: RateLimitWindow?) -> Bool {
        let present = ["used-percent", "reset-at", "window-minutes"].contains {
            text.contains("\"x-codex-\(slot)-\($0)\"")
        }
        return present && parsed == nil
    }

    private static func headerDouble(_ name: String, in text: String) -> Double? {
        headerValue(name, in: text)
            .flatMap(Double.init)
            .flatMap { $0.isFinite ? $0 : nil }
    }

    private static func headerInt(_ name: String, in text: String) -> Int? {
        guard let number = headerDouble(name, in: text),
              number.rounded(.towardZero) == number,
              number >= Double(Int.min),
              number < Double(Int.max) else {
            return nil
        }
        return Int(number)
    }

    private static func headerValue(_ name: String, in text: String) -> String? {
        let marker = "\"\(name)\""
        guard let markerRange = text.range(of: marker) else { return nil }
        var cursor = markerRange.upperBound

        skipWhitespace(in: text, cursor: &cursor)
        guard cursor < text.endIndex, text[cursor] == ":" else { return nil }
        cursor = text.index(after: cursor)
        skipWhitespace(in: text, cursor: &cursor)
        guard cursor < text.endIndex else { return nil }

        if text[cursor] == "\"" {
            let valueStart = text.index(after: cursor)
            guard let valueEnd = text[valueStart...].firstIndex(of: "\"") else { return nil }
            return String(text[valueStart..<valueEnd])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let valueStart = cursor
        while cursor < text.endIndex,
              !text[cursor].isWhitespace,
              text[cursor] != ",",
              text[cursor] != "}" {
            cursor = text.index(after: cursor)
        }
        guard cursor > valueStart else { return nil }
        return String(text[valueStart..<cursor])
    }

    private static func skipWhitespace(in text: String, cursor: inout String.Index) {
        while cursor < text.endIndex, text[cursor].isWhitespace {
            cursor = text.index(after: cursor)
        }
    }
}
