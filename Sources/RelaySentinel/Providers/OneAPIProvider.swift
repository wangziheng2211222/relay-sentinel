import Foundation

/// One API 系适配器（原版 One API / One Hub / Done Hub）。
///
/// 共同点：
/// - 登录态保存在服务端会话 Cookie `session` 中（gin-contrib/sessions 默认名，HttpOnly），没有刷新令牌接口；
///   网页登录后由 WebLoginView 读取 `session` Cookie（以及 localStorage.user 的用户 ID）组装凭证。
/// - 接口统一返回 `{success, message, data}`；`/api/user/self` 的 `quota` 为剩余额度、`used_quota` 为累计消耗。
/// - `/api/token/` 直接返回明文 Key；用量明细来自 `/api/log/self`（`type` / `log_type` = 2 表示消费日志）。
///
/// 差异：
/// - 原版 One API：日志与 Token 分页参数 `p`（0 起始）+ 服务端固定页大小；没有标价与分组倍率接口。
/// - One Hub / Done Hub：日志与 Token 分页参数 `page`（1 起始）+ `size`；提供 `/api/available_model` 与 `/api/user_group_map`。
struct OneAPIProvider: RelayProvider {
    let type: ProviderType = .oneapi
    let displayName = "One API 系"
    let defaultLoginPath = "/login"
    var webSessionKeys: WebSessionKeys {
        WebSessionKeys(
            accessToken: "",
            refreshToken: "",
            expiresAt: "",
            user: "user",
            cookieName: "session",
            localUserKey: "user",
            cookieIsRotating: false,
            localUserIDRequired: false
        )
    }
    /// 站点能力探测结果。nil 表示尚未探测，按原版 One API 路径 + 可选接口容错运行。
    let capabilities: SiteCapabilities?

    init(capabilities: SiteCapabilities? = nil) {
        self.capabilities = capabilities
    }

    private var architecture: SiteArchitecture {
        capabilities?.architecture ?? .oneapi
    }

    /// One Hub / Done Hub 使用 page/size 分页，并提供标价与分组倍率接口。
    private var usesPagedList: Bool {
        architecture == .onehub || architecture == .donehub
    }

    private func supports(_ key: SiteCapabilityKey) -> Bool {
        guard let capabilities else { return true }
        return capabilities.supports(key)
    }

    // MARK: - Session

    /// One API 系使用服务端会话 Cookie，没有刷新接口；这里只校验并规范化保存的凭证。
    func createSession(site: RelaySite, storedRefreshToken: String) async throws -> ProviderSession {
        let raw = storedRefreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let credential = SessionCookieCredential.parse(raw) else {
            throw ProviderError.sessionExpired("登录会话已失效，请重新登录")
        }
        return ProviderSession(accessToken: credential.encodedString, rotatedRefreshToken: nil, expiresIn: nil)
    }

    // MARK: - Quick balance

    func fetchQuickBalance(site: RelaySite, apiKey: String?, accessToken: String?) async throws -> QuickBalanceSnapshot {
        guard let accessToken = accessToken?.trimmingCharacters(in: .whitespacesAndNewlines), !accessToken.isEmpty else {
            // One API 系没有可由 API Key 直接查询钱包余额的稳定接口，由调用方回退到登录会话 + 账户资料接口。
            throw ProviderError.configuration("One API 系站点需要使用登录会话读取余额")
        }
        async let profileTask: LegacySelfDTO = get(site, path: "/api/user/self", accessToken: accessToken)
        async let statusTask: LegacyStatusDTO? = optionalGet(site, path: "/api/status", accessToken: nil)
        let profile = try await profileTask
        let status = await statusTask
        let quotaPerUnit = Self.quotaPerUnit(from: status)
        let balance = Double(profile.quota ?? 0) / quotaPerUnit
        return QuickBalanceSnapshot(
            balance: balance,
            todayActualCost: nil,
            todayRequests: nil,
            todayTokens: nil,
            totalActualCost: profile.usedQuota.map { Double($0) / quotaPerUnit },
            totalRequests: profile.requestCount.map { Int($0) },
            totalTokens: nil,
            source: "账户资料接口"
        )
    }

    // MARK: - Snapshot

    func fetchSnapshot(site: RelaySite, session: ProviderSession, now: Date, timeZone: TimeZone) async throws -> ProviderFetchResult {
        let accessToken = session.accessToken
        if let capabilities, !capabilities.isSupported {
            throw ProviderError.configuration("未识别的站点架构：请先在「站点与设置」中重新探测该站点的能力")
        }
        if let capabilities, !capabilities.supports(.profile) {
            throw ProviderError.configuration("站点缺少账户资料接口（/api/user/self），无法读取余额")
        }

        let calendar = Self.calendar(timeZone)
        let todayStart = calendar.startOfDay(for: now)
        let monthStartDate = calendar.date(byAdding: .day, value: -29, to: todayStart) ?? todayStart
        let monthStartTs = Int64(monthStartDate.timeIntervalSince1970)
        let endTs = Int64(now.timeIntervalSince1970)

        async let statusTask: LegacyStatusDTO? = optionalGet(site, path: "/api/status", accessToken: nil)
        async let profileTask: LegacySelfDTO = get(site, path: "/api/user/self", accessToken: accessToken)
        async let tokensTask: [LegacyTokenDTO] = fetchTokensIfAvailable(site: site, accessToken: accessToken)
        async let groupMapTask: [String: LegacyGroupDTO]? = fetchGroupMapIfAvailable(site: site, accessToken: accessToken)
        async let availableModelsTask: [String: LegacyAvailableModelDTO]? = fetchAvailableModelsIfAvailable(site: site, accessToken: accessToken)
        let logsTask: Task<(rows: [LegacyLogDTO], truncated: Bool), Never>? = {
            guard supports(.usageStats) else { return nil }
            return Task {
                await self.fetchLogs(site: site, accessToken: accessToken, start: monthStartTs, end: endTs)
            }
        }()
        let monthQuotaTask: Task<Double?, Never>? = {
            guard supports(.usageStats) else { return nil }
            return Task {
                await self.fetchLogSelfStatQuota(site: site, accessToken: accessToken, start: monthStartTs, end: endTs)
            }
        }()

        let status = await statusTask
        let profileDTO = try await profileTask
        let tokenDTOs = await tokensTask
        let groupMap = await groupMapTask
        let availableModels = await availableModelsTask
        let logResult = await logsTask?.value
        let monthStatQuota = await monthQuotaTask?.value

        let quotaPerUnit = Self.quotaPerUnit(from: status)

        // 分组倍率：One Hub / Done Hub 的 /api/user_group_map 直接给出 symbol → ratio。
        var groupRatios: [String: Double] = [:]
        for (rawName, info) in groupMap ?? [:] {
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, let ratio = info.ratio?.value, ratio > 0 else { continue }
            groupRatios[name] = ratio
        }

        // /api/user_group_map 返回当前用户可用的分组（自己的分组 + 公开分组），未绑定 Key 的分组也一并展示。
        let selectableGroups = (groupMap ?? [:]).keys
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .sorted()
        let (userGroups, groupIDs) = Self.buildUserGroups(
            tokens: tokenDTOs,
            profile: profileDTO,
            ratios: groupRatios,
            extraGroups: selectableGroups
        )
        var mutableGroupIDs = groupIDs
        let pricingGroups = Self.buildPricingGroups(ratios: groupRatios, groupIDs: &mutableGroupIDs)
        let prices = Self.buildPriceQuotes(
            available: availableModels,
            userGroupNames: Set(userGroups.map(\.name)),
            groupRatios: groupRatios,
            groupIDs: mutableGroupIDs
        )

        let profileGroup = (profileDTO.group ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let divisor: Double = {
            if let rate = groupRatios[profileGroup], rate > 0 { return rate }
            return 1
        }()

        let rangeData = Self.buildRangeData(
            logs: logResult?.rows ?? [],
            now: now,
            timeZone: timeZone,
            quotaPerUnit: quotaPerUnit,
            standardDivisor: divisor
        )
        var rangeStats = rangeData.stats
        var rangeModels = rangeData.models

        // 日志分页被截断时，用 /api/log/self/stat 的区间消费总额校准近 30 天花费。
        if logResult?.truncated == true, let monthStatQuota, monthStatQuota > 0 {
            let actual = monthStatQuota / quotaPerUnit
            if var month = rangeStats[UsageRange.month.rawValue], actual > month.actualCost {
                month.actualCost = actual
                month.standardCost = divisor > 0 ? actual / divisor : actual
                month.hasActualCost = true
                rangeStats[UsageRange.month.rawValue] = month
            }
        }

        // 账户资料里的累计用量（全时段）。
        let usedQuota = Double(profileDTO.usedQuota ?? 0)
        let profileRequests = Int(profileDTO.requestCount ?? 0)
        let allActual = usedQuota / quotaPerUnit
        let allStandard = divisor > 0 ? allActual / divisor : allActual
        let monthStats = rangeStats[UsageRange.month.rawValue] ?? .zero
        let monthModels = rangeModels[UsageRange.month.rawValue] ?? []
        let monthCoversAll = profileRequests > 0 && monthStats.requests == profileRequests && logResult?.truncated != true

        if monthCoversAll {
            rangeStats[UsageRange.all.rawValue] = monthStats
            rangeModels[UsageRange.all.rawValue] = monthModels
        } else if profileRequests > 0 || allActual > 0 {
            rangeStats[UsageRange.all.rawValue] = PeriodStats(
                requests: profileRequests,
                inputTokens: 0,
                outputTokens: 0,
                cacheCreationTokens: 0,
                cacheReadTokens: 0,
                totalTokens: 0,
                standardCost: allStandard,
                actualCost: allActual,
                hasActualCost: true,
                hasCacheRead: false
            )
            rangeModels[UsageRange.all.rawValue] = []
        }

        let todayStats = rangeStats[UsageRange.today.rawValue] ?? .zero
        let allTime = UsageStats(
            totalRequests: profileRequests,
            totalInputTokens: 0,
            totalOutputTokens: 0,
            totalCacheCreationTokens: monthCoversAll ? monthStats.cacheCreationTokens : 0,
            totalCacheReadTokens: monthCoversAll ? monthStats.cacheReadTokens : 0,
            totalTokens: monthCoversAll ? monthStats.totalTokens : 0,
            totalCost: allStandard,
            totalActualCost: allActual,
            todayRequests: todayStats.requests,
            todayInputTokens: todayStats.inputTokens,
            todayOutputTokens: todayStats.outputTokens,
            todayTokens: todayStats.totalTokens,
            todayCost: todayStats.standardCost,
            todayActualCost: todayStats.actualCost,
            hasTodayActualCost: todayStats.hasActualCost
        )

        let displayName = (profileDTO.displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let accountLabel = Sub2APIProvider.maskAccount(
            email: profileDTO.email,
            username: displayName.isEmpty ? profileDTO.username : displayName
        )
        let profile = AccountProfile(
            accountLabel: accountLabel,
            balance: Double(profileDTO.quota ?? 0) / quotaPerUnit,
            frozenBalance: 0,
            totalRecharged: 0,
            createdAt: nil
        )

        // API Key 摘要 + 明文（One API 系 token 列表直接返回明文 Key）。
        var keySummaries: [APIKeySummary] = []
        var discoveredKeys: [DiscoveredAPIKey] = []
        if supports(.keys), !tokenDTOs.isEmpty {
            for dto in tokenDTOs {
                guard let id = dto.id else { continue }
                let name = (dto.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let group = Self.tokenGroup(dto, fallback: profileGroup)
                let statusText = Self.tokenStatus(dto)
                let fullKey = Self.normalizedRawKey(dto.key)
                let masked: String
                if let fullKey {
                    masked = Sub2APIProvider.maskAPIKey(fullKey)
                } else {
                    masked = "—"
                }
                let summary = APIKeySummary(
                    id: id,
                    name: name,
                    maskedKey: masked,
                    groupId: mutableGroupIDs[group],
                    groupName: group,
                    platform: "",
                    rateMultiplier: groupRatios[group],
                    status: statusText
                )
                keySummaries.append(summary)
                if let fullKey {
                    discoveredKeys.append(DiscoveredAPIKey(id: id, rawKey: fullKey, summary: summary))
                }
            }
            keySummaries.sort { lhs, rhs in
                if lhs.isActive != rhs.isActive { return lhs.isActive && !rhs.isActive }
                return lhs.id > rhs.id
            }
        }

        let apiBaseURL = Self.apiBaseURL(for: site)
        let snapshot = SiteSnapshot(
            siteID: site.id,
            fetchedAt: now,
            profile: profile,
            allTime: allTime,
            rangeStats: rangeStats,
            rangeModels: rangeModels,
            trend: rangeData.trend,
            prices: prices,
            pricingGroups: pricingGroups,
            userGroups: userGroups,
            orders: [],
            ordersSummary: .empty,
            ordersAvailable: false,
            lifetimeCostAvailable: profileDTO.usedQuota != nil,
            apiKeys: keySummaries,
            apiBaseURL: apiBaseURL,
            balanceCheckedAt: nil,
            balanceSource: nil
        )
        return ProviderFetchResult(
            snapshot: snapshot,
            discoveredKeys: discoveredKeys,
            apiBaseURL: apiBaseURL
        )
    }

    // MARK: - HTTP

    private func get<T: Decodable>(
        _ site: RelaySite,
        path: String,
        accessToken: String?,
        query: [String: String] = [:]
    ) async throws -> T {
        let data = try await requestRaw(site: site, path: path, method: "GET", query: query, accessToken: accessToken)
        return try decodeEnvelope(data, as: T.self)
    }

    private func optionalGet<T: Decodable>(
        _ site: RelaySite,
        path: String,
        accessToken: String?,
        query: [String: String] = [:]
    ) async -> T? {
        do {
            return try await get(site, path: path, accessToken: accessToken, query: query)
        } catch {
            return nil
        }
    }

    private func requestRaw(
        site: RelaySite,
        path: String,
        method: String,
        query: [String: String],
        accessToken: String?
    ) async throws -> Data {
        guard var components = URLComponents(string: site.normalizedBaseURL + path) else {
            throw ProviderError.configuration("站点地址无效，请检查设置")
        }
        if !query.isEmpty {
            var items = components.queryItems ?? []
            for (key, value) in query {
                items.removeAll { $0.name == key }
                items.append(URLQueryItem(name: key, value: value))
            }
            components.queryItems = items
        }
        guard let url = components.url else {
            throw ProviderError.configuration("无法生成请求地址")
        }

        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("RelaySentinel/1.2 (macOS)", forHTTPHeaderField: "User-Agent")
        if let accessToken, !accessToken.isEmpty {
            if let credential = SessionCookieCredential.parse(accessToken) {
                request.setValue("session=\(credential.cookie)", forHTTPHeaderField: "Cookie")
                if let userId = credential.userId {
                    let value = String(userId)
                    // 兼容各 New API 系分支的用户 ID 头命名（One Hub / Done Hub 不强制，带上无害）。
                    for name in ["New-Api-User", "New-API-User", "User-id", "Veloera-User"] {
                        request.setValue(value, forHTTPHeaderField: name)
                    }
                }
            } else {
                request.setValue("session=\(accessToken)", forHTTPHeaderField: "Cookie")
            }
        }
        if method != "GET" {
            request.httpBody = Data("{}".utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw ProviderError.network("服务器响应异常")
            }
            guard (200..<300).contains(http.statusCode) else {
                let message = Self.extractErrorMessage(from: data)
                if http.statusCode == 401 {
                    throw ProviderError.sessionExpired(message ?? "登录会话已失效，请重新登录")
                }
                if http.statusCode == 429 {
                    throw ProviderError.server("请求过于频繁，请稍后再试")
                }
                throw ProviderError.server(message ?? "服务器返回错误（\(http.statusCode)）")
            }
            return data
        } catch let error as ProviderError {
            throw error
        } catch let error as URLError {
            throw Self.mapURLError(error)
        } catch {
            throw ProviderError.network(error.localizedDescription)
        }
    }

    private static func mapURLError(_ error: URLError) -> ProviderError {
        switch error.code {
        case .notConnectedToInternet:
            return ProviderError.network("当前没有网络连接")
        case .timedOut:
            return ProviderError.network("请求超时，请稍后重试")
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return ProviderError.network("无法连接站点，请检查网址或网络")
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
            return ProviderError.network("站点的 HTTPS 证书校验失败")
        default:
            return ProviderError.network(error.localizedDescription)
        }
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    private func decodeEnvelope<T: Decodable>(_ data: Data, as type: T.Type) throws -> T {
        do {
            let envelope = try Self.makeDecoder().decode(LegacyEnvelope<T>.self, from: data)
            if envelope.success == false {
                let message = (envelope.message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = message.lowercased()
                if message.contains("无权") || message.contains("未登录") || message.contains("登录已过期")
                    || lower.contains("unauthorized") || lower.contains("not logged") {
                    throw ProviderError.sessionExpired(message.isEmpty ? "登录会话已失效，请重新登录" : message)
                }
                throw ProviderError.server(message.isEmpty ? "接口返回异常" : message)
            }
            guard let payload = envelope.data else {
                throw ProviderError.decoding(envelope.message ?? "接口数据为空")
            }
            return payload
        } catch let error as ProviderError {
            throw error
        } catch {
            throw ProviderError.decoding(Self.describeDecodingError(error))
        }
    }

    private static func describeDecodingError(_ error: Error) -> String {
        guard let decodingError = error as? DecodingError else { return error.localizedDescription }
        switch decodingError {
        case .keyNotFound(let key, _):
            return "缺少字段 \(key.stringValue)"
        case .typeMismatch(_, let context):
            return "字段类型不匹配：\(context.debugDescription)"
        case .valueNotFound(_, let context):
            return "字段值为空：\(context.debugDescription)"
        case .dataCorrupted(let context):
            return context.debugDescription
        @unknown default:
            return error.localizedDescription
        }
    }

    private static func extractErrorMessage(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let message = object["message"] as? String, !message.isEmpty { return message }
        if let error = object["error"] as? String, !error.isEmpty { return error }
        if let detail = object["detail"] as? String, !detail.isEmpty { return detail }
        return nil
    }

    private static func quotaPerUnit(from status: LegacyStatusDTO?) -> Double {
        if let value = status?.quotaPerUnit, value > 0 { return value }
        return 500_000
    }

    // MARK: - Usage logs

    /// 拉取近 30 天消费日志。返回 `truncated = true` 表示分页到达上限、数据可能不完整。
    private func fetchLogs(site: RelaySite, accessToken: String, start: Int64, end: Int64) async -> (rows: [LegacyLogDTO], truncated: Bool) {
        if usesPagedList {
            // One Hub / Done Hub：page 从 1 开始，size 最大 100，返回 {data:[...], total_count}。
            var all: [LegacyLogDTO] = []
            let size = 100
            var total = Int.max
            var page = 1
            while page <= 12 {
                guard let payload: LegacyLogPagePayload = await optionalGet(
                    site,
                    path: "/api/log/self",
                    accessToken: accessToken,
                    query: [
                        "page": String(page),
                        "size": String(size),
                        "log_type": "2",
                        "start_timestamp": String(start),
                        "end_timestamp": String(end)
                    ]
                ) else { break }
                let items = payload.items ?? []
                if let count = payload.total { total = count }
                all.append(contentsOf: items)
                if items.isEmpty || items.count < size || all.count >= total { return (all, false) }
                page += 1
            }
            return (all, all.count < total)
        }

        // 原版 One API：p 从 0 开始，服务端固定页大小，返回 data 为数组且省略日志 id。
        var all: [LegacyLogDTO] = []
        var seen = Set<String>()
        let maxPages = 30
        var page = 0
        while page < maxPages {
            guard let items: [LegacyLogDTO] = await optionalGet(
                site,
                path: "/api/log/self",
                accessToken: accessToken,
                query: [
                    "p": String(page),
                    "type": "2",
                    "start_timestamp": String(start),
                    "end_timestamp": String(end)
                ]
            ) else { break }
            if items.isEmpty { return (all, false) }
            var newCount = 0
            for item in items {
                let key = "\(item.createdAt ?? 0)|\(item.modelName ?? "")|\(item.quota ?? 0)|\(item.promptTokens ?? 0)|\(item.completionTokens ?? 0)|\(item.tokenName ?? "")|\(item.content ?? "")"
                if seen.insert(key).inserted {
                    all.append(item)
                    newCount += 1
                }
            }
            if newCount == 0 { return (all, false) }
            page += 1
        }
        return (all, true)
    }

    /// `/api/log/self/stat` 返回指定区间的消费 quota 总额（用于校准被截断的日志分页）。
    private func fetchLogSelfStatQuota(site: RelaySite, accessToken: String, start: Int64, end: Int64) async -> Double? {
        guard let payload: LegacyQuotaStatDTO = await optionalGet(
            site,
            path: "/api/log/self/stat",
            accessToken: accessToken,
            query: ["type": "2", "start_timestamp": String(start), "end_timestamp": String(end)]
        ) else { return nil }
        return payload.quota
    }

    // MARK: - Tokens, groups & pricing

    private func fetchTokensIfAvailable(site: RelaySite, accessToken: String) async -> [LegacyTokenDTO] {
        guard supports(.keys) else { return [] }
        var all: [LegacyTokenDTO] = []
        if usesPagedList {
            var page = 1
            let size = 100
            while page <= 5 {
                guard let payload: LegacyTokenPagePayload = await optionalGet(
                    site,
                    path: "/api/token/",
                    accessToken: accessToken,
                    query: ["page": String(page), "size": String(size)]
                ) else { break }
                let items = payload.items ?? []
                all.append(contentsOf: items)
                if items.count < size || all.count >= (payload.total ?? all.count) { break }
                page += 1
            }
            return all
        }
        var page = 0
        var seenIDs = Set<Int>()
        while page < 8 {
            guard let payload: LegacyTokenPagePayload = await optionalGet(
                site,
                path: "/api/token/",
                accessToken: accessToken,
                query: ["p": String(page)]
            ) else { break }
            let items = payload.items ?? []
            if items.isEmpty { break }
            var newCount = 0
            for item in items {
                if let id = item.id {
                    if seenIDs.insert(id).inserted {
                        all.append(item)
                        newCount += 1
                    }
                } else {
                    all.append(item)
                    newCount += 1
                }
            }
            if newCount == 0 { break }
            if items.count < 10 { break }
            page += 1
        }
        return all
    }

    private func fetchGroupMapIfAvailable(site: RelaySite, accessToken: String) async -> [String: LegacyGroupDTO]? {
        guard usesPagedList, supports(.groupRates) || supports(.availableGroups) else { return nil }
        return await optionalGet(site, path: "/api/user_group_map", accessToken: accessToken)
    }

    private func fetchAvailableModelsIfAvailable(site: RelaySite, accessToken: String) async -> [String: LegacyAvailableModelDTO]? {
        guard usesPagedList, supports(.pricingCatalog) else { return nil }
        return await optionalGet(site, path: "/api/available_model", accessToken: accessToken)
    }

    // MARK: - Mapping helpers

    private static func normalizedRawKey(_ raw: String?) -> String? {
        let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !value.isEmpty else { return nil }
        return value.hasPrefix("sk-") ? value : "sk-" + value
    }

    private static func tokenGroup(_ token: LegacyTokenDTO, fallback: String) -> String {
        let group = (token.group ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !group.isEmpty { return group }
        return fallback.isEmpty ? "default" : fallback
    }

    private static func tokenStatus(_ token: LegacyTokenDTO) -> String {
        let code = token.status ?? 1
        if code != 1 {
            switch code {
            case 2: return "disabled"
            case 3: return "expired"
            case 4: return "exhausted"
            default: return "disabled"
            }
        }
        if let expired = token.expiredTime, expired > 0, expired < Int(Date().timeIntervalSince1970) {
            return "expired"
        }
        return "active"
    }

    private static func buildUserGroups(
        tokens: [LegacyTokenDTO],
        profile: LegacySelfDTO,
        ratios: [String: Double],
        extraGroups: [String] = []
    ) -> (groups: [UserGroup], groupIDs: [String: Int]) {
        let profileGroup = (profile.group ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let sortedTokens = tokens.sorted { lhs, rhs in
            let lActive = tokenStatus(lhs) == "active"
            let rActive = tokenStatus(rhs) == "active"
            if lActive != rActive { return lActive && !rActive }
            return (lhs.id ?? 0) > (rhs.id ?? 0)
        }

        var ordered: [String] = []
        for token in sortedTokens {
            let group = tokenGroup(token, fallback: profileGroup)
            if !ordered.contains(group) { ordered.append(group) }
        }
        if !profileGroup.isEmpty, !ordered.contains(profileGroup) {
            ordered.append(profileGroup)
        }
        for name in extraGroups where !ordered.contains(name) {
            ordered.append(name)
        }

        var groupIDs: [String: Int] = [:]
        var groups: [UserGroup] = []
        for (index, name) in ordered.enumerated() {
            let id = index + 1
            groupIDs[name] = id
            let keyNames = sortedTokens
                .filter { tokenGroup($0, fallback: profileGroup) == name }
                .map { token -> String in
                    let trimmed = (token.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                    return "Key #\(token.id ?? 0)"
                }
            groups.append(UserGroup(
                id: id,
                name: name,
                platform: "",
                rateMultiplier: ratios[name],
                keyNames: keyNames
            ))
        }
        return (groups, groupIDs)
    }

    private static func buildPricingGroups(ratios: [String: Double], groupIDs: inout [String: Int]) -> [PricingGroupInfo] {
        var nextID = (groupIDs.values.max() ?? 0) + 1
        var items: [PricingGroupInfo] = []
        for (name, rate) in ratios {
            let id: Int
            if let existing = groupIDs[name] {
                id = existing
            } else {
                id = nextID
                nextID += 1
                groupIDs[name] = id
            }
            items.append(PricingGroupInfo(id: id, name: name, platform: "", effectiveRate: rate))
        }
        return items.sorted { lhs, rhs in
            let l = lhs.effectiveRate ?? .greatestFiniteMagnitude
            let r = rhs.effectiveRate ?? .greatestFiniteMagnitude
            if l != r { return l < r }
            return lhs.name < rhs.name
        }
    }

    /// One Hub / Done Hub 计价规则（与 new-api 的 `model_ratio` 口径一致）：
    /// - 按量计费（type = tokens）：`input` / `output` 是相对基准倍率，1 倍率 = $0.002 / 1K = $2 / 1M tokens；
    /// - 按次计费（type = times）：`input` × $0.002 = 每次调用的美元价格；
    /// - 分组实际价 = 基准价 × 分组倍率。
    private static func buildPriceQuotes(
        available: [String: LegacyAvailableModelDTO]?,
        userGroupNames: Set<String>,
        groupRatios: [String: Double],
        groupIDs: [String: Int]
    ) -> [String: ModelPriceQuote] {
        guard let available, !available.isEmpty else { return [:] }
        var quotes: [String: ModelPriceQuote] = [:]
        for (rawName, dto) in available {
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, let price = dto.price else { continue }
            let isPerCall = (price.type ?? "tokens").lowercased() == "times"
            let input = price.input ?? 0
            let output = price.output ?? 0

            let baseToken: TokenPriceQuote?
            let baseCall: Double?
            if isPerCall {
                baseToken = nil
                baseCall = input > 0 ? input * 0.002 : nil
            } else {
                baseCall = nil
                baseToken = input > 0
                    ? TokenPriceQuote(input: input * 2.0, output: output > 0 ? output * 2.0 : nil, cacheRead: nil, cacheWrite: nil, cacheWrite1h: nil)
                    : nil
            }
            if baseToken == nil && baseCall == nil { continue }

            let baseCallDescription: String? = baseCall.map {
                "按次计费 · 标准价 \(MoneyFormat.price($0, currency: "USD")) / 次"
            }
            let eligibleNames = (dto.groups ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && userGroupNames.contains($0) }

            var options: [GroupPriceOption] = []
            for groupName in eligibleNames {
                guard let rate = groupRatios[groupName], rate > 0, let groupId = groupIDs[groupName] else { continue }
                if isPerCall {
                    guard let baseCall else { continue }
                    options.append(GroupPriceOption(
                        groupId: groupId,
                        groupName: groupName,
                        effectiveRate: rate,
                        token: nil,
                        longContextThreshold: nil,
                        longContext: nil,
                        callUnitPrice: baseCall * rate,
                        callDescription: baseCallDescription
                    ))
                } else {
                    guard let scaled = scaleTokenQuote(baseToken, by: rate) else { continue }
                    options.append(GroupPriceOption(
                        groupId: groupId,
                        groupName: groupName,
                        effectiveRate: rate,
                        token: scaled,
                        longContextThreshold: nil,
                        longContext: nil,
                        callUnitPrice: nil,
                        callDescription: nil
                    ))
                }
            }
            options.sort { lhs, rhs in
                let l = lhs.effectiveRate ?? .greatestFiniteMagnitude
                let r = rhs.effectiveRate ?? .greatestFiniteMagnitude
                if l != r { return l < r }
                return lhs.groupId < rhs.groupId
            }

            let primary = options.first
            quotes[name] = ModelPriceQuote(
                model: name,
                platform: guessedPlatform(forModel: name),
                billingMode: isPerCall ? "per_call" : "token",
                currency: "USD",
                note: "",
                isBasePrice: primary == nil,
                groupId: primary?.groupId,
                groupName: primary?.groupName,
                effectiveRate: primary?.effectiveRate,
                token: primary?.token ?? (isPerCall ? nil : baseToken),
                longContextThreshold: nil,
                longContext: nil,
                callUnitPrice: primary?.callUnitPrice ?? (isPerCall ? baseCall : nil),
                callDescription: primary?.callDescription ?? (isPerCall ? baseCallDescription : nil),
                baseToken: baseToken,
                baseLongContextThreshold: nil,
                baseLongContext: nil,
                baseCallUnitPrice: baseCall,
                baseCallDescription: baseCallDescription,
                alternateGroups: Array(options.dropFirst()),
                officialToken: nil,
                officialCurrency: nil
            )
        }
        return quotes
    }

    private static func scaleTokenQuote(_ quote: TokenPriceQuote?, by rate: Double) -> TokenPriceQuote? {
        guard let quote else { return nil }
        return TokenPriceQuote(
            input: quote.input.map { $0 * rate },
            output: quote.output.map { $0 * rate },
            cacheRead: quote.cacheRead.map { $0 * rate },
            cacheWrite: quote.cacheWrite.map { $0 * rate },
            cacheWrite1h: quote.cacheWrite1h.map { $0 * rate }
        )
    }

    private static func guessedPlatform(forModel name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("claude") { return "anthropic" }
        if lower.contains("gemini") || lower.contains("imagen") || lower.contains("veo") { return "gemini" }
        if lower.contains("gpt") || lower.contains("dall-e") || lower.contains("sora")
            || lower.contains("text-embedding") || lower.contains("whisper") || lower.contains("tts")
            || lower.hasPrefix("o1") || lower.hasPrefix("o3") || lower.hasPrefix("o4") {
            return "openai"
        }
        if lower.contains("deepseek") { return "deepseek" }
        if lower.contains("glm") || lower.contains("chatglm") { return "zhipu" }
        if lower.contains("kimi") || lower.contains("moonshot") { return "kimi" }
        if lower.contains("minimax") || lower.contains("abab") { return "minimax" }
        return ""
    }

    // MARK: - Range aggregation

    private struct MetricBucket {
        var requests = 0
        var inputTokens: Int64 = 0
        var outputTokens: Int64 = 0
        var quota: Double = 0
        var models: [String: MetricBucket] = [:]

        mutating func add(row: LegacyLogDTO, modelName: String) {
            let quota = row.quota ?? 0
            let prompt = row.promptTokens ?? 0
            let completion = row.completionTokens ?? 0
            requests += 1
            inputTokens += prompt
            outputTokens += completion
            self.quota += quota

            var bucket = models[modelName] ?? MetricBucket()
            bucket.requests += 1
            bucket.inputTokens += prompt
            bucket.outputTokens += completion
            bucket.quota += quota
            models[modelName] = bucket
        }
    }

    private static func buildRangeData(
        logs: [LegacyLogDTO],
        now: Date,
        timeZone: TimeZone,
        quotaPerUnit: Double,
        standardDivisor: Double
    ) -> (stats: [String: PeriodStats], models: [String: [ModelUsage]], trend: [DailySpend]) {
        let calendar = calendar(timeZone)
        let todayStart = calendar.startOfDay(for: now)
        let weekStart = calendar.date(byAdding: .day, value: -6, to: todayStart) ?? todayStart
        let monthStart = calendar.date(byAdding: .day, value: -29, to: todayStart) ?? todayStart

        var buckets: [UsageRange: MetricBucket] = [
            .today: MetricBucket(),
            .week: MetricBucket(),
            .month: MetricBucket()
        ]

        struct LogValue {
            let date: Date
            let model: String
            let dto: LegacyLogDTO
        }
        var values: [LogValue] = []
        for row in logs {
            if let type = row.type, type != 2 { continue }
            guard let ts = row.createdAt, ts > 0 else { continue }
            let date = Date(timeIntervalSince1970: TimeInterval(ts))
            let model = (row.modelName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            values.append(LogValue(date: date, model: model.isEmpty ? "未知模型" : model, dto: row))
        }

        for value in values {
            if value.date >= todayStart { buckets[.today]?.add(row: value.dto, modelName: value.model) }
            if value.date >= weekStart { buckets[.week]?.add(row: value.dto, modelName: value.model) }
            if value.date >= monthStart { buckets[.month]?.add(row: value.dto, modelName: value.model) }
        }

        var stats: [String: PeriodStats] = [:]
        var models: [String: [ModelUsage]] = [:]
        for range in [UsageRange.today, .week, .month] {
            let bucket = buckets[range] ?? MetricBucket()
            stats[range.rawValue] = periodStats(from: bucket, quotaPerUnit: quotaPerUnit, divisor: standardDivisor)
            var list: [ModelUsage] = []
            for (name, modelBucket) in bucket.models {
                list.append(modelUsage(name: name, bucket: modelBucket, quotaPerUnit: quotaPerUnit, divisor: standardDivisor))
            }
            models[range.rawValue] = list
        }

        // 近 14 天趋势（按本地自然日聚合）。
        var trend: [DailySpend] = []
        for offset in stride(from: 13, through: 0, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: todayStart),
                  let next = calendar.date(byAdding: .day, value: 1, to: day) else { continue }
            var bucket = MetricBucket()
            for value in values where value.date >= day && value.date < next {
                bucket.add(row: value.dto, modelName: value.model)
            }
            let dayStats = periodStats(from: bucket, quotaPerUnit: quotaPerUnit, divisor: standardDivisor)
            trend.append(DailySpend(
                date: day,
                standardCost: dayStats.standardCost,
                actualCost: dayStats.actualCost,
                requests: bucket.requests,
                totalTokens: bucket.inputTokens + bucket.outputTokens
            ))
        }
        return (stats, models, trend)
    }

    private static func periodStats(from bucket: MetricBucket, quotaPerUnit: Double, divisor: Double) -> PeriodStats {
        let actual = bucket.quota / max(quotaPerUnit, 1)
        let hasData = bucket.requests > 0 || bucket.quota > 0 || bucket.inputTokens > 0 || bucket.outputTokens > 0
        return PeriodStats(
            requests: bucket.requests,
            inputTokens: bucket.inputTokens,
            outputTokens: bucket.outputTokens,
            cacheCreationTokens: 0,
            cacheReadTokens: 0,
            totalTokens: bucket.inputTokens + bucket.outputTokens,
            standardCost: divisor > 0 ? actual / divisor : actual,
            actualCost: actual,
            hasActualCost: hasData,
            hasCacheRead: false
        )
    }

    private static func modelUsage(name: String, bucket: MetricBucket, quotaPerUnit: Double, divisor: Double) -> ModelUsage {
        let actual = bucket.quota / max(quotaPerUnit, 1)
        let hasData = bucket.requests > 0 || bucket.quota > 0 || bucket.inputTokens > 0 || bucket.outputTokens > 0
        return ModelUsage(
            model: name,
            requests: bucket.requests,
            inputTokens: bucket.inputTokens,
            outputTokens: bucket.outputTokens,
            cacheCreationTokens: 0,
            cacheReadTokens: 0,
            totalTokens: bucket.inputTokens + bucket.outputTokens,
            standardCost: divisor > 0 ? actual / divisor : actual,
            actualCost: actual,
            hasActualCost: hasData,
            hasCacheRead: false
        )
    }

    private static func calendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    static func apiBaseURL(for site: RelaySite) -> String {
        let base = site.normalizedBaseURL
        return base.hasSuffix("/v1") ? base : base + "/v1"
    }
}

// MARK: - DTOs

private struct LegacyEnvelope<T: Decodable>: Decodable {
    let success: Bool?
    let message: String?
    let data: T?
}

private struct LegacyFlexibleDouble: Decodable {
    let value: Double?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Double.self) {
            value = number
        } else if let string = try? container.decode(String.self) {
            value = Double(string)
        } else {
            value = nil
        }
    }
}

private struct LegacyStatusDTO: Decodable {
    let quotaPerUnit: Double?
}

private struct LegacySelfDTO: Decodable {
    let id: Int?
    let username: String?
    let displayName: String?
    let email: String?
    let group: String?
    let quota: Int64?
    let usedQuota: Int64?
    let requestCount: Int64?
}

private struct LegacyTokenDTO: Decodable {
    let id: Int?
    let name: String?
    let key: String?
    let status: Int?
    let group: String?
    let remainQuota: Int64?
    let unlimitedQuota: Bool?
    let usedQuota: Int64?
    let expiredTime: Int64?
    let createdTime: Int64?
    let accessedTime: Int64?
}

/// `/api/token/` 的 `data`：原版 One API 直接是数组；One Hub / Done Hub 是 `{data:[...], total_count}` 分页对象。
private struct LegacyTokenPagePayload: Decodable {
    let items: [LegacyTokenDTO]?
    let total: Int?

    init(from decoder: Decoder) throws {
        if let array = try? decoder.singleValueContainer().decode([LegacyTokenDTO].self) {
            items = array
            total = nil
            return
        }
        let keyed = try decoder.container(keyedBy: CodingKeys.self)
        items = try keyed.decodeIfPresent([LegacyTokenDTO].self, forKey: .items)
        total = try keyed.decodeIfPresent(Int.self, forKey: .total)
    }

    enum CodingKeys: String, CodingKey {
        case items = "data"
        case total = "totalCount"
    }
}

private struct LegacyLogDTO: Decodable {
    let createdAt: Int64?
    let type: Int?
    let modelName: String?
    let quota: Double?
    let promptTokens: Int64?
    let completionTokens: Int64?
    let tokenName: String?
    let content: String?
}

/// `/api/log/self` 的 `data`：原版 One API 是数组；One Hub / Done Hub 是 `{data:[...], total_count}` 分页对象。
private struct LegacyLogPagePayload: Decodable {
    let items: [LegacyLogDTO]?
    let total: Int?

    init(from decoder: Decoder) throws {
        if let array = try? decoder.singleValueContainer().decode([LegacyLogDTO].self) {
            items = array
            total = nil
            return
        }
        let keyed = try decoder.container(keyedBy: CodingKeys.self)
        items = try keyed.decodeIfPresent([LegacyLogDTO].self, forKey: .items)
        total = try keyed.decodeIfPresent(Int.self, forKey: .total)
    }

    enum CodingKeys: String, CodingKey {
        case items = "data"
        case total = "totalCount"
    }
}

private struct LegacyQuotaStatDTO: Decodable {
    let quota: Double?
}

private struct LegacyGroupDTO: Decodable {
    let ratio: LegacyFlexibleDouble?
    let name: String?
}

private struct LegacyAvailableModelDTO: Decodable {
    let groups: [String]?
    let ownedBy: String?
    let price: LegacyPriceDTO?
}

private struct LegacyPriceDTO: Decodable {
    let type: String?
    let input: Double?
    let output: Double?
}