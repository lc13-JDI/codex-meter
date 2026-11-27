import Foundation

/// A source read keeps its records intact until selection across both sources.
public struct QuotaSourceBatch: Sendable {
    public let records: [RateLimitRecord]
    public let source: QuotaSourceIdentity
    public let sourceName: String
    public let accessMetrics: SourceAccessMetrics

    public init(records: [RateLimitRecord], source: QuotaSourceIdentity, sourceName: String,
                accessMetrics: SourceAccessMetrics = .zero) {
        self.records = records
        self.source = source
        self.sourceName = sourceName
        self.accessMetrics = accessMetrics
    }

    public static func resolve(_ batches: [QuotaSourceBatch], at date: Date) -> QuotaRefreshResult {
        let metrics = batches.reduce(SourceAccessMetrics.zero) { $0.adding($1.accessMetrics) }
        guard let record = RecordSelector().bestCurrentRecord(from: batches.flatMap(\.records), now: date),
              let batch = batches.first(where: { batch in
                  batch.records.contains {
                      $0.timestamp == record.timestamp && $0.fileModifiedAt == record.fileModifiedAt
                          && $0.primary == record.primary && $0.secondary == record.secondary
                  }
              }) else {
            return QuotaRefreshResult(snapshot: nil, accessMetrics: metrics)
        }
        return QuotaRefreshResult(
            snapshot: QuotaSnapshot(record: record, sourceName: batch.sourceName, lastRefreshAttemptAt: date),
            fingerprint: QuotaFingerprint(record: record, source: batch.source), accessMetrics: metrics
        )
    }
}
