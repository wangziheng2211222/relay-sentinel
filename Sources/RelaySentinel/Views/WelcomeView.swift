import SwiftUI

struct WelcomeView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            if model.sites.isEmpty {
                emptyState
            } else {
                continueState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 新用户：没有任何站点时只显示「添加中转站」

    private var emptyState: some View {
        VStack(spacing: 0) {
            Spacer()
            AppMark(size: 76)
            Text("添加中转站")
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
                .padding(.top, 20)

            Button {
                model.showAddSiteSheet = true
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .bold))
                    Text("添加中转站")
                }
            }
            .buttonStyle(WidePrimaryButtonStyle())
            .keyboardShortcut(.defaultAction)
            .padding(.top, 24)

            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text("登录凭证和 Key 只保存在本机")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.bottom, 22)
        }
        .padding(.horizontal, 32)
    }

    // MARK: - 已有站点但尚未登录（例如用户取消了登录）

    private var continueState: some View {
        VStack(spacing: 0) {
            Spacer()
            AppMark(size: 62)
            if model.sites.count > 1 {
                welcomeSitePicker
                    .padding(.top, 20)
            }
            Button {
                model.startLogin(for: model.activeSite)
            } label: {
                HStack(spacing: 7) {
                    Text("登录 \(model.activeSite.name) 账户")
                    Image(systemName: "arrow.right")
                        .font(.system(size: 11.5, weight: .bold))
                }
            }
            .buttonStyle(WidePrimaryButtonStyle())
            .keyboardShortcut(.defaultAction)
            .padding(.top, 22)

            Button {
                model.showAddSiteSheet = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .bold))
                    Text("添加其他站点")
                }
            }
            .buttonStyle(SecondaryButtonStyle())
            .padding(.top, 12)

            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text("登录凭证和 Key 只保存在本机")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.bottom, 22)
        }
        .padding(.horizontal, 32)
    }

    private var welcomeSitePicker: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("选择要登录的站点")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
            HStack(spacing: 7) {
                ForEach(model.sites) { site in
                    let active = site.id == model.activeSiteID
                    Button {
                        model.selectSite(site.id)
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(active ? Theme.accent : Theme.borderStrong)
                                .frame(width: 6, height: 6)
                            Text(site.name)
                                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                            if model.hasCredential(for: site.id) && !model.authExpiredSiteIDs.contains(site.id) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(Theme.accent)
                            }
                        }
                        .foregroundStyle(active ? Theme.accent : Theme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule().fill(active ? Theme.accentSoft : Theme.card)
                        )
                        .overlay(
                            Capsule().strokeBorder(active ? Theme.accent.opacity(0.35) : Theme.border, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct WidePrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Theme.accentBright, Color(hex: 0x0C7E68)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .opacity(configuration.isPressed ? 0.86 : 1)
            )
            .shadow(color: Color(hex: 0x0C7E68).opacity(0.28), radius: 12, x: 0, y: 6)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}