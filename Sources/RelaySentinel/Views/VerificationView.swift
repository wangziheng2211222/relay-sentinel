import SwiftUI

struct VerificationView: View {
    @EnvironmentObject private var model: AppModel

    @State private var showKey = false
    @State private var showModelPicker = false
    @State private var formError: String?
    @State private var didConfigure = false

    private var site: RelaySite { model.activeSite }
    private var snapshot: SiteSnapshot? { model.activeSnapshot }
    private var draft: VerificationDraft { model.verificationDraft(for: site.id) }
    private var endpoint: String { draft.endpoint }
    private var modelName: String { draft.model }
    private var apiKey: String { model.verificationKey(for: site.id) }
    private var selectedKeyID: Int? { draft.selectedKeyID }
    private var isManualKey: Bool { draft.isManualKey }
    private var suite: VerificationSuite { draft.suite }
    private var keySummaries: [APIKeySummary] { model.apiKeySummaries(for: site.id) }
    private var reports: [ModelVerificationReport] { model.verificationReports(for: site.id) }
    private var currentReport: ModelVerificationReport? { model.selectedVerificationReport(for: site.id) }
    private var run: VerificationRun? { model.verificationRun(for: site.id) }
    private var isRunning: Bool { run != nil }
    private var catalog: VerificationModelCatalog? { model.verificationModelCatalogs[site.id] }
    private var apiModels: [String] { catalog?.models ?? [] }
    private var siteModels: [String] { model.siteSnapshotModels(for: site.id) }
    private var knownModels: [String] { model.verificationKnownModels(for: site.id) }
    private var selectedKey: APIKeySummary? {
        guard let selectedKeyID else { return nil }
        return keySummaries.first(where: { $0.id == selectedKeyID })
    }

    private var endpointBinding: Binding<String> {
        Binding(
            get: { model.verificationDraft(for: site.id).endpoint },
            set: { newValue in
                model.updateVerificationDraft(siteID: site.id) { $0.endpoint = newValue }
            }
        )
    }

    private var modelBinding: Binding<String> {
        Binding(
            get: { model.verificationDraft(for: site.id).model },
            set: { newValue in
                model.updateVerificationDraft(siteID: site.id) { $0.model = newValue }
            }
        )
    }

    private var manualKeyBinding: Binding<String> {
        Binding(
            get: { model.manualVerificationKey(for: site.id) },
            set: { newValue in
                model.setVerificationManualKey(newValue, siteID: site.id)
            }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageTopBar(title: "模型验真") {
                    HStack(spacing: 10) {
                        LastUpdatedLabel()
                        RefreshIconButton()
                    }
                }

                configPanel
                if let run {
                    progressPanel(run)
                }
                if let formError {
                    errorStrip(formError)
                }
                if let report = currentReport {
                    VerificationReportView(report: report)
                }
                if !reports.isEmpty { historyPanel }
            }
            .padding(.horizontal, 26)
            .padding(.top, 16)
            .padding(.bottom, 28)
        }
        .onAppear {
            configureIfNeeded(force: false)
        }
        .onChange(of: model.activeSiteID) { _, _ in
            configureIfNeeded(force: true)
        }
        .onChange(of: model.activeSnapshot?.fetchedAt) { _, _ in
            handleSnapshotUpdated()
        }
    }

    // MARK: - Configuration panel

    private var configPanel: some View {
        Panel(padding: 0, radius: 18) {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 14) {
                        labeledField("API 请求地址") {
                            HStack(spacing: 7) {
                                Image(systemName: "link")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Theme.textTertiary)
                                TextField("https://example.com/v1", text: endpointBinding)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(Theme.textPrimary)
                                    .onSubmit { refreshModels(force: true) }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(inputBackground)
                        }
                        labeledField("模型名称") {
                            HStack(spacing: 7) {
                                Image(systemName: "cpu")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Theme.textTertiary)
                                TextField("例如 gpt-6.2-sol", text: modelBinding)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(Theme.textPrimary)
                                    .onSubmit {
                                        if !isManualKey {
                                            applyAutoKey(preferredForModel: modelName, force: false)
                                        }
                                    }
                                Button {
                                    showModelPicker = true
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "list.bullet")
                                            .font(.system(size: 9.5, weight: .semibold))
                                        Text(knownModels.isEmpty ? "选择模型" : "模型列表 \(knownModels.count)")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(Theme.accent)
                                    .padding(.horizontal, 8)
                                    .frame(height: 22)
                                    .background(Theme.accent.opacity(0.10), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .help("打开可选模型列表（自动获取与站点目录）")
                                .popover(isPresented: $showModelPicker, arrowEdge: .bottom) {
                                    VerificationModelPicker(
                                        models: knownModels,
                                        siteModels: Set(siteModels),
                                        selected: modelName,
                                        onSelect: { name in
                                            chooseModel(name)
                                            showModelPicker = false
                                        }
                                    )
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(inputBackground)
                        }
                    }

                    modelListStatusRow

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text("API Key")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Theme.textSecondary)
                            if !keySummaries.isEmpty {
                                Text("自动发现的 Key 保存在本机")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Theme.textTertiary)
                            }
                        }
                        keyInputRow
                    }

                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("检测方式")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Theme.textSecondary)
                            HStack(spacing: 8) {
                                ForEach(VerificationSuite.allCases) { item in
                                    suiteChip(item)
                                }
                            }
                        }
                        Spacer(minLength: 12)
                        Button {
                            startVerification()
                        } label: {
                            HStack(spacing: 6) {
                                if isRunning {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(Color.white)
                                } else {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 10.5, weight: .bold))
                                }
                                Text(isRunning ? "正在检测…" : "开始验真")
                            }
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(isRunning || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .opacity(isRunning ? 0.75 : 1)
                    }
                }
                .padding(18)
            }
        }
    }

    private var modelListStatusRow: some View {
        let isLoading = catalog?.isLoading ?? false
        let error = catalog?.error
        return HStack(spacing: 8) {
            Group {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在获取模型…")
                } else if let error, apiModels.isEmpty {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.orange)
                    Text(siteModels.isEmpty
                         ? "模型列表获取失败：\(error)"
                         : "模型列表获取失败：\(error)；仍可从站点目录选择 \(siteModels.count) 个模型")
                } else if let error, !apiModels.isEmpty {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.orange)
                    Text("已保留上次获取的 \(apiModels.count) 个模型；刷新失败：\(error)")
                } else if !apiModels.isEmpty {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.accent)
                    Text("\(apiModels.count) 个可用模型")
                } else if !siteModels.isEmpty {
                    Image(systemName: "list.bullet.rectangle")
                        .foregroundStyle(Theme.textSecondary)
                    Text("站点目录共 \(siteModels.count) 个模型")
                } else {
                    Image(systemName: "list.bullet")
                        .foregroundStyle(Theme.textTertiary)
                    Text("填入 Key 后自动获取模型")
                }
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(Theme.textSecondary)
            .lineLimit(2)

            Spacer(minLength: 8)

            Button(apiModels.isEmpty ? "获取模型列表" : "刷新模型列表") {
                refreshModels(force: true)
            }
            .buttonStyle(SecondaryButtonStyle(compact: true))
            .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLoading)
            .help("使用当前 API Key 请求站点 /models 接口")
        }
        .padding(.horizontal, 2)
    }

    private var inputBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Theme.cardMuted)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 1)
            )
    }

    private func labeledField<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var keyInputRow: some View {
        if !keySummaries.isEmpty, let key = selectedKey {
            HStack(spacing: 9) {
                Image(systemName: "key.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(key.displayName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Text("\(key.maskedKey)")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.textTertiary)
                }
                Spacer(minLength: 8)
                Menu {
                    ForEach(keySummaries) { item in
                        Button {
                            selectAutoKey(item.id)
                        } label: {
                            Text("\(item.displayName) · \(item.maskedKey)")
                        }
                    }
                    Divider()
                    Button("手动输入其他 Key") {
                        beginManualKey()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("切换 Key")
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Theme.accent.opacity(0.10), in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(inputBackground)
        } else {
            HStack(spacing: 8) {
                Image(systemName: "key")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
                Group {
                    if showKey {
                        TextField("粘贴 API Key（sk-…）", text: manualKeyBinding)
                    } else {
                        SecureField("粘贴 API Key（sk-…）", text: manualKeyBinding)
                    }
                }
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.textPrimary)
                .onSubmit { refreshModels(force: true) }
                Button {
                    showKey.toggle()
                } label: {
                    Image(systemName: showKey ? "eye.slash.fill" : "eye.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help(showKey ? "隐藏 Key" : "显示 Key")
                if !keySummaries.isEmpty {
                    Button("使用自动发现的 Key") {
                        useAutoKey()
                    }
                    .buttonStyle(QuietButtonStyle(tint: Theme.accent))
                } else {
                    Button("刷新站点并发现 Key") {
                        model.refresh(manual: true)
                    }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(inputBackground)
        }
    }

    private func suiteChip(_ item: VerificationSuite) -> some View {
        let selected = suite == item
        return Button {
            model.updateVerificationDraft(siteID: site.id) { $0.suite = item }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("\(item.title)档")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(selected ? Theme.accent : Theme.textPrimary)
                Text(item.detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textSecondary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Theme.accentSoft : Theme.cardMuted)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Theme.accent.opacity(0.45) : Theme.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func progressPanel(_ run: VerificationRun) -> some View {
        let progress = run.progress
        return Panel(padding: 16, radius: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    SoftIcon(icon: "waveform.path.ecg", tint: Theme.accent, size: 30, iconSize: 12.5)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("正在验真 \(run.model)")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("步骤 \(progress.step)/\(progress.total) · \(progress.title) · \(progress.detail)")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Text("\(progress.step)/\(progress.total)")
                        .font(.number(12, .semibold))
                        .foregroundStyle(Theme.accent)
                }
                ProgressView(value: Double(progress.step), total: Double(max(1, progress.total)))
                    .progressViewStyle(.linear)
                    .tint(Theme.accent)
                Text("可切换页面，完成后自动保存报告。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
    }

    private func errorStrip(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.orange)
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.orange.opacity(0.25), lineWidth: 1)
        )
    }

    // MARK: - History

    private var historyPanel: some View {
        Panel(padding: 0, radius: 18) {
            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: 10) {
                    SoftIcon(icon: "clock.arrow.circlepath", tint: Theme.blue, size: 30, iconSize: 12.5)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("验真记录")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                    }
                    Spacer()
                    Pill("\(reports.count) 条", color: Theme.blue)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)

                Divider().overlay(Theme.border)

                VStack(spacing: 0) {
                    ForEach(Array(reports.enumerated()), id: \.element.id) { index, report in
                        historyRow(report)
                        if index < reports.count - 1 {
                            Divider().overlay(Theme.border.opacity(0.6)).padding(.leading, 58)
                        }
                    }
                }
            }
        }
    }

    private func historyRow(_ report: ModelVerificationReport) -> some View {
        let selected = currentReport?.id == report.id
        let color = VerificationPalette.color(report.verdict)
        return HStack(spacing: 10) {
            Image(systemName: report.verdict.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 26, height: 26)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(report.model)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Pill(report.verdict.title, color: color)
                    Pill("\(report.suite.title)档", color: Theme.blue)
                }
                Text("\(DateFormat.shortDayTime(report.testedAt)) · \(report.keyLabel) · 耗时 \(report.totalLatencyMs) ms")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text("\(report.score) 分")
                .font(.number(13, .bold))
                .foregroundStyle(color)
            if selected {
                Pill("当前查看", color: Theme.accent)
            } else {
                Button("查看") {
                    withAnimation(.easeOut(duration: 0.15)) {
                        model.selectVerificationReport(siteID: site.id, id: report.id)
                    }
                }
                .buttonStyle(QuietButtonStyle(tint: Theme.accent))
            }
            Button {
                model.deleteVerificationReport(id: report.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .help("删除这条记录")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(selected ? Theme.accent.opacity(0.05) : Color.clear)
        .contentShape(Rectangle())
    }

    // MARK: - Actions & auto fill

    private func configureIfNeeded(force: Bool) {
        if didConfigure && !force { return }
        didConfigure = true
        let siteID = site.id
        var current = model.ensureVerificationDraft(for: siteID)
        formError = nil

        if current.isManualKey && model.manualVerificationKey(for: siteID).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            model.updateVerificationDraft(siteID: siteID) { $0.isManualKey = false }
            current = model.verificationDraft(for: siteID)
        }

        if current.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let first = apiModels.first ?? siteModels.first {
            model.updateVerificationDraft(siteID: siteID) { $0.model = first }
            current = model.verificationDraft(for: siteID)
        }

        if current.isManualKey {
            let key = model.verificationKey(for: siteID).trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty, let identity = model.verificationKeyIdentity(for: siteID) {
                model.fetchVerificationModels(siteID: siteID, endpoint: current.endpoint, apiKey: key, keyIdentity: identity, force: false)
            }
        } else if let keyID = current.selectedKeyID, keySummaries.contains(where: { $0.id == keyID }) {
            loadKeyFromStore(keyID: keyID)
        } else {
            applyAutoKey(preferredForModel: current.model, force: true)
        }
    }

    private func handleSnapshotUpdated() {
        let siteID = site.id
        let current = model.verificationDraft(for: siteID)
        if current.endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let base = model.apiBaseURL(for: siteID)
            if !base.isEmpty {
                model.updateVerificationDraft(siteID: siteID) { $0.endpoint = base }
            }
        }
        if model.verificationDraft(for: siteID).model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let first = apiModels.first ?? siteModels.first {
            model.updateVerificationDraft(siteID: siteID) { $0.model = first }
        }

        let updated = model.verificationDraft(for: siteID)
        if updated.isManualKey {
            let key = model.verificationKey(for: siteID).trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty, let identity = model.verificationKeyIdentity(for: siteID) {
                model.fetchVerificationModels(siteID: siteID, endpoint: updated.endpoint, apiKey: key, keyIdentity: identity, force: false)
            }
            return
        }
        if let keyID = updated.selectedKeyID, keySummaries.contains(where: { $0.id == keyID }) {
            if model.verificationKey(for: siteID).isEmpty {
                loadKeyFromStore(keyID: keyID)
            }
        } else {
            applyAutoKey(preferredForModel: updated.model, force: true)
        }
    }

    private func chooseModel(_ name: String) {
        model.updateVerificationDraft(siteID: site.id) { $0.model = name }
        formError = nil
        if !model.verificationDraft(for: site.id).isManualKey {
            applyAutoKey(preferredForModel: name, force: false)
        }
    }

    private func applyAutoKey(preferredForModel: String, force: Bool) {
        let siteID = site.id
        let keys = keySummaries
        guard !keys.isEmpty else { return }
        let current = model.verificationDraft(for: siteID)
        if current.isManualKey && !force { return }
        let quote = snapshot?.prices[preferredForModel]
        let preferredGroup = quote?.groupId ?? quote?.alternateGroups.first?.groupId
        let keyID = model.effectiveAPIKeyID(for: siteID, preferredGroupID: preferredGroup, honorStored: false) ?? keys.first?.id

        if !force, current.selectedKeyID == keyID, !current.isManualKey {
            let key = model.verificationKey(for: siteID).trimmingCharacters(in: .whitespacesAndNewlines)
            if key.isEmpty, let keyID {
                loadKeyFromStore(keyID: keyID)
            } else if let identity = model.verificationKeyIdentity(for: siteID), !key.isEmpty {
                model.fetchVerificationModels(siteID: siteID, endpoint: current.endpoint, apiKey: key, keyIdentity: identity, force: false)
            }
            return
        }

        model.updateVerificationDraft(siteID: siteID) { draft in
            draft.isManualKey = false
            draft.selectedKeyID = keyID
        }
        if let keyID {
            loadKeyFromStore(keyID: keyID)
        }
    }

    private func loadKeyFromStore(keyID: Int) {
        let siteID = site.id
        Task {
            let raw = await model.loadVerificationKey(siteID: siteID, keyID: keyID)
            guard siteID == site.id else { return }
            let current = model.verificationDraft(for: siteID)
            guard !current.isManualKey, current.selectedKeyID == keyID else { return }
            if let raw, !raw.isEmpty {
                formError = nil
            } else {
                formError = "没有在本机凭证库中找到这个 API Key，请刷新站点数据或手动粘贴 Key。"
            }
        }
    }

    private func selectAutoKey(_ id: Int) {
        model.updateVerificationDraft(siteID: site.id) { draft in
            draft.isManualKey = false
            draft.selectedKeyID = id
        }
        formError = nil
        loadKeyFromStore(keyID: id)
    }

    private func beginManualKey() {
        model.updateVerificationDraft(siteID: site.id) { draft in
            draft.isManualKey = true
            draft.selectedKeyID = nil
        }
        showKey = false
        formError = nil
    }

    private func useAutoKey() {
        applyAutoKey(preferredForModel: modelName, force: true)
    }

    private func refreshModels(force: Bool) {
        let siteID = site.id
        let current = model.verificationDraft(for: siteID)
        let key = model.verificationKey(for: siteID).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            formError = "请先等待 API Key 自动填入，或手动粘贴 Key 后再获取模型列表"
            return
        }
        let trimmedEndpoint = current.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEndpoint.isEmpty else {
            formError = "请先填写 API 请求地址"
            return
        }
        guard let identity = model.verificationKeyIdentity(for: siteID) else { return }
        formError = nil
        model.fetchVerificationModels(
            siteID: siteID,
            endpoint: trimmedEndpoint,
            apiKey: key,
            keyIdentity: identity,
            force: force
        )
    }

    private func startVerification() {
        let siteID = site.id
        let current = model.verificationDraft(for: siteID)
        let trimmedEndpoint = current.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = current.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = model.verificationKey(for: siteID).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEndpoint.isEmpty else {
            formError = "请填写 API 请求地址"
            return
        }
        guard !trimmedModel.isEmpty else {
            formError = "请选择或填写要验真的模型名称"
            return
        }
        guard !trimmedKey.isEmpty else {
            formError = "请先发现或手动粘贴 API Key"
            return
        }
        guard let url = URL(string: trimmedEndpoint), url.scheme?.lowercased() == "https" || url.host == "localhost" || url.host == "127.0.0.1" else {
            formError = "API 地址需为有效的 HTTPS 地址"
            return
        }
        formError = nil
        let label = selectedKey.map { "\($0.name.isEmpty ? "Key #\($0.id)" : $0.name) · \($0.maskedKey)" } ?? "手动填写的 Key"
        model.startVerification(
            siteID: siteID,
            endpoint: trimmedEndpoint,
            model: trimmedModel,
            apiKey: trimmedKey,
            keyLabel: label,
            suite: current.suite
        )
    }
}

// MARK: - Model picker

private struct VerificationModelPicker: View {
    let models: [String]
    let siteModels: Set<String>
    let selected: String
    let onSelect: (String) -> Void

    @State private var query = ""

    private var filtered: [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return models }
        return models.filter { $0.localizedCaseInsensitiveContains(trimmed) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
                TextField("搜索模型…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textPrimary)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.cardMuted))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 1)
            )

            if models.isEmpty {
                VStack(spacing: 6) {
                    Text("还没有可选模型")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Text("等待 API Key 自动填入后会自动获取；也可以在配置面板点「获取模型列表」。")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 26)
            } else if filtered.isEmpty {
                Text("没有匹配“\(query)”的模型")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 26)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(filtered, id: \.self) { name in
                            Button {
                                onSelect(name)
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: selected == name ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(selected == name ? Theme.accent : Theme.textTertiary)
                                    Text(name)
                                        .font(.system(size: 12, weight: selected == name ? .semibold : .regular, design: .monospaced))
                                        .foregroundStyle(Theme.textPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 6)
                                    if siteModels.contains(name) {
                                        Text("站点目录")
                                            .font(.system(size: 9, weight: .semibold))
                                            .foregroundStyle(Theme.blue)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(Theme.blue.opacity(0.11), in: Capsule())
                                    }
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    selected == name ? Theme.accent.opacity(0.09) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 250)
            }

            HStack {
                Text(models.isEmpty ? "模型列表来自 /v1/models 与站点目录 / 用量" : "共 \(models.count) 个模型 · /v1/models 与站点目录 / 用量")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textTertiary)
                Spacer()
            }
        }
        .padding(12)
        .frame(width: 340, height: 348)
    }
}

// MARK: - Report view

enum VerificationPalette {
    static func color(_ verdict: VerificationVerdict) -> Color {
        switch verdict {
        case .authentic: return Theme.accent
        case .suspicious: return Theme.orange
        case .likelyFake: return Theme.red
        case .inconclusive: return Theme.blue
        }
    }

    static func color(_ status: ProbeStatus) -> Color {
        switch status {
        case .pass: return Theme.accent
        case .warn: return Theme.orange
        case .fail: return Theme.red
        case .skip: return Theme.textTertiary
        case .error: return Theme.red
        }
    }
}

struct VerificationReportView: View {
    let report: ModelVerificationReport

    private var verdictColor: Color { VerificationPalette.color(report.verdict) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            verdictBanner
            checksPanel
        }
    }

    private var verdictBanner: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top, spacing: 13) {
                ZStack {
                    Circle()
                        .fill(verdictColor.opacity(0.15))
                    Image(systemName: report.verdict.symbol)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(verdictColor)
                }
                .frame(width: 50, height: 50)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(report.verdict.title)
                            .font(.system(size: 19, weight: .bold))
                            .foregroundStyle(Theme.textPrimary)
                        Pill("\(report.score) 分", color: verdictColor)
                        Pill("\(report.suite.title)档", color: Theme.blue)
                        Pill(DateFormat.shortDayTime(report.testedAt), color: Theme.textSecondary)
                    }
                    Text(report.summary)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("结果来自响应与计费检查，无法单独证明模型身份。")
                        .font(.ui(11)).foregroundStyle(Theme.textSecondary)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(report.model)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("用时 \(report.totalLatencyMs) ms")
                        .font(.number(10.5, .medium))
                        .foregroundStyle(Theme.textTertiary)
                }
            }

            Divider().overlay(verdictColor.opacity(0.18))

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 16) {
                    metaItem("站点", report.siteName, icon: "antenna.radiowaves.left.and.right")
                    metaItem("API Key", report.keyLabel, icon: "key.fill")
                    metaItem("返回模型", report.modelReturned ?? "未返回", icon: "cpu")
                }
                HStack(spacing: 16) {
                    metaItem("请求地址", report.endpoint, icon: "link")
                    if let total = report.totalTokens {
                        metaItem("基础请求 tokens", "\(TokenFormat.exact(Int64(total)))（入 \(report.promptTokens ?? 0) / 出 \(report.completionTokens ?? 0)）", icon: "number")
                    } else {
                        metaItem("基础请求 tokens", "未返回 usage", icon: "number")
                    }
                }
            }
        }
        .padding(18)
        .background(
            ZStack {
                Theme.card
                LinearGradient(
                    colors: [verdictColor.opacity(0.16), verdictColor.opacity(0.02), Color.clear],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(verdictColor.opacity(0.30), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.04), radius: 14, x: 0, y: 4)
    }

    private func metaItem(_ title: String, _ value: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var checksPanel: some View {
        let passCount = report.checks.filter { $0.status == .pass }.count
        let warnCount = report.checks.filter { $0.status == .warn }.count
        let failCount = report.checks.filter { $0.status == .fail || $0.status == .error }.count
        return Panel(padding: 0, radius: 18) {
            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("探针明细")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("异常和注意项建议复测")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    HStack(spacing: 6) {
                        Pill("\(passCount) 通过", color: Theme.accent)
                        if warnCount > 0 { Pill("\(warnCount) 注意", color: Theme.orange) }
                        if failCount > 0 { Pill("\(failCount) 异常", color: Theme.red) }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)

                Divider().overlay(Theme.border)

                VStack(spacing: 0) {
                    ForEach(Array(report.checks.enumerated()), id: \.element.id) { index, check in
                        checkRow(check)
                        if index < report.checks.count - 1 {
                            Divider().overlay(Theme.border.opacity(0.6)).padding(.leading, 46)
                        }
                    }
                }

                Divider().overlay(Theme.border)

                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.top, 1)
                    Text(report.note)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textTertiary)
                        .lineSpacing(2.5)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            }
        }
    }

    private func checkRow(_ check: VerificationCheck) -> some View {
        let color = VerificationPalette.color(check.status)
        return HStack(alignment: .top, spacing: 11) {
            Image(systemName: check.status.symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Text(check.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Pill(check.status.title, color: color)
                    if check.critical && check.status == .fail {
                        Pill("关键异常", color: Theme.red, icon: "exclamationmark.triangle.fill")
                    }
                    Spacer(minLength: 6)
                    if let ms = check.latencyMs, ms > 0 {
                        Text("\(ms) ms")
                            .font(.number(10.5, .medium))
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                Text(check.summary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textSecondary)
                    .lineSpacing(2.5)
                    .fixedSize(horizontal: false, vertical: true)
                if !check.evidence.isEmpty {
                    VStack(alignment: .leading, spacing: 2.5) {
                        ForEach(Array(check.evidence.enumerated()), id: \.offset) { _, line in
                            HStack(alignment: .top, spacing: 5) {
                                Text("·")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(Theme.textTertiary)
                                Text(line)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Theme.textTertiary)
                                    .lineSpacing(2)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .padding(.top, 2)
                    .padding(.leading, 2)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }
}