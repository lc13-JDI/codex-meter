import Foundation
import XCTest
@testable import CodexMeterCore

final class LiveQuotaTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    func testOfficialWeeklyResponseReplacesOldLogValue() throws {
        let result = AppServerQuotaClient(runner: StubQuery(data: try response(used: 50)), executableURL: URL(fileURLWithPath: "/fixture/codex"))
            .refresh(at: now)
        XCTAssertEqual(result.snapshot?.remainingPercent, 50)
        XCTAssertEqual(result.snapshot?.planDisplayName, "Pro Lite")
        XCTAssertNil(result.snapshot?.fiveHour)
        XCTAssertEqual(result.snapshot?.dataUpdatedAt, now)
        XCTAssertEqual(result.fingerprint?.source, .appServer)
        XCTAssertNil(result.failureDescription)
    }

    func testGroupedAggregateWinsOverModelSpecificLegacyBucket() throws {
        var object = try JSONSerialization.jsonObject(with: response(used: 50)) as! [String: Any]
        object["rateLimits"] = ["limitId": "codex_model", "primary": window(used: 10, minutes: 300)]
        let record = try AppServerQuotaParser().record(from: JSONSerialization.data(withJSONObject: object), observedAt: now)
        XCTAssertEqual(record.weekly?.usedPercent, 50)
    }

    func testLegacyAggregateAndDualWindowResponse() throws {
        let object: [String: Any] = ["rateLimits": ["limitId": "codex", "planType": "plus",
            "primary": window(used: 20, minutes: 300), "secondary": window(used: 50, minutes: 10_080)]]
        let record = try AppServerQuotaParser().record(from: JSONSerialization.data(withJSONObject: object), observedAt: now)
        XCTAssertEqual(record.fiveHour?.usedPercent, 20)
        XCTAssertEqual(record.weekly?.usedPercent, 50)
    }

    func testRejectsCorruptAndModelOnlyResponses() throws {
        let corrupt: [[String: Any]] = [
            [:], ["rateLimits": ["limitId": "codex_model", "primary": window(used: 50, minutes: 10_080)]],
            ["rateLimits": ["limitId": "codex", "primary": NSNull(), "secondary": NSNull()]],
            ["rateLimits": ["limitId": "codex", "primary": window(used: 50, minutes: 10_080), "secondary": [:]]],
            ["rateLimits": ["limitId": "codex", "primary": ["usedPercent": true, "windowDurationMins": 10080, "resetsAt": 1700500000]]],
            ["rateLimits": ["limitId": "codex", "primary": ["usedPercent": 50, "windowDurationMins": 10080, "resetsAt": 1]]]
        ]
        for object in corrupt {
            XCTAssertThrowsError(try AppServerQuotaParser().record(from: JSONSerialization.data(withJSONObject: object), observedAt: now))
        }
    }

    func testFailureIsExplicitAndNeverReturnsOldDataAsLive() {
        let client = AppServerQuotaClient(runner: FailingQuery(), executableURL: URL(fileURLWithPath: "/fixture/codex"))
        let result = client.refresh(at: now)
        XCTAssertNil(result.snapshot)
        XCTAssertNotNil(result.failureDescription)
        XCTAssertFalse(result.failureDescription?.contains("private server error") ?? true)
        XCTAssertNotNil(AppServerQuotaClient(executableURL: nil).refresh(at: now).failureDescription)
    }

    func testStartupScheduledWakeAndManualRefreshUseLiveService() {
        let local = CountingProvider()
        let live = CountingProvider()
        let provider = OnDemandQuotaProvider(local: local, live: live)
        for trigger in [RefreshTrigger.startup, .scheduled, .wake, .panelOpen] {
            _ = provider.refresh(at: now, trigger: trigger)
        }
        XCTAssertEqual(local.count, 0)
        XCTAssertEqual(live.count, 4)
        _ = provider.refresh(at: now, trigger: .manual)
        XCTAssertEqual(live.count, 5)
        XCTAssertEqual(local.count, 0)
    }

    func testBackgroundOldLogDoesNotReplaceOrMarkRecentLiveQueryFailed() throws {
        let record = try AppServerQuotaParser().record(from: response(used: 50), observedAt: now)
        let fresh = QuotaSnapshot(record: record, sourceName: "Codex 实时查询", lastRefreshAttemptAt: now)
        let old = QuotaSnapshot(fiveHour: nil,
                                weekly: QuotaWindowSnapshot(remainingPercent: 64, resetDate: now.addingTimeInterval(500_000)),
                                dataUpdatedAt: now.addingTimeInterval(-86_400), lastRefreshAttemptAt: now,
                                lastSuccessfulRefreshAt: now, sourceName: "old", freshness: .fresh)
        let resolver = SnapshotResolver()
        let preserved = resolver.resolve(previous: fresh, candidate: old, attemptedAt: now.addingTimeInterval(60))
        XCTAssertEqual(preserved.remainingPercent, 50)
        XCTAssertEqual(preserved.freshness, .fresh)
        XCTAssertEqual(preserved.lastSuccessfulRefreshAt, now)
        let aged = resolver.resolve(previous: preserved, candidate: old, attemptedAt: now.addingTimeInterval(901))
        XCTAssertEqual(aged.freshness, .stale)
        XCTAssertEqual(aged.remainingPercent, 50)
    }

    func testReadingYesterdayLogDoesNotMakeItFresh() {
        let old = QuotaSnapshot(fiveHour: nil,
                                weekly: QuotaWindowSnapshot(remainingPercent: 64, resetDate: now.addingTimeInterval(500_000)),
                                dataUpdatedAt: now.addingTimeInterval(-86_400), lastRefreshAttemptAt: now,
                                lastSuccessfulRefreshAt: now, sourceName: "old", freshness: .fresh)
        let resolved = SnapshotResolver().resolve(previous: nil, candidate: old, attemptedAt: now)
        XCTAssertEqual(resolved.freshness, .stale)
        XCTAssertEqual(resolved.dataUpdatedAt, old.dataUpdatedAt)
        XCTAssertNil(resolved.lastSuccessfulRefreshAt)
    }

    func testProcessHandshakeWithNotificationsAndUnrelatedResponses() throws {
        let data = try response(used: 50)
        let json = String(decoding: data, as: UTF8.self)
        let script = """
        #!/bin/sh
        IFS= read -r init
        case "$init" in *'"method":"initialize"'*) ;; *) exit 9 ;; esac
        printf '%s\\n' '{"method":"notice","params":{}}' '{"id":99,"result":{}}' '{"id":1,"result":{}}'
        IFS= read -r ready
        case "$ready" in *'"method":"initialized"'*) ;; *) exit 9 ;; esac
        IFS= read -r query
        case "$query" in *'"method":"account/rateLimits/read"'*) ;; *) exit 9 ;; esac
        printf '%s\\n' '{"id":2,"result":\(json)}'
        """
        try withExecutable(script) { url in
            let result = try AppServerQueryRunner(timeout: 2).readRateLimits(executableURL: url)
            let record = try AppServerQuotaParser().record(from: result, observedAt: now)
            XCTAssertEqual(record.weekly?.usedPercent, 50)
        }
    }

    func testProcessErrorIsSanitized() throws {
        let script = """
        #!/bin/sh
        IFS= read -r init
        printf '%s\\n' '{"id":1,"error":{"message":"private server error"}}'
        """
        try withExecutable(script) { url in
            let client = AppServerQuotaClient(executableURL: url)
            let result = client.refresh(at: now)
            XCTAssertNil(result.snapshot)
            XCTAssertFalse(result.failureDescription?.contains("private server error") ?? true)
        }
    }

    private let handshake = """
    #!/bin/sh
    IFS= read -r init
    echo '{"id":1,"result":{}}'
    IFS= read -r ready
    IFS= read -r query
    """

    func testTransientFailureRecoversWithOneRetryOnTheSameSession() throws {
        let json = String(decoding: try response(used: 50), as: UTF8.self)
        let script = handshake + "\n" + """
        echo '{"id":2,"error":{"code":-32603,"message":"error sending request"}}'
        IFS= read -r retry
        case "$retry" in *'"id":3'*) ;; *) exit 9 ;; esac
        echo '{"id":3,"result":\(json)}'
        """
        try withExecutable(script) { url in
            let client = AppServerQuotaClient(runner: AppServerQueryRunner(timeout: 2), executableURL: url)
            let result = client.refresh(at: now)
            XCTAssertNil(result.failureDescription)
            XCTAssertEqual(result.snapshot?.remainingPercent, 50)
        }
    }

    func testErrorsAreSanitizedAndOnlyTransientFailuresRetry() throws {
        for (code, expected) in [(401, QuotaQueryError.signInRequired), (403, .accessDenied),
                                 (429, .rateLimited), (503, .transientConnection)] {
            let tail = code == 503
                ? "IFS= read -r retry\necho '{\"id\":3,\"error\":{\"code\":503}}'\n"
                : ""
            // Any unexpected follow-up would receive a success instead of the expected failure.
            let script = handshake + "\necho '{\"id\":2,\"error\":{\"code\":\(code),\"message\":\"private\"}}'\n"
                + tail + "IFS= read -r extra\necho '{\"id\":3,\"result\":{}}'\n"
            try withExecutable(script) { url in
                XCTAssertThrowsError(try AppServerQueryRunner(timeout: 2).readRateLimits(executableURL: url)) {
                    XCTAssertEqual($0 as? QuotaQueryError, expected)
                }
            }
        }
    }

    func testSlowQuotaResponseUsesQueryBudget() throws {
        let script = handshake + "\nsleep 0.2\necho '{\"id\":2,\"result\":{}}'\n"
        try withExecutable(script) { url in
            XCTAssertNoThrow(try AppServerQueryRunner(timeout: 1).readRateLimits(executableURL: url))
            XCTAssertThrowsError(try AppServerQueryRunner(timeout: 0.1).readRateLimits(executableURL: url)) {
                XCTAssertEqual($0 as? QuotaQueryError, .timedOut)
            }
        }
    }

    func testProcessTimeoutIsBoundedEvenWhenChildIgnoresTermination() throws {
        try withExecutable("#!/bin/sh\ntrap '' TERM\nwhile :; do :; done\n") { url in
            let start = ProcessInfo.processInfo.systemUptime
            XCTAssertThrowsError(try AppServerQueryRunner(timeout: 0.1).readRateLimits(executableURL: url))
            XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 2)
        }
    }

    func testProcessExitWithoutResponseFailsWithoutHanging() throws {
        try withExecutable("#!/bin/sh\nexit 0\n") { url in
            XCTAssertThrowsError(try AppServerQueryRunner(timeout: 1).readRateLimits(executableURL: url))
        }
    }

    private func window(used: Double, minutes: Int) -> [String: Any] {
        ["usedPercent": used, "windowDurationMins": minutes,
         "resetsAt": now.addingTimeInterval(minutes == 300 ? 1000 : 500_000).timeIntervalSince1970]
    }

    private func response(used: Double) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["rateLimitsByLimitId": ["codex": ["limitId": "codex", "planType": "prolite",
            "primary": window(used: used, minutes: 10_080), "secondary": NSNull()]]])
    }

    private func withExecutable(_ script: String, action: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("CodexMeterProcessTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("fixture-codex")
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        try action(url)
    }
}

private struct StubQuery: AppServerQueryRunning {
    let data: Data
    func readRateLimits(executableURL: URL) throws -> Data { data }
}
private struct FailingQuery: AppServerQueryRunning {
    func readRateLimits(executableURL: URL) throws -> Data { throw NSError(domain: "private server error", code: 1) }
}
private final class CountingProvider: QuotaProviding, @unchecked Sendable {
    var count = 0
    func refresh(at date: Date) -> QuotaRefreshResult {
        count += 1
        return QuotaRefreshResult(snapshot: nil)
    }
}
