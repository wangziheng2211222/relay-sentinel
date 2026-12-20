import SwiftUI

struct OrdersView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            if let snapshot = model.activeSnapshot {
                content(snapshot)
            } else if model.isRefreshing {
                LoadingStateView(title: "正在读取充值订单…")
            } else {
                VStack(spacing: 0) {
                    topBar
                        .padding(.horizontal, 26)
                        .padding(.top, 16)
                    Spacer()
                    EmptyStateView(
                        icon: "creditcard",
                        title: "还没有充值记录",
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
        PageTopBar(
            title: "充值记录",
            subtitle: "\(model.activeSite.name) · 已完成订单"
        ) {
            HStack(spacing: 10) {
                LastUpdatedLabel()
                RefreshIconButton()
            }
        }
    }

    private func content(_ snapshot: SiteSnapshot) -> some View {
        let summary = snapshot.ordersSummary
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                topBar
                HStack(spacing: 12) {
                    summaryCard(
                        icon: "yensign.circle.fill",
                        tint: Theme.orange,
                        title: "累计实付充值",
                        value: MoneyFormat.money(summary.totalPaid, currency: summary.currency),
                        subtitle: "\(summary.count) 笔已完成订单"
                    )
                    summaryCard(
                        icon: "dollarsign.circle.fill",
                        tint: Theme.blue,
                        title: "累计到账余额",
                        value: MoneyFormat.usd(summary.totalCredited),
                        subtitle: creditedSubtitle(summary)
                    )
                    summaryCard(
                        icon: "gift.fill",
                        tint: Theme.purple,
                        title: "累计赠送金额",
                        value: MoneyFormat.usd(summary.totalBonus),
                        subtitle: bonusSubtitle(summary)
                    )
                }
                ordersTable(snapshot)
            }
            .padding(.horizontal, 26)
            .padding(.top, 16)
            .padding(.bottom, 28)
        }
    }

    private func creditedSubtitle(_ summary: RechargeSummary) -> String {
        guard summary.totalPaid > 0 else { return "含赠送 \(MoneyFormat.usd(summary.totalBonus))" }
        let ratio = summary.totalCredited / summary.totalPaid
        return String(format: "含赠送 %@ · 平均到账 %.3f×", MoneyFormat.usd(summary.totalBonus), ratio)
    }

    private func bonusSubtitle(_ summary: RechargeSummary) -> String {
        guard summary.totalPaid > 0, summary.totalBonus > 0 else { return "无赠送金额" }
        let percent = summary.totalBonus / summary.totalPaid * 100
        return String(format: "约为实付金额的 %.1f%%", percent)
    }

    private func summaryCard(icon: String, tint: Color, title: String, value: String, subtitle: String) -> some View {
        Panel(padding: 17, radius: 16) {
            HStack(alignment: .top, spacing: 12) {
                SoftIcon(icon: icon, tint: tint, size: 34, iconSize: 14)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                    Text(value)
                        .font(.number(25, .bold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Table

    private func ordersTable(_ snapshot: SiteSnapshot) -> some View {
        Panel(padding: 0, radius: 18) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("已完成订单")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Pill("\(snapshot.orders.count) 笔", color: Theme.accent)
                    Spacer()
                    Text("按完成时间倒序")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)

                Divider().overlay(Theme.border)

                if snapshot.orders.isEmpty {
                    EmptyStateView(icon: "creditcard", title: "暂无已完成充值", subtitle: "状态为“已完成”的订单会统计并展示在这里。")
                } else {
                    tableHeader
                    Divider().overlay(Theme.border.opacity(0.7))
                    VStack(spacing: 0) {
                        ForEach(Array(snapshot.orders.enumerated()), id: \.element.id) { index, order in
                            orderRow(order)
                            if index < snapshot.orders.count - 1 {
                                Divider().overlay(Theme.border.opacity(0.55)).padding(.leading, 18)
                            }
                        }
                    }
                }
            }
        }
    }

    private var tableHeader: some View {
        HStack(spacing: 14) {
            Text("完成时间").frame(width: 134, alignment: .leading)
            Text("订单号").frame(maxWidth: .infinity, alignment: .leading)
            Text("支付方式").frame(width: 78, alignment: .leading)
            Text("实付").frame(width: 92, alignment: .trailing)
            Text("到账金额").frame(width: 118, alignment: .trailing)
            Text("状态").frame(width: 66, alignment: .trailing)
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(Theme.textTertiary)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private func orderRow(_ order: RechargeOrder) -> some View {
        HStack(spacing: 14) {
            Text(DateFormat.dayTime(order.effectiveDate))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 134, alignment: .leading)

            Text(order.outTradeNo)
                .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(order.outTradeNo)

            Text(LabelFormat.paymentMethod(order.paymentType))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .frame(width: 78, alignment: .leading)

            Text(MoneyFormat.money(order.payAmount, currency: order.currency))
                .font(.number(12.5, .semibold))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .frame(width: 92, alignment: .trailing)

            VStack(alignment: .trailing, spacing: 2) {
                Text("+\(MoneyFormat.usd(order.amount, decimals: 2))")
                    .font(.number(12.5, .semibold))
                    .foregroundStyle(Theme.green)
                if order.bonusAmount > 0 {
                    Text("含赠 \(MoneyFormat.usd(order.bonusAmount))")
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .frame(width: 118, alignment: .trailing)

            HStack {
                Spacer(minLength: 0)
                Pill(LabelFormat.orderStatus(order.status), color: Theme.green, icon: "checkmark")
            }
            .frame(width: 66, alignment: .trailing)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

}
