import Foundation
import XCTest
@testable import CodexMeterCore

final class SnapshotResolverTests: XCTestCase {
    private let resolver = SnapshotResolver()
    private let initialAttempt = Date(timeIntervalSince1970: 1_700_000_100)

    func testSingleFailurePreservesRecentValuesWithoutMarkingStale() {
        let previous = makeSnapshot()
        let failedAttempt = Date(timeIntervalSince1970: 1_700_000_200)

        let result = resolver.resolve(previous: previous, candidate: nil, attemptedAt: failedAttempt)

        XCTAssertEqual(result.freshness, .fresh)
        XCTAssertEqual(result.remainingPercent, previous.remainingPercent)
        XCTAssertEqual(result.weeklyRemainingPercent, previous.weeklyRemainingPercent)
        XCTAssertEqual(result.resetDate, previous.resetDate)
        XCTAssertEqual(result.weeklyResetDate, previous.weeklyResetDate)
        XCTAssertEqual(result.dataUpdatedAt, previous.dataUpdatedAt)
        XCTAssertEqual(result.sourceName, previous.sourceName)
        XCTAssertEqual(result.lastRefreshAttemptAt, failedAttempt)
        XCTAssertEqual(result.lastSuccessfulRefreshAt, initialAttempt)
    }

    func testConsecutiveFailuresOnlyUpdateAttemptTime() {
        let firstFailure = resolver.resolve(
            previous: makeSnapshot(),
            candidate: nil,
            attemptedAt: Date(timeIntervalSince1970: 1_700_000_200)
        )
        let secondAttempt = Date(timeIntervalSince1970: 1_700_000_300)

        let secondFailure = resolver.resolve(previous: firstFailure, candidate: nil, attemptedAt: secondAttempt,
                                             consecutiveFailures: 2)

        XCTAssertEqual(secondFailure.freshness, .stale)
        XCTAssertEqual(secondFailure.lastRefreshAttemptAt, secondAttempt)
        XCTAssertEqual(secondFailure.lastSuccessfulRefreshAt, initialAttempt)
        XCTAssertEqual(secondFailure.dataUpdatedAt, firstFailure.dataUpdatedAt)
    }

    func testPrimaryOrSecondaryExpirationMarksSnapshotExpired() {
        let now = Date(timeIntervalSince1970: 1_700_000_500)
        let primaryExpired = makeSnapshot(primaryResetAt: 1_700_000_400)
        let secondaryExpired = makeSnapshot(secondaryResetAt: 1_700_000_400)

        XCTAssertEqual(
            resolver.resolve(previous: primaryExpired, candidate: nil, attemptedAt: now).freshness,
            .expired
        )
        XCTAssertEqual(
            resolver.resolve(previous: secondaryExpired, candidate: nil, attemptedAt: now).freshness,
            .expired
        )
    }

    func testExpiredCandidateIsNeverMarkedFresh() {
        let now = Date(timeIntervalSince1970: 1_700_000_500)
        let candidate = makeSnapshot(primaryResetAt: 1_700_000_400)

        let result = resolver.resolve(previous: nil, candidate: candidate, attemptedAt: now)

        XCTAssertEqual(result.freshness, .expired)
    }

    func testFailureWithoutHistoryIsUnavailable() {
        let attempt = Date(timeIntervalSince1970: 1_700_000_200)

        let result = resolver.resolve(previous: nil, candidate: nil, attemptedAt: attempt)

        XCTAssertEqual(result.freshness, .unavailable)
        XCTAssertNil(result.dataUpdatedAt)
        XCTAssertEqual(result.lastRefreshAttemptAt, attempt)
    }

    func testSuccessfulCandidateReplacesStaleSnapshot() {
        let stale = resolver.resolve(
            previous: makeSnapshot(remainingPercent: 75),
            candidate: nil,
            attemptedAt: Date(timeIntervalSince1970: 1_700_000_200), consecutiveFailures: 2
        )
        let candidate = makeSnapshot(remainingPercent: 55)
        let successAt = Date(timeIntervalSince1970: 1_700_000_300)

        let result = resolver.resolve(previous: stale, candidate: candidate, attemptedAt: successAt)

        XCTAssertEqual(result.freshness, .fresh)
        XCTAssertEqual(result.remainingPercent, 55)
        XCTAssertEqual(result.lastRefreshAttemptAt, successAt)
        XCTAssertEqual(result.lastSuccessfulRefreshAt, successAt)
    }

    private func makeSnapshot(
        remainingPercent: Int = 75,
        primaryResetAt: TimeInterval = 1_900_001_000,
        secondaryResetAt: TimeInterval = 1_900_010_000
    ) -> QuotaSnapshot {
        QuotaSnapshot(
            remainingPercent: remainingPercent,
            weeklyRemainingPercent: 60,
            resetDate: Date(timeIntervalSince1970: primaryResetAt),
            weeklyResetDate: Date(timeIntervalSince1970: secondaryResetAt),
            dataUpdatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastRefreshAttemptAt: initialAttempt,
            lastSuccessfulRefreshAt: initialAttempt,
            sourceName: "测试来源",
            freshness: .fresh
        )
    }
}
