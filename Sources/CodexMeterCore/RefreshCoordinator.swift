import Foundation

public protocol QuotaProviding: Sendable {
    func refresh(at refreshAttemptAt: Date) -> QuotaRefreshResult
    func refresh(at refreshAttemptAt: Date, trigger: RefreshTrigger) -> QuotaRefreshResult
}

public extension QuotaProviding {
    func refresh(at refreshAttemptAt: Date, trigger: RefreshTrigger) -> QuotaRefreshResult {
        refresh(at: refreshAttemptAt)
    }
}

private struct TriggeredQuotaProvider: QuotaProviding {
    let provider: any QuotaProviding
    let trigger: RefreshTrigger
    func refresh(at date: Date) -> QuotaRefreshResult { provider.refresh(at: date, trigger: trigger) }
}

public protocol QuotaSnapshotCaching: AnyObject {
    func load(at date: Date) -> QuotaSnapshot?
    func save(_ snapshot: QuotaSnapshot)
}

@MainActor
public protocol OneShotScheduling: AnyObject {
    func schedule(
        after interval: TimeInterval,
        tolerance: TimeInterval,
        action: @escaping @MainActor () -> Void
    )
    func cancel()
}

@MainActor
public protocol RefreshExecuting: AnyObject {
    func execute(
        provider: any QuotaProviding,
        at date: Date,
        completion: @escaping @MainActor @Sendable (QuotaRefreshResult) -> Void
    )
}

@MainActor
public protocol RefreshDiagnostics: AnyObject {
    func recordRequest(_ trigger: RefreshTrigger)
    func recordStart()
    func recordCoalescedRequest()
    func recordCompletion(
        freshness: SnapshotFreshness,
        quotaChanged: Bool,
        accessMetrics: SourceAccessMetrics,
        scheduledInterval: TimeInterval
    )
}

@MainActor
public protocol RefreshSideEffecting: AnyObject {
    func evaluateNotifications(for snapshot: QuotaSnapshot, referenceDate: Date)
    func speak(_ snapshot: QuotaSnapshot, referenceDate: Date)
}

@MainActor
public final class RefreshCoordinator {
    public private(set) var snapshot: QuotaSnapshot
    public var onSnapshotChange: ((QuotaSnapshot) -> Void)?
    public private(set) var isRefreshing = false
    public private(set) var refreshError: String?
    public var onRefreshStateChange: ((Bool, String?) -> Void)?

    private let provider: any QuotaProviding
    private let clock: any DateProviding
    private let cache: any QuotaSnapshotCaching
    private let scheduler: any OneShotScheduling
    private let diagnostics: any RefreshDiagnostics
    private let sideEffects: any RefreshSideEffecting
    private let executor: any RefreshExecuting
    private let resolver: SnapshotResolver
    private let policy: RefreshPolicy
    private var gate = RefreshRequestGate()
    private var consecutiveFailures = 0
    private var pendingVoiceBroadcast = false
    private var pendingManualRefresh = false
    private var lastFingerprint: QuotaFingerprint?
    private var generation = 0
    private var isStopped = true

    public init(
        provider: any QuotaProviding,
        clock: any DateProviding,
        cache: any QuotaSnapshotCaching,
        scheduler: any OneShotScheduling,
        diagnostics: any RefreshDiagnostics,
        sideEffects: any RefreshSideEffecting,
        executor: any RefreshExecuting,
        resolver: SnapshotResolver = SnapshotResolver(),
        policy: RefreshPolicy = RefreshPolicy()
    ) {
        self.provider = provider
        self.clock = clock
        self.cache = cache
        self.scheduler = scheduler
        self.diagnostics = diagnostics
        self.sideEffects = sideEffects
        self.executor = executor
        self.resolver = resolver
        self.policy = policy
        self.snapshot = cache.load(at: clock.now) ?? .unavailable()
    }

    public func start() {
        isStopped = false
        request(.startup)
    }

    public func requestVoiceBroadcast() {
        let now = clock.now
        if gate.isRefreshing {
            pendingVoiceBroadcast = true
            request(.voice)
            return
        }
        guard policy.shouldRefreshForVoice(snapshot: snapshot, now: now) else {
            sideEffects.speak(snapshot, referenceDate: now)
            return
        }
        pendingVoiceBroadcast = true
        request(.voice)
    }

    public func request(_ trigger: RefreshTrigger) {
        guard !isStopped else { return }
        let attemptedAt = clock.now
        diagnostics.recordRequest(trigger)
        guard gate.request(trigger, at: attemptedAt) else {
            if trigger == .manual, gate.isRefreshing {
                pendingManualRefresh = true
            }
            diagnostics.recordCoalescedRequest()
            return
        }

        isRefreshing = true
        refreshError = nil
        onRefreshStateChange?(isRefreshing, refreshError)
        diagnostics.recordStart()
        scheduler.cancel()
        generation += 1
        let requestGeneration = generation
        executor.execute(provider: TriggeredQuotaProvider(provider: provider, trigger: trigger), at: attemptedAt) { [weak self] result in
            guard let self,
                  !self.isStopped,
                  requestGeneration == self.generation else { return }
            self.complete(result, attemptedAt: attemptedAt)
        }
    }

    public func stop() {
        isStopped = true
        generation += 1
        pendingVoiceBroadcast = false
        pendingManualRefresh = false
        scheduler.cancel()
        gate.finish()
        isRefreshing = false
        refreshError = nil
        onRefreshStateChange?(isRefreshing, refreshError)
    }

    public func refreshFreshness() {
        let aged = resolver.age(snapshot, at: clock.now)
        guard aged.freshness != snapshot.freshness else { return }
        snapshot = aged
        onSnapshotChange?(aged)
    }

    private func complete(_ result: QuotaRefreshResult, attemptedAt: Date) {
        let succeeded = result.snapshot?.hasQuotaData == true && result.failureDescription == nil
        if succeeded { consecutiveFailures = 0 } else { consecutiveFailures += 1 }
        let resolved = resolver.resolve(
            previous: snapshot,
            candidate: result.snapshot,
            attemptedAt: attemptedAt,
            consecutiveFailures: consecutiveFailures
        )
        snapshot = resolved
        onSnapshotChange?(resolved)

        if succeeded, resolved.freshness == .fresh {
            cache.save(resolved)
        }
        let quotaChanged: Bool
        if let fingerprint = result.fingerprint {
            quotaChanged = fingerprint != lastFingerprint
            lastFingerprint = fingerprint
        } else {
            quotaChanged = false
        }
        gate.finish()
        isRefreshing = false
        refreshError = result.failureDescription
        onRefreshStateChange?(isRefreshing, refreshError)
        if succeeded, resolved.freshness == .fresh {
            sideEffects.evaluateNotifications(for: resolved, referenceDate: attemptedAt)
        }
        if pendingVoiceBroadcast, succeeded, resolved.freshness == .fresh {
            pendingVoiceBroadcast = false
            sideEffects.speak(resolved, referenceDate: attemptedAt)
        } else {
            pendingVoiceBroadcast = false
        }
        scheduleNextRefresh(quotaChanged: quotaChanged, accessMetrics: result.accessMetrics)
        if pendingManualRefresh {
            pendingManualRefresh = false
            request(.manual)
        }
    }

    private func scheduleNextRefresh(quotaChanged: Bool, accessMetrics: SourceAccessMetrics) {
        let interval = policy.nextInterval(
            snapshot: snapshot,
            quotaChanged: quotaChanged,
            consecutiveFailures: consecutiveFailures,
            now: clock.now
        )
        diagnostics.recordCompletion(
            freshness: snapshot.freshness,
            quotaChanged: quotaChanged,
            accessMetrics: accessMetrics,
            scheduledInterval: interval
        )
        scheduler.schedule(
            after: interval,
            tolerance: min(interval * 0.02, 5)
        ) { [weak self] in
            self?.request(.scheduled)
        }
    }
}

@MainActor
public final class DisplayClock {
    public private(set) var referenceDate: Date
    public var onChange: ((Date) -> Void)?

    private let clock: any DateProviding
    private let scheduler: any OneShotScheduling
    private var isRunning = false

    public init(clock: any DateProviding, scheduler: any OneShotScheduling) {
        self.clock = clock
        self.scheduler = scheduler
        self.referenceDate = clock.now
    }

    public func start() {
        isRunning = true
        refreshNow()
    }

    public func refreshNow() {
        referenceDate = clock.now
        onChange?(referenceDate)
        guard isRunning else { return }
        scheduler.cancel()
        let remainder = referenceDate.timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
        let interval = remainder == 0 ? 60 : 60 - remainder
        scheduler.schedule(after: interval, tolerance: 1) { [weak self] in
            self?.refreshNow()
        }
    }

    public func stop() {
        isRunning = false
        scheduler.cancel()
    }
}
