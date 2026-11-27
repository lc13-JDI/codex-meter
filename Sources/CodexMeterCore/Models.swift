import Foundation

public struct RateLimitWindow: Sendable, Equatable, Codable {
    public let usedPercent: Double
    public let resetsAt: Double
    public let windowMinutes: Int?

    public init(usedPercent: Double, resetsAt: Double, windowMinutes: Int?) {
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.windowMinutes = windowMinutes
    }
}

public struct RateLimitRecord: Sendable {
    public let limitID: String
    public let timestamp: Date?
    public let fileModifiedAt: Date
    public let primary: RateLimitWindow?
    public let secondary: RateLimitWindow?
    public let planType: String?

    public init(limitID: String, timestamp: Date?, fileModifiedAt: Date,
                primary: RateLimitWindow?, secondary: RateLimitWindow?, planType: String? = nil) {
        self.limitID = limitID
        self.timestamp = timestamp
        self.fileModifiedAt = fileModifiedAt
        self.primary = primary
        self.secondary = secondary
        self.planType = planType
    }

    public var windows: [RateLimitWindow] { [primary, secondary].compactMap { $0 } }
    public var fiveHour: RateLimitWindow? { windows.first { $0.windowMinutes == 300 } }
    public var weekly: RateLimitWindow? { windows.first { $0.windowMinutes == 10_080 } }
    public var mainWindow: RateLimitWindow? { fiveHour ?? weekly }
    public var hasSupportedLayout: Bool {
        !windows.isEmpty && windows.allSatisfy { $0.windowMinutes == 300 || $0.windowMinutes == 10_080 }
            && Set(windows.compactMap(\.windowMinutes)).count == windows.count
    }
    public var dataUpdatedAt: Date { timestamp ?? fileModifiedAt }
    public var sortDate: Date { dataUpdatedAt }

    public func withPlanType(_ planType: String?) -> RateLimitRecord {
        RateLimitRecord(limitID: limitID, timestamp: timestamp, fileModifiedAt: fileModifiedAt,
                        primary: primary, secondary: secondary, planType: planType)
    }
}

public enum QuotaSourceIdentity: String, Sendable, Equatable, Codable {
    case sqlite
    case jsonl
    case appServer
}

public struct QuotaFingerprint: Sendable, Equatable {
    public let source: QuotaSourceIdentity
    public let dataUpdatedAt: Date
    public let primary: RateLimitWindow?
    public let secondary: RateLimitWindow?
    public let planType: String?

    public init?(record: RateLimitRecord, source: QuotaSourceIdentity) {
        guard !record.windows.isEmpty, record.windows.allSatisfy({ $0.windowMinutes != nil }) else { return nil }
        self.source = source
        self.dataUpdatedAt = record.dataUpdatedAt
        self.primary = record.primary
        self.secondary = record.secondary
        self.planType = record.planType
    }
}

public enum SnapshotFreshness: String, Sendable, Equatable, Codable {
    case fresh
    case stale
    case expired
    case unavailable
}

public struct QuotaWindowSnapshot: Sendable, Equatable, Codable {
    public let remainingPercent: Int
    public let resetDate: Date

    public init(remainingPercent: Int, resetDate: Date) {
        self.remainingPercent = remainingPercent
        self.resetDate = resetDate
    }

    public init(window: RateLimitWindow) {
        // Clamp before converting to Int, including finite but enormous values.
        let used = window.usedPercent.isFinite ? min(100, max(0, window.usedPercent)) : 100
        self.init(remainingPercent: 100 - Int(used.rounded()),
                  resetDate: Date(timeIntervalSince1970: window.resetsAt))
    }
}

public struct QuotaSnapshot: Sendable, Codable {
    public let fiveHour: QuotaWindowSnapshot?
    public let weekly: QuotaWindowSnapshot?
    public let planType: String?
    public let dataUpdatedAt: Date?
    public let lastRefreshAttemptAt: Date?
    public let lastSuccessfulRefreshAt: Date?
    public let sourceName: String
    public let freshness: SnapshotFreshness

    public var mainQuota: QuotaWindowSnapshot? { fiveHour ?? weekly }
    public var remainingPercent: Int { mainQuota?.remainingPercent ?? 0 }
    public var resetDate: Date { mainQuota?.resetDate ?? .distantPast }
    public var weeklyRemainingPercent: Int { weekly?.remainingPercent ?? 0 }
    public var weeklyResetDate: Date { weekly?.resetDate ?? .distantPast }
    public var showsSecondaryQuota: Bool { fiveHour != nil && weekly != nil }
    public var mainQuotaName: String { fiveHour != nil ? "5 小时额度" : "周额度" }
    public var mainQuotaShortName: String { fiveHour != nil ? "5h 额度" : "周额度" }
    public var planDisplayName: String? {
        switch planType?.lowercased() {
        case "plus": return "Plus"
        case "pro": return "Pro"
        case "prolite": return "Pro Lite"
        default: return nil
        }
    }

    public init(fiveHour: QuotaWindowSnapshot?, weekly: QuotaWindowSnapshot?, planType: String? = nil,
                dataUpdatedAt: Date?, lastRefreshAttemptAt: Date?, lastSuccessfulRefreshAt: Date?,
                sourceName: String, freshness: SnapshotFreshness) {
        self.fiveHour = fiveHour
        self.weekly = weekly
        self.planType = planType
        self.dataUpdatedAt = dataUpdatedAt
        self.lastRefreshAttemptAt = lastRefreshAttemptAt
        self.lastSuccessfulRefreshAt = lastSuccessfulRefreshAt
        self.sourceName = sourceName
        self.freshness = freshness
    }

    // Compatibility initializer for legacy dual-window snapshots and cache migration.
    public init(remainingPercent: Int, weeklyRemainingPercent: Int, resetDate: Date, weeklyResetDate: Date,
                dataUpdatedAt: Date?, lastRefreshAttemptAt: Date?, lastSuccessfulRefreshAt: Date?,
                sourceName: String, freshness: SnapshotFreshness) {
        self.init(
            fiveHour: freshness == .unavailable ? nil : QuotaWindowSnapshot(remainingPercent: remainingPercent, resetDate: resetDate),
            weekly: freshness == .unavailable ? nil : QuotaWindowSnapshot(remainingPercent: weeklyRemainingPercent, resetDate: weeklyResetDate),
            dataUpdatedAt: dataUpdatedAt, lastRefreshAttemptAt: lastRefreshAttemptAt,
            lastSuccessfulRefreshAt: lastSuccessfulRefreshAt, sourceName: sourceName, freshness: freshness
        )
    }

    public init(record: RateLimitRecord, sourceName: String, lastRefreshAttemptAt: Date) {
        self.init(fiveHour: record.fiveHour.map(QuotaWindowSnapshot.init),
                  weekly: record.weekly.map(QuotaWindowSnapshot.init), planType: record.planType,
                  dataUpdatedAt: record.dataUpdatedAt, lastRefreshAttemptAt: lastRefreshAttemptAt,
                  lastSuccessfulRefreshAt: lastRefreshAttemptAt, sourceName: sourceName, freshness: .fresh)
    }

    public var isUnavailable: Bool { freshness == .unavailable }
    public var hasQuotaData: Bool { mainQuota != nil && dataUpdatedAt != nil && freshness != .unavailable }

    public static func unavailable(lastRefreshAttemptAt: Date? = nil) -> QuotaSnapshot {
        QuotaSnapshot(fiveHour: nil, weekly: nil, dataUpdatedAt: nil,
                      lastRefreshAttemptAt: lastRefreshAttemptAt, lastSuccessfulRefreshAt: nil,
                      sourceName: "额度未获取", freshness: .unavailable)
    }
}

public protocol DateProviding: Sendable {
    var now: Date { get }
}

public struct SystemDateProvider: DateProviding {
    public init() {}
    public var now: Date { Date() }
}
