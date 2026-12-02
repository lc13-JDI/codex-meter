import Foundation

public enum RuntimeMode: Sendable, Equatable {
    case production
    case diagnostics(UUID)
    case tests(UUID)

    public static func resolved(
        environment: [String: String],
        diagnosticsInstanceID: UUID = UUID()
    ) -> RuntimeMode {
        let diagnosticsEnabled = [
            environment["CODEX_METER_DIAGNOSTICS_HOME"],
            environment["CODEX_METER_DIAGNOSTICS_FILE"]
        ].contains { value in
            guard let value else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return diagnosticsEnabled ? .diagnostics(diagnosticsInstanceID) : .production
    }

    public static func testInstance(_ id: UUID = UUID()) -> RuntimeMode {
        .tests(id)
    }

    public var allowsUserSideEffects: Bool {
        self == .production
    }

    public var preferencesSuiteName: String? {
        switch self {
        case .production:
            // Keep the original quota preferences and snapshot across the bundle ID change.
            return "app.codex-meter.prototype"
        case let .diagnostics(id):
            return "app.codex-meter.prototype.diagnostics.\(id.uuidString)"
        case let .tests(id):
            return "app.codex-meter.prototype.tests.\(id.uuidString)"
        }
    }

    public func makeUserDefaults(production: UserDefaults? = nil) -> UserDefaults {
        if self == .production, let production { return production }
        guard let defaults = UserDefaults(suiteName: preferencesSuiteName) else {
            preconditionFailure("Unable to create Codex Meter preferences suite")
        }
        return defaults
    }
}
