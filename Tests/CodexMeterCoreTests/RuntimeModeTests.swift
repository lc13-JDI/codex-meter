import Foundation
import XCTest
@testable import CodexMeterCore

final class RuntimeModeTests: XCTestCase {
    func testProductionKeepsOriginalQuotaPreferencesDomain() {
        XCTAssertEqual(RuntimeMode.production.preferencesSuiteName, "app.codex-meter.prototype")
    }

    func testDiagnosticsHomeAloneSelectsDiagnosticsAndDisablesSideEffects() {
        let mode = RuntimeMode.resolved(
            environment: ["CODEX_METER_DIAGNOSTICS_HOME": " /tmp/artificial-home "],
            diagnosticsInstanceID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        )

        guard case .diagnostics = mode else {
            return XCTFail("Expected diagnostics mode")
        }
        XCTAssertFalse(mode.allowsUserSideEffects)
        XCTAssertNotNil(mode.preferencesSuiteName)
    }

    func testProductionDiagnosticsAndTestsUseIndependentSuites() throws {
        let productionName = "CodexMeterRuntimeProduction.\(UUID().uuidString)"
        let productionDefaults = try XCTUnwrap(UserDefaults(suiteName: productionName))
        let diagnosticA = RuntimeMode.diagnostics(UUID())
        let diagnosticB = RuntimeMode.diagnostics(UUID())
        let testA = RuntimeMode.testInstance()
        let testB = RuntimeMode.testInstance()
        let modes = [diagnosticA, diagnosticB, testA, testB]
        defer {
            productionDefaults.removePersistentDomain(forName: productionName)
            for mode in modes {
                if let name = mode.preferencesSuiteName {
                    mode.makeUserDefaults().removePersistentDomain(forName: name)
                }
            }
        }

        let production = RuntimeMode.production.makeUserDefaults(production: productionDefaults)
        let defaultsA = diagnosticA.makeUserDefaults()
        let defaultsB = diagnosticB.makeUserDefaults()
        production.set("production", forKey: "sentinel")
        defaultsA.set("diagnostic-a", forKey: "sentinel")
        defaultsB.set("diagnostic-b", forKey: "sentinel")
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let diagnosticRecord = RateLimitRecord(
            limitID: "codex",
            timestamp: now,
            fileModifiedAt: now,
            primary: RateLimitWindow(usedPercent: 25, resetsAt: 1_700_018_000, windowMinutes: 300),
            secondary: RateLimitWindow(usedPercent: 40, resetsAt: 1_700_600_000, windowMinutes: 10_080)
        )
        QuotaSnapshotCache(defaults: defaultsA).save(
            QuotaSnapshot(record: diagnosticRecord, sourceName: "诊断 A", lastRefreshAttemptAt: now)
        )

        XCTAssertEqual(production.string(forKey: "sentinel"), "production")
        XCTAssertEqual(defaultsA.string(forKey: "sentinel"), "diagnostic-a")
        XCTAssertEqual(defaultsB.string(forKey: "sentinel"), "diagnostic-b")
        XCTAssertNotEqual(diagnosticA.preferencesSuiteName, diagnosticB.preferencesSuiteName)
        XCTAssertNotEqual(testA.preferencesSuiteName, testB.preferencesSuiteName)
        XCTAssertNil(production.object(forKey: "quota.cacheVersion"))
        XCTAssertNotNil(QuotaSnapshotCache(defaults: defaultsA).load(at: now))
        XCTAssertNil(QuotaSnapshotCache(defaults: defaultsB).load(at: now))
    }
}
