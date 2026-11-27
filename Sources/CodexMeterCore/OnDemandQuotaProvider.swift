import Foundation

/// Production refresh triggers query the official service; diagnostics inject a local provider.
public struct OnDemandQuotaProvider: QuotaProviding {
    private let local: any QuotaProviding
    private let live: any QuotaProviding

    public init(local: any QuotaProviding, live: any QuotaProviding) {
        self.local = local
        self.live = live
    }

    public func refresh(at date: Date) -> QuotaRefreshResult { local.refresh(at: date) }

    public func refresh(at date: Date, trigger: RefreshTrigger) -> QuotaRefreshResult {
        live.refresh(at: date)
    }
}

extension AppServerQuotaClient: QuotaProviding {}
