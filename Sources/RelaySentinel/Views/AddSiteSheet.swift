import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct AddSiteSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var address = ""
    @State private var report: SiteProbeReport?
    @State private var checkedURL: String?
    @State private var nonce = 0
    @State private var error: String?
    @State private var importedAdapter: CustomAdapterDefinition?
    @State private var adapterFileName: String?
    @State private var adapterError: String?
    @State private var adapterNonce = 0

    private var url: String? { AppModel.normalizeSiteURL(address) }
    private var result: SiteProbeReport? { url == checkedURL ? report : nil }
    private var suggestedName: String {
        let title = result?.capabilities.siteTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !title.isEmpty { return String(title.prefix(20)) }
        if let adapter = importedAdapter, !adapter.name.isEmpty { return String(adapter.name.prefix(20)) }
        return url.flatMap { URL(string: $0)?.host } ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("添加中转站").font(.ui(19, .bold))
            field("站点地址", placeholder: "example.com", text: $address)
            field("显示名称（可选）", placeholder: suggestedName.isEmpty ? "自动识别" : suggestedName, text: $name)
            importedAdapterRow
            if let adapterError {
                Text(adapterError)
                    .font(.ui(11))
                    .foregroundStyle(Theme.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let result {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: result.isRecognized ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(result.isRecognized ? Theme.accent : Theme.orange)
                        Text(status(result)).font(.ui(12)).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if importedAdapter == nil {
                            Button("重新检测") {
                                report = nil
                                nonce += 1
                            }.buttonStyle(QuietButtonStyle(tint: Theme.accent))
                        }
                    }
                    if !result.isRecognized && importedAdapter == nil {
                        HStack(spacing: 6) {
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Theme.accent)
                            Text("也可以复制提示词交给 Codex 生成 .relayadapter.json 适配文件，再回到这里导入")
                                .font(.ui(10.5))
                                .foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 6)
                            Button("复制 Codex 提示词") {
                                copyCodexPrompt(result)
                            }
                            .buttonStyle(QuietButtonStyle(tint: Theme.accent))
                        }
                    }
                }
                .padding(12).background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                .help(result.capabilities.capabilitySummary)
            } else if url != nil {
                HStack { ProgressView().controlSize(.small); Text("正在识别站点…") }
            } else if !address.isEmpty {
                Text("请输入有效的 HTTPS 地址").foregroundStyle(Theme.orange)
            }
            if let error { Text(error).foregroundStyle(Theme.red) }
            Divider()
            HStack {
                Label("登录凭证和 Key 保存在本机", systemImage: "lock")
                    .font(.ui(11)).foregroundStyle(Theme.textSecondary)
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
                Button(result?.isRecognized == false && importedAdapter == nil ? "仍然保存并登录" : "保存并登录", action: submit)
                    .buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                    .disabled(result == nil)
            }
        }
        .foregroundStyle(Theme.textPrimary).padding(24).frame(width: 490)
        .background(Theme.background)
        .onChange(of: address) { _, _ in error = nil }
        .onChange(of: name) { _, _ in error = nil }
        .task(id: "\(url ?? "")|\(nonce)|\(adapterNonce)") {
            report = nil
            guard let url else { return }
            if let adapter = importedAdapter {
                let caps = adapter.makeCapabilities(siteTitle: adapter.name, probedAt: Date())
                checkedURL = url
                report = SiteProbeReport(
                    capabilities: caps,
                    providerType: .custom,
                    reachable: true,
                    isRecognized: true,
                    message: "已加载自定义适配器：\(adapter.name)"
                )
                return
            }
            try? await Task.sleep(nanoseconds: 420_000_000)
            guard !Task.isCancelled else { return }
            let value = await SiteCapabilityProbe.probe(baseURL: url)
            guard !Task.isCancelled, url == self.url else { return }
            checkedURL = url
            report = value
        }
    }

    @ViewBuilder
    private var importedAdapterRow: some View {
        if let adapter = importedAdapter {
            HStack(spacing: 9) {
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("已加载自定义适配器：\(adapter.name)")
                        .font(.ui(12, .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Text("\(adapter.id) · \(adapter.declaredCapabilities.count) 项能力\(adapterFileName.map { " · \($0)" } ?? "")")
                        .font(.ui(10.5))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 6)
                Button("移除") {
                    importedAdapter = nil
                    adapterFileName = nil
                    adapterError = nil
                    adapterNonce += 1
                }
                .buttonStyle(QuietButtonStyle(tint: Theme.red))
            }
            .padding(10)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.accent.opacity(0.25)))
        } else {
            HStack(spacing: 8) {
                Button {
                    chooseAdapterFile()
                } label: {
                    Label("导入适配文件（可选）", systemImage: "puzzlepiece.extension")
                }
                .buttonStyle(SecondaryButtonStyle(compact: true))
                Text("已有 Codex 生成的 .relayadapter.json？导入后无需等待自动识别")
                    .font(.ui(10.5))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
    }

    private func chooseAdapterFile() {
        let panel = NSOpenPanel()
        panel.title = "选择适配文件"
        panel.message = "选择 Codex 生成的 .relayadapter.json 文件"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let fileURL = panel.url else { return }
        do {
            let adapter = try CustomAdapterDefinition.parse(fileURL: fileURL)
            importedAdapter = adapter
            adapterFileName = fileURL.lastPathComponent
            adapterError = nil
            adapterNonce += 1
            if address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let host = adapter.match?.hosts?.first, !host.isEmpty {
                address = "https://" + host
            }
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                name = adapter.name
            }
        } catch {
            importedAdapter = nil
            adapterFileName = fileURL.lastPathComponent
            adapterError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            adapterNonce += 1
        }
    }

    private func field(_ title: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.ui(12, .medium)).foregroundStyle(Theme.textSecondary)
            TextField(placeholder, text: text).textFieldStyle(.plain).font(.ui(14))
                .autocorrectionDisabled(true).padding(.horizontal, 12).frame(height: 38)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.border))
        }
    }

    private func status(_ result: SiteProbeReport) -> String {
        guard result.reachable else { return "暂时无法连接，请核对地址" }
        guard result.isRecognized else { return "暂不支持该站点，保存后可能无法同步" }
        let caps = result.capabilities
        if caps.architecture == .custom {
            let adapterName = caps.siteTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return "自定义适配器\(adapterName.isEmpty ? "" : " · \(adapterName)") · \(caps.supported.count) 项能力 · 登录后同步"
        }
        if !caps.supports(.profile) { return "未检测到账户余额接口" }
        if !caps.supports(.usageStats) && !caps.supports(.dashboard) { return "可查余额，暂无用量数据" }
        return caps.architecture.displayName + " · 登录后同步余额和用量"
    }

    private func copyCodexPrompt(_ result: SiteProbeReport) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        CodexSupportPrompt.copyToPasteboard(
            siteName: trimmedName.isEmpty ? suggestedName : trimmedName,
            baseURL: url ?? address.trimmingCharacters(in: .whitespacesAndNewlines),
            capabilities: result.capabilities,
            providerType: result.providerType,
            probeMessage: result.reachable ? nil : result.message
        )
        model.showToast("已复制 Codex 提示词，粘贴给 Codex 生成 .relayadapter.json 后导入")
    }

    private func submit() {
        guard let url, let result else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? suggestedName : trimmed
        if let message = model.validateNewSite(name: resolved, baseURL: url) {
            error = message
            return
        }
        let adapter = importedAdapter
        let providerType: ProviderType = adapter != nil ? .custom : (result.providerType ?? .sub2api)
        let capabilities: SiteCapabilities?
        if let adapter {
            capabilities = adapter.makeCapabilities(siteTitle: adapter.name, probedAt: Date())
        } else {
            capabilities = result.reachable ? result.capabilities : nil
        }
        guard let site = model.addSite(name: resolved, baseURL: url, providerType: providerType,
                                       capabilities: capabilities, customAdapter: adapter) else {
            error = "保存失败，请检查地址"
            return
        }
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            model.startLogin(for: site)
        }
    }
}
