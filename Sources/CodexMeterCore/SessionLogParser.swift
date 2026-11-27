import Foundation
import CoreFoundation

public struct SessionLogParser: Sendable {
    public init() {}

    public func records(
        in text: String,
        fileModifiedAt: Date,
        maxRecords: Int = 40
    ) -> [RateLimitRecord] {
        guard maxRecords > 0 else { return [] }

        var records: [RateLimitRecord] = []
        for line in text.split(separator: "\n").reversed() {
            guard line.contains("\"rate_limits\"") else { continue }
            guard let data = String(line).data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let payload = object["payload"] as? [String: Any],
                  let rateLimits = payload["rate_limits"] as? [String: Any],
                  let limitID = rateLimits["limit_id"] as? String,
                  limitID == "codex" else {
                continue
            }

            let primary = parseWindow(rateLimits["primary"])
            let secondary = parseWindow(rateLimits["secondary"])
            // Missing/null means absent; a present but malformed window invalidates the record.
            guard !isMalformed(rateLimits["primary"], parsed: primary),
                  !isMalformed(rateLimits["secondary"], parsed: secondary) else { continue }
            let record = RateLimitRecord(
                limitID: limitID,
                timestamp: parseDate(object["timestamp"] as? String),
                fileModifiedAt: fileModifiedAt,
                primary: primary,
                secondary: secondary,
                planType: rateLimits["plan_type"] as? String
            )
            guard record.hasSupportedLayout else { continue }
            records.append(record)
            if records.count >= maxRecords {
                break
            }
        }

        return records
    }

    private func isMalformed(_ value: Any?, parsed: RateLimitWindow?) -> Bool {
        value != nil && !(value is NSNull) && parsed == nil
    }

    private func parseWindow(_ value: Any?) -> RateLimitWindow? {
        guard let dictionary = value as? [String: Any],
              let usedPercent = Self.double(dictionary["used_percent"]),
              let resetsAt = Self.double(dictionary["resets_at"]),
              usedPercent.isFinite, resetsAt.isFinite else {
            return nil
        }
        return RateLimitWindow(
            usedPercent: usedPercent,
            resetsAt: resetsAt,
            windowMinutes: Self.int(dictionary["window_minutes"])
        )
    }

    private func parseDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractionalFormatter.date(from: value) {
            return date
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    private static func double(_ value: Any?) -> Double? {
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            return number.doubleValue
        }
        if let string = value as? String {
            return Double(string.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func int(_ value: Any?) -> Int? {
        guard let number = double(value),
              number.isFinite,
              number.rounded(.towardZero) == number,
              number >= Double(Int.min),
              number < Double(Int.max) else { return nil }
        return Int(number)
    }
}
