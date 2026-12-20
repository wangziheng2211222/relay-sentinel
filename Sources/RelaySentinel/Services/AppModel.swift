import Foundation
import AppKit
import UserNotifications

enum SidebarSection: String, CaseIterable, Identifiable {
    case overview, models, verify, compare, orders, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "总览"
        case .models: return "模型消费"
        case .verify: return "模型验真"
        case .compare: return "横向对比"
        case .orders: return "充值记录"
        case .settings: return "站点与设置"
        }
    }

    var icon: String {
        switch self {
        case .overview: return "square.grid.2x2.fill"
        case .models: return "chart.bar.xaxis"
        case .verify: return "checkmark.shield.fill"
        case .compare: return "arrow.left.arrow.right"
        case .orders: return "creditcard.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

private enum DefaultsKey {
    static let sites = "relay.sites.v1"
    static let todayModels = "relay.todayModels.v1"
    static let activeSiteID = "relay.activeSiteID"
    static let settings = "relay.settings.v1"
    static let lowBalancePrefix = "relay.lowBalanceNotified."
    static let selectedAPIKeyPrefix = "relay.selectedAPIKey."
    static let verificationReports = "relay.verifications.v1"
    static let verificationDrafts = "relay.verifyDrafts.v1"
}

private struct CachedSession {
    let session: ProviderSession
    let expiresAt: Date
}

@MainActor
final class AppModel: ObservableObject {
    @Published var sites: [RelaySite] = []
    @Published var activeSiteID: String = ""
    @Published var snapshots: [String: SiteSnapshot] = [:]
    @Published var selectedSection: SidebarSection = .overview
    @Published private var todayModels = UserDefaults.standard.dictionary(forKey: DefaultsKey.todayModels) as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(todayModels, forKey: DefaultsKey.todayModels) }
    }

    @Published var selectedRange: UsageRange = .today
    @Published var settings = AppSettings()
    @Published var refreshingSiteIDs: Set<String> = []
    @Published var quickRefreshingSiteIDs: Set<String> = []
    @Published var probingSiteIDs: Set<String> = []
    @Published var siteErrors: [String: String] = [:]
    @Published var authExpiredSiteIDs: Set<String> = []
    @Published var credentialSiteIDs: Set<String> = []
    @Published var loginSheetSite: RelaySite?
    @Published var showAddSiteSheet = false
    @Published var toastMessage: String?
    @Published var quickLatency: [String: Int] = [:]
    @Published var quickErrors: [String: String] = [:]
    @Published var verificationReports: [ModelVerificationReport] = []
    @Published var verifyModelName: String?
    /// 每个站点的验真表单草稿（持久化；不含 API Key 明文）。
    @Published var verificationDrafts: [String: VerificationDraft] = [:]
    /// 每个站点正在运行的验真任务；提升到 AppModel 持有，切换菜单不会中断。
    @Published var verificationRuns: [String: VerificationRun] = [:]
    /// 每个站点从 `/v1/models` 自动获取的模型列表（内存缓存）。
    @Published var verificationModelCatalogs: [String: VerificationModelCatalog] = [:]
    /// 已解析到内存的自动发现 API Key（不落盘）；按 keyID 校验，避免切换 Key 时误用旧值。
    @Published var verificationResolvedKeys: [String: VerificationResolvedKey] = [:]
    /// 手动填写的 API Key（只在本次运行内保存在内存，不写入磁盘）。
    @Published var verificationManualKeys: [String: String] = [:]
    /// 当前查看的验真报告 ID（按站点），切换菜单后仍保持。
    @Published var selectedVerificationReportIDs: [String: String] = [:]

    private let notificationDelegate = NotificationDelegate()
    private var timerTask: Task<Void, Never>?
    private var fastTimerTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var cachedSessions: [String: CachedSession] = [:]
    private var secretAccounts: Set<String> = []
    /// 本次运行内已读取过的 refresh token；避免 access token 过期或重试时反复访问本机凭证库。
    private var cachedRefreshTokens: [String: String] = [:]
    /// 本次运行内已拿到的 API Key 明文（按站点）；本机内存保存，不落盘、不写日志，快刷与验真不再反复读凭证库。
    private var cachedAPIKeyPayloads: [String: [String: String]] = [:]
    private var verificationTasks: [String: Task<Void, Never>] = [:]
    private var modelCatalogTasks: [String: Task<Void, Never>] = [:]

    init() {
        let defaults = UserDefaults.standard

        if let data = defaults.data(forKey: DefaultsKey.sites),
           let decoded = try? JSONDecoder().decode([RelaySite].self, from: data) {
            sites = decoded
        }

        if let savedActive = defaults.string(forKey: DefaultsKey.activeSiteID),
           sites.contains(where: { $0.id == savedActive }) {
            activeSiteID = savedActive
        } else {
            activeSiteID = sites.first?.id ?? ""
        }

        if let data = defaults.data(forKey: DefaultsKey.settings),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            settings = decoded
        }

        var cached: [String: SiteSnapshot] = [:]
        for site in sites {
            if let snapshot = SnapshotStore.load(siteID: site.id) {
                cached[site.id] = snapshot
            }
        }
        snapshots = cached

        if let data = defaults.data(forKey: DefaultsKey.verificationReports),
           let decoded = try? JSONDecoder().decode([ModelVerificationReport].self, from: data) {
            verificationReports = decoded
        }

        if let data = defaults.data(forKey: DefaultsKey.verificationDrafts),
           let decoded = try? JSONDecoder().decode([String: VerificationDraft].self, from: data) {
            verificationDrafts = decoded
        }

        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().delegate = notificationDelegate
        }

        rescheduleAutoRefresh()

        Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            // 本机凭证检查放到后台线程，避免阻塞界面启动。
            let accounts = self.sites.map { (id: $0.id, apiKey: Self.apiKeyAccount($0.id)) }
            let existing = await Task.detached(priority: .userInitiated) {
                Set(accounts.flatMap { pair -> [String] in
                    var found: [String] = []
                    if SecretStore.exists(account: pair.id) { found.append(pair.id) }
                    if SecretStore.exists(account: pair.apiKey) { found.append(pair.apiKey) }
                    return found
                })
            }.value
            guard !Task.isCancelled else { return }
            self.secretAccounts = existing
            self.credentialSiteIDs = Set(accounts.map(\.id).filter { existing.contains($0) })
            self.refreshMonitoredSites()
            self.probeMissingCapabilities()
        }
    }

    deinit {
        timerTask?.cancel()
        fastTimerTask?.cancel()
        toastTask?.cancel()
    }

    // MARK: - Derived state

    var activeSite: RelaySite {
        sites.first(where: { $0.id == activeSiteID }) ?? sites.first ?? .empty
    }

    func todayUsage(for snapshot: SiteSnapshot) -> TodayUsage {
        TodayUsage(snapshot: snapshot, settings: settings, selection: todayModels[snapshot.siteID])
    }

    func selectTodayModel(_ name: String?, siteID: String) {
        todayModels[siteID] = name
    }

    var activeSnapshot: SiteSnapshot? {
        snapshots[activeSiteID]
    }

    var globalFinanceSummary: GlobalFinanceSummary {
        GlobalFinanceSummary(sites.compactMap { snapshots[$0.id] })
    }

    var isRefreshing: Bool {
        refreshingSiteIDs.contains(activeSiteID)
    }

    var activeError: String? {
        siteErrors[activeSiteID]
    }

    var activeNeedsLogin: Bool {
        !credentialSiteIDs.contains(activeSiteID) || authExpiredSiteIDs.contains(activeSiteID)
    }

    var shouldShowWelcome: Bool {
        // 没有任何站点时始终停在欢迎页，引导用户自己添加站点。
        if sites.isEmpty { return true }
        return selectedSection != .settings && selectedSection != .compare && activeSnapshot == nil && activeNeedsLogin
    }

    var isLowBalance: Bool {
        guard settings.lowBalanceAlertEnabled, let snapshot = activeSnapshot else { return false }
        return snapshot.profile.balance < settings.lowBalanceThreshold
    }

    var menuSites: [RelaySite] {
        if sites.isEmpty { return [] }
        let pinned = sites.filter { settings.menuSiteIDs.contains($0.id) }
        return pinned.isEmpty ? [activeSite] : pinned
    }

    var menuBarText: String {
        if sites.isEmpty { return "中转站钱包保镖" }
        let displayed = menuSites
        return displayed.map { site in
            let amount = needsLogin(for: site) ? "—" : snapshots[site.id].map { MoneyFormat.usd($0.profile.balance) } ?? "—"
            guard settings.showMenuSiteName || displayed.count > 1 else { return amount }
            let name = site.name.count > 8 ? String(site.name.prefix(8)) + "…" : site.name
            return "\(name) \(amount)"
        }.joined(separator: "  ·  ")
    }

    func pinMenuSite(_ site: RelaySite, enabled: Bool) {
        updateSettings {
            if enabled { $0.menuSiteIDs.insert(site.id) }
            else { $0.menuSiteIDs.remove(site.id) }
        }
        if enabled {
            refreshIfStale(siteID: site.id)
            if snapshots[site.id] != nil { refreshQuickBalance(siteID: site.id) }
        }
    }

    private var monitoredSites: [RelaySite] {
        sites.filter { site in
            !needsLogin(for: site) && (site.id == activeSiteID || settings.menuSiteIDs.contains(site.id) || selectedSection == .compare)
        }
    }

    func refreshMonitoredSites() {
        for site in monitoredSites {
            refreshIfStale(siteID: site.id, maxAge: 60)
            if snapshots[site.id] != nil { refreshQuickBalance(siteID: site.id) }
        }
    }

    func refreshComparison(force: Bool = false) {
        for site in sites where !needsLogin(for: site) {
            if force { refresh(siteID: site.id) }
            else { refreshIfStale(siteID: site.id, maxAge: 60) }
        }
    }

    func hasCredential(for siteID: String) -> Bool {
        credentialSiteIDs.contains(siteID)
    }

    func needsLogin(for site: RelaySite) -> Bool {
        !credentialSiteIDs.contains(site.id) || authExpiredSiteIDs.contains(site.id)
    }

    func snapshot(for siteID: String) -> SiteSnapshot? {
        snapshots[siteID]
    }

    func error(for siteID: String) -> String? {
        siteErrors[siteID]
    }

    // MARK: - Refresh

    func refreshIfStale(siteID: String? = nil, maxAge: TimeInterval = 60) {
        let id = siteID ?? activeSiteID
        guard credentialSiteIDs.contains(id), !authExpiredSiteIDs.contains(id) else { return }
        guard !refreshingSiteIDs.contains(id) else { return }
        if let snapshot = snapshots[id], Calendar.current.isDateInToday(snapshot.fetchedAt), Date().timeIntervalSince(snapshot.fetchedAt) < maxAge { return }
        refresh(siteID: id)
    }

    func refresh(siteID: String? = nil, manual: Bool = false) {
        let id = siteID ?? activeSiteID
        guard let site = sites.first(where: { $0.id == id }),
              let provider = ProviderRegistry.provider(for: site) else { return }
        guard !refreshingSiteIDs.contains(id) else { return }
        refreshingSiteIDs.insert(id)

        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.fetchFullSnapshotWithRetry(site: site, provider: provider)
                await self.storeDiscoveredAPIKeys(result.discoveredKeys, siteID: id)
                self.applySnapshot(result.snapshot, for: site)
                self.quickLatency[id] = nil
                if manual { self.showToast("已更新 \(site.name) 数据") }
            } catch {
                self.handleRefreshError(error, siteID: id, siteName: site.name, manual: manual)
            }
            self.refreshingSiteIDs.remove(id)
        }
    }

    /// 复用未过期的 access token，避免每次刷新都轮换 refresh token；只有接口返回 401 时才强制换新会话并重试一次。
    private func fetchFullSnapshotWithRetry(site: RelaySite, provider: RelayProvider) async throws -> ProviderFetchResult {
        let current = try await session(for: site, forceRefresh: false)
        do {
            return try await provider.fetchSnapshot(site: site, session: current, now: Date(), timeZone: .current)
        } catch let error as ProviderError where error.isSessionExpired {
            cachedSessions.removeValue(forKey: site.id)
            let fresh = try await session(for: site, forceRefresh: true)
            return try await provider.fetchSnapshot(site: site, session: fresh, now: Date(), timeZone: .current)
        }
    }

    private func session(for site: RelaySite, forceRefresh: Bool) async throws -> ProviderSession {
        if !forceRefresh, let cached = cachedSessions[site.id], cached.expiresAt > Date().addingTimeInterval(60) {
            return cached.session
        }
        let storedToken: String?
        if let cachedToken = cachedRefreshTokens[site.id], !cachedToken.isEmpty {
            storedToken = cachedToken
        } else {
            let token = await Task.detached(priority: .userInitiated) {
                SecretStore.read(account: site.id)
            }.value
            if let token, !token.isEmpty {
                cachedRefreshTokens[site.id] = token
            }
            storedToken = token
        }
        guard let storedToken, !storedToken.isEmpty else {
            credentialSiteIDs.remove(site.id)
            authExpiredSiteIDs.insert(site.id)
            throw ProviderError.sessionExpired("请先登录 \(site.name)")
        }
        guard let provider = ProviderRegistry.provider(for: site) else {
            throw ProviderError.configuration("暂不支持该站点类型")
        }
        let session: ProviderSession
        do {
            session = try await provider.createSession(site: site, storedRefreshToken: storedToken)
        } catch let error as ProviderError where error.isSessionExpired {
            cachedRefreshTokens.removeValue(forKey: site.id)
            throw error
        }
        if let rotated = session.rotatedRefreshToken, !rotated.isEmpty, rotated != storedToken {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try SecretStore.save(rotated, account: site.id)
                }.value
                secretAccounts.insert(site.id)
                cachedRefreshTokens[site.id] = rotated
            } catch {
                authExpiredSiteIDs.insert(site.id)
                throw ProviderError.server("登录凭证已更新，但写入本机凭证库失败，请重新登录")
            }
        }
        let lifetime = TimeInterval(max(60, session.expiresIn ?? 3600))
        cachedSessions[site.id] = CachedSession(session: session, expiresAt: Date().addingTimeInterval(lifetime))
        return session
    }

    // MARK: - Quick balance

    /// 轻量余额检查：优先用 API Key 单请求 `/v1/usage`，无需刷新登录会话；失败时回退到缓存的会话 + 账户资料接口。
    func refreshQuickBalance(siteID: String? = nil, manual: Bool = false) {
        let id = siteID ?? activeSiteID
        guard let site = sites.first(where: { $0.id == id }),
              let provider = ProviderRegistry.provider(for: site) else { return }
        guard credentialSiteIDs.contains(id), !authExpiredSiteIDs.contains(id) else {
            if manual { showToast("请先登录 \(site.name)") }
            return
        }
        guard !quickRefreshingSiteIDs.contains(id), !refreshingSiteIDs.contains(id) else {
            if manual { showToast("正在刷新，请稍候") }
            return
        }
        quickRefreshingSiteIDs.insert(id)

        Task { [weak self] in
            guard let self else { return }
            let started = Date()
            do {
                let rawKey: String?
                if let keyID = self.effectiveAPIKeyID(for: id) {
                    rawKey = await self.rawAPIKey(siteID: id, keyID: keyID)
                } else {
                    rawKey = nil
                }
                let update: QuickBalanceSnapshot
                if let rawKey, !rawKey.isEmpty {
                    do {
                        update = try await provider.fetchQuickBalance(site: site, apiKey: rawKey, accessToken: nil)
                    } catch {
                        update = try await self.quickBalanceUsingSession(site: site, provider: provider)
                    }
                } else {
                    update = try await self.quickBalanceUsingSession(site: site, provider: provider)
                }
                let ms = max(1, Int(Date().timeIntervalSince(started) * 1000))
                self.applyQuickBalance(update, siteID: id, latencyMs: ms)
                if manual { self.showToast("余额已核对：\(MoneyFormat.usd(update.balance)) · \(ms) ms") }
            } catch {
                let message = (error as? ProviderError)?.errorDescription ?? error.localizedDescription
                if let providerError = error as? ProviderError, providerError.isSessionExpired {
                    self.authExpiredSiteIDs.insert(id)
                    self.cachedSessions.removeValue(forKey: id)
                }
                self.quickErrors[id] = message
                if manual { self.showToast("余额快刷失败：\(message)") }
            }
            self.quickRefreshingSiteIDs.remove(id)
        }
    }

    /// 用登录会话调账户资料接口；access token 过期（401）时强制刷新一次再重试。
    private func quickBalanceUsingSession(site: RelaySite, provider: RelayProvider) async throws -> QuickBalanceSnapshot {
        let current = try await session(for: site, forceRefresh: false)
        do {
            return try await provider.fetchQuickBalance(site: site, apiKey: nil, accessToken: current.accessToken)
        } catch let error as ProviderError where error.isSessionExpired {
            cachedSessions.removeValue(forKey: site.id)
            let fresh = try await session(for: site, forceRefresh: true)
            return try await provider.fetchQuickBalance(site: site, apiKey: nil, accessToken: fresh.accessToken)
        }
    }

    private func applyQuickBalance(_ update: QuickBalanceSnapshot, siteID: String, latencyMs: Int) {
        guard var snapshot = snapshots[siteID] else {
            quickErrors.removeValue(forKey: siteID)
            return
        }
        let changed = snapshot.profile.balance != update.balance
        snapshot.profile.balance = update.balance
        snapshot.balanceCheckedAt = Date()
        snapshot.balanceSource = update.source
        snapshots[siteID] = snapshot
        SnapshotStore.save(snapshot)
        quickErrors.removeValue(forKey: siteID)
        quickLatency[siteID] = latencyMs
        if changed, let site = sites.first(where: { $0.id == siteID }) {
            checkLowBalance(snapshot: snapshot, site: site)
        }
    }

    // MARK: - API Key 自动发现与读取

    nonisolated static func apiKeyAccount(_ siteID: String) -> String {
        "apikey.\(siteID)"
    }

    private func storeDiscoveredAPIKeys(_ keys: [DiscoveredAPIKey], siteID: String) async {
        let account = Self.apiKeyAccount(siteID)
        var dict: [String: String] = [:]
        for key in keys {
            dict[String(key.id)] = key.rawKey
        }
        let previousSummaries = (snapshots[siteID]?.apiKeyList ?? []).sorted { $0.id < $1.id }
        let newSummaries = keys.map(\.summary).sorted { $0.id < $1.id }
        do {
            if dict.isEmpty {
                cachedAPIKeyPayloads.removeValue(forKey: siteID)
                if secretAccounts.contains(account) {
                    await Task.detached(priority: .utility) {
                        SecretStore.delete(account: account)
                    }.value
                }
                secretAccounts.remove(account)
                UserDefaults.standard.removeObject(forKey: DefaultsKey.selectedAPIKeyPrefix + siteID)
                return
            }
            // 完整同步已经从站点响应拿到明文 Key：直接放入本次运行的内存缓存，快刷 / 验真无需再读凭证库。
            cachedAPIKeyPayloads[siteID] = dict
            let unchanged = newSummaries == previousSummaries && secretAccounts.contains(account)
            if !unchanged {
                let data = try JSONEncoder().encode(dict)
                guard let text = String(data: data, encoding: .utf8) else { return }
                try await Task.detached(priority: .userInitiated) {
                    try SecretStore.save(text, account: account)
                }.value
                secretAccounts.insert(account)
            }
            if let stored = UserDefaults.standard.object(forKey: DefaultsKey.selectedAPIKeyPrefix + siteID) as? Int,
               !keys.contains(where: { $0.id == stored }) {
                UserDefaults.standard.removeObject(forKey: DefaultsKey.selectedAPIKeyPrefix + siteID)
            }
        } catch {
            showToast("API Key 自动保存失败，模型验真可手动粘贴 Key")
        }
    }

    func apiKeySummaries(for siteID: String) -> [APIKeySummary] {
        snapshots[siteID]?.apiKeyList ?? []
    }

    /// 选择默认使用的 Key：可选优先保留用户显式选择、按模型分组匹配或取首个可用 Key。
    func effectiveAPIKeyID(for siteID: String, preferredGroupID: Int? = nil, honorStored: Bool = true) -> Int? {
        let keys = apiKeySummaries(for: siteID)
        guard !keys.isEmpty else { return nil }
        if honorStored,
           let stored = UserDefaults.standard.object(forKey: DefaultsKey.selectedAPIKeyPrefix + siteID) as? Int,
           keys.contains(where: { $0.id == stored }) {
            return stored
        }
        if let preferredGroupID {
            if let match = keys.first(where: { $0.groupId == preferredGroupID && $0.isActive })
                ?? keys.first(where: { $0.groupId == preferredGroupID }) {
                return match.id
            }
        }
        return keys.first(where: { $0.isActive })?.id ?? keys.first?.id
    }

    func setSelectedAPIKey(siteID: String, keyID: Int?) {
        let key = DefaultsKey.selectedAPIKeyPrefix + siteID
        if let keyID {
            UserDefaults.standard.set(keyID, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    func rawAPIKey(siteID: String, keyID: Int) async -> String? {
        if let cached = cachedAPIKeyPayloads[siteID] {
            return cached[String(keyID)]
        }
        let account = Self.apiKeyAccount(siteID)
        let raw = await Task.detached(priority: .userInitiated) {
            SecretStore.read(account: account)
        }.value
        guard let raw, let data = raw.data(using: .utf8),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            return nil
        }
        cachedAPIKeyPayloads[siteID] = dict
        return dict[String(keyID)]
    }

    func apiBaseURL(for siteID: String) -> String {
        if let cached = snapshots[siteID]?.apiBaseURL, !cached.isEmpty {
            return cached
        }
        guard let site = sites.first(where: { $0.id == siteID }) else { return "" }
        switch site.providerType {
        case .sub2api:
            return Sub2APIProvider.apiBaseURL(for: site)
        case .newapi, .veloera:
            return NewAPIProvider.apiBaseURL(for: site)
        case .oneapi:
            return OneAPIProvider.apiBaseURL(for: site)
        case .custom:
            if let adapter = site.customAdapter {
                return adapter.resolvedAPIBaseURL(siteBaseURL: site.normalizedBaseURL)
            }
            return site.normalizedBaseURL + "/v1"
        }
    }

    // MARK: - Verification

    func startVerification(for model: String) {
        let siteID = activeSiteID
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        updateVerificationDraft(siteID: siteID) { draft in
            if !trimmed.isEmpty { draft.model = trimmed }
            if draft.endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                draft.endpoint = self.apiBaseURL(for: siteID)
            }
        }
        verifyModelName = nil
        ensureVerificationDraft(for: siteID)
        selectedSection = .verify
    }

    // MARK: Verification drafts & keys

    func verificationDraft(for siteID: String) -> VerificationDraft {
        if let draft = verificationDrafts[siteID] { return draft }
        return VerificationDraft(endpoint: apiBaseURL(for: siteID))
    }

    @discardableResult
    func ensureVerificationDraft(for siteID: String) -> VerificationDraft {
        var draft = verificationDrafts[siteID] ?? VerificationDraft(endpoint: apiBaseURL(for: siteID))
        let base = apiBaseURL(for: siteID)
        if draft.endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !base.isEmpty {
            draft.endpoint = base
        }
        if let pending = verifyModelName?.trimmingCharacters(in: .whitespacesAndNewlines), !pending.isEmpty {
            draft.model = pending
            verifyModelName = nil
        }
        if verificationDrafts[siteID] != draft {
            verificationDrafts[siteID] = draft
            persistVerificationDrafts()
        }
        return draft
    }

    func updateVerificationDraft(siteID: String, _ mutate: (inout VerificationDraft) -> Void) {
        var draft = verificationDrafts[siteID] ?? VerificationDraft(endpoint: apiBaseURL(for: siteID))
        mutate(&draft)
        guard verificationDrafts[siteID] != draft else { return }
        verificationDrafts[siteID] = draft
        persistVerificationDrafts()
    }

    func setVerificationManualKey(_ value: String, siteID: String) {
        if value.isEmpty {
            verificationManualKeys.removeValue(forKey: siteID)
        } else {
            verificationManualKeys[siteID] = value
        }
    }

    func manualVerificationKey(for siteID: String) -> String {
        verificationManualKeys[siteID] ?? ""
    }

    func verificationKeyIdentity(for siteID: String) -> String? {
        let draft = verificationDraft(for: siteID)
        if draft.isManualKey {
            let key = manualVerificationKey(for: siteID).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { return nil }
            return "manual-\(key.count)-\(key.suffix(6))"
        }
        guard let keyID = draft.selectedKeyID else { return nil }
        return "key-\(keyID)"
    }

    /// 当前验真实际可用的 API Key 明文；手动 Key 或已解析的自动发现 Key 都保存在内存中。
    func verificationKey(for siteID: String) -> String {
        let draft = verificationDraft(for: siteID)
        if draft.isManualKey {
            return manualVerificationKey(for: siteID)
        }
        guard let keyID = draft.selectedKeyID,
              let resolved = verificationResolvedKeys[siteID],
              resolved.keyID == keyID else { return "" }
        return resolved.value
    }

    /// 从内存缓存 / 本机凭证库解析自动发现的 API Key，并在成功后自动获取模型列表。
    @discardableResult
    func loadVerificationKey(siteID: String, keyID: Int) async -> String? {
        let raw = await rawAPIKey(siteID: siteID, keyID: keyID)
        guard let raw, !raw.isEmpty else {
            if verificationResolvedKeys[siteID]?.keyID == keyID {
                verificationResolvedKeys.removeValue(forKey: siteID)
            }
            return nil
        }
        let current = verificationDraft(for: siteID)
        guard !current.isManualKey, current.selectedKeyID == keyID else { return raw }
        verificationResolvedKeys[siteID] = VerificationResolvedKey(keyID: keyID, value: raw)
        fetchVerificationModels(
            siteID: siteID,
            endpoint: current.endpoint,
            apiKey: raw,
            keyIdentity: "key-\(keyID)",
            force: false
        )
        return raw
    }

    // MARK: Verification model catalog

    func siteSnapshotModels(for siteID: String) -> [String] {
        guard let snapshot = snapshots[siteID] else { return [] }
        var names = Set(snapshot.prices.keys)
        for list in snapshot.rangeModels.values {
            for usage in list where !usage.model.isEmpty {
                names.insert(usage.model)
            }
        }
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func verificationKnownModels(for siteID: String) -> [String] {
        var names = Set(siteSnapshotModels(for: siteID))
        if let catalog = verificationModelCatalogs[siteID] {
            names.formUnion(catalog.models)
        }
        let current = verificationDraft(for: siteID).model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !current.isEmpty { names.insert(current) }
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func fetchVerificationModels(
        siteID: String,
        endpoint: String,
        apiKey: String,
        keyIdentity: String,
        force: Bool = false
    ) {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty, !trimmedEndpoint.isEmpty else { return }
        if !force,
           let existing = verificationModelCatalogs[siteID],
           existing.endpoint == trimmedEndpoint,
           existing.keyIdentity == keyIdentity,
           !existing.models.isEmpty {
            return
        }
        modelCatalogTasks[siteID]?.cancel()
        var catalog = verificationModelCatalogs[siteID] ?? VerificationModelCatalog()
        catalog.isLoading = true
        catalog.error = nil
        catalog.endpoint = trimmedEndpoint
        catalog.keyIdentity = keyIdentity
        verificationModelCatalogs[siteID] = catalog

        modelCatalogTasks[siteID] = Task { [weak self] in
            do {
                let models = try await ModelCatalogFetcher.fetch(endpoint: trimmedEndpoint, apiKey: trimmedKey)
                guard !Task.isCancelled, let self else { return }
                guard var updated = self.verificationModelCatalogs[siteID],
                      updated.endpoint == trimmedEndpoint,
                      updated.keyIdentity == keyIdentity else { return }
                updated.models = models
                updated.isLoading = false
                updated.error = nil
                updated.fetchedAt = Date()
                self.verificationModelCatalogs[siteID] = updated
                let draft = self.verificationDraft(for: siteID)
                if draft.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let first = models.first {
                    self.updateVerificationDraft(siteID: siteID) { $0.model = first }
                }
                self.showToast("已获取 \(models.count) 个可用模型")
                self.modelCatalogTasks.removeValue(forKey: siteID)
            } catch {
                guard !Task.isCancelled, let self else { return }
                guard var updated = self.verificationModelCatalogs[siteID],
                      updated.endpoint == trimmedEndpoint,
                      updated.keyIdentity == keyIdentity else { return }
                updated.isLoading = false
                updated.error = error.localizedDescription
                self.verificationModelCatalogs[siteID] = updated
                self.modelCatalogTasks.removeValue(forKey: siteID)
            }
        }
    }

    // MARK: Verification runs

    func verificationRun(for siteID: String) -> VerificationRun? {
        verificationRuns[siteID]
    }

    var hasRunningVerification: Bool {
        !verificationRuns.isEmpty
    }

    func startVerification(
        siteID: String,
        endpoint: String,
        model: String,
        apiKey: String,
        keyLabel: String,
        suite: VerificationSuite
    ) {
        guard verificationRuns[siteID] == nil else { return }
        guard let site = sites.first(where: { $0.id == siteID }) else { return }
        let runID = UUID().uuidString.lowercased()
        let initial = VerificationProgress(
            step: 0,
            total: suite == .standard ? 8 : 4,
            title: "准备请求",
            detail: "校验配置"
        )
        let run = VerificationRun(
            id: runID,
            siteID: siteID,
            siteName: site.name,
            endpoint: endpoint,
            model: model,
            keyLabel: keyLabel,
            suite: suite,
            progress: initial,
            startedAt: Date()
        )
        verificationRuns[siteID] = run
        let config = VerificationConfig(
            endpoint: endpoint,
            apiKey: apiKey,
            model: model,
            siteID: siteID,
            siteName: site.name,
            keyLabel: keyLabel,
            suite: suite
        )
        let verifier = ModelVerifier(config: config) { [weak self] update in
            guard let self else { return }
            guard var current = self.verificationRuns[siteID], current.id == runID else { return }
            current.progress = update
            self.verificationRuns[siteID] = current
        }
        verificationTasks[siteID] = Task { @MainActor [weak self] in
            let report = await verifier.run()
            guard let self else { return }
            guard let current = self.verificationRuns[siteID], current.id == runID else { return }
            self.verificationRuns.removeValue(forKey: siteID)
            self.verificationTasks.removeValue(forKey: siteID)
            guard self.sites.contains(where: { $0.id == siteID }) else { return }
            self.saveVerificationReport(report)
            self.selectedVerificationReportIDs[siteID] = report.id
            self.showToast("验真完成：\(report.verdict.title) · \(report.score) 分")
        }
    }

    // MARK: Verification reports

    func saveVerificationReport(_ report: ModelVerificationReport) {
        verificationReports.removeAll { $0.id == report.id }
        verificationReports.insert(report, at: 0)
        if verificationReports.count > 80 {
            verificationReports = Array(verificationReports.prefix(80))
        }
        persistVerificationReports()
    }

    func deleteVerificationReport(id: String) {
        let affectedSiteID = verificationReports.first(where: { $0.id == id })?.siteID
        verificationReports.removeAll { $0.id == id }
        persistVerificationReports()
        if let affectedSiteID, selectedVerificationReportIDs[affectedSiteID] == id {
            selectedVerificationReportIDs[affectedSiteID] = verificationReports(for: affectedSiteID).first?.id
        }
    }

    func verificationReports(for siteID: String) -> [ModelVerificationReport] {
        verificationReports.filter { $0.siteID == siteID }
    }

    func selectedVerificationReport(for siteID: String) -> ModelVerificationReport? {
        let list = verificationReports(for: siteID)
        if let id = selectedVerificationReportIDs[siteID],
           let hit = list.first(where: { $0.id == id }) {
            return hit
        }
        return list.first
    }

    func selectVerificationReport(siteID: String, id: String) {
        selectedVerificationReportIDs[siteID] = id
    }

    private func persistVerificationReports() {
        if let data = try? JSONEncoder().encode(verificationReports) {
            UserDefaults.standard.set(data, forKey: DefaultsKey.verificationReports)
        }
    }

    private func persistVerificationDrafts() {
        if let data = try? JSONEncoder().encode(verificationDrafts) {
            UserDefaults.standard.set(data, forKey: DefaultsKey.verificationDrafts)
        }
    }

    private func applySnapshot(_ snapshot: SiteSnapshot, for site: RelaySite) {
        var updated = snapshot
        updated.siteID = site.id
        if updated.balanceCheckedAt == nil {
            updated.balanceCheckedAt = updated.fetchedAt
            updated.balanceSource = "完整同步"
        }
        snapshots[site.id] = updated
        SnapshotStore.save(updated)
        siteErrors[site.id] = nil
        quickErrors.removeValue(forKey: site.id)
        authExpiredSiteIDs.remove(site.id)
        credentialSiteIDs.insert(site.id)
        checkLowBalance(snapshot: updated, site: site)
    }

    private func handleRefreshError(_ error: Error, siteID: String, siteName: String, manual: Bool) {
        let message: String
        if let providerError = error as? ProviderError {
            message = providerError.errorDescription ?? "同步失败"
            if providerError.isSessionExpired {
                authExpiredSiteIDs.insert(siteID)
                cachedSessions.removeValue(forKey: siteID)
            }
        } else {
            message = error.localizedDescription
        }
        siteErrors[siteID] = message
        if manual {
            showToast("\(siteName)：\(message)")
        }
    }

    // MARK: - Site management

    nonisolated static func normalizeSiteURL(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        if !lower.hasPrefix("http://") && !lower.hasPrefix("https://") {
            text = "https://" + text
        }
        guard let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              let host = components.host,
              !host.isEmpty else { return nil }
        let isLocal = host == "localhost" || host == "127.0.0.1"
        guard scheme == "https" || (scheme == "http" && isLocal) else { return nil }
        var normalized = "\(scheme)://\(host)"
        if let port = components.port { normalized += ":\(port)" }
        return normalized
    }

    func validateNewSite(name: String, baseURL: String) -> String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "请填写站点名称"
        }
        guard let normalized = Self.normalizeSiteURL(baseURL) else {
            return "请输入有效的 HTTPS 站点地址（本机调试可用 localhost）"
        }
        if sites.contains(where: { $0.normalizedBaseURL.lowercased() == normalized.lowercased() }) {
            return "这个站点已经在列表里了"
        }
        return nil
    }

    @discardableResult
    func addSite(
        name: String,
        baseURL: String,
        providerType: ProviderType = .sub2api,
        capabilities: SiteCapabilities? = nil,
        customAdapter: CustomAdapterDefinition? = nil
    ) -> RelaySite? {
        guard validateNewSite(name: name, baseURL: baseURL) == nil,
              let normalized = Self.normalizeSiteURL(baseURL) else { return nil }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let site = RelaySite(
            id: UUID().uuidString.lowercased(),
            name: trimmedName,
            baseURL: normalized,
            providerType: providerType,
            createdAt: Date(),
            capabilities: capabilities,
            customAdapter: customAdapter
        )
        sites.append(site)
        activeSiteID = site.id
        selectedSection = .overview
        persistSites()
        if capabilities == nil {
            probeSiteCapabilities(siteID: site.id, silent: true)
        }
        return site
    }

    // MARK: - Site capability probe

    /// 旧版本保存的站点还没有能力信息，或此前未能识别的站点（例如新版本才支持的 New API 站点）；
    /// 启动后在后台补探测一次，识别成功后会同步切换适配器类型。
    func probeMissingCapabilities() {
        for site in sites where site.providerType != .custom && site.customAdapter == nil
            && (site.capabilities == nil || !(site.capabilities?.isSupported ?? false)) {
            probeSiteCapabilities(siteID: site.id, silent: true)
        }
    }

    /// 复制给 Codex 的站点适配提示词：让它输出可直接导入的 `.relayadapter.json` 适配文件，不需要修改源码。
    func copyCodexSupportPrompt(for site: RelaySite) {
        CodexSupportPrompt.copyToPasteboard(site: site)
        showToast("已复制 Codex 适配提示词，粘贴给 Codex 生成 .relayadapter.json 后点「导入适配文件」")
    }

    /// 把校验通过的适配文件应用到指定站点；返回 nil 表示成功，否则返回错误提示。
    @discardableResult
    func applyCustomAdapter(_ adapter: CustomAdapterDefinition, toSiteID siteID: String) -> String? {
        guard let index = sites.firstIndex(where: { $0.id == siteID }) else {
            return "找不到要应用适配文件的站点"
        }
        let existingTitle = sites[index].capabilities?.siteTitle
        let title = (existingTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) ? adapter.name : existingTitle
        let capabilities = adapter.makeCapabilities(siteTitle: title, probedAt: Date())
        sites[index].providerType = .custom
        sites[index].customAdapter = adapter
        sites[index].capabilities = capabilities
        cachedSessions.removeValue(forKey: siteID)
        siteErrors.removeValue(forKey: siteID)
        quickErrors.removeValue(forKey: siteID)
        persistSites()
        let host = sites[index].host
        if !adapter.normalizedHosts.isEmpty && !adapter.matches(baseURL: sites[index].baseURL) {
            showToast("已导入适配文件：\(adapter.name)。注意：文件匹配的域名与当前站点 \(host) 不一致，请确认文件是否选对")
        } else {
            showToast("已导入适配文件：\(adapter.name) · \(capabilities.supported.count) 项能力")
        }
        if credentialSiteIDs.contains(siteID) && !authExpiredSiteIDs.contains(siteID) {
            refresh(siteID: siteID)
        }
        return nil
    }

    /// 探测站点架构与可用接口，并写回站点配置；探测结果会直接改变适配器的端点与降级策略。
    func probeSiteCapabilities(siteID: String, silent: Bool = false) {
        guard let site = sites.first(where: { $0.id == siteID }) else { return }
        if site.providerType == .custom {
            guard let adapter = site.customAdapter else {
                if !silent { showToast("\(site.name)：缺少自定义适配器，请重新导入适配文件") }
                return
            }
            let existingTitle = site.capabilities?.siteTitle
            let title = (existingTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) ? adapter.name : existingTitle
            let capabilities = adapter.makeCapabilities(siteTitle: title, probedAt: Date())
            if let index = sites.firstIndex(where: { $0.id == siteID }) {
                sites[index].capabilities = capabilities
                persistSites()
            }
            if !silent {
                showToast("\(site.name)：自定义适配器 \(adapter.name) · \(capabilities.supported.count) 项能力")
            }
            if credentialSiteIDs.contains(siteID) && !authExpiredSiteIDs.contains(siteID) {
                refresh(siteID: siteID)
            }
            return
        }
        guard !probingSiteIDs.contains(siteID) else {
            if !silent { showToast("\(site.name) 正在探测中…") }
            return
        }
        probingSiteIDs.insert(siteID)
        let baseURL = site.baseURL
        let siteName = site.name
        Task { [weak self] in
            let report = await SiteCapabilityProbe.probe(baseURL: baseURL)
            guard let self else { return }
            self.probingSiteIDs.remove(siteID)
            guard let index = self.sites.firstIndex(where: { $0.id == siteID }) else { return }
            if report.reachable {
                let changed = self.sites[index].capabilities != report.capabilities
                self.sites[index].capabilities = report.capabilities
                if let providerType = report.providerType {
                    self.sites[index].providerType = providerType
                }
                if changed { self.persistSites() }
            }
            if !silent {
                if report.reachable && report.isRecognized {
                    self.showToast("\(siteName)：\(report.capabilities.architecture.displayName) · \(report.capabilities.supported.count) 项接口可用")
                } else {
                    self.showToast("\(siteName)：\(report.message ?? "未能识别站点架构")")
                }
            }
            if report.reachable && report.isRecognized,
               self.credentialSiteIDs.contains(siteID),
               !self.authExpiredSiteIDs.contains(siteID) {
                self.refresh(siteID: siteID)
            }
        }
    }

    func selectSite(_ id: String) {
        guard sites.contains(where: { $0.id == id }) else { return }
        activeSiteID = id
        UserDefaults.standard.set(activeSiteID, forKey: DefaultsKey.activeSiteID)
        refreshIfStale(siteID: id, maxAge: 45)
        if snapshots[id] != nil, credentialSiteIDs.contains(id), !authExpiredSiteIDs.contains(id) {
            refreshQuickBalance(siteID: id)
        }
    }

    func removeSite(_ site: RelaySite) {
        guard let index = sites.firstIndex(where: { $0.id == site.id }) else { return }
        let wasActive = activeSiteID == site.id
        clearStoredSession(siteID: site.id)
        sites.remove(at: index)
        updateSettings { $0.menuSiteIDs.remove(site.id) }
        quickLatency[site.id] = nil
        todayModels.removeValue(forKey: site.id)
        snapshots.removeValue(forKey: site.id)
        siteErrors.removeValue(forKey: site.id)
        quickErrors.removeValue(forKey: site.id)
        authExpiredSiteIDs.remove(site.id)
        credentialSiteIDs.remove(site.id)
        cachedRefreshTokens.removeValue(forKey: site.id)
        cachedAPIKeyPayloads.removeValue(forKey: site.id)
        quickRefreshingSiteIDs.remove(site.id)
        verificationTasks.removeValue(forKey: site.id)?.cancel()
        modelCatalogTasks.removeValue(forKey: site.id)?.cancel()
        verificationRuns.removeValue(forKey: site.id)
        verificationDrafts.removeValue(forKey: site.id)
        verificationModelCatalogs.removeValue(forKey: site.id)
        verificationResolvedKeys.removeValue(forKey: site.id)
        verificationManualKeys.removeValue(forKey: site.id)
        selectedVerificationReportIDs.removeValue(forKey: site.id)
        persistVerificationDrafts()
        if wasActive {
            if sites.isEmpty {
                activeSiteID = ""
            } else {
                activeSiteID = sites[min(index, sites.count - 1)].id
            }
        }
        persistSites()
        if wasActive && !sites.isEmpty {
            refreshIfStale(siteID: activeSiteID, maxAge: 45)
        }
        showToast("已移除 \(site.name)")
    }

    // MARK: - Login / session

    nonisolated static func rememberedLoginAccount(_ siteID: String) -> String {
        "login.\(siteID)"
    }

    func rememberedLogin(for siteID: String) -> RememberedLogin? {
        guard let raw = SecretStore.read(account: Self.rememberedLoginAccount(siteID)),
              let data = raw.data(using: .utf8),
              let credential = try? JSONDecoder().decode(RememberedLogin.self, from: data),
              !credential.username.isEmpty,
              !credential.password.isEmpty else {
            return nil
        }
        return credential
    }

    func saveRememberedLogin(siteID: String, username: String, password: String) {
        let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !password.isEmpty else { return }
        do {
            let data = try JSONEncoder().encode(RememberedLogin(username: trimmed, password: password))
            guard let text = String(data: data, encoding: .utf8) else { return }
            try SecretStore.save(text, account: Self.rememberedLoginAccount(siteID))
        } catch {
            showToast("账号密码保存失败：\(error.localizedDescription)")
        }
    }

    func forgetRememberedLogin(siteID: String) {
        SecretStore.delete(account: Self.rememberedLoginAccount(siteID))
    }

    func startLogin(for site: RelaySite) {
        loginSheetSite = site
    }

    func cancelLogin() {
        loginSheetSite = nil
    }

    func completeLogin(siteID: String, refreshToken: String) {
        guard let site = sites.first(where: { $0.id == siteID }) else {
            loginSheetSite = nil
            return
        }
        let token = refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            siteErrors[siteID] = "登录凭证为空，请重试"
            return
        }
        loginSheetSite = nil
        showToast("正在保存 \(site.name) 登录凭证…")
        Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try SecretStore.save(token, account: siteID)
                }.value
                self.credentialSiteIDs.insert(siteID)
                self.secretAccounts.insert(siteID)
                self.authExpiredSiteIDs.remove(siteID)
                self.cachedSessions.removeValue(forKey: siteID)
                self.cachedRefreshTokens[siteID] = token
                self.cachedAPIKeyPayloads.removeValue(forKey: siteID)
                self.siteErrors[siteID] = nil
                self.quickErrors.removeValue(forKey: siteID)
                self.selectedSection = .overview
                self.showToast("\(site.name) 登录成功，正在同步…")
                self.refresh(siteID: siteID)
            } catch {
                self.siteErrors[siteID] = "无法将登录凭证保存到本机凭证库：\(error.localizedDescription)"
                self.showToast(self.siteErrors[siteID] ?? "登录凭证保存失败")
            }
        }
    }

    func clearSession(siteID: String) {
        guard let site = sites.first(where: { $0.id == siteID }) else { return }
        clearStoredSession(siteID: siteID)
        todayModels.removeValue(forKey: siteID)
        snapshots.removeValue(forKey: siteID)
        siteErrors.removeValue(forKey: siteID)
        quickErrors.removeValue(forKey: siteID)
        authExpiredSiteIDs.remove(siteID)
        credentialSiteIDs.remove(siteID)
        quickRefreshingSiteIDs.remove(siteID)
        if activeSiteID == siteID {
            selectedSection = .overview
        }
        showToast("已清除 \(site.name) 的登录会话")
    }

    private func clearStoredSession(siteID: String) {
        let apiKeyAccount = Self.apiKeyAccount(siteID)
        cachedSessions.removeValue(forKey: siteID)
        cachedRefreshTokens.removeValue(forKey: siteID)
        cachedAPIKeyPayloads.removeValue(forKey: siteID)
        verificationResolvedKeys.removeValue(forKey: siteID)
        verificationManualKeys.removeValue(forKey: siteID)
        secretAccounts.remove(siteID)
        secretAccounts.remove(apiKeyAccount)
        UserDefaults.standard.removeObject(forKey: DefaultsKey.selectedAPIKeyPrefix + siteID)
        let rememberedAccount = Self.rememberedLoginAccount(siteID)
        Task.detached(priority: .utility) {
            SecretStore.delete(account: siteID)
            SecretStore.delete(account: apiKeyAccount)
            SecretStore.delete(account: rememberedAccount)
        }
        SnapshotStore.remove(siteID: siteID)
    }

    // MARK: - Settings & background refresh

    func updateSettings(_ mutate: (inout AppSettings) -> Void) {
        var copy = settings
        mutate(&copy)
        guard copy != settings else { return }
        let timersChanged = copy.refreshMinutes != settings.refreshMinutes || copy.fastBalanceMinutes != settings.fastBalanceMinutes
        settings = copy
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: DefaultsKey.settings)
        }
        if timersChanged { rescheduleAutoRefresh() }
    }

    func setLowBalanceAlert(enabled: Bool) {
        updateSettings { $0.lowBalanceAlertEnabled = enabled }
        if enabled {
            NotificationService.requestAuthorization { [weak self] granted in
                if !granted {
                    self?.showToast("未获得系统通知权限，仍会在应用内提示")
                }
            }
        }
    }

    func rescheduleAutoRefresh() {
        timerTask?.cancel()
        timerTask = nil
        fastTimerTask?.cancel()
        fastTimerTask = nil

        let minutes = settings.refreshMinutes
        if minutes > 0 {
            let interval = UInt64(minutes) * 60 * 1_000_000_000
            timerTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(nanoseconds: interval)
                    } catch {
                        break
                    }
                    guard let self, !Task.isCancelled else { break }
                    for site in self.monitoredSites {
                        self.refresh(siteID: site.id)
                    }
                }
            }
        }

        let fastMinutes = settings.fastBalanceMinutes
        if fastMinutes > 0 {
            let fastInterval = UInt64(fastMinutes) * 60 * 1_000_000_000
            fastTimerTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(nanoseconds: fastInterval)
                    } catch {
                        break
                    }
                    guard let self, !Task.isCancelled else { break }
                    for site in self.monitoredSites {
                        self.refreshQuickBalance(siteID: site.id)
                    }
                }
            }
        }
    }

    private func persistSites() {
        if let data = try? JSONEncoder().encode(sites) {
            UserDefaults.standard.set(data, forKey: DefaultsKey.sites)
        }
        UserDefaults.standard.set(activeSiteID, forKey: DefaultsKey.activeSiteID)
    }

    // MARK: - Toast

    func showToast(_ message: String) {
        toastMessage = message
        toastTask?.cancel()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.toastMessage == message {
                self.toastMessage = nil
            }
        }
    }

    // MARK: - Low balance alert

    private func checkLowBalance(snapshot: SiteSnapshot, site: RelaySite) {
        guard settings.lowBalanceAlertEnabled else { return }
        let threshold = settings.lowBalanceThreshold
        guard threshold > 0, snapshot.profile.balance < threshold else { return }
        let key = DefaultsKey.lowBalancePrefix + site.id
        if let last = UserDefaults.standard.object(forKey: key) as? Date, Date().timeIntervalSince(last) < 6 * 3600 {
            return
        }
        let balance = snapshot.profile.balance
        NotificationService.sendLowBalance(siteName: site.name, balance: balance, threshold: threshold) { [weak self] _ in
            UserDefaults.standard.set(Date(), forKey: key)
            Task { @MainActor in
                self?.showToast("\(site.name) 余额 \(MoneyFormat.usd(balance)) 低于预警线 \(MoneyFormat.usd(threshold))")
            }
        }
    }
}

final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}

enum NotificationService {
    private static var isAvailable: Bool {
        Bundle.main.bundleIdentifier != nil
    }

    static func requestAuthorization(completion: @escaping (Bool) -> Void) {
        guard isAvailable else {
            DispatchQueue.main.async { completion(false) }
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    static func sendTest(completion: @escaping (Bool) -> Void) {
        guard isAvailable else {
            DispatchQueue.main.async { completion(false) }
            return
        }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            let allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            guard allowed else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            let content = UNMutableNotificationContent()
            content.title = "中转站钱包保镖"
            content.body = "通知已开启，余额低于预警线时会在这里提醒你。"
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: "relay-sentinel-test-\(Int(Date().timeIntervalSince1970))",
                content: content,
                trigger: nil
            )
            center.add(request) { error in
                DispatchQueue.main.async { completion(error == nil) }
            }
        }
    }

    static func sendLowBalance(
        siteName: String,
        balance: Double,
        threshold: Double,
        completion: @escaping (Bool) -> Void
    ) {
        guard isAvailable else {
            DispatchQueue.main.async { completion(false) }
            return
        }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            let allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            guard allowed else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            let content = UNMutableNotificationContent()
            content.title = "\(siteName) 余额预警"
            content.body = "当前余额 \(MoneyFormat.usd(balance))，已低于预警线 \(MoneyFormat.usd(threshold))。"
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: "low-balance-\(siteName)-\(Int(Date().timeIntervalSince1970))",
                content: content,
                trigger: nil
            )
            center.add(request) { error in
                DispatchQueue.main.async { completion(error == nil) }
            }
        }
    }
}