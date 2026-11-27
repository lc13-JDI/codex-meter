import Foundation

public final class QuotaSnapshotCache: QuotaSnapshotCaching {
    private static let currentVersion = 3

    private let defaults: UserDefaults
    private let resolver = SnapshotResolver()
    private let validator = RateLimitRecordValidator()

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public func load(at date: Date) -> QuotaSnapshot? {
        let version = defaults.object(forKey: Key.cacheVersion).map { _ in
            defaults.integer(forKey: Key.cacheVersion)
        }
        guard version == nil || version == 2 || version == Self.currentVersion,
              let snapshot = version == Self.currentVersion ? loadVersion3() : (version == 2 ? loadVersion2() : loadLegacy()),
              isValid(snapshot, at: date) else {
            return nil
        }

        return resolver.restore(snapshot, at: date)
    }

    public func save(_ snapshot: QuotaSnapshot) {
        guard snapshot.freshness == .fresh, let dataUpdatedAt = snapshot.dataUpdatedAt else {
            return
        }

        let cached = QuotaSnapshot(
            fiveHour: snapshot.fiveHour, weekly: snapshot.weekly, planType: snapshot.planType,
            dataUpdatedAt: dataUpdatedAt, lastRefreshAttemptAt: nil,
            lastSuccessfulRefreshAt: snapshot.lastSuccessfulRefreshAt,
            sourceName: snapshot.sourceName, freshness: .fresh
        )
        guard let data = try? JSONEncoder().encode(cached) else { return }
        defaults.set(data, forKey: Key.snapshot)
        defaults.set(Self.currentVersion, forKey: Key.cacheVersion)
    }

    private func loadVersion3() -> QuotaSnapshot? {
        guard let data = defaults.data(forKey: Key.snapshot) else { return nil }
        return try? JSONDecoder().decode(QuotaSnapshot.self, from: data)
    }

    private func loadVersion2() -> QuotaSnapshot? {
        guard hasRequiredSnapshotFields,
              defaults.object(forKey: Key.dataUpdatedAt) != nil,
              let sourceName = defaults.string(forKey: Key.sourceName) else {
            return nil
        }

        let lastSuccessfulRefreshAt = defaults.object(forKey: Key.lastSuccessfulRefreshAt).map { _ in
            Date(timeIntervalSince1970: defaults.double(forKey: Key.lastSuccessfulRefreshAt))
        }
        return makeSnapshot(
            dataUpdatedAt: Date(timeIntervalSince1970: defaults.double(forKey: Key.dataUpdatedAt)),
            lastSuccessfulRefreshAt: lastSuccessfulRefreshAt,
            sourceName: sourceName
        )
    }

    private func loadLegacy() -> QuotaSnapshot? {
        guard hasRequiredSnapshotFields else { return nil }
        let dataUpdatedAt: Date
        if defaults.object(forKey: Key.dataUpdatedAt) != nil {
            dataUpdatedAt = Date(timeIntervalSince1970: defaults.double(forKey: Key.dataUpdatedAt))
        } else if defaults.object(forKey: Key.legacyLastUpdated) != nil {
            dataUpdatedAt = Date(timeIntervalSince1970: defaults.double(forKey: Key.legacyLastUpdated))
        } else {
            return nil
        }
        return makeSnapshot(
            dataUpdatedAt: dataUpdatedAt,
            lastSuccessfulRefreshAt: nil,
            sourceName: "本机缓存"
        )
    }

    private var hasRequiredSnapshotFields: Bool {
        [Key.remainingPercent, Key.weeklyRemainingPercent, Key.resetDate, Key.weeklyResetDate]
            .allSatisfy { defaults.object(forKey: $0) != nil }
    }

    private func makeSnapshot(
        dataUpdatedAt: Date,
        lastSuccessfulRefreshAt: Date?,
        sourceName: String
    ) -> QuotaSnapshot {
        QuotaSnapshot(
            remainingPercent: defaults.integer(forKey: Key.remainingPercent),
            weeklyRemainingPercent: defaults.integer(forKey: Key.weeklyRemainingPercent),
            resetDate: Date(timeIntervalSince1970: defaults.double(forKey: Key.resetDate)),
            weeklyResetDate: Date(timeIntervalSince1970: defaults.double(forKey: Key.weeklyResetDate)),
            dataUpdatedAt: dataUpdatedAt,
            lastRefreshAttemptAt: nil,
            lastSuccessfulRefreshAt: lastSuccessfulRefreshAt,
            sourceName: sourceName,
            freshness: .stale
        )
    }

    private func isValid(_ snapshot: QuotaSnapshot, at date: Date) -> Bool {
        guard snapshot.hasQuotaData,
              snapshot.dataUpdatedAt?.timeIntervalSince1970.isFinite == true,
              snapshot.lastSuccessfulRefreshAt?.timeIntervalSince1970.isFinite != false else { return false }
        return [(snapshot.fiveHour, 300), (snapshot.weekly, 10_080)].allSatisfy { window, minutes in
            guard let window else { return true }
            return (0...100).contains(window.remainingPercent) && validator.isValid(
                RateLimitWindow(usedPercent: Double(100 - window.remainingPercent),
                                resetsAt: window.resetDate.timeIntervalSince1970, windowMinutes: minutes),
                expectedWindowMinutes: minutes, now: date
            )
        }
    }

    private enum Key {
        static let snapshot = "quota.snapshot.v3"
        static let cacheVersion = "quota.cacheVersion"
        static let remainingPercent = "quota.remainingPercent"
        static let weeklyRemainingPercent = "quota.weeklyRemainingPercent"
        static let resetDate = "quota.resetDate"
        static let weeklyResetDate = "quota.weeklyResetDate"
        static let dataUpdatedAt = "quota.dataUpdatedAt"
        static let lastSuccessfulRefreshAt = "quota.lastSuccessfulRefreshAt"
        static let sourceName = "quota.sourceName"
        static let legacyLastUpdated = "quota.lastUpdated"
    }
}
