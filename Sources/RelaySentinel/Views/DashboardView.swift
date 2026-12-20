import SwiftUI
import Charts

struct DashboardView: View {
    @EnvironmentObject private var model: AppModel

    @State private var showAllSites = false

    var body: some View {
        Group {
            if let snapshot = model.activeSnapshot {
                let today = model.todayUsage(for: snapshot)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        PageTopBar(title: "总览") {
                            HStack(spacing: 10) {
                                LastUpdatedLabel()
                                Button { model.selectedSection = .compare } label: {
                                    Label("横向对比", systemImage: "arrow.left.arrow.right")
                                }.buttonStyle(QuietButtonStyle())
                                QuickBalanceButton()
                                RefreshIconButton()
                            }
                        }

                        HStack(spacing: 16) {
                            HeroBalanceCard(snapshot: snapshot, today: today)
                            TodayBriefCard(siteName: model.activeSite.name, today: today)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        todaySummary(snapshot, today: today)
                        SpendTrendCard(snapshot: snapshot)

                        HStack(alignment: .top, spacing: 16) {
                            TopModelsCard(snapshot: snapshot)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            RecentOrdersCard(snapshot: snapshot)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        cumulativeStats(snapshot)
                    }
                    .padding(.horizontal, 26)
                    .padding(.top, 16)
                    .padding(.bottom, 28)
                }
                .scrollIndicators(.automatic)
            } else if model.isRefreshing && model.snapshots.isEmpty {
                LoadingStateView(title: "正在从 \(model.activeSite.name) 读取余额与用量…")
            } else {
                VStack(spacing: 0) {
                    PageTopBar(title: "总览") {
                        RefreshIconButton()
                    }
                    .padding(.horizontal, 26)
                    .padding(.top, 16)
                    Spacer()
                    EmptyStateView(
                        icon: "tray",
                        title: "当前站点暂无数据",
                        subtitle: "点击右上角刷新重试，或到“站点与设置”检查登录状态与站点地址。"
                    )
                    .padding(.horizontal, 26)
                    Spacer()
                    Spacer()
                    if !model.snapshots.isEmpty {
                        cumulativeStats(nil)
                            .padding(.horizontal, 26)
                            .padding(.bottom, 28)
                    }
                }
            }
        }
    }

    private func cumulativeStats(_ snapshot: SiteSnapshot?) -> some View {
        DisclosureGroup("累计统计") {
            VStack(alignment: .leading, spacing: 12) {
                if snapshot != nil && model.sites.count > 1 {
                    Picker("统计范围", selection: $showAllSites) {
                        Text("当前站点").tag(false)
                        Text("全部站点").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 190)
                }
                if let snapshot, !showAllSites || model.sites.count == 1 {
                    metricsGrid(snapshot)
                } else {
                    globalFinanceCard
                }
            }
            .padding(.top, 8)
        }
        .font(.ui(12))
        .tint(Theme.accent)
    }

    private var globalFinanceCard: some View {
        let summary = model.globalFinanceSummary
        let total = model.sites.count
        let refreshing = !model.refreshingSiteIDs.isEmpty
        let cached = model.sites.filter {
            model.snapshots[$0.id] != nil && (model.needsLogin(for: $0) || model.error(for: $0.id) != nil)
        }.count
        return Panel(padding: 14, radius: 16) {
            HStack(spacing: 0) {
                financeCell(title: "全部站点 · 总充值（实付）", value: summary.paidText,
                            detail: "已完成 \(summary.orderCount) 笔 · \(summary.paidSites)/\(total) 站", color: Theme.orange)
                    .help("仅计已完成订单的实付，扣除已记录退款，不含赠送。按支付币种分别汇总。")
                Divider().frame(height: 44).overlay(Theme.border)
                financeCell(title: "全部站点 · 总消费", value: summary.costText,
                            detail: (summary.estimateText ?? "累计实际扣费") + " · \(summary.costSites)/\(total) 站", color: Theme.red)
                    .help("站内累计实际扣费。人民币估算按每站实付与到账的比例折算后相加。")
                VStack(spacing: 5) {
                    Button { model.refreshComparison(force: true) } label: {
                        Label(refreshing ? "同步中…" : "刷新全部", systemImage: "arrow.clockwise")
                    }.buttonStyle(SecondaryButtonStyle(compact: true)).disabled(refreshing)
                    if cached > 0 {
                        Text("\(cached) 站沿用缓存").font(.ui(11)).foregroundStyle(Theme.orange)
                    } else if let oldest = model.sites.compactMap({ model.snapshots[$0.id]?.fetchedAt }).min() {
                        Text("最早同步 " + DateFormat.dayTime(oldest)).font(.ui(10)).foregroundStyle(Theme.textTertiary)
                    }
                }
            }
        }
    }

    private func financeCell(title: String, value: String, detail: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.textSecondary)
            Text(value).font(.number(20, .bold)).foregroundStyle(color).lineLimit(nil).minimumScaleFactor(0.7).textSelection(.enabled)
            Text(detail).font(.system(size: 10.5)).foregroundStyle(Theme.textTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
    }

    private func todaySummary(_ snapshot: SiteSnapshot, today: TodayUsage) -> some View {
        let cost = today.cost
        let report = model.verificationReports(for: snapshot.siteID).first
        return Panel(padding: 18, radius: 16) {
            HStack(spacing: 16) {
                SummaryCell(title: today.selectedName == nil ? "今日 Token" : "所选模型 · 今日 Token", value: today.missingSelection ? "—" : TokenFormat.compact(cost.stats.totalTokens),
                            subtitle: today.missingSelection ? "暂无明细" : "\(cost.stats.requests) 次请求")
                SummaryCell(title: "缓存读取占比", value: cost.cacheText,
                            subtitle: cost.cacheShare == nil ? "暂无明细" : "读取 \(TokenFormat.compact(cost.stats.cacheReadTokens)) Token")
                SummaryCell(title: "实扣倍率", value: LabelFormat.rate(cost.realized),
                            subtitle: "标称 " + cost.nominalText,
                            valueColor: cost.aboveNominal ? Theme.orange : Theme.textPrimary)
                    .help("实际扣费 ÷ 站点标准价")
                Button {
                    if let report { model.selectVerificationReport(siteID: report.siteID, id: report.id) }
                    model.selectedSection = .verify
                } label: {
                    SummaryCell(title: "最近验真  ↗", value: report?.verdict.title ?? "去验真",
                                subtitle: report.map { DateFormat.monthDay($0.testedAt) + " · " + $0.model } ?? "模型身份与计费",
                                valueColor: report.map { VerificationPalette.color($0.verdict) } ?? Theme.accent)
                }.buttonStyle(.plain)
            }
        }
    }

    private func metricsGrid(_ snapshot: SiteSnapshot) -> some View {
        let summary = snapshot.ordersSummary
        let groupsCount = snapshot.userGroups.count
        return LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4),
            spacing: 12
        ) {
            MetricCard(
                icon: "yensign.circle.fill",
                tint: Theme.orange,
                title: "累计实付充值",
                value: MoneyFormat.money(summary.totalPaid, currency: summary.currency),
                detail: "\(summary.count) 笔已完成"
            )
            MetricCard(
                icon: "dollarsign.circle.fill",
                tint: Theme.blue,
                title: "历史到账余额",
                value: MoneyFormat.usd(summary.totalCredited),
                detail: summary.totalBonus > 0 ? "含赠送 \(MoneyFormat.usd(summary.totalBonus))" : "无赠送金额"
            )
            MetricCard(
                icon: "flame.fill",
                tint: Theme.red,
                title: "累计实际消耗",
                value: MoneyFormat.usd(snapshot.allTime.totalActualCost),
                detail: "按标准价 \(MoneyFormat.usd(snapshot.allTime.totalCost))"
            )
            MetricCard(
                icon: "bolt.fill",
                tint: Theme.purple,
                title: "累计请求",
                value: TokenFormat.exact(Int64(snapshot.allTime.totalRequests)),
                detail: "\(TokenFormat.compact(snapshot.allTime.totalTokens)) tokens · \(groupsCount) 个分组"
            )
        }
    }
}

// MARK: - Hero

struct HeroBalanceCard: View {
    @EnvironmentObject private var model: AppModel
    let snapshot: SiteSnapshot
    let today: TodayUsage

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Text(model.activeSite.name + " · 余额").font(.ui(13, .semibold)).lineLimit(1)
                    lowBalanceBadge
                }
                Text(MoneyFormat.usd(snapshot.profile.balance))
                    .font(.number(38, .bold)).lineLimit(1).minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
                    .help(snapshot.profile.accountLabel)
                HStack(spacing: 14) {
                    heroStat("今日已用", today.total.stats.spendText)
                    heroStat("近 7 天日均", MoneyFormat.usd(snapshot.last7DaysAverage))
                    heroStat("预计可用", snapshot.estimatedRemainingLabel)
                }
                if snapshot.profile.frozenBalance > 0 {
                    Text("冻结 " + MoneyFormat.usd(snapshot.profile.frozenBalance)).font(.ui(11))
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Rectangle().fill(Color.white.opacity(0.2)).frame(width: 1, height: 108)
            VStack(alignment: .leading, spacing: 11) {
                Text("今日均价 / \(today.unit)").font(.ui(13, .semibold))
                TodayPriceValue(today: today)
                TodayPriceMenu(today: today)
            }
            .frame(width: 178, alignment: .leading)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20).padding(.vertical, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ZStack { Theme.heroGradient; HeroBackdrop().opacity(0.55) } }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func heroStat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.58))
            Text(value)
                .font(.number(14, .semibold)).minimumScaleFactor(0.75)
                .foregroundStyle(Color.white.opacity(0.95))
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var lowBalanceBadge: some View {
        if model.settings.lowBalanceAlertEnabled && snapshot.profile.balance < model.settings.lowBalanceThreshold {
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .bold))
                Text("低于预警线 \(MoneyFormat.usd(model.settings.lowBalanceThreshold))")
                    .font(.system(size: 11, weight: .semibold))
            }
            .lineLimit(1).fixedSize()
            .foregroundStyle(Theme.orange)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.92), in: Capsule())
        }
    }
}

struct TodayBriefCard: View {
    let siteName: String
    let today: TodayUsage

    private var priceText: String {
        let scope = today.selectedName.map { $0 == today.models.first?.model ? "这个模型" : $0 } ?? "全站"
        guard today.price != "—" else { return "\(scope) 暂无均价" }
        return "\(scope) 均价 \(today.price) / \(today.unit)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("保镖说", systemImage: "text.bubble.fill")
                .font(.ui(14, .bold)).foregroundStyle(Theme.accent)
            let message = "今天在「\(siteName)」，" + today.favoriteText
            Text(message)
                .font(.ui(13, .medium)).lineSpacing(3).help(message)
            if today.missingSelection {
                Text("\(today.scope) 暂无今日明细，等有记录再帮你算。")
                    .font(.ui(12)).foregroundStyle(Theme.textSecondary)
            } else if today.hasUsage {
                Text(priceText).font(.ui(12, .semibold)).help(today.cost.conversion)
                Text(today.rateText)
                    .font(.ui(12, .semibold))
                    .foregroundStyle(today.cost.aboveNominal ? Theme.orange : Theme.textSecondary)
                    .help("实际扣费 ÷ 站点标准价 · 标称 " + today.cost.nominalText)
            } else {
                Text("有了记录，我再帮你算均价、核对倍率。")
                    .font(.ui(12)).foregroundStyle(Theme.textSecondary)
            }
        }
        .foregroundStyle(Theme.textPrimary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 18).padding(.trailing, 126).padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .containerRelativeFrame(.horizontal) { width, _ in min(440, (width - 68) * 0.43) }
        .background(alignment: .bottomTrailing) {
            ZStack(alignment: .bottomTrailing) {
                Circle().fill(Theme.accent.opacity(0.09)).frame(width: 175, height: 175)
                    .offset(x: 43, y: 49)
                Image(systemName: "sparkles").foregroundStyle(Theme.accent.opacity(0.65))
                    .offset(x: -105, y: -119)
                if let image = Bundle.main.image(forResource: "Portrait") {
                    Image(nsImage: image).resizable().scaledToFit().frame(height: 142)
                        .padding(.trailing, 8)
                } else {
                    AppMark(size: 88).padding(18)
                }
            }.accessibilityHidden(true)
        }
        .background(LinearGradient(colors: [Theme.card, Theme.accentSoft],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.border))
    }
}

struct HeroBackdrop: View {
    var body: some View {
        GeometryReader { geo in
            let c = CGPoint(x: geo.size.width - 112, y: geo.size.height / 2)
            let scanRadius = min(74, max(0, geo.size.height / 2 - 8))
            ZStack {
                let diameters: [CGFloat] = [scanRadius * 2, 282, 394]
                ForEach(diameters.indices, id: \.self) { index in
                    let diameter = diameters[index]
                    Circle()
                        .stroke(Color.white.opacity(0.08 - Double(index) * 0.014), lineWidth: 1)
                        .frame(width: diameter, height: diameter)
                        .position(c)
                }
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color(hex: 0x6FE8C7).opacity(0.26), Color.clear],
                            center: .center,
                            startRadius: 0,
                            endRadius: 150
                        )
                    )
                    .frame(width: 300, height: 300)
                    .position(c)
                Circle()
                    .stroke(Color.white.opacity(0.13), lineWidth: 1)
                    .frame(width: 96, height: 96)
                    .position(c)
                RadarSweep(radius: scanRadius)
                    .position(c)
                Circle()
                    .fill(Color.white.opacity(0.88))
                    .frame(width: 5, height: 5)
                    .position(c)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct RadarSweep: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotating = false
    let radius: CGFloat

    var body: some View {
        let mint = Color(hex: 0x8BF5D9)
        ZStack {
            Circle()
                .fill(AngularGradient(stops: [
                    .init(color: mint.opacity(0), location: 0.80),
                    .init(color: mint.opacity(0.06), location: 0.92),
                    .init(color: mint.opacity(0.25), location: 1)
                ], center: .center))
            Capsule()
                .fill(Color.white.opacity(0.55))
                .frame(width: radius, height: 1)
                .offset(x: radius / 2)
            Circle()
                .fill(mint)
                .frame(width: 5, height: 5)
                .shadow(color: mint, radius: 4)
                .offset(x: radius)
        }
        .frame(width: radius * 2, height: radius * 2)
        .rotationEffect(.degrees(rotating ? 324 : -36))
        .animation(rotating ? .linear(duration: 6).repeatForever(autoreverses: false) : nil, value: rotating)
        .onChange(of: reduceMotion, initial: true) { _, reduced in
            rotating = !reduced
        }
    }
}

// MARK: - Metrics

struct MetricCard: View {
    let icon: String
    let tint: Color
    let title: String
    let value: String
    let detail: String

    var body: some View {
        Panel(padding: 15, radius: 16) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    SoftIcon(icon: icon, tint: tint, size: 26, iconSize: 11.5)
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 0)
                }
                Text(value)
                    .font(.number(21, .bold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
                Text(detail)
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }
        }
    }
}

// MARK: - Trend

struct SpendTrendCard: View {
    let snapshot: SiteSnapshot

    private var trend: [DailySpend] { snapshot.trend }
    private var total: Double { trend.reduce(0) { $0 + $1.actualCost } }
    private var peak: DailySpend? { trend.max(by: { $0.actualCost < $1.actualCost }) }
    private var yMax: Double { max(1.0, (peak?.actualCost ?? 0) * 1.18) }

    var body: some View {
        Panel(padding: 18, radius: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("近 14 天消耗趋势")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                    }
                    Spacer()
                    Text("合计 " + MoneyFormat.usd(total)).font(.number(12))
                    if let peak, peak.actualCost > 0 {
                        Text("峰值 \(MoneyFormat.usd(peak.actualCost)) · \(DateFormat.monthDay(peak.date))")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Theme.textTertiary)
                            .padding(.leading, 8)
                    }
                }

                Chart(trend) { day in
                    BarMark(
                        x: .value("日期", day.date, unit: .day),
                        y: .value("实际消耗", day.actualCost)
                    )
                    .foregroundStyle(day.id == trend.last?.id ? Theme.accent : Theme.accent.opacity(0.52))
                    .cornerRadius(4)
                }
                .chartYScale(domain: 0...yMax)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: 2)) { value in
                        AxisValueLabel {
                            if let date = value.as(Date.self) {
                                Text(Self.shortDay(date))
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(Theme.textTertiary)
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                            .foregroundStyle(Theme.border.opacity(0.75))
                        AxisValueLabel {
                            if let amount = value.as(Double.self) {
                                Text(amount == 0 ? "$0" : MoneyFormat.compactUSD(amount))
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(Theme.textTertiary)
                            }
                        }
                    }
                }
                .frame(height: 176)

            }
        }
    }

    private static func shortDay(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M/d"
        return formatter.string(from: date)
    }
}

// MARK: - Top models

struct TopModelsCard: View {
    @EnvironmentObject private var model: AppModel
    let snapshot: SiteSnapshot

    private var topModels: [ModelUsage] {
        Array(snapshot.models(for: .month).prefix(4))
    }

    private var monthTotal: Double {
        snapshot.stats(for: .month).actualCost
    }

    var body: some View {
        Panel(padding: 18, radius: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Top 模型 · 近 30 天")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                    }
                    Spacer()
                    Button("全部模型") {
                        model.selectedSection = .models
                    }
                    .buttonStyle(QuietButtonStyle())
                }

                if topModels.isEmpty {
                    EmptyStateView(icon: "chart.bar", title: "暂无模型消耗", subtitle: "当前区间还没有产生调用记录。")
                } else {
                    VStack(spacing: 13) {
                        ForEach(Array(topModels.enumerated()), id: \.element.id) { index, item in
                            modelRow(index: index, item: item)
                        }
                    }
                }
            }
        }
    }

    private func modelRow(index: Int, item: ModelUsage) -> some View {
        let quote = snapshot.prices[item.model]
        let platform = quote?.platform ?? "openai"
        let share = monthTotal > 0 ? item.actualCost / monthTotal : 0
        return HStack(spacing: 10) {
            Text("\(index + 1)")
                .font(.number(11, .bold))
                .foregroundStyle(index == 0 ? Theme.accent : Theme.textTertiary)
                .frame(width: 14, alignment: .leading)
            PlatformMark(platform: platform, size: 28)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(item.model)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(MoneyFormat.usd(item.actualCost))
                        .font(.number(12.5, .semibold))
                        .foregroundStyle(Theme.textPrimary)
                }
                ShareBar(value: share, tint: Theme.platformColor(platform), height: 3.5)
                HStack {
                    Text("\(item.requests) 次 · \(TokenFormat.compact(item.totalTokens)) tokens")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textTertiary)
                    Spacer()
                    Text(String(format: "%.1f%%", share * 100))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        }
    }
}

// MARK: - Recent orders

struct RecentOrdersCard: View {
    @EnvironmentObject private var model: AppModel
    let snapshot: SiteSnapshot

    var body: some View {
        Panel(padding: 18, radius: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("最近充值")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                    }
                    Spacer()
                    Button("充值记录") {
                        model.selectedSection = .orders
                    }
                    .buttonStyle(QuietButtonStyle())
                }

                let recent = Array(snapshot.orders.prefix(4))
                if recent.isEmpty {
                    EmptyStateView(icon: "creditcard", title: "暂无已完成充值", subtitle: "完成一笔充值后会展示在这里。")
                } else {
                    VStack(spacing: 11) {
                        ForEach(recent) { order in
                            orderRow(order)
                        }
                    }
                }
            }
        }
    }

    private func orderRow(_ order: RechargeOrder) -> some View {
        HStack(spacing: 10) {
            SoftIcon(icon: "plus", tint: Theme.green, size: 28, iconSize: 11)
            VStack(alignment: .leading, spacing: 2) {
                Text("实付 \(MoneyFormat.money(order.payAmount, currency: order.currency))")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text("\(DateFormat.shortDayTime(order.effectiveDate)) · \(LabelFormat.paymentMethod(order.paymentType))")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 2) {
                Text("+\(MoneyFormat.usd(order.amount))")
                    .font(.number(12.5, .semibold))
                    .foregroundStyle(Theme.green)
                if order.bonusAmount > 0 {
                    Text("含赠 \(MoneyFormat.usd(order.bonusAmount))")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textTertiary)
                } else {
                    Text("无赠送")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
        }
    }
}