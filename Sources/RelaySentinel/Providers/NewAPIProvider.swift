import Foundation

/// New API 家族适配器（QuantumNous/new-api 及 Veloera 分支）。
///
/// - New API：网页登录后拿到 HttpOnly Cookie `new_api_refresh`（形如 `<sid>.<secret>`），
///   用 `POST /api/user/auth/refresh` 换取短期 `access_token`；服务端每次刷新都会轮换 refresh token，
///   新值通过 `Set-Cookie: new_api_refresh=...` 返回，必须回写凭证库。
/// - Veloera：沿用同一套 `/api/user/self`、`/api/data/self`、`/api/pricing`、`/api/token/` 接口，
///   但登录态是 session Cookie `session`，且每个请求都必须携带与登录用户一致的 `Veloera-User` 头。
/// - 业务接口：携带 `Authorization: Bearer <access_token>`（Veloera 用 Cookie + 用户 ID 头）访问。
/// - 金额单位：quota 为整数，`quota / quota_per_unit` 即站点以美元为基准的金额（1 倍率口径）。
/// - 用量统计：`/api/data/self` 返回按小时、按模型汇总的 quota_data；普通用户单次查询区间受
///   `/api/status` 的 `log_max_range_days` 限制（有的站点只有 2 天），因此按窗口分片拉取近 30 天。
struct NewAPIProvider: RelayProvider {
    let type: ProviderType
    var displayName: String { type == .veloera ? "Veloera" : "New API" }
    let defaultLoginPath = "/login"
    var webSessionKeys: WebSessionKeys {
        if isVeloera {
            // Veloera：session Cookie + localStorage.user（用户 ID 用于 Veloera-User 头）。
            return WebSessionKeys(
                accessToken: "",
                refreshToken: "",
                expiresAt: "",
                user: "user",
                cookieName: "session",
                localUserKey: "user",
                cookieIsRotating: false,
                localUserIDRequired: true
            )
        }
        return WebSessionKeys(
            accessToken: "",
            refreshToken: "",
            expiresAt: "",
            user: "",
            cookieName: "new_api_refresh"
        )
    }
    /// 站点能力探测结果。nil 表示尚未探测，按全能力 + 可选接口容错路径运行。
    let capabilities: SiteCapabilities?

    init(type: ProviderType = .newapi, capabilities: SiteCapabilities? = nil) {
        self.type = type
        self.capabilities = capabilities
    }

    /// 是否为 Veloera 分支（Cookie 会话模式）。
    private var isVeloera: Bool {
        type == .veloera || capabilities?.architecture == .veloera
    }

    /// 探测过能力后只请求站点确实提供的接口。
    private func supports(_ key: SiteCapabilityKey) -> Bool {
        guard let capabilities else { return true }
        return capabilities.supports(key)
    }

    // MARK: - Session

    func createSession(site: RelaySite, storedRefreshToken: String) async throws -> ProviderSession {
        let token = storedRefreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            throw ProviderError.sessionExpired("登录会话已失效，请重新登录")
        }
        if isVeloera {
            // Veloera 直接用 session Cookie 访问接口，不走刷新令牌；本地只校验凭证结构。
            guard let credential = SessionCookieCredential.parse(token) else {
                throw ProviderError.sessionExpired("登录会话已失效，请重新登录")
            }
            guard credential.userId != nil else {
                throw ProviderError.sessionExpired("缺少 Veloera 用户 ID，请在应用内重新登录")
            }
            return ProviderSession(accessToken: credential.encodedString, rotatedRefreshToken: nil, expiresIn: nil)
        }
        guard let url = URL(string: site.normalizedBaseURL + "/api/user/auth/refresh") else {
            throw ProviderError.configuration("站点地址无效，请检查设置")
        }

        var request = URLRequest(url: url, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("RelaySentinel/1.2 (macOS)", forHTTPHeaderField: "User-Agent")
        // 部分站点开启了 SessionCookieSecure，刷新接口会校验请求来源必须是站点自身。
        request.setValue(site.normalizedBaseURL, forHTTPHeaderField: "Origin")
        request.setValue(site.normalizedBaseURL + "/", forHTTPHeaderField: "Referer")
        request.setValue("new_api_refresh=\(token)", forHTTPHeaderField: "Cookie")
        if let sid = Self.sessionID(fromRefreshToken: token) {
            request.setValue(sid, forHTTPHeaderField: "X-Auth-Session")
        }

        // 不使用共享 Cookie 存储：refresh token 的轮换由我们读取 Set-Cookie 后手工回写。
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 40
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw Self.mapURLError(error)
        } catch {
            throw ProviderError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.network("服务器响应异常")
        }
        guard (200..<300).contains(http.statusCode) else {
            let message = Self.extractErrorMessage(from: data)
            if http.statusCode == 401 || http.statusCode == 403 {
                throw ProviderError.sessionExpired("登录会话已失效，请重新登录")
            }
            throw ProviderError.server(message ?? "服务器返回错误（\(http.statusCode)）")
        }

        let dto: AuthBundleDTO
        do {
            let envelope = try Self.makeDecoder().decode(NewAPIEnvelope<AuthBundleDTO>.self, from: data)
            if envelope.success == false || envelope.data == nil {
                let code = envelope.code?.text ?? ""
                let message = envelope.message ?? ""
                if code.hasPrefix("AUTH_") || message.lowercased().contains("token") || message.lowercased().contains("session") {
                    throw ProviderError.sessionExpired("登录会话已失效，请重新登录")
                }
                throw ProviderError.server(message.isEmpty ? "登录会话已失效，请重新登录" : message)
            }
            guard let payload = envelope.data else {
                throw ProviderError.sessionExpired("登录会话已失效，请重新登录")
            }
            dto = payload
        } catch let error as ProviderError {
            throw error
        } catch {
            throw ProviderError.decoding(Self.describeDecodingError(error))
        }

        guard let accessToken = dto.accessToken?.trimmingCharacters(in: .whitespacesAndNewlines), !accessToken.isEmpty else {
            throw ProviderError.sessionExpired("登录会话已失效，请重新登录")
        }
        let now = Date().timeIntervalSince1970
        let expiresIn: Int? = dto.accessExpiresAt.map { max(60, Int(Double($0) - now)) }
        let rotated = Self.refreshCookieValue(from: http)
        return ProviderSession(accessToken: accessToken, rotatedRefreshToken: rotated, expiresIn: expiresIn)
    }

    private static func sessionID(fromRefreshToken token: String) -> String? {
        guard let dot = token.firstIndex(of: ".") else { return nil }
        let sid = String(token[..<dot]).trimmingCharacters(in: .whitespacesAndNewlines)
        return sid.isEmpty ? nil : sid
    }

    /// 从响应的 Set-Cookie 头里取出新的 `new_api_refresh` 值（轮换后的 refresh token）。
    private static func refreshCookieValue(from response: HTTPURLResponse) -> String? {
        var headers: [String] = []
        for (key, value) in response.allHeaderFields {
            guard let name = key as? String, name.lowercased() == "set-cookie" else { continue }
            if let text = value as? String { headers.append(text) }
        }
        for header in headers {
            guard let regex = try? NSRegularExpression(pattern: "new_api_refresh=([^;,]+)") else { continue }
            let range = NSRange(header.startIndex..<header.endIndex, in: header)
            guard let match = regex.firstMatch(in: header, options: [], range: range),
                  match.numberOfRanges > 1,
                  let valueRange = Range(match.range(at: 1), in: header) else { continue }
            let value = String(header[valueRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return value }
        }
        return nil
    }

    // MARK: - Quick balance

    func fetchQuickBalance(site: RelaySite, apiKey: String?, accessToken: String?) async throws -> QuickBalanceSnapshot {
        guard let accessToken = accessToken?.trimmingCharacters(in: .whitespacesAndNewlines), !accessToken.isEmpty else {
            // New API 没有可由 API Key 直接查询钱包余额的稳定接口，由调用方回退到登录会话 + 账户资料接口。
            throw ProviderError.configuration("New API 站点需要使用登录会话读取余额")
        }
        async let profileTask: SelfDTO = get(site, path: "/api/user/self", accessToken: accessToken)
        async let statusTask: StatusDTO? = optionalGet(site, path: "/api/status", accessToken: nil)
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
        let token = session.accessToken
        if let capabilities, !capabilities.isSupported {
            throw ProviderError.configuration("未识别的站点架构：请先在「站点与设置」中重新探测该站点的能力")
        }
        if let capabilities, !capabilities.supports(.profile) {
            throw ProviderError.configuration("站点缺少账户资料接口（/api/user/self），无法读取余额")
        }

        async let statusTask: StatusDTO? = optionalGet(site, path: "/api/status", accessToken: nil)
        async let profileTask: SelfDTO = get(site, path: "/api/user/self", accessToken: token)
        async let pricingTask: PricingResponseDTO? = fetchPricingIfAvailable(site: site, accessToken: token)
        async let userGroupsTask: [String: UserGroupInfoDTO]? = optionalGet(site, path: "/api/user/self/groups", accessToken: token)
        async let tokensTask: [TokenDTO] = fetchTokensIfAvailable(site: site, accessToken: token)
        async let ordersTask: [TopUpDTO]? = fetchOrdersIfAvailable(site: site, accessToken: token)

        // 公开状态接口：拿 quota_per_unit、日志区间限制与站点名称。
        let status = await statusTask

        // 近 30 天用量：按 log_max_range_days 分片；先开工，和其他请求并行。
        let rangeTask: Task<[QuotaDataRowDTO], Never>? = {
            guard supports(.usageStats) else { return nil }
            let maxRangeDays = status?.logMaxRangeDays ?? (isVeloera ? 30 : nil)
            return Task {
                await self.fetchQuotaRows(
                    site: site,
                    accessToken: token,
                    now: now,
                    timeZone: timeZone,
                    maxRangeDays: maxRangeDays
                )
            }
        }()

        let profileDTO = try await profileTask
        let pricing = await pricingTask
        let userGroupDTOs = await userGroupsTask
        let tokenDTOs = await tokensTask
        let orderDTOs = await ordersTask
        let quotaRows = await rangeTask?.value ?? []

        let quotaPerUnit = Self.quotaPerUnit(from: status)

        // 分组倍率：优先用个人化的 /api/user/self/groups，/api/pricing 的 group_ratio 覆盖。
        let groupRatios = Self.mergeGroupInfo(userGroups: userGroupDTOs, pricing: pricing).ratios

        let (userGroups, groupIDs) = Self.buildUserGroups(
            tokens: tokenDTOs,
            profile: profileDTO,
            ratios: groupRatios
        )
        var mutableGroupIDs = groupIDs
        let pricingGroups = Self.buildPricingGroups(ratios: groupRatios, groupIDs: &mutableGroupIDs)
        let prices = Self.buildPriceQuotes(
            pricing: pricing,
            userGroupNames: Set(userGroups.map(\.name)),
            groupRatios: groupRatios,
            groupIDs: mutableGroupIDs
        )

        // 账户余额：只有剩余 quota 与累计 used_quota，没有“累计充值”字段，用成功订单的到账合计填充。
        let orders = (orderDTOs ?? []).compactMap { Self.mapOrder($0, quotaDisplayType: status?.quotaDisplayType, quotaPerUnit: quotaPerUnit) }
            .sorted { $0.effectiveDate > $1.effectiveDate }
        let summary = Self.summarize(orders: orders)

        let profileGroup = (profileDTO.group ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let divisor: Double = {
            if let rate = groupRatios[profileGroup], rate > 0 { return rate }
            return 1
        }()

        let rangeData = Self.buildRangeData(
            rows: quotaRows,
            now: now,
            timeZone: timeZone,
            quotaPerUnit: quotaPerUnit,
            standardDivisor: divisor
        )
        var rangeStats = rangeData.stats
        var rangeModels = rangeData.models

        // 账户资料里的累计用量（全时段）。
        let usedQuota = Double(profileDTO.usedQuota ?? 0)
        let profileRequests = Int(profileDTO.requestCount ?? 0)
        let allActual = usedQuota / quotaPerUnit
        let allStandard = divisor > 0 ? allActual / divisor : allActual
        let monthStats = rangeStats[UsageRange.month.rawValue] ?? .zero
        let monthModels = rangeModels[UsageRange.month.rawValue] ?? []
        let monthCoversAll = profileRequests > 0 && monthStats.requests == profileRequests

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
            todayInputTokens: 0,
            todayOutputTokens: 0,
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
            totalRecharged: summary.totalCredited,
            createdAt: nil
        )

        // API Key 摘要 + 明文（POST /api/token/{id}/key 逐个取回）。
        var keySummaries: [APIKeySummary] = []
        var discoveredKeys: [DiscoveredAPIKey] = []
        if supports(.keys), !tokenDTOs.isEmpty {
            let resolved = await Self.resolveTokenKeys(
                site: site,
                provider: self,
                tokens: tokenDTOs,
                accessToken: token,
                groupRatios: groupRatios,
                groupIDs: mutableGroupIDs,
                profileGroup: profileGroup
            )
            keySummaries = resolved.summaries
            discoveredKeys = resolved.discovered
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
            orders: orders,
            ordersSummary: summary,
            ordersAvailable: orderDTOs != nil,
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
        let data = try await requestRaw(
            site: site,
            path: path,
            method: "GET",
            query: query,
            accessToken: accessToken
        )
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

    /// `/api/pricing` 不是标准的 `{success, message, data}` 包装：`group_ratio`、`usable_group`、`vendors`
    /// 与 `data` 平级，需要单独按顶层结构解码。
    private func fetchPricingIfAvailable(site: RelaySite, accessToken: String) async -> PricingResponseDTO? {
        do {
            let data = try await requestRaw(
                site: site,
                path: "/api/pricing",
                method: "GET",
                query: [:],
                accessToken: accessToken
            )
            let decoded = try Self.makeDecoder().decode(PricingResponseDTO.self, from: data)
            if decoded.success == false { return nil }
            return decoded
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
        if isVeloera, let token = accessToken, let credential = SessionCookieCredential.parse(token) {
            // Veloera：session Cookie + 与登录用户一致的用户 ID 头。顺手带上其他 New API 系分支的用户 ID 头。
            request.setValue("session=\(credential.cookie)", forHTTPHeaderField: "Cookie")
            if let userId = credential.userId {
                let value = String(userId)
                request.setValue(value, forHTTPHeaderField: "Veloera-User")
                request.setValue(value, forHTTPHeaderField: "New-Api-User")
                request.setValue(value, forHTTPHeaderField: "New-API-User")
                request.setValue(value, forHTTPHeaderField: "User-id")
            }
        } else if let accessToken, !accessToken.isEmpty {
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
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
            let envelope = try Self.makeDecoder().decode(NewAPIEnvelope<T>.self, from: data)
            if envelope.success == false {
                let message = (envelope.message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let code = envelope.code?.text ?? ""
                if code.hasPrefix("AUTH_") {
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

    // MARK: - Quota data windows

    /// 按 `log_max_range_days` 把近 30 天切成多个窗口，分批并发拉 `/api/data/self` 的小时汇总数据。
    private func fetchQuotaRows(
        site: RelaySite,
        accessToken: String,
        now: Date,
        timeZone: TimeZone,
        maxRangeDays: Int?
    ) async -> [QuotaDataRowDTO] {
        let calendar = Self.calendar(timeZone)
        let todayStart = calendar.startOfDay(for: now)
        guard let monthStart = calendar.date(byAdding: .day, value: -29, to: todayStart) else { return [] }
        let windowSeconds = Int64(max(1, maxRangeDays ?? 1)) * 86_400
        let startTs = Int64(monthStart.timeIntervalSince1970)
        let endTs = Int64(now.timeIntervalSince1970)
        guard startTs < endTs else { return [] }

        var windows: [(start: Int64, end: Int64)] = []
        var cursor = startTs
        var safety = 0
        while cursor < endTs, safety < 120 {
            let upper = min(cursor + windowSeconds, endTs)
            windows.append((cursor, upper))
            cursor = upper + 1
            safety += 1
        }

        var rows: [QuotaDataRowDTO] = []
        let batchSize = 4
        var index = 0
        while index < windows.count {
            let slice = Array(windows[index..<min(index + batchSize, windows.count)])
            let fetched = await withTaskGroup(of: [QuotaDataRowDTO].self) { group -> [QuotaDataRowDTO] in
                for window in slice {
                    group.addTask {
                        await self.fetchQuotaWindow(
                            site: site,
                            accessToken: accessToken,
                            start: window.start,
                            end: window.end,
                            depth: 0
                        )
                    }
                }
                var collected: [QuotaDataRowDTO] = []
                for await part in group { collected.append(contentsOf: part) }
                return collected
            }
            rows.append(contentsOf: fetched)
            index += batchSize
        }
        return rows
    }

    /// 拉取单个时间窗口的用量数据；失败时（例如站点实际区间限制比 /api/status 声明的更短）
    /// 对半拆分重试，最多拆 2 层（4 段），避免对 401 / 429 之类的错误反复重试。
    private func fetchQuotaWindow(
        site: RelaySite,
        accessToken: String,
        start: Int64,
        end: Int64,
        depth: Int
    ) async -> [QuotaDataRowDTO] {
        do {
            let rows: [QuotaDataRowDTO] = try await get(
                site,
                path: "/api/data/self",
                accessToken: accessToken,
                query: [
                    "start_timestamp": String(start),
                    "end_timestamp": String(end)
                ]
            )
            return rows
        } catch let error as ProviderError {
            if error.isSessionExpired { return [] }
            if depth < 2, end - start > 3600 {
                let mid = start + (end - start) / 2
                async let left = fetchQuotaWindow(site: site, accessToken: accessToken, start: start, end: mid, depth: depth + 1)
                async let right = fetchQuotaWindow(site: site, accessToken: accessToken, start: mid + 1, end: end, depth: depth + 1)
                return await left + right
            }
            return []
        } catch {
            return []
        }
    }

    // MARK: - Tokens & orders

    private func fetchTokensIfAvailable(site: RelaySite, accessToken: String) async -> [TokenDTO] {
        guard supports(.keys) else { return [] }
        var all: [TokenDTO] = []
        if isVeloera {
            // Veloera 的 /api/token/ 使用 0 起始的 p 与 size（上限 100），返回 data 为数组。
            var page = 0
            while page < 8 {
                guard let payload: TokenListPayload = await optionalGet(
                    site,
                    path: "/api/token/",
                    accessToken: accessToken,
                    query: ["p": String(page), "size": "100"]
                ) else { break }
                let items = payload.items ?? []
                all.append(contentsOf: items)
                if items.count < 100 { break }
                page += 1
            }
            return all
        }
        var page = 1
        while page <= 5 {
            guard let payload: TokenListPayload = await optionalGet(
                site,
                path: "/api/token/",
                accessToken: accessToken,
                query: ["p": String(page), "page_size": "100"]
            ) else { break }
            let items = payload.items ?? []
            all.append(contentsOf: items)
            if items.count < 100 || all.count >= (payload.total ?? all.count) { break }
            page += 1
        }
        return all
    }

    private func fetchOrdersIfAvailable(site: RelaySite, accessToken: String) async -> [TopUpDTO]? {
        guard supports(.orders) else { return nil }
        var all: [TopUpDTO] = []
        var page = 1
        var seen = Set<Int>()
        while true {
            guard let payload: PageInfoDTO<TopUpDTO> = await optionalGet(
                site,
                path: "/api/user/topup/self",
                accessToken: accessToken,
                query: ["p": String(page), "page_size": "100"]
            ), let items = payload.items else { return nil }
            for item in items {
                guard let id = item.id, seen.insert(id).inserted else { return nil }
                if item.status?.lowercased() == "success" && item.money == nil { return nil }
            }
            all.append(contentsOf: items)
            if let total = payload.total, all.count >= total { break }
            if payload.total == nil && items.count < 100 { break }
            guard !items.isEmpty else { return nil }
            page += 1
        }
        return all
    }

    private func fetchRawTokenKey(site: RelaySite, tokenID: Int, accessToken: String) async -> String? {
        do {
            let data = try await requestRaw(
                site: site,
                path: "/api/token/\(tokenID)/key",
                method: "POST",
                query: [:],
                accessToken: accessToken
            )
            let payload: RawTokenKeyDTO = try decodeEnvelope(data, as: RawTokenKeyDTO.self)
            let raw = payload.key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !raw.isEmpty else { return nil }
            return raw.hasPrefix("sk-") ? raw : "sk-" + raw
        } catch {
            return nil
        }
    }

    private static func normalizedRawKey(_ raw: String?) -> String? {
        let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !value.isEmpty else { return nil }
        return value.hasPrefix("sk-") ? value : "sk-" + value
    }

    private static func resolveTokenKeys(
        site: RelaySite,
        provider: NewAPIProvider,
        tokens: [TokenDTO],
        accessToken: String,
        groupRatios: [String: Double],
        groupIDs: [String: Int],
        profileGroup: String
    ) async -> (summaries: [APIKeySummary], discovered: [DiscoveredAPIKey]) {
        var summaries: [APIKeySummary] = []
        var discovered: [DiscoveredAPIKey] = []
        var fetched = 0
        let maxRawFetches = 24

        for dto in tokens {
            guard let id = dto.id else { continue }
            let name = (dto.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let group = tokenGroup(dto, fallback: profileGroup)
            let statusText = tokenStatus(dto)

            var fullKey: String?
            if provider.isVeloera {
                // Veloera 的 Token 列表直接返回明文 Key（无 sk- 前缀）。
                fullKey = Self.normalizedRawKey(dto.key)
            } else if fetched < maxRawFetches {
                fetched += 1
                fullKey = await provider.fetchRawTokenKey(site: site, tokenID: id, accessToken: accessToken)
            }

            let masked: String
            if let fullKey {
                masked = Sub2APIProvider.maskAPIKey(fullKey)
            } else {
                let shown = (dto.key ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                masked = shown.isEmpty ? "—" : shown
            }

            let summary = APIKeySummary(
                id: id,
                name: name,
                maskedKey: masked,
                groupId: groupIDs[group],
                groupName: group,
                platform: "",
                rateMultiplier: groupRatios[group],
                status: statusText
            )
            summaries.append(summary)
            if let fullKey {
                discovered.append(DiscoveredAPIKey(id: id, rawKey: fullKey, summary: summary))
            }
        }

        summaries.sort { lhs, rhs in
            if lhs.isActive != rhs.isActive { return lhs.isActive && !rhs.isActive }
            return lhs.id > rhs.id
        }
        return (summaries, discovered)
    }

    private static func tokenGroup(_ token: TokenDTO, fallback: String) -> String {
        let group = (token.group ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !group.isEmpty { return group }
        return fallback.isEmpty ? "default" : fallback
    }

    private static func tokenStatus(_ token: TokenDTO) -> String {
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

    // MARK: - Order mapping

    private static func mapOrder(_ dto: TopUpDTO, quotaDisplayType: String?, quotaPerUnit: Double) -> RechargeOrder? {
        guard let id = dto.id else { return nil }
        let status = (dto.status ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard status == "success" else { return nil }
        let displayType = (quotaDisplayType ?? "").uppercased()
        var amount = Double(dto.amount ?? 0)
        if displayType == "TOKENS", quotaPerUnit > 0 { amount /= quotaPerUnit }
        let payAmount = dto.money ?? 0
        let method = (dto.paymentMethod ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let provider = (dto.paymentProvider ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let paymentType = method.isEmpty ? provider : method
        let createdAt = Date(timeIntervalSince1970: TimeInterval(dto.createTime ?? 0))
        let completedTime = dto.completeTime ?? 0
        return RechargeOrder(
            id: id,
            amount: amount,
            payAmount: payAmount,
            bonusAmount: max(0, amount - payAmount),
            currency: currency(forPaymentMethod: paymentType, displayType: displayType),
            paymentType: paymentType,
            outTradeNo: dto.tradeNo ?? "",
            status: "COMPLETED",
            createdAt: createdAt,
            completedAt: completedTime > 0 ? Date(timeIntervalSince1970: TimeInterval(completedTime)) : nil,
            refundAmount: 0
        )
    }

    private static func currency(forPaymentMethod method: String, displayType: String) -> String {
        let lower = method.lowercased()
        if lower.contains("stripe") || lower.contains("creem") || lower.contains("waffo") { return "USD" }
        if lower.contains("epay") || lower.contains("alipay") || lower.contains("wxpay") || lower.contains("wechat") { return "CNY" }
        switch displayType {
        case "CNY": return "CNY"
        case "USD": return "USD"
        default: return "CNY"
        }
    }

    private static func summarize(orders: [RechargeOrder]) -> RechargeSummary {
        let completed = orders.filter { $0.status.uppercased() == "COMPLETED" }
        let currency = completed.first?.currency ?? "CNY"
        return RechargeSummary(
            count: completed.count,
            totalPaid: completed.reduce(0) { $0 + $1.payAmount },
            totalCredited: completed.reduce(0) { $0 + $1.amount },
            totalBonus: completed.reduce(0) { $0 + $1.bonusAmount },
            currency: currency
        )
    }

    // MARK: - Groups & pricing

    private static func quotaPerUnit(from status: StatusDTO?) -> Double {
        if let value = status?.quotaPerUnit, value > 0 { return value }
        return 500_000
    }

    private static func mergeGroupInfo(
        userGroups: [String: UserGroupInfoDTO]?,
        pricing: PricingResponseDTO?
    ) -> (ratios: [String: Double], descs: [String: String]) {
        var ratios: [String: Double] = [:]
        var descs: [String: String] = [:]
        for (name, info) in userGroups ?? [:] {
            let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            if let ratio = info.ratio?.value, ratio > 0 { ratios[key] = ratio }
            if let desc = info.desc?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty { descs[key] = desc }
        }
        for (name, ratio) in pricing?.groupRatio ?? [:] {
            let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            if let value = ratio.value, value > 0 { ratios[key] = value }
        }
        for (name, desc) in pricing?.usableGroup ?? [:] {
            let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = desc.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty, !text.isEmpty { descs[key] = text }
        }
        return (ratios, descs)
    }

    private static func buildUserGroups(
        tokens: [TokenDTO],
        profile: SelfDTO,
        ratios: [String: Double]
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

    /// New API 计价规则：
    /// - 按量计费（quota_type = 0）：`model_ratio` 是相对基准倍率，1 倍率 = $0.002 / 1K tokens = $2 / 1M tokens；
    ///   输出价 = 输入价 × completion_ratio；缓存读价 = 输入价 × cache_ratio（默认 1.0）；缓存写价 = 输入价 × create_cache_ratio（默认 1.25）。
    /// - 按次计费（quota_type = 1）：`model_price` 为每次调用的美元价格。
    /// - 分组实际价 = 基准价 × 分组倍率（group_ratio）。
    private static func buildPriceQuotes(
        pricing: PricingResponseDTO?,
        userGroupNames: Set<String>,
        groupRatios: [String: Double],
        groupIDs: [String: Int]
    ) -> [String: ModelPriceQuote] {
        guard let models = pricing?.data, !models.isEmpty else { return [:] }
        var vendorNames: [Int: String] = [:]
        for vendor in pricing?.vendors ?? [] {
            if let id = vendor.id, let name = vendor.name, !name.isEmpty { vendorNames[id] = name }
        }

        var quotes: [String: ModelPriceQuote] = [:]
        for model in models {
            let name = (model.modelName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let isPerCall = (model.quotaType ?? 0) == 1
            let vendorName = model.vendorId.flatMap { vendorNames[$0] }
            let platform = selfPlatform(forVendor: vendorName, modelName: name)

            let baseToken: TokenPriceQuote? = isPerCall ? nil : baseTokenQuote(model)
            let baseCall: Double? = isPerCall ? model.modelPrice : nil
            if isPerCall, baseCall == nil { continue }
            if !isPerCall, baseToken == nil { continue }

            let baseCallDescription: String? = baseCall.map {
                "按次计费 · 标准价 \(MoneyFormat.price($0, currency: "USD")) / 次"
            }

            let enable = (model.enableGroups ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let eligibleNames: [String]
            if enable.contains("all") {
                eligibleNames = Array(userGroupNames)
            } else {
                eligibleNames = enable.filter { userGroupNames.contains($0) }
            }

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
            let quote = ModelPriceQuote(
                model: name,
                platform: platform,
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
            quotes[name] = quote
        }
        return quotes
    }

    private static func baseTokenQuote(_ model: PricingModelDTO) -> TokenPriceQuote? {
        guard let ratio = model.modelRatio, ratio > 0 else { return nil }
        let input = ratio * 2.0
        let output: Double? = {
            guard let completion = model.completionRatio, completion > 0 else { return nil }
            return input * completion
        }()
        let cacheRead = input * (model.cacheRatio ?? 1.0)
        let cacheWrite = input * (model.createCacheRatio ?? 1.25)
        return TokenPriceQuote(input: input, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite, cacheWrite1h: nil)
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

    private static func selfPlatform(forVendor vendorName: String?, modelName: String) -> String {
        if let vendorName, let mapped = platform(forVendorName: vendorName) { return mapped }
        return guessedPlatform(forModel: modelName)
    }

    private static func platform(forVendorName name: String) -> String? {
        let lower = name.lowercased()
        if lower.contains("openai") { return "openai" }
        if lower.contains("anthropic") || lower.contains("claude") { return "anthropic" }
        if lower.contains("google") || lower.contains("gemini") { return "gemini" }
        if lower.contains("deepseek") || lower.contains("深度求索") { return "deepseek" }
        if lower.contains("zhipu") || lower.contains("智谱") { return "zhipu" }
        if lower.contains("moonshot") || lower.contains("kimi") { return "kimi" }
        if lower.contains("minimax") { return "minimax" }
        return nil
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
        var totalTokens: Int64 = 0
        var cacheRead: Int64 = 0
        var cacheCreation: Int64 = 0
        var quota: Double = 0
        var models: [String: MetricBucket] = [:]

        mutating func add(row: QuotaDataRowDTO, modelName: String) {
            let count = row.count ?? 0
            let tokens = row.tokenUsed ?? 0
            let cacheRead = row.cacheReadTokens ?? 0
            let cacheCreation = row.cacheCreationTokens ?? 0
            let quota = row.quota ?? 0
            requests += count
            totalTokens += tokens
            self.cacheRead += cacheRead
            self.cacheCreation += cacheCreation
            self.quota += quota

            var bucket = models[modelName] ?? MetricBucket()
            bucket.requests += count
            bucket.totalTokens += tokens
            bucket.cacheRead += cacheRead
            bucket.cacheCreation += cacheCreation
            bucket.quota += quota
            models[modelName] = bucket
        }
    }

    private static func buildRangeData(
        rows: [QuotaDataRowDTO],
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

        struct RowValue {
            let date: Date
            let model: String
            let dto: QuotaDataRowDTO
        }
        var values: [RowValue] = []
        for row in rows {
            guard let ts = row.createdAt, ts > 0 else { continue }
            let date = Date(timeIntervalSince1970: TimeInterval(ts))
            let model = (row.modelName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            values.append(RowValue(date: date, model: model.isEmpty ? "未知模型" : model, dto: row))
        }

        for value in values {
            if value.date >= todayStart {
                buckets[.today]?.add(row: value.dto, modelName: value.model)
            }
            if value.date >= weekStart {
                buckets[.week]?.add(row: value.dto, modelName: value.model)
            }
            if value.date >= monthStart {
                buckets[.month]?.add(row: value.dto, modelName: value.model)
            }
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
                totalTokens: bucket.totalTokens
            ))
        }
        return (stats, models, trend)
    }

    private static func periodStats(from bucket: MetricBucket, quotaPerUnit: Double, divisor: Double) -> PeriodStats {
        let actual = bucket.quota / max(quotaPerUnit, 1)
        let hasData = bucket.requests > 0 || bucket.quota > 0 || bucket.totalTokens > 0
            || bucket.cacheRead > 0 || bucket.cacheCreation > 0
        return PeriodStats(
            requests: bucket.requests,
            inputTokens: 0,
            outputTokens: 0,
            cacheCreationTokens: bucket.cacheCreation,
            cacheReadTokens: bucket.cacheRead,
            totalTokens: bucket.totalTokens,
            standardCost: divisor > 0 ? actual / divisor : actual,
            actualCost: actual,
            hasActualCost: hasData,
            hasCacheRead: hasData
        )
    }

    private static func modelUsage(name: String, bucket: MetricBucket, quotaPerUnit: Double, divisor: Double) -> ModelUsage {
        let actual = bucket.quota / max(quotaPerUnit, 1)
        let hasData = bucket.requests > 0 || bucket.quota > 0 || bucket.totalTokens > 0
            || bucket.cacheRead > 0 || bucket.cacheCreation > 0
        return ModelUsage(
            model: name,
            requests: bucket.requests,
            inputTokens: 0,
            outputTokens: 0,
            cacheCreationTokens: bucket.cacheCreation,
            cacheReadTokens: bucket.cacheRead,
            totalTokens: bucket.totalTokens,
            standardCost: divisor > 0 ? actual / divisor : actual,
            actualCost: actual,
            hasActualCost: hasData,
            hasCacheRead: hasData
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

private struct NewAPIEnvelope<T: Decodable>: Decodable {
    let success: Bool?
    let code: FlexibleCode?
    let message: String?
    let data: T?
}

private struct FlexibleCode: Decodable {
    let text: String

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) {
            text = string
            return
        }
        if let number = try? container.decode(Int.self) {
            text = String(number)
            return
        }
        text = ""
    }
}

private struct FlexibleNumber: Decodable {
    let value: Double?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Double.self) {
            value = number
            return
        }
        if let string = try? container.decode(String.self) {
            value = Double(string)
            return
        }
        value = nil
    }
}

private struct StatusDTO: Decodable {
    let systemName: String?
    let version: String?
    let quotaPerUnit: Double?
    let quotaDisplayType: String?
    let logMaxRangeDays: Int?
    let enableDataExport: Bool?
    let serverAddress: String?
}

private struct SelfDTO: Decodable {
    let id: Int?
    let username: String?
    let displayName: String?
    let email: String?
    let group: String?
    let quota: Int64?
    let usedQuota: Int64?
    let requestCount: Int64?
}

private struct AuthBundleDTO: Decodable {
    let accessToken: String?
    let tokenType: String?
    let accessExpiresAt: Int64?
    let user: SelfDTO?
    let session: SessionInfoDTO?
}

private struct SessionInfoDTO: Decodable {
    let sid: String?
}

private struct PricingResponseDTO: Decodable {
    let success: Bool?
    let data: [PricingModelDTO]?
    let groupRatio: [String: FlexibleNumber]?
    let usableGroup: [String: String]?
    let vendors: [VendorDTO]?
    let autoGroups: [String]?
}

private struct VendorDTO: Decodable {
    let id: Int?
    let name: String?
}

private struct PricingModelDTO: Decodable {
    let modelName: String?
    let vendorId: Int?
    let quotaType: Int?
    let modelRatio: Double?
    let modelPrice: Double?
    let completionRatio: Double?
    let cacheRatio: Double?
    let createCacheRatio: Double?
    let enableGroups: [String]?
    let ownerBy: String?
}

private struct UserGroupInfoDTO: Decodable {
    let ratio: FlexibleNumber?
    let desc: String?
}

private struct TokenDTO: Decodable {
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

private struct TokenListPayload: Decodable {
    let items: [TokenDTO]?
    let total: Int?

    init(from decoder: Decoder) throws {
        if let array = try? decoder.singleValueContainer().decode([TokenDTO].self) {
            items = array
            total = array.count
            return
        }
        let keyed = try decoder.container(keyedBy: CodingKeys.self)
        items = try keyed.decodeIfPresent([TokenDTO].self, forKey: .items)
        total = try keyed.decodeIfPresent(Int.self, forKey: .total)
    }

    enum CodingKeys: String, CodingKey {
        case items
        case total
    }
}

private struct PageInfoDTO<T: Decodable>: Decodable {
    let page: Int?
    let total: Int?
    let items: [T]?
}

private struct TopUpDTO: Decodable {
    let id: Int?
    let amount: Int64?
    let money: Double?
    let tradeNo: String?
    let paymentMethod: String?
    let paymentProvider: String?
    let createTime: Int64?
    let completeTime: Int64?
    let status: String?
}

private struct QuotaDataRowDTO: Decodable {
    let createdAt: Int64?
    let modelName: String?
    let count: Int?
    let quota: Double?
    let tokenUsed: Int64?
    let cacheReadTokens: Int64?
    let cacheCreationTokens: Int64?
}

private struct RawTokenKeyDTO: Decodable {
    let key: String?
}