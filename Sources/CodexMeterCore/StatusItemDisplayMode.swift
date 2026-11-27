import Foundation

public enum StatusItemDisplayMode: String, CaseIterable, Sendable, Equatable {
    case percentOnly
    case percentAndReset
}

public final class StatusItemDisplayModePreference {
    public static let defaultMode: StatusItemDisplayMode = .percentOnly

    private static let key = "statusItem.displayMode"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public func load() -> StatusItemDisplayMode {
        guard let storedValue = defaults.string(forKey: Self.key),
              let mode = StatusItemDisplayMode(rawValue: storedValue) else {
            return Self.defaultMode
        }
        return mode
    }

    public func save(_ mode: StatusItemDisplayMode) {
        defaults.set(mode.rawValue, forKey: Self.key)
    }
}
