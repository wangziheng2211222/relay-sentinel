import SwiftUI

struct ModelDetailSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let usage: ModelUsage

    private var snapshot: SiteSnapshot? { model.activeSnapshot }
    private var quote: ModelPriceQuote? { snapshot?.prices[usage.model] }
    private var range: UsageRange { model.selectedRange }
    private var periodStats: PeriodStats { snapshot?.stats(for: range) ?? .zero }

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                Divider().overlay(Theme.border)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        usageStrip
                        priceContent
                    }
                    .padding(22)
                }
            }
        }
        .frame(width: 650, height: 640)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            PlatformMark(platform: quote?.platform ?? "", size: 40)
            VStack(alignment: .leading, spacing: 4) {
                Text(usage.model)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    if let quote {
                        Pill(LabelFormat.platformName(quote.platform), color: Theme.platformColor(quote.platform))
                        Pill(LabelFormat.billingMode(quote.billingMode), color: Theme.blue)
                        if !quote.currency.isEmpty {
                            Pill(quote.currency.uppercased(), color: Theme.textSecondary)
                        }
                    } else {
                        Pill("暂无报价", color: Theme.orange)
                    }
                }
            }
            Spacer()
            Button {
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                    model.startVerification(for: usage.model)
                }
            } label: {
                Label("验真此模型", systemImage: "checkmark.shield.fill")
            }
            .buttonStyle(PrimaryButtonStyle(compact: true))
            .help("用黑盒探针检查这个模型是否被替换、降智或虚报 Token 计费")
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Theme.card))
                    .overlay(Circle().strokeBorder(Theme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
    }

    // MARK: - Usage

    private var usageStrip: some View {
        let cost = snapshot?.usageCost(range, settings: model.settings, usage: usage)
        return Panel(padding: 14, radius: 14) {
            HStack(spacing: 0) {
                SummaryCell(
                    title: "\(range.title)实际消耗",
                    value: cost?.stats.spendText ?? "—",
                    subtitle: "标准价 \(MoneyFormat.usd(usage.standardCost))",
                    valueColor: Theme.accent
                )
                stripDivider
                SummaryCell(
                    title: "请求次数",
                    value: TokenFormat.exact(Int64(usage.requests)),
                    subtitle: "平均每次 \(usage.averagePerRequest.map { MoneyFormat.usd($0, decimals: 3) } ?? "—")"
                )
                stripDivider
                SummaryCell(
                    title: "总 Tokens",
                    value: TokenFormat.compact(usage.totalTokens),
                    subtitle: "精确 \(TokenFormat.exact(usage.totalTokens))"
                )
                stripDivider
                SummaryCell(
                    title: quote?.isPerCall == true ? "实扣倍率" : "均价 / 百万 Token",
                    value: quote?.isPerCall == true ? LabelFormat.rate(cost?.realized) : (cost?.price ?? "—"),
                    subtitle: "缓存读取 " + (cost?.cacheText ?? "—"),
                    valueColor: Theme.blue
                )
            }
        }
    }

    private var stripDivider: some View {
        Rectangle()
            .fill(Theme.border)
            .frame(width: 1, height: 38)
            .padding(.horizontal, 10)
    }

    // MARK: - Prices

    @ViewBuilder
    private var priceContent: some View {
        if let quote {
            if quote.isPerCall {
                perCallSection(quote)
            } else {
                tokenSections(quote)
            }
            if !quote.alternateGroups.isEmpty {
                alternateGroupsSection(quote)
            }
            if !quote.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                noteCard(quote.note)
            }
        } else {
            Panel(padding: 18, radius: 16) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "questionmark.circle.fill")
                        .foregroundStyle(Theme.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("站点价格目录中没有这个模型的报价")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("可能模型已下架，或者中转站使用了不同的模型名称。上面的消耗与 Token 统计仍来自真实接口数据。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.textSecondary)
                            .lineSpacing(3)
                    }
                    Spacer()
                }
            }
        }
    }

    // MARK: Token billing

    @ViewBuilder
    private func tokenSections(_ quote: ModelPriceQuote) -> some View {
        if quote.isBasePrice, let token = quote.token {
            priceCard(
                title: "基准价",
                subtitle: "未匹配到你的 API Key 分组，展示站点基准价",
                tag: "基准价",
                tagColor: Theme.orange,
                token: token,
                threshold: quote.longContextThreshold,
                longContext: quote.longContext,
                highlighted: true,
                currency: quote.currency
            )
        } else if let token = quote.token {
            priceCard(
                title: "你的分组价",
                subtitle: "按 API Key 所属分组匹配，已计入倍率折扣",
                tag: "\(LabelFormat.shortGroupName(quote.groupName ?? "分组")) \(LabelFormat.rate(quote.effectiveRate))",
                tagColor: Theme.accent,
                token: token,
                threshold: quote.longContextThreshold,
                longContext: quote.longContext,
                highlighted: true,
                currency: quote.currency
            )
        }

        if !quote.isBasePrice, quote.baseToken != nil || quote.baseCallUnitPrice != nil {
            basePriceCard(quote)
        }

        if let official = quote.officialToken {
            officialPriceCard(token: official, currency: quote.officialCurrency ?? "USD")
        }
    }

    private func basePriceCard(_ quote: ModelPriceQuote) -> some View {
        Panel(padding: 16, radius: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("基准价")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Pill("折扣前", color: Theme.textSecondary)
                    Spacer()
                    if quote.longContextThreshold != nil {
                        Text("长上下文阈值 \(TokenFormat.exact(Int64(quote.longContextThreshold ?? 0))) tokens")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                if let baseToken = quote.baseToken {
                    tokenColumns(baseToken, currency: quote.currency)
                    if let baseLong = quote.baseLongContext {
                        longDivider
                        longContextColumns(baseLong, threshold: quote.baseLongContextThreshold, currency: quote.currency)
                    }
                } else if let call = quote.baseCallUnitPrice {
                    HStack {
                        Text(quote.baseCallDescription ?? "按次调用")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.textSecondary)
                        Spacer()
                        Text("\(MoneyFormat.price(call, currency: quote.currency)) / 次")
                            .font(.number(14, .semibold))
                            .foregroundStyle(Theme.textPrimary)
                    }
                }
            }
        }
    }

    private func priceCard(
        title: String,
        subtitle: String,
        tag: String,
        tagColor: Color,
        token: TokenPriceQuote,
        threshold: Int?,
        longContext: TokenPriceQuote?,
        highlighted: Bool,
        currency: String
    ) -> some View {
        Panel(padding: 18, radius: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer(minLength: 8)
                    Pill(tag, color: tagColor, icon: highlighted ? "checkmark.seal.fill" : nil)
                }

                tokenColumns(token, currency: currency)

                if let longContext {
                    longDivider
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.right.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.orange)
                        Text("长上下文价" + (threshold.map { "（超过 \(TokenFormat.exact(Int64($0))) tokens 后）" } ?? ""))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                    }
                    tokenColumns(longContext, tint: Theme.orange, currency: currency)
                } else if let threshold {
                    Text("长上下文阈值 \(TokenFormat.exact(Int64(threshold))) tokens，站点未单独给出长上下文价格。")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
        }
    }

    private var longDivider: some View {
        Rectangle()
            .fill(Theme.border.opacity(0.8))
            .frame(height: 1)
    }

    private func tokenColumns(_ token: TokenPriceQuote, tint: Color = Theme.accent, currency: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 0) {
                priceColumn("输入", token.input, tint: tint, currency: currency)
                priceColumn("输出", token.output, tint: tint, currency: currency)
                priceColumn("缓存读取", token.cacheRead, tint: tint, currency: currency)
                priceColumn("缓存写入", token.cacheWrite, tint: tint, currency: currency)
            }
            if let oneHour = token.cacheWrite1h {
                HStack(alignment: .top, spacing: 0) {
                    priceColumn("缓存写入（1h）", oneHour, tint: tint, currency: currency)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func longContextColumns(_ token: TokenPriceQuote, threshold: Int?, currency: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let threshold {
                Text("长上下文价（超过 \(TokenFormat.exact(Int64(threshold))) tokens 后）")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.orange)
            }
            HStack(alignment: .top, spacing: 0) {
                priceColumn("输入", token.input, tint: Theme.orange, currency: currency)
                priceColumn("输出", token.output, tint: Theme.orange, currency: currency)
                priceColumn("缓存读取", token.cacheRead, tint: Theme.orange, currency: currency)
                priceColumn("缓存写入", token.cacheWrite, tint: Theme.orange, currency: currency)
            }
        }
    }

    private func priceColumn(_ title: String, _ value: Double?, tint: Color, currency: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
            Text(value.map { MoneyFormat.price($0, currency: currency) } ?? "—")
                .font(.number(15, .semibold))
                .foregroundStyle(value == nil ? Theme.textTertiary : Theme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text("\(MoneyFormat.currencySymbol(currency)) / 1M")
                .font(.system(size: 9.5, weight: .regular))
                .foregroundStyle(Theme.textTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func officialPriceCard(token: TokenPriceQuote, currency: String) -> some View {
        Panel(padding: 16, radius: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("官方参考价")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Pill("官方", color: Theme.purple)
                    Spacer()
                    Text("不受分组倍率影响")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textTertiary)
                }
                tokenColumns(token, tint: Theme.purple, currency: currency)
            }
        }
    }

    // MARK: Per-call billing

    private func perCallSection(_ quote: ModelPriceQuote) -> some View {
        VStack(spacing: 12) {
            Panel(padding: 18, radius: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(quote.isBasePrice ? "基准按次价" : "你的分组按次价")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                            Text("按调用次数计费，不按 Token 数量计费")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textSecondary)
                        }
                        Spacer()
                        if quote.isBasePrice {
                            Pill("基准价", color: Theme.orange, icon: "checkmark.seal.fill")
                        } else {
                            Pill("\(LabelFormat.shortGroupName(quote.groupName ?? "分组")) \(LabelFormat.rate(quote.effectiveRate))", color: Theme.accent, icon: "checkmark.seal.fill")
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(quote.callUnitPrice.map { MoneyFormat.price($0, currency: quote.currency) } ?? "—")
                            .font(.number(28, .bold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("/ 次")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                        Spacer()
                        Text(quote.callDescription ?? "每次调用")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
            }

            if !quote.isBasePrice, let baseCall = quote.baseCallUnitPrice {
                Panel(padding: 14, radius: 14) {
                    HStack(spacing: 8) {
                        Text("基准价")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Pill("折扣前", color: Theme.textSecondary)
                        Spacer()
                        Text("\(MoneyFormat.price(baseCall, currency: quote.currency)) / 次")
                            .font(.number(14, .semibold))
                            .foregroundStyle(Theme.textPrimary)
                    }
                }
            }
        }
    }

    // MARK: Alternate groups

    private func alternateGroupsSection(_ quote: ModelPriceQuote) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("你的其他可用分组")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .padding(.leading, 2)
            VStack(spacing: 0) {
                ForEach(Array(quote.alternateGroups.enumerated()), id: \.element.id) { index, group in
                    HStack(spacing: 10) {
                        PlatformMark(platform: quote.platform, size: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(LabelFormat.shortGroupName(group.groupName))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                                .lineLimit(1)
                            Text("分组 #\(group.groupId) · 倍率 \(LabelFormat.rate(group.effectiveRate))")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        Spacer(minLength: 8)
                        Text(alternatePriceSummary(group, currency: quote.currency))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                            .multilineTextAlignment(.trailing)
                            .lineLimit(2)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    if index < quote.alternateGroups.count - 1 {
                        Divider().overlay(Theme.border.opacity(0.6)).padding(.leading, 50)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
        }
    }

    private func alternatePriceSummary(_ group: GroupPriceOption, currency: String) -> String {
        if let call = group.callUnitPrice {
            return "\(MoneyFormat.price(call, currency: currency)) / 次"
        }
        if let token = group.token {
            let input = token.input.map { MoneyFormat.price($0, currency: currency) } ?? "—"
            let output = token.output.map { MoneyFormat.price($0, currency: currency) } ?? "—"
            let cache = token.cacheRead.map { MoneyFormat.price($0, currency: currency) } ?? "—"
            return "入 \(input) · 出 \(output) · 缓存读 \(cache)"
        }
        return "暂无报价"
    }

    private func noteCard(_ note: String) -> some View {
        Panel(padding: 14, radius: 14) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "text.quote")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.top, 1)
                Text(note)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
    }

}
