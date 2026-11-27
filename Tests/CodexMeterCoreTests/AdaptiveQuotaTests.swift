import Foundation
import XCTest
@testable import CodexMeterCore

final class AdaptiveQuotaTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private var formatter: QuotaTimeFormatter {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return QuotaTimeFormatter(calendar: calendar, locale: Locale(identifier: "zh_CN"))
    }

    func testJSONLWeeklyWindowInEitherSlotAndNullOrMissingOtherSlot() throws {
        for slot in ["primary", "secondary"] {
            for includeNull in [false, true] {
                var limits: [String: Any] = ["limit_id": "codex", "plan_type": "prolite", slot: windowJSON(10_080)]
                if includeNull { limits[slot == "primary" ? "secondary" : "primary"] = NSNull() }
                let record = try XCTUnwrap(parse(limits).first)
                XCTAssertNil(record.fiveHour)
                XCTAssertEqual(record.weekly?.usedPercent, 34)
                let snapshot = QuotaSnapshot(record: record, sourceName: "fixture", lastRefreshAttemptAt: now)
                XCTAssertEqual(snapshot.remainingPercent, 66)
                XCTAssertEqual(snapshot.planDisplayName, "Pro Lite")
                XCTAssertFalse(snapshot.showsSecondaryQuota)
                XCTAssertTrue(RateLimitRecordValidator().isValid(record, now: now))
            }
        }
    }

    func testJSONLSingleFiveHourAndSwappedDualWindows() throws {
        let single = try XCTUnwrap(parse(["limit_id": "codex", "primary": windowJSON(300)]).first)
        XCTAssertNotNil(single.fiveHour)
        XCTAssertNil(single.weekly)
        let dual = try XCTUnwrap(parse(["limit_id": "codex", "primary": windowJSON(10_080), "secondary": windowJSON(300)]).first)
        XCTAssertTrue(QuotaSnapshot(record: dual, sourceName: "fixture", lastRefreshAttemptAt: now).showsSecondaryQuota)
    }

    func testJSONLRejectsMalformedPresentWindowRatherThanChangingLayout() throws {
        let badValues: [Any] = [[:], ["used_percent": 0], "bad", windowJSON(299), windowJSON(10_080)]
        for bad in badValues {
            XCTAssertTrue(try parse(["limit_id": "codex", "primary": windowJSON(10_080), "secondary": bad]).isEmpty)
        }
        XCTAssertTrue(try parse(["limit_id": "codex", "primary": NSNull(), "secondary": NSNull()]).isEmpty)
        XCTAssertTrue(try parse(["limit_id": "codex_model", "primary": windowJSON(10_080)]).isEmpty)
        var invalid = windowJSON(10_080)
        invalid["used_percent"] = "NaN"
        XCTAssertTrue(try parse(["limit_id": "codex", "primary": invalid]).isEmpty)
        invalid = windowJSON(10_080)
        invalid["window_minutes"] = "9223372036854775808"
        XCTAssertTrue(try parse(["limit_id": "codex", "primary": invalid]).isEmpty)
    }

    func testSQLiteSingleWindowInEitherSlotAndPartialOtherWindow() throws {
        for slot in ["primary", "secondary"] {
            let body = sqliteWindow(slot, minutes: 10_080)
            let parsed = SQLiteQuotaParser().records(from: "1700000000\t{\(body)}", sourceModifiedAt: now)
            XCTAssertEqual(parsed.count, 1)
            XCTAssertEqual(parsed.first?.weekly?.usedPercent, 34)
            XCTAssertNil(parsed.first?.fiveHour)
            let other = slot == "primary" ? "secondary" : "primary"
            let corrupt = "1700000000\t{\(body),\"x-codex-\(other)-used-percent\":0}"
            XCTAssertTrue(SQLiteQuotaParser().records(from: corrupt, sourceModifiedAt: now).isEmpty)
        }
        let singleFive = "1700000000\t{\(sqliteWindow("primary", minutes: 300))}"
        XCTAssertNotNil(SQLiteQuotaParser().records(from: singleFive, sourceModifiedAt: now).first?.fiveHour)
        let swapped = "1700000000\t{\(sqliteWindow("primary", minutes: 10_080)),\(sqliteWindow("secondary", minutes: 300))}"
        XCTAssertEqual(SQLiteQuotaParser().records(from: swapped, sourceModifiedAt: now).first?.windows.count, 2)
    }

    func testSQLiteQueryIncludesSecondaryOnlyHeadersWithoutMatchingOwnQuery() {
        let query = SQLiteQuotaQuery.recentAggregateHeaders
        XCTAssertTrue(query.contains("'x-codex-secondary-' || 'used-percent'"))
        XCTAssertFalse(query.contains("x-codex-secondary-used-percent"))
    }

    func testPlanLabelsDoNotInferFromWindowCount() {
        for (raw, label) in [("plus", "Plus"), ("pro", "Pro"), ("prolite", "Pro Lite")] {
            XCTAssertEqual(snapshot(plan: raw).planDisplayName, label)
        }
        XCTAssertNil(snapshot(plan: "future_plan").planDisplayName)
        XCTAssertNil(snapshot(plan: nil).planDisplayName)
        XCTAssertEqual(snapshot(dual: true, plan: "pro").planDisplayName, "Pro")
    }

    func testLatestLayoutWinsAcrossSourcesInBothDirections() throws {
        for newerIsDual in [false, true] {
            let old = record(dual: !newerIsDual, used: 95, timestampOffset: -120, plan: "plus")
            let new = record(dual: newerIsDual, used: 34, timestampOffset: -10, plan: "prolite")
            let result = QuotaSourceBatch.resolve([
                QuotaSourceBatch(records: [old], source: .sqlite, sourceName: "sqlite"),
                QuotaSourceBatch(records: [new], source: .jsonl, sourceName: "jsonl")
            ], at: now)
            let value = try XCTUnwrap(result.snapshot)
            XCTAssertEqual(value.showsSecondaryQuota, newerIsDual)
            XCTAssertEqual(value.remainingPercent, 66)
            XCTAssertEqual(value.planDisplayName, "Pro Lite")
            XCTAssertEqual(result.fingerprint?.source, .jsonl)
        }
    }

    func testLayoutSwitchBackExcludesRecordsFromEarlierSameLayout() throws {
        let first = record(dual: false, used: 95, timestampOffset: -300)
        let middle = record(dual: true, used: 50, timestampOffset: -200)
        let last = record(dual: false, used: 20, timestampOffset: -100)
        let selected = try XCTUnwrap(RecordSelector().bestCurrentRecord(from: [first, middle, last], now: now))
        XCTAssertEqual(selected.mainWindow?.usedPercent, 20)
    }

    func testPlanSwitchAndNewestWeeklyZeroCorrection() throws {
        let high = record(used: 70, timestampOffset: -200, plan: "plus")
        let low = record(used: 0, timestampOffset: -100, plan: "plus")
        XCTAssertEqual(RecordSelector().bestCurrentRecord(from: [high, low], now: now)?.weekly?.usedPercent, 0)
        let changedPlan = record(used: 10, timestampOffset: -10, plan: "prolite")
        XCTAssertEqual(RecordSelector().bestCurrentRecord(from: [high, low, changedPlan], now: now)?.weekly?.usedPercent, 10)
    }

    func testOneSecondResetDriftCannotPinOldWeeklyUsageAcrossSources() throws {
        let old = record(used: 34, timestampOffset: -120, resetOffset: 500_001)
        let new = record(used: 35, timestampOffset: -10, resetOffset: 500_000)
        for newestSource in [QuotaSourceIdentity.jsonl, .sqlite] {
            let olderSource: QuotaSourceIdentity = newestSource == .jsonl ? .sqlite : .jsonl
            let result = QuotaSourceBatch.resolve([
                QuotaSourceBatch(records: [old], source: olderSource, sourceName: "old"),
                QuotaSourceBatch(records: [new], source: newestSource, sourceName: "new")
            ], at: now)
            let value = try XCTUnwrap(result.snapshot)
            XCTAssertEqual(value.remainingPercent, 65)
            XCTAssertEqual(value.dataUpdatedAt, new.dataUpdatedAt)
            XCTAssertEqual(value.resetDate, Date(timeIntervalSince1970: 1_700_500_000))
            XCTAssertEqual(result.fingerprint?.source, newestSource)
        }
    }

    func testNewestWeeklyCorrectionWinsEvenWhenResetMovesBackward() throws {
        let old = record(used: 95, timestampOffset: -120, resetOffset: 500_001)
        for used in [20.0, 0.0] {
            let new = record(used: used, timestampOffset: -10, resetOffset: 500_000)
            let selected = try XCTUnwrap(RecordSelector().bestCurrentRecord(from: [old, new], now: now))
            XCTAssertEqual(selected.weekly?.usedPercent, used)
            XCTAssertEqual(selected.dataUpdatedAt, new.dataUpdatedAt)
        }
    }

    func testNewestDualWindowRecordCorrectsBothQuotasTogether() throws {
        let old = record(dual: true, used: 90, timestampOffset: -120)
        let new = RateLimitRecord(
            limitID: "codex", timestamp: now.addingTimeInterval(-10), fileModifiedAt: now,
            primary: RateLimitWindow(usedPercent: 20, resetsAt: old.fiveHour!.resetsAt - 1, windowMinutes: 300),
            secondary: RateLimitWindow(usedPercent: 35, resetsAt: old.weekly!.resetsAt - 1, windowMinutes: 10_080),
            planType: "plus"
        )
        let selected = try XCTUnwrap(RecordSelector().bestCurrentRecord(from: [old, new], now: now))
        let value = QuotaSnapshot(record: selected, sourceName: "fixture", lastRefreshAttemptAt: now)
        XCTAssertEqual(value.remainingPercent, 80)
        XCTAssertEqual(value.weeklyRemainingPercent, 65)
        XCTAssertEqual(value.planDisplayName, "Plus")
    }

    func testLatestUnknownPlanDoesNotBorrowPreviousKnownPlan() throws {
        let old = record(timestampOffset: -100, plan: "plus")
        let new = record(timestampOffset: -10, plan: "future_plan")
        let selected = try XCTUnwrap(RecordSelector().bestCurrentRecord(from: [old, new], now: now))
        XCTAssertEqual(selected.planType, "future_plan")
        XCTAssertNil(QuotaSnapshot(record: selected, sourceName: "fixture", lastRefreshAttemptAt: now).planDisplayName)
    }

    func testInvalidNewRecordDoesNotHideValidRecordAndAllInvalidIsUnavailable() {
        let valid = record()
        let expired = record(timestampOffset: 1, resetOffset: -1)
        let result = QuotaSourceBatch.resolve([
            QuotaSourceBatch(records: [valid, expired], source: .jsonl, sourceName: "fixture")
        ], at: now)
        XCTAssertEqual(result.snapshot?.remainingPercent, 66)
        XCTAssertNil(QuotaSourceBatch.resolve([
            QuotaSourceBatch(records: [expired], source: .jsonl, sourceName: "fixture")
        ], at: now).snapshot)
    }

    func testFingerprintTracksPresenceAndPlan() throws {
        let single = try XCTUnwrap(QuotaFingerprint(record: record(), source: .jsonl))
        let dual = try XCTUnwrap(QuotaFingerprint(record: record(dual: true), source: .jsonl))
        let plan = try XCTUnwrap(QuotaFingerprint(record: record(plan: "pro"), source: .jsonl))
        XCTAssertNotEqual(single, dual)
        XCTAssertNotEqual(single, plan)
    }

    func testWeeklyFreshStaleExpiredAndUnavailableDoNotRequireFiveHour() {
        let value = snapshot()
        let resolver = SnapshotResolver()
        XCTAssertFalse(resolver.isExpired(value, at: now))
        let stale = resolver.resolve(previous: value, candidate: nil, attemptedAt: now, consecutiveFailures: 2)
        XCTAssertEqual(stale.freshness, .stale)
        XCTAssertNil(stale.fiveHour)
        XCTAssertEqual(stale.planType, "prolite")
        let expired = resolver.resolve(previous: stale, candidate: nil, attemptedAt: now.addingTimeInterval(500_001))
        XCTAssertEqual(expired.freshness, .expired)
        XCTAssertNil(expired.fiveHour)
        XCTAssertFalse(QuotaSnapshot.unavailable().hasQuotaData)
        XCTAssertFalse(QuotaSnapshot.unavailable().showsSecondaryQuota)
    }

    func testOlderCandidateCannotReplaceNewerSnapshotOrRestoreOldLayout() {
        let new = snapshot()
        let old = snapshot(dual: true, timestampOffset: -100)
        let result = SnapshotResolver().resolve(previous: new, candidate: old, attemptedAt: now)
        XCTAssertNil(result.fiveHour)
        XCTAssertEqual(result.dataUpdatedAt, new.dataUpdatedAt)
        XCTAssertEqual(result.freshness, .fresh)
    }

    func testWeeklyCacheRoundTripAndLegacyV2Migration() throws {
        let suite = "app.codex-meter.prototype.tests.adaptive.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cache = QuotaSnapshotCache(defaults: defaults)
        cache.save(snapshot())
        let restored = try XCTUnwrap(cache.load(at: now))
        XCTAssertNil(restored.fiveHour)
        XCTAssertEqual(restored.weekly?.remainingPercent, 66)
        XCTAssertEqual(restored.planDisplayName, "Pro Lite")
        XCTAssertEqual(restored.freshness, .fresh)
        XCTAssertNil(restored.lastRefreshAttemptAt)
        XCTAssertNil(cache.load(at: now.addingTimeInterval(500_001)))
        defaults.removePersistentDomain(forName: suite)
        defaults.set(2, forKey: "quota.cacheVersion")
        defaults.set(70, forKey: "quota.remainingPercent")
        defaults.set(80, forKey: "quota.weeklyRemainingPercent")
        defaults.set(now.addingTimeInterval(1000).timeIntervalSince1970, forKey: "quota.resetDate")
        defaults.set(now.addingTimeInterval(500_000).timeIntervalSince1970, forKey: "quota.weeklyResetDate")
        defaults.set(now.timeIntervalSince1970, forKey: "quota.dataUpdatedAt")
        defaults.set("legacy", forKey: "quota.sourceName")
        let legacy = try XCTUnwrap(cache.load(at: now))
        XCTAssertTrue(legacy.showsSecondaryQuota)
        XCTAssertNil(legacy.planType)
        cache.save(snapshot())
        XCTAssertNil(cache.load(at: now)?.fiveHour)
        XCTAssertEqual(defaults.integer(forKey: "quota.cacheVersion"), 3)
    }

    func testWeeklyStatusModesAndSpeechUseWeeklyQuota() {
        let value = snapshot()
        for mode in [StatusItemDisplayMode.percentOnly, .percentAndReset] {
            let presentation = StatusItemPresentation.make(snapshot: value, referenceDate: now,
                                                           formatter: formatter, displayMode: mode)
            XCTAssertTrue(presentation.title.hasPrefix("66%"))
            XCTAssertTrue(presentation.tooltip.contains("周额度"))
            XCTAssertTrue(presentation.accessibilityLabel.contains("周额度"))
            XCTAssertFalse(presentation.tooltip.contains("5h"))
            XCTAssertTrue(presentation.title.count <= 18)
        }
        XCTAssertTrue(value.speechText(referenceDate: now, formatter: formatter).contains("周额度剩余 66%"))
        let dual = snapshot(dual: true)
        XCTAssertTrue(dual.speechText(referenceDate: now, formatter: formatter).contains("五小时额度"))
        let stale = SnapshotResolver().age(value, at: now.addingTimeInterval(901))
        let presentation = StatusItemPresentation.make(snapshot: stale, referenceDate: now,
                                                       formatter: formatter, displayMode: .percentOnly)
        XCTAssertEqual(presentation.title, "~66%")
        XCTAssertTrue(presentation.tooltip.contains("周额度"))
    }

    func testNotificationsResetForNewPlanOrWindowAndNeverUseStaleData() throws {
        var gate = QuotaNotificationGate()
        let low = snapshot(used: 85)
        let first = try XCTUnwrap(gate.announcement(for: low, referenceDate: now, formatter: formatter))
        XCTAssertEqual(first.level, 20)
        XCTAssertTrue(first.body.contains("周额度剩余 15%"))
        XCTAssertNil(gate.announcement(for: low, referenceDate: now, formatter: formatter))
        XCTAssertNotNil(gate.announcement(for: snapshot(used: 95), referenceDate: now, formatter: formatter))
        XCTAssertNotNil(gate.announcement(for: snapshot(used: 85, plan: "pro"), referenceDate: now, formatter: formatter))
        XCTAssertNotNil(gate.announcement(for: snapshot(used: 85, plan: "pro", resetOffset: 510_000), referenceDate: now, formatter: formatter))
        let stale = SnapshotResolver().age(low, at: now.addingTimeInterval(901))
        XCTAssertNil(gate.announcement(for: stale, referenceDate: now, formatter: formatter))
        XCTAssertNil(gate.announcement(for: .unavailable(), referenceDate: now, formatter: formatter))
    }

    func testHeaderOnlyLatestRecordUsesExplicitPlanFromCurrentLayoutOnly() throws {
        let old = record(dual: true, timestampOffset: -300, plan: "plus")
        let current = record(timestampOffset: -100, plan: nil)
        let selected = try XCTUnwrap(RecordSelector().bestCurrentRecord(from: [old, current], now: now))
        XCTAssertNil(selected.planType)
        let explicit = record(timestampOffset: -50, plan: "prolite")
        let latestHeader = record(timestampOffset: -10, plan: nil)
        let enriched = try XCTUnwrap(RecordSelector().bestCurrentRecord(from: [old, explicit, latestHeader], now: now))
        XCTAssertEqual(enriched.planType, "prolite")
    }

    func testNewestSQLiteRecordCanReplaceOlderJSONLLayout() {
        let result = QuotaSourceBatch.resolve([
            QuotaSourceBatch(records: [record(dual: true, used: 95, timestampOffset: -100, plan: "plus")],
                             source: .jsonl, sourceName: "jsonl"),
            QuotaSourceBatch(records: [record(used: 34, plan: nil)], source: .sqlite, sourceName: "sqlite")
        ], at: now)
        XCTAssertNil(result.snapshot?.fiveHour)
        XCTAssertEqual(result.snapshot?.remainingPercent, 66)
        XCTAssertNil(result.snapshot?.planDisplayName)
        XCTAssertEqual(result.fingerprint?.source, .sqlite)
    }

    func testPlanTransitionDoesNotReuseHighUsageAtBoundary() {
        let old = record(used: 95, timestampOffset: -100, plan: "plus")
        let new = record(used: 20, timestampOffset: -10, plan: "prolite")
        XCTAssertEqual(RecordSelector().bestCurrentRecord(from: [old, new], now: now)?.weekly?.usedPercent, 20)
    }

    func testNotificationIgnoresMinorResetEstimateDrift() {
        var gate = QuotaNotificationGate()
        XCTAssertNotNil(gate.announcement(for: snapshot(used: 85), referenceDate: now, formatter: formatter))
        XCTAssertNil(gate.announcement(for: snapshot(used: 85, resetOffset: 500_001), referenceDate: now, formatter: formatter))
    }

    func testCacheRejectsCorruptAndEmptyCanonicalSnapshot() throws {
        let suite = "app.codex-meter.prototype.tests.adaptive.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(3, forKey: "quota.cacheVersion")
        defaults.set(Data("{bad".utf8), forKey: "quota.snapshot.v3")
        let cache = QuotaSnapshotCache(defaults: defaults)
        XCTAssertNil(cache.load(at: now))
        let empty = QuotaSnapshot(fiveHour: nil, weekly: nil, dataUpdatedAt: now,
                                  lastRefreshAttemptAt: nil, lastSuccessfulRefreshAt: now,
                                  sourceName: "fixture", freshness: .fresh)
        defaults.set(try JSONEncoder().encode(empty), forKey: "quota.snapshot.v3")
        XCTAssertNil(cache.load(at: now))
    }

    func testSingleFiveHourCacheAndExpirationDoNotRequireWeekly() throws {
        let suite = "app.codex-meter.prototype.tests.adaptive.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let record = RateLimitRecord(limitID: "codex", timestamp: now, fileModifiedAt: now,
                                     primary: RateLimitWindow(usedPercent: 20, resetsAt: now.addingTimeInterval(1000).timeIntervalSince1970,
                                                              windowMinutes: 300), secondary: nil, planType: "plus")
        let value = QuotaSnapshot(record: record, sourceName: "fixture", lastRefreshAttemptAt: now)
        let cache = QuotaSnapshotCache(defaults: defaults)
        cache.save(value)
        XCTAssertNotNil(cache.load(at: now)?.fiveHour)
        XCTAssertNil(cache.load(at: now)?.weekly)
        XCTAssertFalse(SnapshotResolver().isExpired(value, at: now))
        XCTAssertTrue(SnapshotResolver().isExpired(value, at: now.addingTimeInterval(1001)))
    }

    private func record(dual: Bool = false, used: Double = 34, timestampOffset: Double = 0,
                        plan: String? = "prolite", resetOffset: Double = 500_000) -> RateLimitRecord {
        let weekly = RateLimitWindow(usedPercent: used, resetsAt: now.addingTimeInterval(resetOffset).timeIntervalSince1970,
                                     windowMinutes: 10_080)
        let fiveHour = RateLimitWindow(usedPercent: used, resetsAt: now.addingTimeInterval(1000).timeIntervalSince1970,
                                       windowMinutes: 300)
        return RateLimitRecord(limitID: "codex", timestamp: now.addingTimeInterval(timestampOffset), fileModifiedAt: now,
                               primary: dual ? fiveHour : weekly, secondary: dual ? weekly : nil, planType: plan)
    }

    private func snapshot(dual: Bool = false, used: Double = 34, timestampOffset: Double = 0,
                          plan: String? = "prolite", resetOffset: Double = 500_000) -> QuotaSnapshot {
        QuotaSnapshot(record: record(dual: dual, used: used, timestampOffset: timestampOffset, plan: plan, resetOffset: resetOffset),
                      sourceName: "fixture", lastRefreshAttemptAt: now)
    }

    private func windowJSON(_ minutes: Int) -> [String: Any] {
        ["used_percent": 34, "window_minutes": minutes,
         "resets_at": now.addingTimeInterval(minutes == 300 ? 1000 : 500_000).timeIntervalSince1970]
    }

    private func parse(_ limits: [String: Any]) throws -> [RateLimitRecord] {
        let data = try JSONSerialization.data(withJSONObject: ["timestamp": "2023-11-14T22:13:20Z",
                                                               "payload": ["rate_limits": limits]])
        return SessionLogParser().records(in: String(decoding: data, as: UTF8.self), fileModifiedAt: now)
    }

    private func sqliteWindow(_ slot: String, minutes: Int) -> String {
        "\"x-codex-\(slot)-used-percent\":34,\"x-codex-\(slot)-window-minutes\":\(minutes),\"x-codex-\(slot)-reset-at\":\(now.addingTimeInterval(minutes == 300 ? 1000 : 500_000).timeIntervalSince1970)"
    }
}
