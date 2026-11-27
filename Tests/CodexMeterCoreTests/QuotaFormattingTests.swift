import Foundation
import XCTest
@testable import CodexMeterCore

final class QuotaTimeFormatterTests: XCTestCase {
    func testTomorrowAcrossMidnightAndRelativeCountdown() throws {
        let formatter = makeFormatter(timeZone: "Asia/Shanghai")
        let reference = try date("2026-07-12 23:30", timeZone: "Asia/Shanghai")
        let reset = try date("2026-07-13 02:03", timeZone: "Asia/Shanghai")

        XCTAssertEqual(formatter.primaryAbsoluteText(resetDate: reset, referenceDate: reference), "明天 02:03")
        XCTAssertEqual(formatter.compactResetText(resetDate: reset, referenceDate: reference), "2h33m")
        XCTAssertEqual(formatter.relativeResetText(resetDate: reset, referenceDate: reference), "2小时33分后")
    }

    func testMonthYearAndWeeklyFormats() throws {
        let formatter = makeFormatter(timeZone: "Asia/Shanghai")
        let reference = try date("2026-12-31 20:00", timeZone: "Asia/Shanghai")

        XCTAssertEqual(
            formatter.primaryAbsoluteText(
                resetDate: try date("2027-01-01 01:00", timeZone: "Asia/Shanghai"),
                referenceDate: reference
            ),
            "明天 01:00"
        )
        XCTAssertEqual(
            formatter.weeklyAbsoluteText(
                resetDate: try date("2027-01-06 09:00", timeZone: "Asia/Shanghai"),
                referenceDate: reference
            ),
            "2027年1月6日恢复"
        )
        XCTAssertEqual(
            formatter.weeklyAbsoluteText(
                resetDate: try date("2026-07-18 09:00", timeZone: "Asia/Shanghai"),
                referenceDate: try date("2026-07-12 09:00", timeZone: "Asia/Shanghai")
            ),
            "7月18日恢复"
        )
    }

    func testCountdownBoundariesAndDefensiveDays() {
        let formatter = makeFormatter(timeZone: "UTC")
        let reference = Date(timeIntervalSince1970: 1_700_000_000)

        XCTAssertEqual(formatter.compactResetText(resetDate: reference.addingTimeInterval(3_600), referenceDate: reference), "1h0m")
        XCTAssertEqual(formatter.compactResetText(resetDate: reference.addingTimeInterval(3_599), referenceDate: reference), "59m")
        XCTAssertEqual(formatter.compactResetText(resetDate: reference.addingTimeInterval(60), referenceDate: reference), "1m")
        XCTAssertEqual(formatter.compactResetText(resetDate: reference.addingTimeInterval(59), referenceDate: reference), "0m")
        XCTAssertEqual(formatter.compactResetText(resetDate: reference.addingTimeInterval(93_600), referenceDate: reference), "1d2h")
    }

    func testDSTAndTimeZoneChanges() throws {
        let losAngeles = makeFormatter(timeZone: "America/Los_Angeles")
        let reference = try date("2026-03-08 01:30", timeZone: "America/Los_Angeles")
        let reset = try date("2026-03-08 03:30", timeZone: "America/Los_Angeles")

        XCTAssertEqual(losAngeles.compactResetText(resetDate: reset, referenceDate: reference), "1h0m")
        XCTAssertEqual(losAngeles.primaryAbsoluteText(resetDate: reset, referenceDate: reference), "03:30")

        let shanghai = makeFormatter(timeZone: "Asia/Shanghai")
        XCTAssertNotEqual(
            losAngeles.primaryAbsoluteText(resetDate: reset, referenceDate: reference),
            shanghai.primaryAbsoluteText(resetDate: reset, referenceDate: reference)
        )
    }

    private func makeFormatter(timeZone identifier: String) -> QuotaTimeFormatter {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier)!
        return QuotaTimeFormatter(calendar: calendar, locale: Locale(identifier: "zh_CN"))
    }

    private func date(_ value: String, timeZone identifier: String) throws -> Date {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: identifier)
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return try XCTUnwrap(formatter.date(from: value))
    }
}

final class StatusItemPresentationTests: XCTestCase {
    func testAllFreshnessStatesHaveStableTextAndTone() {
        let reference = Date(timeIntervalSince1970: 1_700_000_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let formatter = QuotaTimeFormatter(calendar: calendar, locale: Locale(identifier: "zh_CN"))

        let fresh = presentation(.fresh, mode: .percentAndReset, reference: reference, formatter: formatter)
        let stale = presentation(.stale, mode: .percentAndReset, reference: reference, formatter: formatter)
        let expired = presentation(.expired, mode: .percentAndReset, reference: reference, formatter: formatter)
        let unavailable = StatusItemPresentation.make(
            snapshot: .unavailable(),
            referenceDate: reference,
            formatter: formatter,
            displayMode: .percentAndReset
        )

        XCTAssertEqual(fresh.title, "75% | 1h0m")
        XCTAssertEqual(fresh.tone, .quota(75))
        XCTAssertEqual(stale.title, "~75% | 1h0m")
        XCTAssertEqual(stale.tone, .stale(75))
        XCTAssertEqual(expired.title, "待同步")
        XCTAssertEqual(expired.tone, .expired)
        XCTAssertEqual(unavailable.title, "未同步")
        XCTAssertEqual(unavailable.tone, .unavailable)
        XCTAssertTrue([fresh, stale, expired, unavailable].allSatisfy { !$0.tooltip.isEmpty && !$0.accessibilityLabel.isEmpty })
        XCTAssertTrue([fresh, stale, expired, unavailable].allSatisfy { $0.title.count <= 18 })
    }

    func testPercentOnlyModeShortensFreshAndStaleTitlesWithoutLosingSemantics() {
        let reference = Date(timeIntervalSince1970: 1_700_000_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let formatter = QuotaTimeFormatter(calendar: calendar, locale: Locale(identifier: "zh_CN"))

        let compactFresh = presentation(.fresh, mode: .percentOnly, reference: reference, formatter: formatter)
        let detailedFresh = presentation(.fresh, mode: .percentAndReset, reference: reference, formatter: formatter)
        let compactStale = presentation(.stale, mode: .percentOnly, reference: reference, formatter: formatter)
        let detailedStale = presentation(.stale, mode: .percentAndReset, reference: reference, formatter: formatter)

        XCTAssertEqual(compactFresh.title, "75%")
        XCTAssertEqual(compactStale.title, "~75%")
        XCTAssertLessThan(compactFresh.title.count, detailedFresh.title.count)
        XCTAssertLessThan(compactStale.title.count, detailedStale.title.count)
        XCTAssertEqual(compactFresh.tooltip, detailedFresh.tooltip)
        XCTAssertEqual(compactFresh.accessibilityLabel, detailedFresh.accessibilityLabel)
        XCTAssertEqual(compactStale.tooltip, detailedStale.tooltip)
        XCTAssertEqual(compactStale.accessibilityLabel, detailedStale.accessibilityLabel)
    }

    func testUnavailableStatesIgnoreDisplayMode() {
        let reference = Date(timeIntervalSince1970: 1_700_000_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let formatter = QuotaTimeFormatter(calendar: calendar, locale: Locale(identifier: "zh_CN"))

        for freshness in [SnapshotFreshness.expired, .unavailable] {
            let snapshot = freshness == .unavailable ? QuotaSnapshot.unavailable() : snapshot(freshness)
            let compact = StatusItemPresentation.make(
                snapshot: snapshot,
                referenceDate: reference,
                formatter: formatter,
                displayMode: .percentOnly
            )
            let detailed = StatusItemPresentation.make(
                snapshot: snapshot,
                referenceDate: reference,
                formatter: formatter,
                displayMode: .percentAndReset
            )
            XCTAssertEqual(compact, detailed)
        }
    }

    func testAccessibilityIdentifiersAreStableAndUnique() {
        let identifiers = [
            CodexMeterAccessibilityID.statusItem,
            CodexMeterAccessibilityID.refreshButton,
            CodexMeterAccessibilityID.moreButton,
            CodexMeterAccessibilityID.voiceToggle,
            CodexMeterAccessibilityID.displayPercentOnly,
            CodexMeterAccessibilityID.displayPercentAndReset,
            CodexMeterAccessibilityID.quitButton,
            CodexMeterAccessibilityID.voiceInterval(1),
            CodexMeterAccessibilityID.voiceInterval(5),
            CodexMeterAccessibilityID.voiceInterval(10)
        ]

        XCTAssertEqual(Set(identifiers).count, identifiers.count)
        XCTAssertTrue(identifiers.allSatisfy { $0.hasPrefix("codexMeter.") })
    }

    private func presentation(
        _ freshness: SnapshotFreshness,
        mode: StatusItemDisplayMode,
        reference: Date,
        formatter: QuotaTimeFormatter
    ) -> StatusItemPresentation {
        StatusItemPresentation.make(
            snapshot: snapshot(freshness),
            referenceDate: reference,
            formatter: formatter,
            displayMode: mode
        )
    }

    private func snapshot(_ freshness: SnapshotFreshness) -> QuotaSnapshot {
        QuotaSnapshot(
            remainingPercent: 75,
            weeklyRemainingPercent: 60,
            resetDate: Date(timeIntervalSince1970: 1_700_003_600),
            weeklyResetDate: Date(timeIntervalSince1970: 1_700_500_000),
            dataUpdatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastRefreshAttemptAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastSuccessfulRefreshAt: Date(timeIntervalSince1970: 1_700_000_000),
            sourceName: "测试",
            freshness: freshness
        )
    }
}
