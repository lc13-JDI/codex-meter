import Foundation

public struct SnapshotResolver: Sendable {
    public init() {}

    public func resolve(
        previous: QuotaSnapshot?,
        candidate: QuotaSnapshot?,
        attemptedAt: Date,
        consecutiveFailures: Int = 1
    ) -> QuotaSnapshot {
        if let candidate, candidate.hasQuotaData {
            if let previous, previous.hasQuotaData,
               (candidate.dataUpdatedAt ?? .distantPast) < (previous.dataUpdatedAt ?? .distantPast) {
                return copy(previous,
                            freshness: isExpired(previous, at: attemptedAt) ? .expired
                                : (isOld(previous, at: attemptedAt) ? .stale : previous.freshness),
                            lastRefreshAttemptAt: attemptedAt,
                            lastSuccessfulRefreshAt: previous.lastSuccessfulRefreshAt)
            }
            let freshness: SnapshotFreshness = isExpired(candidate, at: attemptedAt) ? .expired
                : (isOld(candidate, at: attemptedAt) ? .stale : .fresh)
            return copy(candidate, freshness: freshness, lastRefreshAttemptAt: attemptedAt,
                        lastSuccessfulRefreshAt: freshness == .fresh ? attemptedAt : previous?.lastSuccessfulRefreshAt)
        }

        guard let previous, previous.hasQuotaData else {
            return .unavailable(lastRefreshAttemptAt: attemptedAt)
        }

        return copy(
            previous,
            freshness: isExpired(previous, at: attemptedAt) ? .expired
                : (consecutiveFailures >= RefreshPolicy.failureThreshold || isOld(previous, at: attemptedAt)
                   || previous.freshness != .fresh ? .stale : .fresh),
            lastRefreshAttemptAt: attemptedAt,
            lastSuccessfulRefreshAt: previous.lastSuccessfulRefreshAt
        )
    }

    public func restore(_ snapshot: QuotaSnapshot, at date: Date) -> QuotaSnapshot {
        copy(
            snapshot,
            freshness: isExpired(snapshot, at: date) ? .expired
                : (isOld(snapshot, at: date) || snapshot.lastSuccessfulRefreshAt == nil
                   || snapshot.freshness != .fresh ? .stale : .fresh),
            lastRefreshAttemptAt: nil,
            lastSuccessfulRefreshAt: snapshot.lastSuccessfulRefreshAt
        )
    }

    public func age(_ snapshot: QuotaSnapshot, at date: Date) -> QuotaSnapshot {
        let freshness: SnapshotFreshness = isExpired(snapshot, at: date) ? .expired
            : (snapshot.hasQuotaData && isOld(snapshot, at: date) ? .stale : snapshot.freshness)
        return copy(snapshot, freshness: freshness, lastRefreshAttemptAt: snapshot.lastRefreshAttemptAt,
                    lastSuccessfulRefreshAt: snapshot.lastSuccessfulRefreshAt)
    }

    private func isOld(_ snapshot: QuotaSnapshot, at date: Date) -> Bool {
        guard let dataUpdatedAt = snapshot.dataUpdatedAt else { return true }
        return date.timeIntervalSince(dataUpdatedAt) > RefreshPolicy.staleAfter
    }

    public func isExpired(_ snapshot: QuotaSnapshot, at date: Date) -> Bool {
        [snapshot.fiveHour, snapshot.weekly].compactMap { $0 }.contains { $0.resetDate <= date }
    }

    private func copy(
        _ snapshot: QuotaSnapshot,
        freshness: SnapshotFreshness,
        lastRefreshAttemptAt: Date?,
        lastSuccessfulRefreshAt: Date?
    ) -> QuotaSnapshot {
        QuotaSnapshot(
            fiveHour: snapshot.fiveHour,
            weekly: snapshot.weekly,
            planType: snapshot.planType,
            dataUpdatedAt: snapshot.dataUpdatedAt,
            lastRefreshAttemptAt: lastRefreshAttemptAt,
            lastSuccessfulRefreshAt: lastSuccessfulRefreshAt,
            sourceName: snapshot.sourceName,
            freshness: freshness
        )
    }
}
