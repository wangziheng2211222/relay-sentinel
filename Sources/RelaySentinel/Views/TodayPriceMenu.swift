import SwiftUI

struct TodayPriceMenu: View {
    @EnvironmentObject private var model: AppModel
    let today: TodayUsage
    var compact = false

    var body: some View {
        Menu {
            option(nil)
            Divider()
            if today.missingSelection {
                option(today.selectedName).disabled(true)
            }
            ForEach(today.models) { usage in
                option(usage.model)
            }
        } label: {
            HStack(spacing: 5) {
                Text(today.scope).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.ui(9, .bold))
            }
            .font(.ui(compact ? 11 : 12, .semibold))
            .foregroundStyle(compact ? Theme.accent : Color.white)
            .padding(.horizontal, 10).frame(height: compact ? 23 : 28)
            .background(compact ? Theme.accentSoft : Color.white.opacity(0.17), in: Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(today.models.isEmpty && today.selectedName == nil)
        .accessibilityLabel("今日均价模型，\(today.scope)")
        .help(today.models.isEmpty ? "暂无今日模型明细" : "切换今日均价模型 · " + today.scope)
    }

    private func option(_ name: String?) -> some View {
        Button {
            model.selectTodayModel(name, siteID: today.siteID)
        } label: {
            if today.selectedName == name {
                Label(name ?? "全部模型", systemImage: "checkmark")
            } else {
                Text(name ?? "全部模型")
            }
        }
    }
}

struct TodayPriceValue: View {
    let today: TodayUsage
    var compact = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: compact ? 5 : 8) {
            Text(today.price)
                .font(.number(compact ? 17 : 36, .bold))
                .minimumScaleFactor(0.55)
                .contentTransition(.numericText())
                .help(today.cost.conversion)
            if let rate = today.cost.realized {
                Text(LabelFormat.rate(rate))
                    .font(.number(compact ? 11 : 14, .semibold))
                    .foregroundStyle(compact ? (today.cost.aboveNominal ? Theme.orange : Theme.accent) : Color.white)
                    .padding(.horizontal, compact ? 5 : 7).padding(.vertical, 3)
                    .background(compact ? Theme.cardMuted : Color.black.opacity(0.20), in: Capsule())
                    .layoutPriority(1)
                    .accessibilityLabel("实扣倍率 " + LabelFormat.rate(rate))
                    .help("实扣倍率 = 实际扣费 ÷ 站点标准价")
            }
        }
        .lineLimit(1)
    }
}
