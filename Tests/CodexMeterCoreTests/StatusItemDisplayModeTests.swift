import Foundation
import XCTest
@testable import CodexMeterCore

final class StatusItemDisplayModeTests: XCTestCase {
    func testMissingAndInvalidValuesUseCompactDefault() throws {
        let fixture = try makeDefaults()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let preference = StatusItemDisplayModePreference(defaults: fixture.defaults)

        XCTAssertEqual(preference.load(), .percentOnly)
        fixture.defaults.set("unknown", forKey: "statusItem.displayMode")
        XCTAssertEqual(preference.load(), .percentOnly)
    }

    func testSelectedModeSurvivesPreferenceRecreation() throws {
        let fixture = try makeDefaults()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }

        StatusItemDisplayModePreference(defaults: fixture.defaults).save(.percentAndReset)

        XCTAssertEqual(
            StatusItemDisplayModePreference(defaults: fixture.defaults).load(),
            .percentAndReset
        )
    }

    func testRuntimeModeSuitesKeepDisplayModeIndependent() throws {
        let productionFixture = try makeDefaults()
        let diagnosticMode = RuntimeMode.diagnostics(UUID())
        let testMode = RuntimeMode.testInstance()
        let diagnosticDefaults = diagnosticMode.makeUserDefaults()
        let testDefaults = testMode.makeUserDefaults()
        defer {
            productionFixture.defaults.removePersistentDomain(forName: productionFixture.suiteName)
            if let name = diagnosticMode.preferencesSuiteName {
                diagnosticDefaults.removePersistentDomain(forName: name)
            }
            if let name = testMode.preferencesSuiteName {
                testDefaults.removePersistentDomain(forName: name)
            }
        }

        let productionDefaults = RuntimeMode.production.makeUserDefaults(
            production: productionFixture.defaults
        )
        StatusItemDisplayModePreference(defaults: productionDefaults).save(.percentAndReset)

        XCTAssertEqual(StatusItemDisplayModePreference(defaults: productionDefaults).load(), .percentAndReset)
        XCTAssertEqual(StatusItemDisplayModePreference(defaults: diagnosticDefaults).load(), .percentOnly)
        XCTAssertEqual(StatusItemDisplayModePreference(defaults: testDefaults).load(), .percentOnly)
    }

    private func makeDefaults() throws -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "CodexMeterDisplayModeTests.\(UUID().uuidString)"
        return (try XCTUnwrap(UserDefaults(suiteName: suiteName)), suiteName)
    }
}
