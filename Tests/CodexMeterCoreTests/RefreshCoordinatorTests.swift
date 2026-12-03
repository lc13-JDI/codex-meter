import Foundation
import XCTest
@testable import CodexMeterCore

@MainActor
final class RefreshCoordinatorTests: XCTestCase {
    func testCoalescedTriggersSpeakOncePerActualSuccessEvenWhenQuotaIsUnchanged() {
        let fixture = makeFixture(results: [successResult(), successResult()])
        fixture.coordinator.start()
        fixture.coordinator.request(.scheduled)
        fixture.coordinator.request(.manual)
        fixture.coordinator.request(.wake)
        fixture.coordinator.setVoiceBroadcastEnabled(true)

        XCTAssertEqual(fixture.executor.pendingCount, 1)
        XCTAssertEqual(fixture.diagnostics.coalescedCount, 3)

        fixture.executor.completeNext()

        XCTAssertEqual(fixture.provider.refreshCount, 1)
        XCTAssertEqual(fixture.cache.saved.count, 1)
        XCTAssertEqual(fixture.effects.notificationCount, 1)
        XCTAssertEqual(fixture.effects.spoken.count, 1)
        XCTAssertEqual(fixture.scheduler.scheduledIntervals, [300])
        XCTAssertEqual(fixture.executor.pendingCount, 1)

        fixture.executor.completeNext()
        XCTAssertEqual(fixture.provider.refreshCount, 2)
        XCTAssertEqual(fixture.executor.pendingCount, 0)
        XCTAssertEqual(fixture.effects.spoken.count, 2)
    }

    func testOpeningPanelJoinsRunningReadAndOpensAFreshReadWhenIdle() {
        let fixture = makeFixture(results: [successResult(), successResult()])
        fixture.coordinator.setVoiceBroadcastEnabled(true)
        fixture.coordinator.start()
        fixture.coordinator.request(.panelOpen)
        fixture.coordinator.request(.panelOpen)
        fixture.executor.completeNext()
        XCTAssertEqual(fixture.executor.pendingCount, 0)
        XCTAssertEqual(fixture.effects.spoken.count, 1)

        fixture.coordinator.request(.panelOpen)
        fixture.executor.completeNext()
        XCTAssertEqual(fixture.provider.triggers, [.startup, .panelOpen])
        XCTAssertEqual(fixture.effects.spoken.count, 2)
    }

    func testManualRefreshPublishesNewWeeklyRecordAfterRunningRead() {
        let fixture = makeFixture(results: [weeklyResult(used: 34), weeklyResult(used: 35, secondsLater: 1)])
        fixture.coordinator.start()
        fixture.coordinator.request(.manual)

        fixture.executor.completeNext()
        XCTAssertEqual(fixture.coordinator.snapshot.remainingPercent, 66)
        XCTAssertEqual(fixture.executor.pendingCount, 1)

        fixture.executor.completeNext()
        XCTAssertEqual(fixture.coordinator.snapshot.remainingPercent, 65)
        XCTAssertEqual(fixture.coordinator.snapshot.dataUpdatedAt, Date(timeIntervalSince1970: 1_700_000_001))
        XCTAssertEqual(fixture.cache.saved.last?.remainingPercent, 65)
        XCTAssertEqual(fixture.executor.pendingCount, 0)
    }

    func testRepeatedManualClicksQueueOnlyOneFollowup() {
        let fixture = makeFixture(results: [successResult(), successResult()])
        fixture.coordinator.start()
        for _ in 0..<10 {
            fixture.coordinator.request(.manual)
        }
        XCTAssertEqual(fixture.executor.pendingCount, 1)
        fixture.executor.completeNext()
        XCTAssertEqual(fixture.executor.pendingCount, 1)
        fixture.executor.completeNext()
        XCTAssertEqual(fixture.provider.refreshCount, 2)
        XCTAssertEqual(fixture.executor.pendingCount, 0)
    }

    func testManualClickDuringFollowupQueuesOneMoreRead() {
        let fixture = makeFixture(results: [successResult(), successResult(), successResult()])
        fixture.coordinator.start()
        fixture.coordinator.request(.manual)
        fixture.executor.completeNext()
        fixture.coordinator.request(.manual)
        fixture.coordinator.request(.manual)
        fixture.executor.completeNext()
        XCTAssertEqual(fixture.executor.pendingCount, 1)
        fixture.executor.completeNext()
        XCTAssertEqual(fixture.provider.refreshCount, 3)
        XCTAssertEqual(fixture.executor.pendingCount, 0)
    }

    func testManualRefreshWhileIdleStartsImmediately() {
        let fixture = makeFixture(results: [successResult(), successResult()])
        fixture.coordinator.start()
        fixture.executor.completeNext()
        fixture.coordinator.request(.manual)
        XCTAssertEqual(fixture.executor.pendingCount, 1)
        fixture.executor.completeNext()
        XCTAssertEqual(fixture.provider.refreshCount, 2)
        XCTAssertEqual(fixture.executor.pendingCount, 0)
    }

    func testQueuedManualRefreshRunsImmediatelyAfterFailure() {
        let fixture = makeFixture(results: [QuotaRefreshResult(snapshot: nil), successResult()])
        fixture.coordinator.start()
        fixture.coordinator.request(.manual)
        fixture.executor.completeNext()
        XCTAssertEqual(fixture.coordinator.snapshot.freshness, .unavailable)
        XCTAssertEqual(fixture.executor.pendingCount, 1)
        fixture.executor.completeNext()
        XCTAssertEqual(fixture.coordinator.snapshot.freshness, .fresh)
        XCTAssertEqual(fixture.provider.refreshCount, 2)
    }

    func testStopCancelsQueuedManualRefreshAndRestartDoesNotReplayIt() {
        let fixture = makeFixture(results: [successResult(), successResult()])
        fixture.coordinator.start()
        fixture.coordinator.request(.manual)
        fixture.coordinator.stop()
        fixture.executor.completeNext()
        XCTAssertEqual(fixture.executor.pendingCount, 0)
        XCTAssertTrue(fixture.cache.saved.isEmpty)
        XCTAssertTrue(fixture.scheduler.scheduledIntervals.isEmpty)

        fixture.coordinator.start()
        fixture.executor.completeNext()
        XCTAssertEqual(fixture.executor.pendingCount, 0)
        XCTAssertEqual(fixture.cache.saved.count, 1)
    }

    func testVoiceDuringRunningRefreshDoesNotSpeakPreviousFreshSnapshot() {
        let cached = makeSnapshot(freshness: .fresh)
        let fixture = makeFixture(results: [successResult()], cached: cached)
        fixture.coordinator.start()

        fixture.coordinator.setVoiceBroadcastEnabled(true)
        XCTAssertTrue(fixture.effects.spoken.isEmpty)
        XCTAssertEqual(fixture.executor.pendingCount, 1)

        fixture.executor.completeNext()
        XCTAssertEqual(fixture.effects.spoken.count, 1)
        XCTAssertEqual(fixture.provider.refreshCount, 1)
    }

    func testChangingIntervalsResetsOneDeadlineAndQueriesWithVoiceOff() {
        let fixture = makeFixture(results: Array(repeating: successResult(), count: 4))
        fixture.coordinator.start()
        fixture.executor.completeNext()

        for interval in [QueryInterval.oneMinute, .tenMinutes, .fiveMinutes] {
            fixture.scheduler.advance(by: 20)
            fixture.coordinator.setQueryInterval(interval)
            XCTAssertEqual(fixture.executor.pendingCount, 0)
            fixture.scheduler.advance(by: TimeInterval(interval.rawValue * 60 - 1))
            XCTAssertEqual(fixture.executor.pendingCount, 0)
            fixture.scheduler.advance(by: 1)
            XCTAssertEqual(fixture.executor.pendingCount, 1)
            fixture.executor.completeNext()
        }
        XCTAssertEqual(fixture.provider.triggers, [.startup, .scheduled, .scheduled, .scheduled])
        XCTAssertTrue(fixture.effects.spoken.isEmpty)
    }

    func testRunningQuerySchedulesLatestIntervalFromCompletion() {
        let fixture = makeFixture(results: [successResult()])
        fixture.coordinator.start()
        fixture.coordinator.setQueryInterval(.oneMinute)
        fixture.scheduler.advance(by: 120)
        fixture.coordinator.setQueryInterval(.tenMinutes)
        XCTAssertTrue(fixture.scheduler.scheduledIntervals.isEmpty)
        XCTAssertEqual(fixture.executor.pendingCount, 1)
        fixture.executor.completeNext()
        fixture.scheduler.advance(by: 599)
        XCTAssertEqual(fixture.executor.pendingCount, 0)
        fixture.scheduler.advance(by: 1)
        XCTAssertEqual(fixture.executor.pendingCount, 1)
    }

    func testEnablingWhenIdleWaitsForSuccessAndDisablingDuringQueryStopsSpeech() {
        let fixture = makeFixture(results: Array(repeating: successResult(), count: 3))
        fixture.coordinator.start()
        fixture.executor.completeNext()
        fixture.coordinator.setVoiceBroadcastEnabled(true)
        XCTAssertTrue(fixture.effects.spoken.isEmpty)
        XCTAssertEqual(fixture.executor.pendingCount, 0)
        fixture.coordinator.request(.wake)
        fixture.executor.completeNext()
        XCTAssertEqual(fixture.effects.spoken.count, 1)
        fixture.coordinator.request(.manual)
        fixture.coordinator.setVoiceBroadcastEnabled(false)
        XCTAssertEqual(fixture.effects.stopCount, 1)
        fixture.executor.completeNext()
        XCTAssertEqual(fixture.effects.spoken.count, 1)
        XCTAssertEqual(fixture.effects.notificationCount, 3)
    }

    func testRestoredOrRetainedDisplayIsSilentUntilScheduledSuccess() {
        let cached = makeSnapshot(freshness: .fresh)
        let fixture = makeFixture(results: [
            QuotaRefreshResult(snapshot: nil, failureDescription: "synthetic failure"),
            weeklyResult(used: 90, secondsLater: -1),
            weeklyResult(used: 25, secondsLater: 600)
        ], cached: cached)
        fixture.coordinator.setVoiceBroadcastEnabled(true)
        fixture.coordinator.start()
        fixture.executor.completeNext()
        XCTAssertEqual(fixture.coordinator.refreshError, "synthetic failure")
        XCTAssertEqual(fixture.coordinator.snapshot.freshness, .fresh)
        fixture.scheduler.advance(by: 300)
        fixture.executor.completeNext()
        fixture.coordinator.refreshFreshness()
        XCTAssertEqual(fixture.coordinator.snapshot.dataUpdatedAt, cached.dataUpdatedAt)
        XCTAssertTrue(fixture.effects.spoken.isEmpty)
        fixture.scheduler.advance(by: 300)
        fixture.executor.completeNext()
        XCTAssertEqual(fixture.effects.spoken.count, 1)
    }

    func testFailuresKeepFiveMinuteRetryInterval() {
        let failures = Array(repeating: QuotaRefreshResult(snapshot: nil), count: 5)
        let fixture = makeFixture(results: failures)
        fixture.coordinator.start()

        for index in 0..<5 {
            fixture.executor.completeNext()
            if index < 4 {
                fixture.scheduler.fire()
            }
        }

        XCTAssertEqual(fixture.provider.refreshCount, 5)
        XCTAssertEqual(fixture.scheduler.scheduledIntervals, [300, 300, 300, 300, 300])
        XCTAssertEqual(fixture.coordinator.snapshot.freshness, .unavailable)
    }

    func testFailureRetainsCachedSnapshotAsStale() {
        let cached = makeSnapshot(freshness: .stale)
        let fixture = makeFixture(results: [QuotaRefreshResult(snapshot: nil)], cached: cached)

        fixture.coordinator.start()
        fixture.executor.completeNext()

        XCTAssertEqual(fixture.coordinator.snapshot.freshness, .stale)
        XCTAssertEqual(fixture.coordinator.snapshot.remainingPercent, cached.remainingPercent)
        XCTAssertTrue(fixture.cache.saved.isEmpty)
        XCTAssertEqual(fixture.effects.notificationCount, 0)
        XCTAssertTrue(fixture.effects.spoken.isEmpty)
    }

    func testStopCancelsSchedulerAndIgnoresLateCompletion() {
        let fixture = makeFixture(results: [successResult()])
        fixture.coordinator.start()
        fixture.coordinator.stop()
        fixture.executor.completeNext()

        XCTAssertEqual(fixture.coordinator.snapshot.freshness, .unavailable)
        XCTAssertTrue(fixture.cache.saved.isEmpty)
        XCTAssertGreaterThanOrEqual(fixture.scheduler.cancelCount, 2)
    }

    func testDisplayClockTicksWithoutProviderAccess() {
        let clock = FakeClock(now: Date(timeIntervalSince1970: 1_700_000_030))
        let scheduler = FakeScheduler(clock: clock)
        let provider = FakeProvider(results: [])
        let displayClock = DisplayClock(clock: clock, scheduler: scheduler)
        var updates: [Date] = []
        displayClock.onChange = { updates.append($0) }

        displayClock.start()
        XCTAssertEqual(scheduler.scheduledIntervals, [10])
        clock.now = clock.now.addingTimeInterval(10)
        scheduler.fire()

        XCTAssertEqual(updates.count, 2)
        XCTAssertEqual(provider.refreshCount, 0)
        XCTAssertEqual(scheduler.scheduledIntervals, [10, 60])
    }

    func testStableFingerprintKeepsFiveMinuteChecks() {
        let fingerprint = makeFingerprint()
        let metrics = SourceAccessMetrics(
            cacheHitCount: 0,
            cacheMissCount: 1,
            jsonlReadCount: 0,
            sqliteQueryCount: 1
        )
        let idleSnapshot = makeSnapshot(
            freshness: .fresh,
            dataUpdatedAt: Date(timeIntervalSince1970: 1_699_999_000)
        )
        let result = QuotaRefreshResult(
            snapshot: idleSnapshot,
            fingerprint: fingerprint,
            accessMetrics: metrics
        )
        let fixture = makeFixture(results: [result, result])

        fixture.coordinator.start()
        fixture.executor.completeNext()
        fixture.scheduler.fire()
        fixture.executor.completeNext()

        XCTAssertEqual(fixture.scheduler.scheduledIntervals, [300, 300])
        XCTAssertEqual(fixture.diagnostics.completions.map(\.1), [true, false])
        XCTAssertEqual(fixture.diagnostics.completions.count, 2)
        XCTAssertTrue(metrics.accessedContent)
    }

    func testChangedQuotaOrSourceStillChecksEveryFiveMinutes() {
        let idleDataDate = Date(timeIntervalSince1970: 1_699_999_000)
        let snapshots = [
            QuotaRefreshResult(
                snapshot: makeSnapshot(freshness: .fresh, dataUpdatedAt: idleDataDate),
                fingerprint: makeFingerprint()
            ),
            QuotaRefreshResult(
                snapshot: makeSnapshot(freshness: .fresh, dataUpdatedAt: idleDataDate),
                fingerprint: makeFingerprint(usedPercent: 26)
            ),
            QuotaRefreshResult(
                snapshot: makeSnapshot(freshness: .fresh, dataUpdatedAt: idleDataDate),
                fingerprint: makeFingerprint(source: .jsonl, usedPercent: 26)
            )
        ]
        let fixture = makeFixture(results: snapshots)

        fixture.coordinator.start()
        fixture.executor.completeNext()
        fixture.scheduler.fire()
        fixture.executor.completeNext()
        fixture.scheduler.fire()
        fixture.executor.completeNext()

        XCTAssertEqual(fixture.scheduler.scheduledIntervals, [300, 300, 300])
        XCTAssertEqual(fixture.diagnostics.completions.map(\.1), [true, true, true])
    }

    func testFailureDoesNotDiscardLastSuccessfulFingerprint() {
        let idleSnapshot = makeSnapshot(
            freshness: .fresh,
            dataUpdatedAt: Date(timeIntervalSince1970: 1_699_999_000)
        )
        let fingerprint = makeFingerprint()
        let fixture = makeFixture(results: [
            QuotaRefreshResult(snapshot: idleSnapshot, fingerprint: fingerprint),
            QuotaRefreshResult(snapshot: nil),
            QuotaRefreshResult(snapshot: idleSnapshot, fingerprint: fingerprint)
        ])

        fixture.coordinator.start()
        fixture.executor.completeNext()
        fixture.scheduler.fire()
        fixture.executor.completeNext()
        fixture.scheduler.fire()
        fixture.executor.completeNext()

        XCTAssertEqual(fixture.diagnostics.completions.map(\.1), [true, false, false])
        XCTAssertEqual(fixture.scheduler.scheduledIntervals, [300, 300, 300])
    }

    func testRefreshProgressFailureAndRecoveryArePublished() {
        let fixture = makeFixture(results: [
            QuotaRefreshResult(snapshot: nil, failureDescription: "synthetic failure"), successResult()
        ])
        var states: [(Bool, String?)] = []
        fixture.coordinator.onRefreshStateChange = { states.append(($0, $1)) }
        fixture.coordinator.start()
        XCTAssertTrue(fixture.coordinator.isRefreshing)
        fixture.executor.completeNext()
        XCTAssertFalse(fixture.coordinator.isRefreshing)
        XCTAssertEqual(fixture.coordinator.refreshError, "synthetic failure")
        fixture.coordinator.request(.manual)
        XCTAssertTrue(fixture.coordinator.isRefreshing)
        XCTAssertNil(fixture.coordinator.refreshError)
        fixture.executor.completeNext()
        XCTAssertFalse(fixture.coordinator.isRefreshing)
        XCTAssertNil(fixture.coordinator.refreshError)
        XCTAssertEqual(states.map(\.0), [true, false, true, false])
    }

    func testQueuedManualTriggerReachesProviderAsManual() {
        let fixture = makeFixture(results: [successResult(), successResult()])
        fixture.coordinator.start()
        fixture.coordinator.request(.manual)
        fixture.executor.completeNext()
        fixture.executor.completeNext()
        XCTAssertEqual(fixture.provider.triggers, [.startup, .manual])
    }

    func testUnchangedQuotaRemainsFreshAcrossRepeatedFiveMinuteChecks() {
        let results = (0...6).map { weeklyResult(used: 51, secondsLater: Double($0 * 300)) }
        let fixture = makeFixture(results: results)
        fixture.coordinator.start()
        fixture.executor.completeNext()
        for index in 1...6 {
            fixture.clock.now = Date(timeIntervalSince1970: 1_700_000_000 + Double(index * 300))
            fixture.scheduler.fire()
            fixture.executor.completeNext()
            XCTAssertEqual(fixture.coordinator.snapshot.freshness, .fresh)
            XCTAssertEqual(fixture.coordinator.snapshot.remainingPercent, 49)
            XCTAssertEqual(fixture.scheduler.scheduledIntervals.last, 300)
        }
        XCTAssertEqual(fixture.provider.triggers, [.startup] + Array(repeating: .scheduled, count: 6))
    }

    func testFirstFailureStaysFreshSecondFailureMarksStaleAndSuccessResetsFailures() {
        let fixture = makeFixture(results: [weeklyResult(used: 51), QuotaRefreshResult(snapshot: nil),
            QuotaRefreshResult(snapshot: nil), weeklyResult(used: 51, secondsLater: 900), QuotaRefreshResult(snapshot: nil)])
        fixture.coordinator.start()
        fixture.executor.completeNext()
        let lastSuccess = fixture.coordinator.snapshot.lastSuccessfulRefreshAt
        fixture.clock.now = fixture.clock.now.addingTimeInterval(300)
        fixture.scheduler.fire()
        fixture.executor.completeNext()
        XCTAssertEqual(fixture.coordinator.snapshot.freshness, .fresh)
        XCTAssertEqual(fixture.coordinator.snapshot.lastSuccessfulRefreshAt, lastSuccess)
        XCTAssertEqual(fixture.cache.saved.count, 1)
        XCTAssertEqual(fixture.effects.notificationCount, 1)
        fixture.clock.now = fixture.clock.now.addingTimeInterval(300)
        fixture.scheduler.fire()
        fixture.executor.completeNext()
        XCTAssertEqual(fixture.coordinator.snapshot.freshness, .stale)
        XCTAssertEqual(fixture.coordinator.snapshot.remainingPercent, 49)
        fixture.clock.now = fixture.clock.now.addingTimeInterval(300)
        fixture.scheduler.fire()
        fixture.executor.completeNext()
        XCTAssertEqual(fixture.coordinator.snapshot.freshness, .fresh)
        fixture.clock.now = fixture.clock.now.addingTimeInterval(300)
        fixture.scheduler.fire()
        fixture.executor.completeNext()
        XCTAssertEqual(fixture.coordinator.snapshot.freshness, .fresh)
        XCTAssertEqual(fixture.cache.saved.count, 2)
    }

    func testDisplayTickMarksLongUnchangedDataStaleWithoutReadingOrWritingSources() {
        let fixture = makeFixture(results: [weeklyResult(used: 51)])
        fixture.coordinator.start()
        fixture.executor.completeNext()
        fixture.clock.now = fixture.clock.now.addingTimeInterval(900)
        fixture.coordinator.refreshFreshness()
        XCTAssertEqual(fixture.coordinator.snapshot.freshness, .fresh)
        fixture.clock.now = fixture.clock.now.addingTimeInterval(1)
        fixture.coordinator.refreshFreshness()
        XCTAssertEqual(fixture.coordinator.snapshot.freshness, .stale)
        XCTAssertEqual(fixture.provider.refreshCount, 1)
        XCTAssertEqual(fixture.cache.saved.count, 1)
    }

    private func makeFixture(
        results: [QuotaRefreshResult],
        cached: QuotaSnapshot? = nil
    ) -> Fixture {
        let clock = FakeClock(now: Date(timeIntervalSince1970: 1_700_000_000))
        let provider = FakeProvider(results: results)
        let cache = FakeCache(snapshot: cached)
        let scheduler = FakeScheduler(clock: clock)
        let diagnostics = FakeDiagnostics()
        let effects = FakeEffects()
        let executor = ControlledExecutor()
        let coordinator = RefreshCoordinator(
            provider: provider,
            clock: clock,
            cache: cache,
            scheduler: scheduler,
            diagnostics: diagnostics,
            sideEffects: effects,
            executor: executor
        )
        return Fixture(
            clock: clock,
            coordinator: coordinator,
            provider: provider,
            cache: cache,
            scheduler: scheduler,
            diagnostics: diagnostics,
            effects: effects,
            executor: executor
        )
    }

    private func successResult() -> QuotaRefreshResult {
        QuotaRefreshResult(snapshot: makeSnapshot(freshness: .fresh), fingerprint: makeFingerprint())
    }

    private func weeklyResult(used: Double, secondsLater: TimeInterval = 0) -> QuotaRefreshResult {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let record = RateLimitRecord(
            limitID: "codex", timestamp: now.addingTimeInterval(secondsLater), fileModifiedAt: now,
            primary: RateLimitWindow(usedPercent: used, resetsAt: 1_700_500_000, windowMinutes: 10_080),
            secondary: nil, planType: "prolite"
        )
        return QuotaRefreshResult(
            snapshot: QuotaSnapshot(record: record, sourceName: "fixture", lastRefreshAttemptAt: now),
            fingerprint: QuotaFingerprint(record: record, source: .jsonl)
        )
    }

    private func makeFingerprint(
        source: QuotaSourceIdentity = .sqlite,
        usedPercent: Double = 25
    ) -> QuotaFingerprint {
        let record = RateLimitRecord(
            limitID: "codex",
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            fileModifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
            primary: RateLimitWindow(usedPercent: usedPercent, resetsAt: 1_700_018_000, windowMinutes: 300),
            secondary: RateLimitWindow(usedPercent: 40, resetsAt: 1_700_600_000, windowMinutes: 10_080)
        )
        return QuotaFingerprint(record: record, source: source)!
    }

    private func makeSnapshot(
        freshness: SnapshotFreshness,
        dataUpdatedAt: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> QuotaSnapshot {
        QuotaSnapshot(
            remainingPercent: 75,
            weeklyRemainingPercent: 60,
            resetDate: Date(timeIntervalSince1970: 1_700_018_000),
            weeklyResetDate: Date(timeIntervalSince1970: 1_700_600_000),
            dataUpdatedAt: dataUpdatedAt,
            lastRefreshAttemptAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastSuccessfulRefreshAt: Date(timeIntervalSince1970: 1_700_000_000),
            sourceName: "测试",
            freshness: freshness
        )
    }
}

@MainActor
private struct Fixture {
    let clock: FakeClock
    let coordinator: RefreshCoordinator
    let provider: FakeProvider
    let cache: FakeCache
    let scheduler: FakeScheduler
    let diagnostics: FakeDiagnostics
    let effects: FakeEffects
    let executor: ControlledExecutor
}

private final class FakeClock: DateProviding, @unchecked Sendable {
    var now: Date
    init(now: Date) { self.now = now }
}

private final class FakeProvider: QuotaProviding, @unchecked Sendable {
    var results: [QuotaRefreshResult]
    var refreshCount = 0
    var triggers: [RefreshTrigger] = []
    func refresh(at date: Date, trigger: RefreshTrigger) -> QuotaRefreshResult {
        triggers.append(trigger)
        return refresh(at: date)
    }
    init(results: [QuotaRefreshResult]) { self.results = results }
    func refresh(at refreshAttemptAt: Date) -> QuotaRefreshResult {
        refreshCount += 1
        return results.removeFirst()
    }
}

private final class FakeCache: QuotaSnapshotCaching {
    let snapshot: QuotaSnapshot?
    var saved: [QuotaSnapshot] = []
    init(snapshot: QuotaSnapshot?) { self.snapshot = snapshot }
    func load(at date: Date) -> QuotaSnapshot? { snapshot }
    func save(_ snapshot: QuotaSnapshot) { saved.append(snapshot) }
}

@MainActor
private final class FakeScheduler: OneShotScheduling {
    var scheduledIntervals: [TimeInterval] = []
    var cancelCount = 0
    private let clock: FakeClock
    private var deadline: Date?
    private var action: (@MainActor () -> Void)?

    init(clock: FakeClock) { self.clock = clock }

    func advance(by seconds: TimeInterval) {
        clock.now = clock.now.addingTimeInterval(seconds)
        if let deadline, deadline <= clock.now { fire() }
    }

    func schedule(after interval: TimeInterval, tolerance: TimeInterval, action: @escaping @MainActor () -> Void) {
        XCTAssertNil(self.action, "A previous timer is still pending")
        deadline = clock.now.addingTimeInterval(interval)
        scheduledIntervals.append(interval)
        self.action = action
    }
    func cancel() {
        cancelCount += 1
        action = nil
        deadline = nil
    }
    func fire() {
        let pending = action
        action = nil
        deadline = nil
        pending?()
    }
}

@MainActor
private final class FakeDiagnostics: RefreshDiagnostics {
    var coalescedCount = 0
    var completions: [(SnapshotFreshness, Bool, TimeInterval)] = []
    func recordRequest(_ trigger: RefreshTrigger) {}
    func recordStart() {}
    func recordCoalescedRequest() { coalescedCount += 1 }
    func recordCompletion(
        freshness: SnapshotFreshness,
        quotaChanged: Bool,
        accessMetrics: SourceAccessMetrics,
        scheduledInterval: TimeInterval
    ) {
        completions.append((freshness, quotaChanged, scheduledInterval))
    }
}

@MainActor
private final class FakeEffects: RefreshSideEffecting {
    var stopCount = 0
    func stopSpeaking() { stopCount += 1 }
    var notificationCount = 0
    var spoken: [QuotaSnapshot] = []
    func evaluateNotifications(for snapshot: QuotaSnapshot, referenceDate: Date) { notificationCount += 1 }
    func speak(_ snapshot: QuotaSnapshot, referenceDate: Date) {
        guard snapshot.freshness == .fresh else { return }
        spoken.append(snapshot)
    }
}

@MainActor
private final class ControlledExecutor: RefreshExecuting {
    private var pending: [(any QuotaProviding, Date, @MainActor @Sendable (QuotaRefreshResult) -> Void)] = []
    var pendingCount: Int { pending.count }
    func execute(
        provider: any QuotaProviding,
        at date: Date,
        completion: @escaping @MainActor @Sendable (QuotaRefreshResult) -> Void
    ) {
        pending.append((provider, date, completion))
    }
    func completeNext() {
        let next = pending.removeFirst()
        next.2(next.0.refresh(at: next.1))
    }
}
