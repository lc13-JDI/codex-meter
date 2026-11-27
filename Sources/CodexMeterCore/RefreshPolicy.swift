import Foundation

public enum RefreshTrigger: Sendable, Equatable {
    case startup
    case scheduled
    case manual
    case wake
    case voice
}

public struct QuotaRefreshResult: Sendable {
    public let snapshot: QuotaSnapshot?
    public let fingerprint: QuotaFingerprint?
    public let accessMetrics: SourceAccessMetrics
    public let failureDescription: String?

    public init(
        snapshot: QuotaSnapshot?,
        fingerprint: QuotaFingerprint? = nil,
        accessMetrics: SourceAccessMetrics = .zero,
        failureDescription: String? = nil
    ) {
        self.snapshot = snapshot
        self.fingerprint = fingerprint
        self.accessMetrics = accessMetrics
        self.failureDescription = failureDescription
    }

    public func fallingBack(to fallback: QuotaRefreshResult) -> QuotaRefreshResult {
        guard snapshot == nil else { return self }
        return QuotaRefreshResult(
            snapshot: fallback.snapshot,
            fingerprint: fallback.fingerprint,
            accessMetrics: accessMetrics.adding(fallback.accessMetrics),
            failureDescription: fallback.failureDescription ?? failureDescription
        )
    }
}

public struct RefreshPolicy: Sendable {
    public static let automaticInterval: TimeInterval = 5 * 60
    public static let staleAfter: TimeInterval = 15 * 60
    public static let failureThreshold = 2
    public static let voiceSnapshotMaxAge = automaticInterval

    public init() {}

    public func nextInterval(
        snapshot: QuotaSnapshot,
        quotaChanged: Bool,
        consecutiveFailures: Int,
        now: Date
    ) -> TimeInterval {
        Self.automaticInterval
    }

    public func shouldRefreshForVoice(snapshot: QuotaSnapshot, now: Date) -> Bool {
        guard snapshot.freshness == .fresh,
              let lastSuccessfulRefreshAt = snapshot.lastSuccessfulRefreshAt else {
            return true
        }
        return now.timeIntervalSince(lastSuccessfulRefreshAt) > Self.voiceSnapshotMaxAge
    }


}

public struct RefreshRequestGate: Sendable {
    public static let wakeDebounceInterval: TimeInterval = 5

    public private(set) var isRefreshing = false
    private var lastWakeRequestAt: Date?

    public init() {}

    public mutating func request(_ trigger: RefreshTrigger, at date: Date) -> Bool {
        if trigger == .wake {
            if let lastWakeRequestAt {
                let elapsed = date.timeIntervalSince(lastWakeRequestAt)
                if elapsed >= 0, elapsed < Self.wakeDebounceInterval {
                    return false
                }
            }
            lastWakeRequestAt = date
        }
        guard !isRefreshing else { return false }
        isRefreshing = true
        return true
    }

    public mutating func finish() {
        isRefreshing = false
    }
}
