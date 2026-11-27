public enum QuotaVisualLevel: Sendable, Equatable {
    case low
    case medium
    case high

    public init(remainingPercent: Int) {
        switch min(max(remainingPercent, 0), 100) {
        case 0...20:
            self = .low
        case 21...45:
            self = .medium
        default:
            self = .high
        }
    }
}
