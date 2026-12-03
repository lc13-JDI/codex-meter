import CoreFoundation
import Foundation

public enum RefreshTrigger: Sendable, Equatable {
    case startup
    case scheduled
    case panelOpen
    case manual
    case wake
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

public enum QueryInterval: Int, CaseIterable, Sendable {
    case oneMinute = 1
    case fiveMinutes = 5
    case tenMinutes = 10

    private static let preferenceKey = "quota.queryIntervalMinutes"

    var seconds: TimeInterval { TimeInterval(rawValue * 60) }

    public static func load(from defaults: UserDefaults) -> Self {
        guard let value = defaults.object(forKey: preferenceKey) as? NSNumber,
              CFGetTypeID(value) != CFBooleanGetTypeID(),
              let minutes = Int(exactly: value),
              let interval = Self(rawValue: minutes) else { return .fiveMinutes }
        return interval
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.preferenceKey)
    }
}

public enum RefreshPolicy {
    public static let staleAfter: TimeInterval = 15 * 60
    public static let failureThreshold = 2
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
