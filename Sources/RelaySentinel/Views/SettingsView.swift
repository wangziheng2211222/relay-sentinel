import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var thresholdText: String = ""
    @State private var cnyText: String = ""
    @State private var pendingRemoveSite: RelaySite?
    @State private var pendingReloginSite: RelaySite?
    @State private var showClearConfirm = false
    @State private var adapterImportError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageTopBar(title: "站点与设置") {
                    Button { model.showAddSiteSheet = true } label: {
                        Label("添加中转站", systemImage: "plus")
                    }.buttonStyle(PrimaryButtonStyle(compact: true))
                }
                menuPreferences
                sitesPanel
                preferencesPanel
                DisclosureGroup("接口详情 · " + model.activeSite.name) {
                    capabilitiesPanel
                }.font(.ui(13, .medium)).tint(Theme.accent)
            }
            .padding(.horizontal, 26)
            .padding(.top, 16)
            .padding(.bottom, 28)
        }
        .onAppear {
            thresholdText = String(format: "%.2f", model.settings.lowBalanceThreshold)
            cnyText = String(format: "%.2f", model.settings.cnyPerUSD)
        }
        .onChange(of: thresholdText) { _, newValue in
            let normalized = newValue.replacingOccurrences(of: ",", with: ".")
            if let value = Double(normalized), value >= 0, value <= 100_000 {
                model.updateSettings { $0.lowBalanceThreshold = value }
            }
        }
        .onChange(of: cnyText) { _, newValue in
            let normalized = newValue.replacingOccurrences(of: ",", with: ".")
            if let value = Double(normalized), value >= 0.1, value <= 30 {
                model.updateSettings { $0.cnyPerUSD = value }
            }
        }
        .alert("重新登录", isPresented: reloginAlertBinding, presenting: pendingReloginSite) { site in
            Button("取消", role: .cancel) {}
            Button("继续登录") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    model.startLogin(for: site)
                }
            }
        } message: { site in
            Text("会打开 \(site.name) 的登录窗口，为应用建立新的独立会话。已有会话会被替换。")
        }
        .alert("移除站点", isPresented: removeAlertBinding, presenting: pendingRemoveSite) { site in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) {
                model.removeSite(site)
            }
        } message: { site in
            Text("会同时删除 \(site.name) 在本机的登录凭证与缓存快照，不会影响站点上的账户。")
        }
        .alert("清除本机登录会话？", isPresented: $showClearConfirm) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                model.clearSession(siteID: model.activeSiteID)
            }
        } message: {
            Text("将删除 \(model.activeSite.name) 保存在本机凭证库中的登录凭证、自动发现的 API Key、记住的账号密码以及缓存快照，需要重新登录才能继续刷新。")
        }
        .alert("导入适配文件失败", isPresented: adapterErrorBinding) {
            Button("好", role: .cancel) {}
        } message: {
            Text(adapterImportError ?? "")
        }
    }

    private var adapterErrorBinding: Binding<Bool> {
        Binding(get: { adapterImportError != nil }, set: { if !$0 { adapterImportError = nil } })
    }

    private func chooseAdapterFile() {
        let panel = NSOpenPanel()
        panel.title = "选择适配文件"
        panel.message = "选择 Codex 生成的 .relayadapter.json 适配文件"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let adapter = try CustomAdapterDefinition.parse(fileURL: url)
            if let error = model.applyCustomAdapter(adapter, toSiteID: model.activeSiteID) {
                adapterImportError = error
            }
        } catch {
            adapterImportError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private var reloginAlertBinding: Binding<Bool> {
        Binding(get: { pendingReloginSite != nil }, set: { if !$0 { pendingReloginSite = nil } })
    }

    private var removeAlertBinding: Binding<Bool> {
        Binding(get: { pendingRemoveSite != nil }, set: { if !$0 { pendingRemoveSite = nil } })
    }

    // MARK: - Sites

    private var menuPreferences: some View {
        Panel(padding: 16, radius: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("菜单栏余额").font(.ui(14, .semibold))
                    Text(verbatim: model.menuBarText)
                        .font(.number(12)).lineLimit(1).truncationMode(.tail)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Theme.cardMuted, in: Capsule())
                    Spacer()
                    Toggle("单站显示名称", isOn: Binding(
                        get: { model.settings.showMenuSiteName },
                        set: { value in model.updateSettings { $0.showMenuSiteName = value } }
                    )).toggleStyle(.switch).controlSize(.small).fixedSize()
                }
                HStack(alignment: .top, spacing: 20) {
                    Button {
                        model.updateSettings { $0.menuSiteIDs = [] }
                    } label: {
                        Label("跟随当前站", systemImage: model.settings.menuSiteIDs.isEmpty ? "checkmark.circle.fill" : "circle")
                    }.buttonStyle(.plain).fixedSize().foregroundStyle(model.settings.menuSiteIDs.isEmpty ? Theme.accent : Theme.textSecondary)
                    Divider().frame(height: 16)
                    Text("固定显示").foregroundStyle(Theme.textSecondary).fixedSize()
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), alignment: .leading)], alignment: .leading) {
                        ForEach(model.sites) { site in
                            Toggle(site.name, isOn: Binding(
                                get: { model.settings.menuSiteIDs.contains(site.id) },
                                set: { model.pinMenuSite(site, enabled: $0) }
                            )).toggleStyle(.checkbox).lineLimit(1).help(site.host)
                        }
                    }
                }
            }.font(.ui(12)).foregroundStyle(Theme.textPrimary).tint(Theme.accent)
        }
    }

    private var sitesPanel: some View {
        Panel(padding: 0, radius: 18) {
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    ForEach(Array(model.sites.enumerated()), id: \.element.id) { index, site in
                        siteRow(site)
                        if index < model.sites.count - 1 {
                            Divider().overlay(Theme.border.opacity(0.6)).padding(.leading, 64)
                        }
                    }
                }
            }
        }
    }

    private func siteRow(_ site: RelaySite) -> some View {
        let active = site.id == model.activeSiteID
        let signedIn = model.hasCredential(for: site.id) && !model.authExpiredSiteIDs.contains(site.id)
        let snapshot = model.snapshot(for: site.id)
        return HStack(spacing: 11) {
            ZStack {
                Circle()
                    .strokeBorder(active ? Theme.accent : Theme.border, lineWidth: active ? 5 : 1.5)
                    .frame(width: 18, height: 18)
                if !active {
                    Circle().fill(Theme.card).frame(width: 10, height: 10)
                }
            }
            SoftIcon(
                icon: "antenna.radiowaves.left.and.right",
                tint: active ? Theme.accent : Theme.textSecondary,
                size: 34,
                iconSize: 14
            )
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(site.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    if active {
                        Pill("当前", color: Theme.accent)
                    }
                    if model.probingSiteIDs.contains(site.id) {
                        Pill("探测中…", color: Theme.orange, icon: "dot.radiowaves.left.and.right")
                    } else if let caps = site.capabilities {
                        Pill(caps.architecture.shortName, color: caps.isSupported ? Theme.blue : Theme.orange, icon: caps.architecture.icon)
                    } else {
                        Pill(site.providerType.shortName, color: Theme.blue)
                    }
                }
                Text(site.baseURL)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 5) {
                    Circle()
                        .fill(signedIn ? Theme.accent : Theme.orange)
                        .frame(width: 5, height: 5)
                    Text(statusText(signedIn: signedIn, snapshot: snapshot, siteID: site.id))
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                if !active {
                    Button("设为当前") {
                        model.selectSite(site.id)
                    }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
                }
                Button(signedIn ? "重新登录" : "登录") {
                    if signedIn { pendingReloginSite = site } else { model.startLogin(for: site) }
                }
                .buttonStyle(SecondaryButtonStyle(compact: true))
                Button("移除") {
                    pendingRemoveSite = site
                }
                .buttonStyle(QuietButtonStyle(tint: Theme.red))
                .help("移除这个站点")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .onTapGesture {
            if !active {
                model.selectSite(site.id)
            }
        }
    }

    private func statusText(signedIn: Bool, snapshot: SiteSnapshot?, siteID: String) -> String {
        if let error = model.error(for: siteID) {
            return signedIn ? "同步失败：\(error)" : "需要重新登录：\(error)"
        }
        if signedIn {
            if let snapshot {
                let keyCount = snapshot.apiKeyList.count
                let keyText = keyCount > 0 ? " · 已发现 \(keyCount) 个 Key" : ""
                return "已登录 · 余额 \(MoneyFormat.usd(snapshot.profile.balance))\(keyText) · \(DateFormat.relativeUpdate(snapshot.balanceCheckedAt ?? snapshot.fetchedAt))"
            }
            return "已登录 · 等待首次同步"
        }
        if snapshot != nil {
            return "登录已过期 · 显示上次缓存"
        }
        return "尚未登录"
    }

    // MARK: - Capabilities

    private var capabilitiesPanel: some View {
        let site = model.activeSite
        let isProbing = model.probingSiteIDs.contains(site.id)
        return Panel(padding: 18, radius: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    SoftIcon(icon: "waveform.path.ecg.rectangle.fill", tint: Theme.blue, size: 30, iconSize: 12.5)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("站点能力探测")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("当前站点：\(site.name) · \(site.displayHost) · 探测只读取公开响应，不接触 Key 或登录凭证。")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Button {
                        chooseAdapterFile()
                    } label: {
                        Label("导入适配文件", systemImage: "puzzlepiece.extension")
                    }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
                    .help("选择 Codex 按提示词生成的 .relayadapter.json，导入后立即用自定义适配器读取当前站点，无需改源码或重新编译")
                    Button {
                        model.copyCodexSupportPrompt(for: site)
                    } label: {
                        Label("复制 Codex 提示词", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
                    .help("复制一段提示词（已带上站点地址与探测结果），粘贴给 Codex 让它生成可导入的 .relayadapter.json 适配文件")
                    Button {
                        model.probeSiteCapabilities(siteID: site.id)
                    } label: {
                        if isProbing {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.small)
                                Text("探测中…")
                            }
                        } else {
                            Label("重新探测", systemImage: "arrow.clockwise")
                        }
                    }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
                    .disabled(isProbing)
                }

                if let caps = site.capabilities {
                    capabilityDetail(site: site, caps: caps)
                } else {
                    HStack(spacing: 9) {
                        SoftIcon(icon: "questionmark.circle", tint: Theme.textTertiary, size: 32, iconSize: 13)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(isProbing ? "正在探测站点能力…" : "这个站点还没有能力探测结果")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                            Text("旧版本保存的站点会在启动时自动补探测；也可以点击右上角立即探测。")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        Spacer()
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Theme.cardMuted)
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func capabilityDetail(site: RelaySite, caps: SiteCapabilities) -> some View {
        let total = SiteCapabilityKey.allCases.count
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                SoftIcon(
                    icon: caps.architecture.icon,
                    tint: caps.isSupported ? Theme.accent : Theme.orange,
                    size: 34,
                    iconSize: 14
                )
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(caps.architecture.displayName)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Theme.textPrimary)
                        if let title = caps.siteTitle, !title.isEmpty {
                            Text(title)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(1)
                        }
                        if let version = caps.version, !version.isEmpty {
                            Pill("v\(version)", color: Theme.purple)
                        }
                    }
                    Text(caps.architecture.detail)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(capabilityMeta(caps))
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textTertiary)
                }
                Spacer(minLength: 8)
                Pill(
                    "\(caps.supported.count)/\(total) 项接口",
                    color: caps.isSupported ? Theme.accent : Theme.orange,
                    icon: caps.isSupported ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
                )
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 96), spacing: 7), count: 5), spacing: 7) {
                ForEach(SiteCapabilityKey.allCases, id: \.self) { key in
                    capabilityCell(key, supported: caps.supports(key), architecture: caps.architecture)
                }
            }

            if !caps.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(caps.warnings.enumerated()), id: \.offset) { _, warning in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(Theme.orange)
                                .padding(.top, 1)
                            Text(warning)
                                .font(.system(size: 10.5))
                                .foregroundStyle(Theme.textSecondary)
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.orange.opacity(0.07))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Theme.orange.opacity(0.18), lineWidth: 1)
                )
            }

            if !caps.isSupported {
                HStack(alignment: .center, spacing: 10) {
                    SoftIcon(icon: "wand.and.stars", tint: Theme.accent, size: 30, iconSize: 12.5)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("读不了这个站点？让 Codex 生成适配文件")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("复制一段提示词粘贴给 Codex，它会输出一个 .relayadapter.json 文件；点上方「导入适配文件」即可适配，不需要源码或重新编译。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button("导入适配文件") {
                        chooseAdapterFile()
                    }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
                    Button("复制提示词") {
                        model.copyCodexSupportPrompt(for: site)
                    }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.accent.opacity(0.07))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Theme.accent.opacity(0.18), lineWidth: 1)
                )
            }
        }
    }

    private func capabilityMeta(_ caps: SiteCapabilities) -> String {
        var parts: [String] = []
        parts.append("探测于 \(DateFormat.shortDayTime(caps.probedAt))")
        if let latency = caps.latencyMs { parts.append("耗时 \(latency) ms") }
        parts.append("登录页 \(caps.loginPath)")
        if !caps.apiPrefix.isEmpty {
            parts.append("API 前缀 \(caps.apiPrefix)")
        }
        if let provider = caps.providerType {
            parts.append("适配器 \(provider.displayName)")
        }
        return parts.joined(separator: " · ")
    }

    private func capabilityCell(_ key: SiteCapabilityKey, supported: Bool, architecture: SiteArchitecture) -> some View {
        HStack(spacing: 5) {
            Image(systemName: supported ? "checkmark.circle.fill" : "xmark.circle")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(supported ? Theme.accent : Theme.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(key.title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(supported ? Theme.textPrimary : Theme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(supported ? "可用" : "已降级")
                    .font(.system(size: 9))
                    .foregroundStyle(supported ? Theme.textTertiary : Theme.orange)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(supported ? Theme.accent.opacity(0.07) : Theme.orange.opacity(0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder((supported ? Theme.accent : Theme.orange).opacity(0.16), lineWidth: 1)
        )
        .help(architecture == .custom
              ? "\(key.title) · 由导入的自定义适配文件提供，\(supported ? "可用" : "未声明或已降级")"
              : "\(architecture.probePathPrefix)\(key.path(for: architecture)) · \(supported ? "接口可用" : "接口缺失或异常，适配器会自动降级")")
    }

    // MARK: - Preferences

    private var preferencesPanel: some View {
        Panel(padding: 0, radius: 18) {
            VStack(spacing: 0) {
                settingRow(
                    icon: "arrow.triangle.2.circlepath",
                    tint: Theme.accent,
                    title: "自动刷新频率",
                    subtitle: "同步当前站和固定站，对比时同步所有站。"
                ) {
                    HStack(spacing: 5) {
                        ForEach(AppSettings.refreshOptions, id: \.self) { minutes in
                            frequencyChip(minutes)
                        }
                    }
                }

                rowDivider

                settingRow(
                    icon: "bolt.fill",
                    tint: Theme.accent,
                    title: "余额快刷频率",
                    subtitle: "只更新余额。"
                ) {
                    HStack(spacing: 5) {
                        ForEach(AppSettings.fastRefreshOptions, id: \.self) { minutes in
                            fastFrequencyChip(minutes)
                        }
                    }
                }

                HStack(spacing: 8) {
                    Button(model.quickRefreshingSiteIDs.contains(model.activeSiteID) ? "核对中…" : "立即快刷余额") {
                        model.refreshQuickBalance(manual: true)
                    }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
                    .disabled(model.quickRefreshingSiteIDs.contains(model.activeSiteID) || model.isRefreshing || model.activeNeedsLogin)
                    Text(quickBalanceStatusText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 54)
                .padding(.trailing, 18)
                .padding(.bottom, 14)
                .padding(.top, -4)

                rowDivider

                settingRow(
                    icon: "bell.badge.fill",
                    tint: Theme.orange,
                    title: "余额预警",
                    subtitle: "同一站点每 6 小时最多提醒一次。"
                ) {
                    Toggle("", isOn: lowBalanceBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(Theme.accent)
                }

                if model.settings.lowBalanceAlertEnabled {
                    HStack(spacing: 8) {
                        Text("预警阈值")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                        HStack(spacing: 3) {
                            Text("$")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Theme.textSecondary)
                            TextField("5.00", text: $thresholdText)
                                .textFieldStyle(.plain)
                                .font(.number(12.5, .semibold))
                                .foregroundStyle(Theme.textPrimary)
                                .frame(width: 62)
                                .onSubmit {
                                    thresholdText = String(format: "%.2f", model.settings.lowBalanceThreshold)
                                }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Theme.cardMuted)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Theme.border, lineWidth: 1)
                        )
                        Text("USD")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Theme.textTertiary)
                        Text("低于此金额时提醒")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.textTertiary)
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 54)
                    .padding(.trailing, 18)
                    .padding(.bottom, 14)
                    .padding(.top, -4)
                }

                rowDivider

                settingRow(
                    icon: "tag.fill",
                    tint: Theme.yellow,
                    title: "横向对比参考价",
                    subtitle: "用于把站点的美元扣费和报价折算成人民币。"
                ) {
                    HStack(spacing: 10) {
                        inlineSettingField(prefix: "汇率 ¥/$", text: $cnyText, width: 48)
                    }
                }

                rowDivider

                settingRow(icon: "yensign.circle", tint: Theme.accent, title: "优先按充值均价折算",
                           subtitle: "各站按历史人民币实付 ÷ 到账金额估算。缺少有效订单时用参考汇率。") {
                    Toggle("", isOn: Binding(
                        get: { model.settings.useRechargeRate },
                        set: { value in model.updateSettings { $0.useRechargeRate = value } }
                    )).labelsHidden().toggleStyle(.switch).tint(Theme.accent)
                }
                rowDivider
                settingRow(
                    icon: "app.badge.fill",
                    tint: Theme.blue,
                    title: "系统通知",
                    subtitle: "在系统设置的「通知」中管理权限。"
                ) {
                    HStack(spacing: 6) {
                        Button("测试通知") {
                            NotificationService.requestAuthorization { granted in
                                DispatchQueue.main.async {
                                    if granted {
                                        NotificationService.sendTest { delivered in
                                            DispatchQueue.main.async {
                                                model.showToast(delivered ? "已发送测试通知" : "测试通知发送失败")
                                            }
                                        }
                                    } else {
                                        model.showToast("未获得通知权限，仍会在应用内提示")
                                    }
                                }
                            }
                        }
                        .buttonStyle(SecondaryButtonStyle(compact: true))
                    }
                }

                rowDivider

                settingRow(
                    icon: "key.slash.fill",
                    tint: Theme.red,
                    title: "清除本机登录会话",
                    subtitle: "登录凭证和自动发现的 Key 保存在本机。"
                ) {
                    Button("清除会话") {
                        showClearConfirm = true
                    }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
                    .disabled(!model.hasCredential(for: model.activeSiteID) && model.activeSnapshot == nil)
                }
            }
        }
    }

    private func settingRow<Accessory: View>(
        icon: String,
        tint: Color,
        title: String,
        subtitle: String,
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            SoftIcon(icon: icon, tint: tint, size: 34, iconSize: 14)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 14)
            accessory().fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private var rowDivider: some View {
        Divider().overlay(Theme.border.opacity(0.6)).padding(.leading, 64)
    }

    private func frequencyChip(_ minutes: Int) -> some View {
        let selected = model.settings.refreshMinutes == minutes
        return Button {
            model.updateSettings { $0.refreshMinutes = minutes }
        } label: {
            Text(AppSettings.refreshLabel(minutes))
                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? Color.white : Theme.textSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(selected ? Theme.accent : Theme.cardMuted)
                )
                .overlay(
                    Capsule().strokeBorder(selected ? Color.clear : Theme.border, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private func fastFrequencyChip(_ minutes: Int) -> some View {
        let selected = model.settings.fastBalanceMinutes == minutes
        return Button {
            model.updateSettings { $0.fastBalanceMinutes = minutes }
        } label: {
            Text(AppSettings.fastRefreshLabel(minutes))
                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? Color.white : Theme.textSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(selected ? Theme.accent : Theme.cardMuted)
                )
                .overlay(
                    Capsule().strokeBorder(selected ? Color.clear : Theme.border, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private func inlineSettingField(prefix: String, text: Binding<String>, width: CGFloat) -> some View {
        HStack(spacing: 5) {
            Text(prefix)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
            TextField("", text: text)
                .textFieldStyle(.plain)
                .font(.number(12, .semibold))
                .foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.trailing)
                .frame(width: width)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Theme.cardMuted)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Theme.border, lineWidth: 1)
                )
        }
    }

    private var quickBalanceStatusText: String {
        let id = model.activeSiteID
        if model.quickRefreshingSiteIDs.contains(id) {
            return "正在请求 /v1/usage…"
        }
        if let error = model.quickErrors[id] {
            return "上次快刷失败：\(error)"
        }
        guard let snapshot = model.activeSnapshot else {
            return "登录并完整同步一次后会自动发现 API Key"
        }
        if let latency = model.quickLatency[model.activeSiteID], let at = snapshot.balanceCheckedAt {
            return "最近核对：\(latency) ms · \(DateFormat.relativeUpdate(at)) · 来源 \(snapshot.balanceSource ?? "—")"
        }
        if !snapshot.apiKeyList.isEmpty {
            return "已缓存 \(snapshot.apiKeyList.count) 个 API Key，可单请求快刷余额"
        }
        return "完整同步后会自动发现 API Key"
    }

    private var lowBalanceBinding: Binding<Bool> {
        Binding(
            get: { model.settings.lowBalanceAlertEnabled },
            set: { model.setLowBalanceAlert(enabled: $0) }
        )
    }

}
