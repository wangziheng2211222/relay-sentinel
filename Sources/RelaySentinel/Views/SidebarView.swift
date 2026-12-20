import SwiftUI

struct SidebarView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 顶部留白避开 hiddenTitleBar 下的红绿灯按钮，同时作为窗口拖动区域。
            Color.clear
                .frame(height: 26)
                .allowsHitTesting(false)

            VStack(spacing: 8) {
                siteSwitcher
                addSiteButton
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 14)

            VStack(spacing: 3) {
                ForEach(SidebarSection.allCases) { section in
                    navButton(section)
                }
            }
            .padding(.horizontal, 12)

            Spacer(minLength: 16)

            statusCard
                .padding(.horizontal, 12)

            AuthorLink()
                .padding(.horizontal, 22)
                .padding(.top, 6)
                .padding(.bottom, 10)
        }
        .frame(width: 232)
        .frame(maxHeight: .infinity)
        .background(Theme.sidebar)
        .overlay(alignment: .trailing) {
            Rectangle().fill(Theme.border).frame(width: 1)
        }
    }

    @ViewBuilder
    private var siteSwitcher: some View {
        if model.sites.count > 1 {
            Menu {
                ForEach(model.sites) { site in
                    Button {
                        model.selectSite(site.id)
                    } label: {
                        if site.id == model.activeSiteID {
                            Label("\(site.name)（当前）", systemImage: "checkmark.circle.fill")
                        } else {
                            Text("\(site.name) · \(site.host)")
                        }
                    }
                }
                Divider()
                Button("添加中转站…") {
                    model.showAddSiteSheet = true
                }
                Button("管理站点…") {
                    model.selectedSection = .settings
                }
            } label: {
                Text(model.activeSite.name).font(.ui(13, .semibold)).lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
            .fixedSize(horizontal: false, vertical: true)
        } else {
            siteCard
        }
    }

    private var addSiteButton: some View {
        Button {
            model.showAddSiteSheet = true
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                Text("添加中转站")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
            }
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Theme.accent.opacity(0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.accent.opacity(0.26), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("添加一个新的中转站，输入网址后自动探测架构并加入横向对比")
    }

    private var siteCard: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Theme.accent.opacity(0.14))
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
            .frame(width: 30, height: 30)
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Theme.accent.opacity(0.22), lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 1) {
                Text(model.activeSite.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Text(model.activeSite.host)
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.card.opacity(0.72))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
        .contentShape(Rectangle())
    }

    private func navButton(_ section: SidebarSection) -> some View {
        let selected = model.selectedSection == section
        return Button {
            model.selectedSection = section
        } label: {
            HStack(spacing: 9) {
                Image(systemName: section.icon)
                    .font(.system(size: 12.5, weight: .semibold))
                    .frame(width: 18)
                Text(section.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                Spacer()
                if section == .verify && model.hasRunningVerification {
                    HStack(spacing: 4) {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.72)
                            .frame(width: 12, height: 12)
                        Text("检测中")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundStyle(Theme.accent)
                }
            }
            .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Theme.sidebarSelection : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6, height: 6)
                Text(statusTitle)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
            }
            if let snapshot = model.activeSnapshot {
                Text(MoneyFormat.usd(snapshot.profile.balance))
                    .font(.number(20, .bold))
                    .foregroundStyle(Theme.textPrimary)
                Text(statusDetail(snapshot))
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(model.activeNeedsLogin ? "尚未登录" : "正在同步…")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                if model.activeNeedsLogin {
                    Button("登录 \(model.activeSite.name)") {
                        model.startLogin(for: model.activeSite)
                    }
                    .buttonStyle(PrimaryButtonStyle(compact: true))
                    .padding(.top, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.card.opacity(0.72))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
    }

    private var statusColor: Color {
        if model.activeNeedsLogin { return Theme.orange }
        if model.isLowBalance { return Theme.orange }
        if model.activeSnapshot != nil { return Theme.accent }
        return Theme.textTertiary
    }

    private var statusTitle: String {
        if model.activeNeedsLogin { return "需要登录" }
        if model.quickRefreshingSiteIDs.contains(model.activeSiteID) { return "正在核对余额" }
        if model.isLowBalance { return "余额预警" }
        if model.activeSnapshot != nil { return "余额监控中" }
        return "正在同步"
    }

    private func statusDetail(_ snapshot: SiteSnapshot) -> String {
        if !model.settings.lowBalanceAlertEnabled {
            return "余额预警已关闭"
        }
        let threshold = MoneyFormat.usd(model.settings.lowBalanceThreshold)
        if snapshot.profile.balance < model.settings.lowBalanceThreshold {
            return "已低于预警线 \(threshold)"
        }
        return "预警线 \(threshold)"
    }
}
