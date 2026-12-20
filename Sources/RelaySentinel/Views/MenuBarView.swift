import SwiftUI
import AppKit

struct MenuBarView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    @State private var switching = false

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                if model.sites.isEmpty {
                    Text("中转站钱包保镖")
                        .font(.ui(13, .semibold))
                        .lineLimit(1)
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 10).frame(height: 29)
                        .background(Theme.accentSoft, in: Capsule())
                } else {
                    Button { switching.toggle() } label: {
                        HStack(spacing: 6) {
                            Text(model.activeSite.name).font(.ui(13, .semibold)).lineLimit(1)
                            Image(systemName: switching ? "chevron.up" : "chevron.down").font(.ui(10, .bold))
                        }
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 10).frame(height: 29)
                        .background(Theme.accentSoft, in: Capsule())
                    }
                    .help("切换中转站")
                }
                Spacer()
                Button { model.refresh(manual: true) } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(model.isRefreshing || model.activeNeedsLogin || model.sites.isEmpty)
                .help("刷新余额和用量")
                Button { openMain(.settings) } label: {
                    Image(systemName: "gearshape")
                }.help("配置菜单栏余额")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.textSecondary)

            if model.sites.isEmpty {
                Button("添加中转站") {
                    openMain(.overview) { model.showAddSiteSheet = true }
                }
                .buttonStyle(PrimaryButtonStyle())
                .padding(.vertical, 14)
            } else if switching {
                siteList
            } else if model.activeNeedsLogin {
                Button(model.activeSnapshot == nil ? "登录中转站" : "重新登录") {
                    let site = model.activeSite
                    openMain(.overview) { model.startLogin(for: site) }
                }
                .buttonStyle(PrimaryButtonStyle())
                .padding(.vertical, 14)
            } else if let snapshot = model.activeSnapshot {
                summary(snapshot)
            } else if model.activeError == nil {
                ProgressView().controlSize(.small).padding()
            }

            if !model.activeNeedsLogin, let error = model.activeError ?? model.quickErrors[model.activeSiteID] {
                HStack {
                    Text("更新失败").help(error)
                    Spacer()
                    Button("重试") { model.refresh(manual: true) }.buttonStyle(.plain)
                }.font(.ui(12)).foregroundStyle(Theme.orange)
            }

            Divider()
            HStack(spacing: 14) {
                Button("总览") { openMain(.overview) }
                Button("横向对比") { openMain(.compare) }
                Button("模型验真") { openMain(.verify) }
                Spacer()
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                    .foregroundStyle(Theme.textSecondary).help("退出中转站钱包保镖")
            }
            .font(.ui(12, .semibold)).buttonStyle(.plain).foregroundStyle(Theme.accent)
        }
        .padding(16)
        .frame(width: 328)
        .background(Theme.background)
        .onAppear { model.refreshIfStale() }
        .onDisappear { switching = false }
    }

    private var siteList: some View {
        VStack(spacing: 6) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(model.sites) { site in
                        Button {
                            if site.id != model.activeSiteID { model.selectSite(site.id) }
                            switching = false
                        } label: {
                            HStack {
                                Image(systemName: "checkmark").opacity(site.id == model.activeSiteID ? 1 : 0)
                                Text(site.name).lineLimit(1)
                                Spacer()
                                Text(balance(site)).font(.number(12))
                            }
                            .font(.ui(12, .medium))
                            .foregroundStyle(site.id == model.activeSiteID ? Theme.accent : Theme.textPrimary)
                            .padding(.horizontal, 10).frame(height: 34).contentShape(Rectangle())
                        }.buttonStyle(.plain).help(site.host)
                    }
                }
            }
            .frame(height: CGFloat(min(5, model.sites.count)) * 34)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
            Button("添加中转站…") { openMain(.settings) { model.showAddSiteSheet = true } }
                .buttonStyle(QuietButtonStyle(tint: Theme.accent))
        }
    }

    private func balance(_ site: RelaySite) -> String {
        if model.needsLogin(for: site) { return "需登录" }
        return model.snapshot(for: site.id).map { MoneyFormat.usd($0.profile.balance) } ?? "—"
    }

    private func summary(_ snapshot: SiteSnapshot) -> some View {
        let today = model.todayUsage(for: snapshot)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                Text(MoneyFormat.usd(snapshot.profile.balance))
                    .font(.number(32, .bold)).foregroundStyle(model.isLowBalance ? Theme.orange : Theme.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.65)
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(DateFormat.relativeUpdate(snapshot.fetchedAt)).font(.ui(11)).foregroundStyle(Theme.textSecondary)
                    balanceStatus(snapshot)
                }
            }
            HStack {
                metric("今日已用") {
                    Text(today.total.stats.spendText).font(.number(17, .bold))
                }
                Divider().frame(height: 30)
                metric("今日均价 / " + today.unit) {
                    TodayPriceValue(today: today, compact: true)
                }
            }
            .padding(12).background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
            HStack {
                Text("缓存读取 \(today.cost.cacheText)").help("缓存读取 Token 占总 Token 的比例")
                Spacer(minLength: 0)
                TodayPriceMenu(today: today, compact: true).frame(maxWidth: 142, alignment: .trailing)
            }
            .font(.ui(11)).foregroundStyle(Theme.textSecondary)
        }
    }

    @ViewBuilder
    private func balanceStatus(_ snapshot: SiteSnapshot) -> some View {
        if model.isLowBalance {
            Pill("余额偏低", color: Theme.orange)
        } else if snapshot.estimatedDaysRemaining != nil {
            Text("可用 \(snapshot.estimatedRemainingLabel)").font(.ui(11)).foregroundStyle(Theme.textSecondary)
        }
    }

    private func metric<Value: View>(_ label: String, @ViewBuilder value: () -> Value) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.ui(11)).foregroundStyle(Theme.textSecondary)
            value().foregroundStyle(Theme.textPrimary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func openMain(_ section: SidebarSection, then: (() -> Void)? = nil) {
        model.selectedSection = section
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
        NSApp.windows.first(where: { $0.identifier?.rawValue.contains("main") == true })?.makeKeyAndOrderFront(nil)
        dismiss()
        if let then { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: then) }
    }
}
