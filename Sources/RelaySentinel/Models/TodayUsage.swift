import Foundation

/// 最常用模型始终按全站今日明细统计。均价、缓存与倍率共用选中的那一行。
struct TodayUsage {
    let siteID: String
    let models: [ModelUsage]
    let selectedName: String?
    private let selected: ModelUsage?
    var missingSelection: Bool { selectedName != nil && selected == nil }
    let total: UsageCost
    let cost: UsageCost
    let perCall: Bool

    init(snapshot: SiteSnapshot, settings: AppSettings, selection: String?) {
        siteID = snapshot.siteID
        models = snapshot.models(for: .today).filter {
            $0.requests > 0 || $0.totalTokens > 0 || $0.actualCost > 0
        }.sorted {
            if $0.requests != $1.requests { return $0.requests > $1.requests }
            if $0.totalTokens != $1.totalTokens { return $0.totalTokens > $1.totalTokens }
            return $0.model < $1.model
        }
        let match = models.first { $0.model == selection }
        selectedName = selection
        selected = match
        total = snapshot.usageCost(.today, settings: settings)
        if let match {
            cost = snapshot.usageCost(.today, settings: settings, usage: match)
        } else if selection != nil {
            // 跨日或接口暂缺明细时保留偏好，不能把全站价格当成所选模型价格。
            cost = UsageCost(stats: .zero, rate: total.rate, usesRecharge: total.usesRecharge, nominal: [])
        } else {
            cost = total
        }
        perCall = selection.flatMap { snapshot.prices[$0] }?.isPerCall == true
    }

    var scope: String { selectedName ?? "全部模型" }
    var unit: String { perCall ? "次" : "百万 Token" }
    var price: String {
        guard perCall else { return cost.price }
        return MoneyFormat.price(selected?.averagePerRequest.map { $0 * cost.rate }, currency: "CNY")
    }

    var hasUsage: Bool {
        !models.isEmpty || total.stats.requests > 0 || total.stats.totalTokens > 0 || total.stats.actualCost > 0
    }

    var favoriteText: String {
        guard let top = models.first else {
            return hasUsage ? "站点还没提供分模型用量。" : "我还没看到用量记录。"
        }
        let byCalls = top.requests > 0
        guard byCalls || top.totalTokens > 0 else { return "暂时看不出你最常用哪个模型。" }
        let tied = models.dropFirst().first.map {
            byCalls ? top.requests == $0.requests : top.totalTokens == $0.totalTokens
        } ?? false
        let count = byCalls ? "\(top.requests) 次" : "\(TokenFormat.compact(top.totalTokens)) Token"
        if tied {
            let action = byCalls ? "调用次数" : "Token 用量"
            return "\(top.model) 的\(action)并列第一，共 \(count)。"
        }
        if byCalls { return "你最常用的是 \(top.model)，共调用 \(count)。" }
        return "\(top.model) 用量最高，共 \(count)。"
    }

    var rateText: String {
        guard let actual = cost.realized else { return "缺少计费明细，暂时无法核对倍率" }
        let charged = "实扣 " + LabelFormat.rate(actual)
        guard let low = cost.nominal.first, let high = cost.nominal.last else {
            return charged + "，暂无标称倍率"
        }
        if cost.aboveNominal { return charged + "，高于标称 " + LabelFormat.rate(high) }
        if actual < low - 0.0005 { return charged + "，低于标称 " + LabelFormat.rate(low) }
        return charged + (low == high ? "，与标称一致" : "，在标称范围内")
    }
}
