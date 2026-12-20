import SwiftUI

struct LoginSheetView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let site: RelaySite

    @State private var isLoading = true
    @State private var loadError: String?
    @State private var showManual = false
    @State private var manualToken = ""
    @State private var manualError: String?
    @State private var didSubmit = false
    @State private var reloadID = UUID()
    @State private var rememberLogin = false
    @State private var savedLogin: RememberedLogin?
    @State private var capturedUsername = ""
    @State private var capturedPassword = ""

    private var provider: RelayProvider? {
        ProviderRegistry.provider(for: site) ?? ProviderRegistry.provider(for: site.providerType)
    }

    /// 站点是否用 Cookie 保存登录态（New API 的 new_api_refresh、One API 系的 session），Sub2API 用 localStorage 里的 refresh_token。
    private var sessionCookieName: String? {
        guard let name = provider?.webSessionKeys.cookieName, !name.isEmpty else { return nil }
        return name
    }

    private var isCookieRotating: Bool {
        provider?.webSessionKeys.cookieIsRotating ?? true
    }

    private var requiresLocalUserID: Bool {
        provider?.webSessionKeys.localUserIDRequired ?? false
    }

    private var manualTokenFieldLabel: String {
        if let sessionCookieName { return "粘贴 \(sessionCookieName) Cookie" }
        return "粘贴 refresh_token"
    }

    private var manualIntroText: String {
        if let sessionCookieName {
            var text = "在已登录站点的浏览器开发者工具里（Application → Cookies → \(site.displayHost)）读取名为 \(sessionCookieName) 的 Cookie 值，粘贴到下方。"
            if isCookieRotating {
                text += "它形如「会话ID.密钥」，应用会用它在后台换取访问令牌。"
            } else if requiresLocalUserID {
                text += "该站点还会校验用户 ID，请粘贴为「Cookie 值|用户ID」；用户 ID 可在浏览器控制台 localStorage.getItem('user') 返回的 JSON 里找到（id 字段）。"
            } else {
                text += "应用会直接使用该会话 Cookie 访问站点接口。"
            }
            return text
        }
        return "在已登录站点的浏览器开发者工具中读取 localStorage 里的 refresh_token，粘贴到下方。应用会用它在后台换取访问令牌。"
    }

    private var manualRotationWarning: String {
        if let sessionCookieName {
            if isCookieRotating {
                return "\(sessionCookieName) 是一次性轮换的：每次换令牌服务端都会下发新值，旧值立即失效。导入后浏览器端保存的旧 Cookie 会失效，浏览器里可能需要重新登录。更推荐直接在上方网页登录，让应用建立自己的独立会话。"
            }
            return "\(sessionCookieName) 是登录会话 Cookie：导入后持续有效，直到在站点退出登录或 Cookie 过期。应用内网页登录会建立独立会话，不占用浏览器登录态，更推荐直接在上方网页登录。"
        }
        return "该站点的 refresh_token 是一次性轮换的：导入后浏览器端保存的旧令牌会失效，浏览器里可能需要重新登录。更推荐直接在上方网页登录，让应用建立自己的独立会话。"
    }

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                Divider().overlay(Theme.border)
                webArea
                Divider().overlay(Theme.border)
                footer
            }
        }
        .frame(width: 700, height: 680)
        .onAppear {
            if let saved = model.rememberedLogin(for: site.id) {
                savedLogin = saved
                capturedUsername = saved.username
                capturedPassword = saved.password
                rememberLogin = true
            }
        }
        .onChange(of: rememberLogin) { _, isOn in
            if !isOn {
                model.forgetRememberedLogin(siteID: site.id)
                savedLogin = nil
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 11) {
            AppMark(size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text("登录 \(site.name)")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
                Text("在应用内登录，凭证只保存到本机应用数据目录")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Pill(site.displayHost, color: Theme.blue, icon: "lock.fill")
            Button {
                model.cancelLogin()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Theme.card))
                    .overlay(Circle().strokeBorder(Theme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: - Web area

    private var webArea: some View {
        ZStack {
            Theme.cardMuted

            if let provider {
                WebLoginView(
                    site: site,
                    sessionKeys: provider.webSessionKeys,
                    autoLoginCredential: rememberLogin ? savedLogin : nil,
                    onCredentialChange: { username, password in
                        capturedUsername = username
                        capturedPassword = password
                    },
                    onSession: handleSession,
                    onLoading: { loading in
                        isLoading = loading
                        if loading { loadError = nil }
                    },
                    onFailure: { message in
                        loadError = message
                    }
                )
                .id(reloadID)
            } else {
                errorOverlay("当前站点类型暂不支持应用内登录。")
            }

            if isLoading && loadError == nil && !showManual {
                loadingOverlay
            }

            if let loadError, !showManual {
                errorOverlay(loadError)
            }

            if showManual {
                manualOverlay
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    private var loadingOverlay: some View {
        ZStack {
            Theme.cardMuted.opacity(0.96)
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.small)
                Text("正在打开 \(site.name) 登录页…")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                Text(site.loginURL?.absoluteString ?? site.baseURL)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 30)
            }
        }
    }

    private func errorOverlay(_ message: String) -> some View {
        ZStack {
            Theme.cardMuted
            VStack(spacing: 12) {
                SoftIcon(icon: "wifi.exclamationmark", tint: Theme.red, size: 44, iconSize: 18)
                Text("登录页加载失败")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .padding(.horizontal, 60)
                HStack(spacing: 10) {
                    Button("重试") {
                        loadError = nil
                        isLoading = true
                        reloadID = UUID()
                    }
                    .buttonStyle(PrimaryButtonStyle(compact: true))
                    Button("手动导入 Token") {
                        manualError = nil
                        showManual = true
                    }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
                }
                Text("如果页面无法访问，请检查站点地址、网络，或尝试\(sessionCookieName != nil ? "手动导入登录 Cookie" : "手动导入 refresh_token")。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.top, 2)
            }
        }
    }

    // MARK: - Manual token

    private var manualOverlay: some View {
        ZStack {
            Color.black.opacity(0.30)
            Panel(padding: 20, radius: 18) {
                VStack(alignment: .leading, spacing: 13) {
                    HStack(spacing: 8) {
                        SoftIcon(icon: "key.horizontal.fill", tint: Theme.orange, size: 30, iconSize: 13)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sessionCookieName != nil ? "手动导入登录 Cookie" : "手动导入 Refresh Token")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                            Text("高级兜底方式，仅在网页登录无法使用时使用")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textSecondary)
                        }
                        Spacer()
                        Pill("高级", color: Theme.orange)
                    }

                    Text(manualIntroText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textSecondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.orange)
                            .padding(.top, 1)
                        Text(manualRotationWarning)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textSecondary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Theme.orange.opacity(0.09))
                    )

                    SecureField(manualTokenFieldLabel, text: $manualToken)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.textPrimary)
                        .padding(.horizontal, 11)
                        .frame(height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Theme.cardMuted)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(manualError == nil ? Theme.border : Theme.red.opacity(0.8), lineWidth: 1)
                        )
                        .onSubmit(submitManual)

                    if let manualError {
                        Text(manualError)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.red)
                    }

                    HStack(spacing: 10) {
                        Spacer()
                        Button("返回网页登录") {
                            showManual = false
                            manualError = nil
                        }
                        .buttonStyle(SecondaryButtonStyle(compact: true))
                        Button("导入并同步") {
                            submitManual()
                        }
                        .buttonStyle(PrimaryButtonStyle(compact: true))
                    }
                }
            }
            .frame(width: 470)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: 9) {
            HStack(spacing: 8) {
                Toggle(isOn: $rememberLogin) {
                    Text("记住账号和密码，下次自动登录")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                }
                .toggleStyle(.checkbox)

                Spacer(minLength: 10)

                HStack(spacing: 5) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(rememberLogin ? Theme.accent : Theme.textTertiary)
                    Text(rememberStatusText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
            }

            HStack(spacing: 10) {
                Circle()
                    .fill(Theme.accent)
                    .frame(width: 6, height: 6)
                Text(rememberLogin && savedLogin != nil ? "正在使用已记住的账号自动登录…" : "登录成功后会自动关闭窗口并开始同步数据")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button("手动导入 Token") {
                    manualError = nil
                    showManual = true
                }
                .buttonStyle(QuietButtonStyle())
                Button("刷新页面") {
                    loadError = nil
                    isLoading = true
                    didSubmit = false
                    reloadID = UUID()
                }
                .buttonStyle(SecondaryButtonStyle(compact: true))
                Button("取消") {
                    model.cancelLogin()
                }
                .buttonStyle(SecondaryButtonStyle(compact: true))
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Theme.card)
    }

    private var rememberStatusText: String {
        if rememberLogin {
            if savedLogin != nil {
                return "已记住，仅当前用户可读 · 将自动填入并登录"
            }
            return "登录成功后保存到本机凭证库"
        }
        return "不保存账号密码"
    }

    // MARK: - Actions

    private func handleSession(_ token: String) {
        guard !didSubmit else { return }
        didSubmit = true
        if rememberLogin {
            let username = capturedUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            if !username.isEmpty, !capturedPassword.isEmpty {
                model.saveRememberedLogin(siteID: site.id, username: username, password: capturedPassword)
            } else if savedLogin == nil {
                model.showToast("已登录，但未读取到账号密码，本次未记住")
            }
        }
        model.completeLogin(siteID: site.id, refreshToken: token)
    }

    private func submitManual() {
        let token = manualToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            manualError = sessionCookieName != nil ? "请先粘贴 \(sessionCookieName!) Cookie 值" : "请先粘贴 refresh_token"
            return
        }
        if requiresLocalUserID, SessionCookieCredential.parse(token)?.userId == nil {
            manualError = "该站点要求同时提供用户 ID，请按「Cookie 值|用户ID」的格式粘贴"
            return
        }
        guard !didSubmit else { return }
        didSubmit = true
        showManual = false
        model.completeLogin(siteID: site.id, refreshToken: token)
    }
}