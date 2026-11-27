import Foundation

public struct RateLimitRecordValidator: Sendable {
    public static let primaryWindowMinutes = 300
    public static let secondaryWindowMinutes = 10_080

    public let tolerance: TimeInterval

    public init(tolerance: TimeInterval = 10 * 60) {
        self.tolerance = tolerance
    }

    public func isValid(_ record: RateLimitRecord, now: Date) -> Bool {
        guard record.limitID == "codex", record.hasSupportedLayout else { return false }
        return record.windows.allSatisfy { window in
            guard let minutes = window.windowMinutes else { return false }
            return isValid(window, expectedWindowMinutes: minutes, now: now)
        }
    }

    public func isValid(
        _ window: RateLimitWindow,
        expectedWindowMinutes: Int,
        now: Date
    ) -> Bool {
        guard tolerance.isFinite,
              tolerance >= 0,
              window.windowMinutes == expectedWindowMinutes,
              window.usedPercent.isFinite,
              window.resetsAt.isFinite else {
            return false
        }

        let nowTimestamp = now.timeIntervalSince1970
        guard nowTimestamp.isFinite else { return false }
        let upperBound = nowTimestamp + TimeInterval(expectedWindowMinutes * 60) + tolerance
        return window.resetsAt > nowTimestamp && window.resetsAt <= upperBound
    }
}
