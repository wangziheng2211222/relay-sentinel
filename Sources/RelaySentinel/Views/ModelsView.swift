import SwiftUI

struct ModelsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var detailModel: ModelUsage?

    var body: some View {
        Group {
            if let snapshot = model.activeSnapshot {
                content(snapshot)
            } else if model.isRefreshing {
                LoadingStateView(title: "正在读取模型用量…")
            } else {
                VStack(spacing: 0) {
                    topBar
                        .padding(.horizontal, 26)
                        .padding(.top, 16)
                    Spacer()
                    EmptyStateView(
                        icon: "chart.bar.xaxis",
                        title: "还没有模型用量数据",
                        subtitle: "点击右上角刷新重试，或到“站点与设置”检查登录状态。"
                    )
                    .padding(.horizontal, 26)
                    Spacer()
                    Spacer()
                }
            }
        }
    }

    private var topBar: some View {
        PageTopBar(title: "模型消费") {
            HStack(spacing: 10) {
                LastUpdatedLabel()
                RefreshIconButton()
            }
        }
    }

    private func content(_ snapshot: SiteSnapshot) -> some View {
        let models = snapshot.models(for: model.selectedRange)
        let prices = snapshot.prices
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                topBar
                HStack(spacing: 12) {
                    RangePicker(selection: $model.selectedRange)
                    Spacer()
                    Text("目录价取可用分组最低价")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                }
                RangeSummaryStrip(snapshot: snapshot, range: model.selectedRange)
                ModelsTable(
                    models: models,
                    range: model.selectedRange,
                    prices: prices,
                    onSelect: { detailModel = $0 }
                )
            }
            .padding(.horizontal, 26)
            .padding(.top, 16)
            .padding(.bottom, 28)
        }
        .sheet(item: $detailModel) { usage in
            ModelDetailSheet(usage: usage)
        }
    }

}

// MARK: - Range summary

struct RangeSummaryStrip: View {
    @EnvironmentObject private var model: AppModel
    let snapshot: SiteSnapshot
    let range: UsageRange

    private var stats: PeriodStats { snapshot.stats(for: range) }

    var body: some View {
        Panel(padding: 16, radius: 16) {
            HStack(spacing: 0) {
                SummaryCell(
                    title: "\(range.title)实际消耗",
                    value: stats.spendText,
                    subtitle: "标准价 \(MoneyFormat.usd(stats.standardCost))",
                    valueColor: Theme.accent
                )
                divider
                SummaryCell(
                    title: "请求次数",
                    value: TokenFormat.exact(Int64(stats.requests)),
                    subtitle: "平均每次 \(averagePerRequestText)"
                )
                divider
                SummaryCell(
                    title: "总 Tokens",
                    value: TokenFormat.compact(stats.totalTokens),
                    subtitle: "入 \(TokenFormat.compact(stats.inputTokens)) · 出 \(TokenFormat.compact(stats.outputTokens))"
                )
                divider
                SummaryCell(
                    title: "均价 / 百万 Token",
                    value: snapshot.usageCost(range, settings: model.settings).price,
                    subtitle: "缓存读取 " + snapshot.usageCost(range, settings: model.settings).cacheText,
                    valueColor: Theme.blue
                )
            }
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(Theme.border)
            .frame(width: 1, height: 38)
            .padding(.horizontal, 14)
    }

    private var averagePerRequestText: String {
        guard stats.requests > 0 else { return "—" }
        return MoneyFormat.usd(stats.actualCost / Double(stats.requests), decimals: 3)
    }
}

// MARK: - Table

struct ModelsTable: View {
    @EnvironmentObject private var model: AppModel
    let models: [ModelUsage]
    let range: UsageRange
    let prices: [String: ModelPriceQuote]
    let onSelect: (ModelUsage) -> Void

    @State private var hoveredID: String?

    private enum Col {
        static let model: CGFloat = 224
        static let spend: CGFloat = 120
        static let tokens: CGFloat = 116
        static let price: CGFloat = 92
        static let cacheReadMax: CGFloat = 180
        static let gap: CGFloat = 10
    }

    private var totalSpend: Double {
        max(models.reduce(0) { $0 + $1.actualCost }, 0.000_001)
    }

    var body: some View {
        Panel(padding: 0, radius: 18) {
            VStack(spacing: 0) {
                header
                if models.isEmpty {
                    EmptyStateView(
                        icon: "chart.bar",
                        title: "\(range.title)还没有调用记录",
                        subtitle: "切换时间范围，或稍后再刷新看看。"
                    )
                } else {
                    Divider().overlay(Theme.border)
                    VStack(spacing: 0) {
                        ForEach(Array(models.enumerated()), id: \.element.id) { index, item in
                            row(item, index: index)
                            if index < models.count - 1 {
                                Divider()
                                    .overlay(Theme.border.opacity(0.6))
                                    .padding(.leading, 60)
                            }
                        }
                    }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: Col.gap) {
            Text("模型")
                .frame(width: Col.model, alignment: .leading)
            Text("实际消耗 · 占比")
                .frame(width: Col.spend, alignment: .leading)
            Text("Token · 实测均价")
                .frame(width: Col.tokens, alignment: .leading)
            Text("输入 / 百万")
                .frame(width: Col.price, alignment: .leading)
            Text("输出 / 百万")
                .frame(width: Col.price, alignment: .leading)
            Text("缓存读 / 百万")
                .frame(minWidth: Col.price, maxWidth: Col.cacheReadMax, alignment: .leading)
            Spacer(minLength: 0)
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(Theme.textTertiary)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private func row(_ item: ModelUsage, index: Int) -> some View {
        let quote = prices[item.model]
        let platform = quote?.platform ?? ""
        let share = item.actualCost / totalSpend
        let hovered = hoveredID == item.id
        return Button {
            onSelect(item)
        } label: {
            HStack(spacing: Col.gap) {
                HStack(spacing: 9) {
                    PlatformMark(platform: platform, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.model)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(modelSubtitle(quote, item: item))
                            .font(.system(size: 10.5))
                            .foregroundStyle(quote == nil ? Theme.orange : Theme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(width: Col.model, alignment: .leading)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text((item.hasActualCost ?? (item.actualCost > 0)) ? MoneyFormat.price(item.actualCost) : "—")
                            .font(.number(12.5, .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text((item.hasActualCost ?? (item.actualCost > 0)) ? String(format: "%.1f%%", share * 100) : "")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    ShareBar(value: share, tint: quote.map { Theme.platformColor($0.platform) } ?? Theme.accent, height: 3.5)
                }
                .frame(width: Col.spend, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.totalTokens > 0 ? TokenFormat.compact(item.totalTokens) : "—")
                        .font(.number(12.5, .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Text(measuredPrice(item, quote: quote))
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
                .frame(width: Col.tokens, alignment: .leading)

                priceCell(quote, column: .input)
                    .frame(width: Col.price, alignment: .leading)
                priceCell(quote, column: .output)
                    .frame(width: Col.price, alignment: .leading)
                priceCell(quote, column: .cacheRead)
                    .frame(minWidth: Col.price, maxWidth: Col.cacheReadMax, alignment: .leading)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(hovered ? Theme.hover : Color.clear)
                    .padding(.horizontal, 6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredID = hovering ? item.id : (hoveredID == item.id ? nil : hoveredID)
        }
        .help("点击查看 \(item.model) 的详细价格")
    }

    private func measuredPrice(_ item: ModelUsage, quote: ModelPriceQuote?) -> String {
        if quote?.isPerCall == true { return "按次计费" }
        guard let cost = model.activeSnapshot?.usageCost(range, settings: model.settings, usage: item),
              cost.cnyPerMillion != nil else { return "—" }
        return cost.price + " / 百万"
    }

    private func modelSubtitle(_ quote: ModelPriceQuote?, item: ModelUsage) -> String {
        guard let quote else { return "暂无报价 · \(item.requests) 次请求" }
        if quote.isPerCall {
            return "按次计费 · \(quote.isBasePrice ? "基准价" : groupLabel(quote))"
        }
        if quote.isBasePrice {
            return "基准价（未匹配到分组价）· \(quote.platform.isEmpty ? "未知平台" : LabelFormat.platformName(quote.platform))"
        }
        return "\(groupLabel(quote)) · \(item.requests) 次"
    }

    private func groupLabel(_ quote: ModelPriceQuote) -> String {
        let name = LabelFormat.shortGroupName(quote.groupName ?? "")
        let rate = LabelFormat.rate(quote.effectiveRate)
        return name.isEmpty ? rate : "\(name) \(rate)"
    }

    private enum PriceColumn {
        case input, output, cacheRead
    }

    @ViewBuilder
    private func priceCell(_ quote: ModelPriceQuote?, column: PriceColumn) -> some View {
        if let quote {
            if quote.isPerCall {
                switch column {
                case .input:
                    Text(quote.callUnitPrice.map { "\(MoneyFormat.price($0, currency: quote.currency)) / 次" } ?? "—")
                        .font(.number(12, .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                default:
                    Text("按次")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                }
            } else if let token = quote.token {
                switch column {
                case .input:
                    priceValue(token.input, currency: quote.currency)
                case .output:
                    priceValue(token.output, currency: quote.currency)
                case .cacheRead:
                    priceValue(token.cacheRead, currency: quote.currency)
                }
            } else {
                Text("—")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
            }
        } else {
            switch column {
            case .input:
                Text("暂无报价")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
            default:
                Text("—")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
    }

    private func priceValue(_ value: Double?, currency: String) -> some View {
        Text(value.map { MoneyFormat.price($0, currency: currency) } ?? "—")
            .font(.number(12, .semibold))
            .foregroundStyle(Theme.textPrimary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }
}