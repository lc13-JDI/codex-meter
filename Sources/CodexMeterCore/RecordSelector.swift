import Foundation

public struct RecordSelector: Sendable {
    private let validator: RateLimitRecordValidator

    public init(validator: RateLimitRecordValidator = RateLimitRecordValidator()) {
        self.validator = validator
    }

    public func bestCurrentRecord(from records: [RateLimitRecord], now: Date) -> RateLimitRecord? {
        let valid = records.filter { validator.isValid($0, now: now) }
        guard let latest = valid.max(by: {
            if $0.dataUpdatedAt != $1.dataUpdatedAt { return $0.dataUpdatedAt < $1.dataUpdatedAt }
            return $0.planType == nil && $1.planType != nil
        }) else { return nil }
        let sameLayout: (RateLimitRecord) -> Bool = {
            ($0.fiveHour != nil) == (latest.fiveHour != nil) && ($0.weekly != nil) == (latest.weekly != nil)
        }
        // Reset estimates can drift by seconds. They describe a quota window,
        // not the age of the observation; always use the newest valid values.
        let layoutBoundary = valid.filter { !sameLayout($0) }.map(\.dataUpdatedAt).max() ?? .distantPast
        let plan = valid.filter { sameLayout($0) && $0.dataUpdatedAt >= layoutBoundary && $0.planType != nil }
            .max { $0.dataUpdatedAt < $1.dataUpdatedAt }?.planType
        return latest.withPlanType(latest.planType ?? plan)
    }
}
