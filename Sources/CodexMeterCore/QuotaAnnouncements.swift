import Foundation

/// Pure text and deduplication rules shared by production side effects and tests.
public struct QuotaAnnouncement: Sendable {
    public let level: Int
    public let title: String
    public let body: String
}

public struct QuotaNotificationGate: Sendable {
    private var context: Context?
    private var notifiedLevels = Set<Int>()

    private struct Context: Equatable, Sendable {
        let planType: String?
        let fiveHourReset: Date?
        let weeklyReset: Date?
    }

    public init() {}

    private func sameContext(_ previous: Context?, _ next: Context) -> Bool {
        guard let previous, previous.planType == next.planType else { return false }
        func sameReset(_ lhs: Date?, _ rhs: Date?) -> Bool {
            switch (lhs, rhs) {
            case (nil, nil): return true
            case let (lhs?, rhs?): return abs(lhs.timeIntervalSince(rhs)) <= 60
            default: return false
            }
        }
        // Header estimates of the same reset can vary by a second; don't notify twice.
        return sameReset(previous.fiveHourReset, next.fiveHourReset)
            && sameReset(previous.weeklyReset, next.weeklyReset)
    }

    public mutating func announcement(for snapshot: QuotaSnapshot, referenceDate: Date,
                                      formatter: QuotaTimeFormatter) -> QuotaAnnouncement? {
        guard snapshot.freshness == .fresh, snapshot.hasQuotaData else { return nil }
        let next = Context(planType: snapshot.planType, fiveHourReset: snapshot.fiveHour?.resetDate,
                           weeklyReset: snapshot.weekly?.resetDate)
        if !sameContext(context, next) {
            context = next
            notifiedLevels.removeAll()
        }
        let remaining = snapshot.remainingPercent
        guard remaining <= 20 else { return nil }
        let level = remaining <= 10 ? 10 : 20
        guard notifiedLevels.insert(level).inserted else { return nil }
        let body = level == 10
            ? "当前 \(snapshot.mainQuotaShortName)剩余 \(remaining)%，建议放慢高消耗任务。"
            : "当前 \(snapshot.mainQuotaShortName)剩余 \(remaining)%，距离额度恢复 \(formatter.relativeResetText(resetDate: snapshot.resetDate, referenceDate: referenceDate))。"
        return QuotaAnnouncement(level: level, title: level == 10 ? "Codex 额度接近耗尽" : "Codex 额度偏低", body: body)
    }
}

public extension QuotaSnapshot {
    func speechText(referenceDate: Date, formatter: QuotaTimeFormatter) -> String {
        "Codex \(fiveHour != nil ? "五小时额度" : "周额度")剩余 \(remainingPercent)%，距离额度恢复 \(formatter.relativeResetText(resetDate: resetDate, referenceDate: referenceDate))。"
    }
}
