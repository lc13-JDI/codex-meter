import Foundation

public struct QuotaTimeFormatter: Sendable {
    public let calendar: Calendar
    public let locale: Locale

    public init(calendar: Calendar, locale: Locale) {
        self.calendar = calendar
        self.locale = locale
    }

    public func relativeResetText(resetDate: Date, referenceDate: Date) -> String {
        let parts = durationParts(resetDate: resetDate, referenceDate: referenceDate)
        if parts.days > 0 {
            return "\(parts.days)天\(parts.hours)小时后"
        }
        if parts.hours > 0 {
            return "\(parts.hours)小时\(parts.minutes)分后"
        }
        return "\(parts.minutes)分后"
    }

    public func compactResetText(resetDate: Date, referenceDate: Date) -> String {
        let parts = durationParts(resetDate: resetDate, referenceDate: referenceDate)
        if parts.days > 0 {
            return "\(parts.days)d\(parts.hours)h"
        }
        if parts.hours > 0 {
            return "\(parts.hours)h\(parts.minutes)m"
        }
        return "\(parts.minutes)m"
    }

    public func primaryAbsoluteText(resetDate: Date, referenceDate: Date) -> String {
        if calendar.isDate(resetDate, inSameDayAs: referenceDate) {
            return string(from: resetDate, format: "HH:mm")
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: referenceDate),
           calendar.isDate(resetDate, inSameDayAs: tomorrow) {
            return "明天 \(string(from: resetDate, format: "HH:mm"))"
        }
        let sameYear = calendar.component(.year, from: resetDate) == calendar.component(.year, from: referenceDate)
        return string(from: resetDate, format: sameYear ? "M月d日 HH:mm" : "yyyy年M月d日 HH:mm")
    }

    public func weeklyAbsoluteText(resetDate: Date, referenceDate: Date) -> String {
        let sameYear = calendar.component(.year, from: resetDate)
            == calendar.component(.year, from: referenceDate)
        let format = sameYear ? "M月d日'恢复'" : "yyyy年M月d日'恢复'"
        return string(from: resetDate, format: format)
    }

    public func dataTimestampText(dataDate: Date, referenceDate: Date) -> String {
        let format = calendar.isDate(dataDate, inSameDayAs: referenceDate)
            ? "HH:mm"
            : "M月d日 HH:mm"
        return string(from: dataDate, format: format)
    }

    private func durationParts(resetDate: Date, referenceDate: Date) -> (days: Int, hours: Int, minutes: Int) {
        let seconds = max(Int(resetDate.timeIntervalSince(referenceDate)), 0)
        return (
            seconds / 86_400,
            (seconds % 86_400) / 3_600,
            (seconds % 3_600) / 60
        )
    }

    private func string(from date: Date, format: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}

public enum StatusItemTone: Sendable, Equatable {
    case quota(Int)
    case stale(Int)
    case expired
    case unavailable
}

public struct StatusItemPresentation: Sendable, Equatable {
    public let title: String
    public let tooltip: String
    public let accessibilityLabel: String
    public let tone: StatusItemTone

    public init(title: String, tooltip: String, accessibilityLabel: String, tone: StatusItemTone) {
        self.title = title
        self.tooltip = tooltip
        self.accessibilityLabel = accessibilityLabel
        self.tone = tone
    }

    public static func make(
        snapshot: QuotaSnapshot,
        referenceDate: Date,
        formatter: QuotaTimeFormatter,
        displayMode: StatusItemDisplayMode
    ) -> StatusItemPresentation {
        switch snapshot.freshness {
        case .fresh:
            let reset = formatter.compactResetText(resetDate: snapshot.resetDate, referenceDate: referenceDate)
            return StatusItemPresentation(
                title: displayMode == .percentOnly
                    ? "\(snapshot.remainingPercent)%"
                    : "\(snapshot.remainingPercent)% | \(reset)",
                tooltip: "\(snapshot.mainQuotaShortName)剩余 \(snapshot.remainingPercent)% ，距离额度恢复 \(formatter.relativeResetText(resetDate: snapshot.resetDate, referenceDate: referenceDate))",
                accessibilityLabel: "Codex Meter，\(snapshot.mainQuotaName)剩余 \(snapshot.remainingPercent)%，距离恢复 \(formatter.relativeResetText(resetDate: snapshot.resetDate, referenceDate: referenceDate))",
                tone: .quota(snapshot.remainingPercent)
            )
        case .stale:
            let reset = formatter.compactResetText(resetDate: snapshot.resetDate, referenceDate: referenceDate)
            return StatusItemPresentation(
                title: displayMode == .percentOnly
                    ? "~\(snapshot.remainingPercent)%"
                    : "~\(snapshot.remainingPercent)% | \(reset)",
                tooltip: "数据可能已过期：上次 \(snapshot.mainQuotaShortName)剩余 \(snapshot.remainingPercent)%",
                accessibilityLabel: "Codex Meter，数据可能已过期，上次 \(snapshot.mainQuotaName)剩余 \(snapshot.remainingPercent)%",
                tone: .stale(snapshot.remainingPercent)
            )
        case .expired:
            return StatusItemPresentation(
                title: "待同步",
                tooltip: "上次额度窗口已过期，正在等待新数据",
                accessibilityLabel: "Codex Meter，上次额度窗口已过期，正在等待新数据",
                tone: .expired
            )
        case .unavailable:
            return StatusItemPresentation(
                title: "未同步",
                tooltip: "正在等待 Codex 会话额度数据",
                accessibilityLabel: "Codex Meter，额度尚未同步",
                tone: .unavailable
            )
        }
    }
}

public enum CodexMeterAccessibilityID {
    public static let statusItem = "codexMeter.statusItem"
    public static let refreshButton = "codexMeter.refreshButton"
    public static let moreButton = "codexMeter.moreButton"
    public static let voiceToggle = "codexMeter.voiceToggle"
    public static let displayPercentOnly = "codexMeter.displayMode.percentOnly"
    public static let displayPercentAndReset = "codexMeter.displayMode.percentAndReset"
    public static let quitButton = "codexMeter.quitButton"
    public static func queryInterval(_ minutes: Int) -> String {
        "codexMeter.queryInterval.\(minutes)"
    }
}
