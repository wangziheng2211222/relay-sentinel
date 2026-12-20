import Foundation

/// 扣费和 Token 均取自同一份区间数据。缓存优惠已计入扣费，不再乘一次折扣。
struct UsageCost {
    let stats: PeriodStats
    let rate: Double
    let usesRecharge: Bool
    let nominal: [Double]

    var cnyPerMillion: Double? { stats.blendedPerMillion.map { $0 * rate } }
    var price: String { MoneyFormat.price(cnyPerMillion, currency: "CNY") }
    var conversion: String {
        (usesRecharge ? "充值均价 " : "参考汇率 ") + MoneyFormat.price(rate, currency: "CNY") + "/$"
    }
    var realized: Double? {
        guard stats.standardCost > 0, stats.hasActualCost ?? (stats.actualCost > 0) else { return nil }
        return stats.actualCost / stats.standardCost
    }
    var nominalText: String {
        guard let low = nominal.first, let high = nominal.last else { return "—" }
        return low == high ? LabelFormat.rate(low) : "\(LabelFormat.rate(low))–\(LabelFormat.rate(high))"
    }
    var aboveNominal: Bool {
        guard let maxRate = nominal.last, let realized else { return false }
        return realized > maxRate + 0.0005
    }
    var cacheShare: Double? {
        guard stats.totalTokens > 0, stats.hasCacheRead ?? (stats.cacheReadTokens > 0),
              (0...stats.totalTokens).contains(stats.cacheReadTokens) else { return nil }
        return Double(stats.cacheReadTokens) / Double(stats.totalTokens)
    }
    var cacheText: String {
        cacheShare.map { String(format: "%.1f%%", $0 * 100) } ?? "—"
    }

    static func weightedPrice(_ costs: [UsageCost]) -> Double? {
        let valid = costs.filter { $0.cnyPerMillion != nil }
        let tokens = valid.reduce(0.0) { $0 + Double($1.stats.totalTokens) }
        guard tokens > 0 else { return nil }
        return valid.reduce(0.0) { $0 + $1.stats.actualCost * $1.rate } / tokens * 1_000_000
    }
}

extension SiteSnapshot {
    func usageCost(_ range: UsageRange, settings: AppSettings, usage: ModelUsage? = nil) -> UsageCost {
        let quote = usage.flatMap { prices[$0.model] }
        let period: PeriodStats
        if let usage {
            period = PeriodStats(requests: usage.requests, inputTokens: usage.inputTokens,
                                 outputTokens: usage.outputTokens, cacheCreationTokens: usage.cacheCreationTokens,
                                 cacheReadTokens: usage.cacheReadTokens, totalTokens: usage.totalTokens,
                                 standardCost: usage.standardCost, actualCost: usage.actualCost,
                                 hasActualCost: usage.hasActualCost, hasCacheRead: usage.hasCacheRead)
        } else {
            period = stats(for: range)
        }
        let useOrders = settings.useRechargeRate && !orders.isEmpty &&
            ordersSummary.totalPaid > 0 && ordersSummary.totalCredited > 0 &&
            orders.allSatisfy {
                ["CNY", "RMB"].contains($0.currency.uppercased()) && $0.refundAmount == 0 &&
                $0.payAmount > 0 && $0.amount > 0 && $0.status.uppercased() == "COMPLETED"
            }
        let rate = useOrders ? ordersSummary.totalPaid / ordersSummary.totalCredited : settings.cnyPerUSD
        var rates = userGroups.compactMap(\.rateMultiplier)
        if let quote, !quote.isBasePrice {
            rates = ([quote.effectiveRate] + quote.alternateGroups.map(\.effectiveRate)).compactMap { $0 }
        }
        return UsageCost(stats: period, rate: rate, usesRecharge: useOrders, nominal: rates.sorted())
    }
}

extension PeriodStats {
    var spendText: String {
        guard hasActualCost ?? (actualCost > 0) else { return "—" }
        return MoneyFormat.price(actualCost)
    }
}
