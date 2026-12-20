import Foundation

/// Sub2API 适配器（Sub2API 经典版与新版站点共用）。
/// 接口版本以 2026-12 线上前端为准。API Key 明文只在抓取时短暂经过内存，
/// 随即写入本机凭证库；快照缓存里只保存脱敏摘要。
struct Sub2APIProvider: RelayProvider {
    let type: ProviderType = .sub2api
    let displayName = "Sub2API"
    let defaultLoginPath = "/login"
    let webSessionKeys = WebSessionKeys(
        accessToken: "auth_token",
        refreshToken: "refresh_token",
        expiresAt: "token_expires_at",
        user: "auth_user"
    )
    /// 站点能力探测结果。nil 表示历史站点尚未探测，按全能力 + 可选接口容错路径运行。
    let capabilities: SiteCapabilities?

    init(capabilities: SiteCapabilities? = nil) {
        self.capabilities = capabilities
    }

    /// 探测过能力后只请求站点确实提供的接口；未探测站点保留旧版兼容行为。
    private func supports(_ key: SiteCapabilityKey) -> Bool {
        guard let capabilities else { return true }
        return capabilities.supports(key)
    }

    /// 是否尝试新版分组模型报价接口 `/groups/{id}/model-pricing`。
    /// v1.3.0 之前的探测结果里还没有 `.groupModelPricing` 这一项，只要新版站点提供了分组接口就补试一次。
    private func supportsGroupModelPricing() -> Bool {
        guard let capabilities else { return true }
        if capabilities.supports(.groupModelPricing) { return true }
        return capabilities.architecture == .sub2apiModern && capabilities.supports(.availableGroups)
    }

    // MARK: - Session

    func createSession(site: RelaySite, storedRefreshToken: String) async throws -> ProviderSession {
        let body = try JSONSerialization.data(withJSONObject: ["refresh_token": storedRefreshToken])
        do {
            let data = try await requestRaw(
                site: site,
                path: "/auth/refresh",
                method: "POST",
                query: [:],
                body: body,
                accessToken: nil,
                timeZone: nil
            )
            let dto: SessionDTO = try decodeEnvelope(data, as: SessionDTO.self)
            guard let accessToken = dto.accessToken, !accessToken.isEmpty else {
                throw ProviderError.sessionExpired("登录会话已失效，请重新登录")
            }
            return ProviderSession(
                accessToken: accessToken,
                rotatedRefreshToken: dto.refreshToken,
                expiresIn: dto.expiresIn
            )
        } catch let error as ProviderError {
            if error.isSessionExpired {
                throw ProviderError.sessionExpired("登录会话已失效，请重新登录")
            }
            throw error
        }
    }

    // MARK: - Snapshot

    func fetchSnapshot(site: RelaySite, session: ProviderSession, now: Date, timeZone: TimeZone) async throws -> ProviderFetchResult {
        let token = session.accessToken

        if let capabilities, !capabilities.isSupported {
            throw ProviderError.configuration("未识别的站点架构：请先在「站点与设置」中重新探测该站点的能力")
        }
        if let capabilities, !capabilities.supports(.profile) {
            throw ProviderError.configuration("站点缺少账户资料接口（/user/profile），无法读取余额")
        }

        async let profileTask: ProfileDTO = get(site, "/user/profile", accessToken: token, timeZone: timeZone)
        async let dashboardTask: DashboardStatsDTO? = fetchDashboardIfAvailable(site: site, accessToken: token, timeZone: timeZone)
        async let keysTask: [APIKeyDTO] = fetchKeysIfAvailable(site: site, accessToken: token, timeZone: timeZone)
        // 标价表只影响基准价；新版站点缺失时走分组倍率接口并降级为“实际消耗单价”。
        async let pricingTask: PricingResponseDTO? = fetchPricingIfAvailable(site: site, accessToken: token, timeZone: timeZone)
        async let ordersTask: [OrderDTO]? = fetchOrdersIfAvailable(site: site, accessToken: token, timeZone: timeZone)
        async let trendTask: TrendResponseDTO? = fetchTrendIfAvailable(site: site, accessToken: token, now: now, timeZone: timeZone)
        async let rangesTask: [String: RangePayload] = fetchAllRanges(site: site, accessToken: token, now: now, timeZone: timeZone)

        let (profileDTO, dashboardOptional, keyDTOs, pricingOptional, orderDTOs, trendOptional, ranges) = try await (
            profileTask, dashboardTask, keysTask, pricingTask, ordersTask, trendTask, rangesTask
        )
        let pricingDTO = pricingOptional ?? PricingResponseDTO(description: nil, catalogUpdatedAt: nil, groups: nil, models: nil)

        // 新站点把分组倍率拆到 /groups/available 与 /groups/rates；标价表缺失或为空时用它们补齐分组名称与费率。
        var availableGroups: [AvailableGroupDTO] = []
        var groupRates: [String: Double] = [:]
        if pricingDTO.models?.isEmpty ?? true {
            if supports(.availableGroups) {
                availableGroups = await optionalGet(site, "/groups/available", accessToken: token, timeZone: timeZone) ?? []
            }
            if supports(.groupRates) {
                groupRates = await optionalGet(site, "/groups/rates", accessToken: token, timeZone: timeZone) ?? [:]
            }
        }

        let profile = profileDTO.toDomain()
        let userGroups = Self.buildUserGroups(
            keys: keyDTOs,
            pricing: pricingDTO,
            availableGroups: availableGroups,
            groupRates: groupRates
        )
        let pricingGroups = Self.buildPricingGroups(
            pricingDTO,
            availableGroups: availableGroups,
            groupRates: groupRates
        )

        // 新版站点没有 /pricing/models，模型报价按分组从 /groups/{id}/model-pricing 获取。
        let prices: [String: ModelPriceQuote]
        if (pricingDTO.models?.isEmpty ?? true), supportsGroupModelPricing() {
            let availableIds = pricingGroups.map(\.id)
            let groupIds = availableIds.isEmpty ? userGroups.map(\.id) : availableIds
            let groupPricing = await fetchGroupModelPricing(
                site: site,
                groupIds: groupIds,
                accessToken: token,
                timeZone: timeZone
            )
            if groupPricing.isEmpty {
                prices = Self.buildPriceQuotes(
                    pricing: pricingDTO,
                    userGroups: userGroups,
                    pricingGroups: pricingGroups
                )
            } else {
                prices = Self.buildPriceQuotes(
                    groupPricing: groupPricing,
                    userGroups: userGroups,
                    pricingGroups: pricingGroups
                )
            }
        } else {
            prices = Self.buildPriceQuotes(
                pricing: pricingDTO,
                userGroups: userGroups,
                pricingGroups: pricingGroups
            )
        }

        var rangeStats: [String: PeriodStats] = [:]
        var rangeModels: [String: [ModelUsage]] = [:]
        for range in UsageRange.allCases {
            let payload = ranges[range.rawValue]
            rangeStats[range.rawValue] = payload?.stats ?? .zero
            rangeModels[range.rawValue] = payload?.models ?? []
        }

        // 兜底：若区间统计接口异常，全部区间至少使用 Dashboard 的总量。
        if (rangeStats[UsageRange.all.rawValue]?.requests ?? 0) == 0, let dashboardOptional, (dashboardOptional.totalRequests ?? 0) > 0 {
            rangeStats[UsageRange.all.rawValue] = PeriodStats(
                requests: dashboardOptional.totalRequests ?? 0,
                inputTokens: dashboardOptional.totalInputTokens ?? 0,
                outputTokens: dashboardOptional.totalOutputTokens ?? 0,
                cacheCreationTokens: dashboardOptional.totalCacheCreationTokens ?? 0,
                cacheReadTokens: dashboardOptional.totalCacheReadTokens ?? 0,
                totalTokens: dashboardOptional.totalTokens ?? 0,
                standardCost: dashboardOptional.totalCost ?? 0,
                actualCost: dashboardOptional.totalActualCost ?? 0,
                hasActualCost: dashboardOptional.totalActualCost != nil,
                hasCacheRead: dashboardOptional.totalCacheReadTokens != nil
            )
        }

        // 总览：优先 Dashboard；该接口缺失或失败时用区间用量兜底，保证其余能力仍可使用。
        var allTime: UsageStats
        if let dashboardOptional {
            allTime = dashboardOptional.toDomain()
        } else {
            var total = rangeStats[UsageRange.all.rawValue] ?? .zero
            if total.requests == 0 && total.totalTokens == 0 && total.actualCost == 0 {
                let month = rangeStats[UsageRange.month.rawValue] ?? .zero
                let week = rangeStats[UsageRange.week.rawValue] ?? .zero
                if month.requests > 0 || month.totalTokens > 0 || month.actualCost > 0 {
                    total = month
                } else if week.requests > 0 || week.totalTokens > 0 || week.actualCost > 0 {
                    total = week
                }
            }
            let today = rangeStats[UsageRange.today.rawValue] ?? .zero
            allTime = UsageStats(
                totalRequests: total.requests,
                totalInputTokens: total.inputTokens,
                totalOutputTokens: total.outputTokens,
                totalCacheCreationTokens: total.cacheCreationTokens,
                totalCacheReadTokens: total.cacheReadTokens,
                totalTokens: total.totalTokens,
                totalCost: total.standardCost,
                totalActualCost: total.actualCost,
                todayRequests: today.requests,
                todayInputTokens: today.inputTokens,
                todayOutputTokens: today.outputTokens,
                todayTokens: today.totalTokens,
                todayCost: today.standardCost,
                todayActualCost: today.actualCost,
                hasTodayActualCost: today.hasActualCost
            )
        }

        let lifetime = rangeStats[UsageRange.all.rawValue]
        let hasLifetime = dashboardOptional?.totalActualCost != nil || lifetime?.hasActualCost == true
        if dashboardOptional?.totalActualCost == nil, let lifetime, lifetime.hasActualCost == true {
            allTime.totalActualCost = lifetime.actualCost
        }
        let orders = (orderDTOs ?? [])
            .filter { ($0.status ?? "").uppercased() == "COMPLETED" }
            .map { $0.toDomain() }
            .sorted { $0.effectiveDate > $1.effectiveDate }
        let summary = Self.summarize(orders: orders)

        let trend = Self.buildTrend(trendDTO: trendOptional, now: now, timeZone: timeZone)
        let apiBaseURL = Self.apiBaseURL(for: site)
        let keySummaries = Self.buildKeySummaries(keys: keyDTOs)
        let discoveredKeys = keyDTOs.compactMap { dto -> DiscoveredAPIKey? in
            guard let id = dto.id,
                  let rawKey = dto.key?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawKey.isEmpty else { return nil }
            let summary = APIKeySummary(
                id: id,
                name: (dto.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                maskedKey: Self.maskAPIKey(rawKey),
                groupId: dto.groupId ?? dto.group?.id,
                groupName: (dto.group?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                platform: dto.group?.platform ?? "",
                rateMultiplier: dto.group?.rateMultiplier,
                status: dto.status ?? ""
            )
            return DiscoveredAPIKey(id: id, rawKey: rawKey, summary: summary)
        }

        let snapshot = SiteSnapshot(
            siteID: site.id,
            fetchedAt: now,
            profile: profile,
            allTime: allTime,
            rangeStats: rangeStats,
            rangeModels: rangeModels,
            trend: trend,
            prices: prices,
            pricingGroups: pricingGroups,
            userGroups: userGroups,
            orders: orders,
            ordersSummary: summary,
            ordersAvailable: orderDTOs != nil,
            lifetimeCostAvailable: hasLifetime,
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

    // MARK: - Quick balance

    func fetchQuickBalance(site: RelaySite, apiKey: String?, accessToken: String?) async throws -> QuickBalanceSnapshot {
        var lastError: Error?
        if let apiKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty {
            do {
                if let update = try await fetchGatewayUsage(site: site, apiKey: apiKey) {
                    return update
                }
            } catch {
                lastError = error
            }
        }
        if let accessToken = accessToken?.trimmingCharacters(in: .whitespacesAndNewlines), !accessToken.isEmpty {
            do {
                let profile: ProfileDTO = try await get(site, "/user/profile", accessToken: accessToken, timeZone: .current)
                return QuickBalanceSnapshot(
                    balance: profile.balance ?? 0,
                    todayActualCost: nil,
                    todayRequests: nil,
                    todayTokens: nil,
                    totalActualCost: nil,
                    totalRequests: nil,
                    totalTokens: nil,
                    source: "账户资料接口"
                )
            } catch {
                lastError = error
            }
        }
        throw lastError ?? ProviderError.configuration("没有可用的 API Key 或登录会话")
    }

    /// 单请求读取 API Key 对应的钱包余额与今日/累计用量。
    /// 仅接受钱包（unrestricted）模式；quota_limited / 订阅模式返回 nil，由调用方回退到账户资料接口。
    private func fetchGatewayUsage(site: RelaySite, apiKey: String) async throws -> QuickBalanceSnapshot? {
        guard var components = URLComponents(string: Self.apiBaseURL(for: site) + "/usage") else { return nil }
        components.queryItems = [
            URLQueryItem(name: "days", value: "1"),
            URLQueryItem(name: "timezone", value: TimeZone.current.identifier)
        ]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("RelaySentinel/1.1 (macOS)", forHTTPHeaderField: "User-Agent")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet:
                throw ProviderError.network("当前没有网络连接")
            case .timedOut:
                throw ProviderError.network("余额快刷请求超时")
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                throw ProviderError.network("无法连接站点，请检查网址或网络")
            default:
                throw ProviderError.network(error.localizedDescription)
            }
        } catch {
            throw ProviderError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let dto = try? decoder.decode(GatewayUsageDTO.self, from: data) else { return nil }
        let mode = dto.mode?.lowercased()
        if let mode, mode != "unrestricted", mode != "wallet" {
            return nil
        }
        guard let balance = dto.balance ?? dto.remaining else { return nil }
        let today = dto.usage?.today
        let total = dto.usage?.total
        return QuickBalanceSnapshot(
            balance: balance,
            todayActualCost: today?.actualCost ?? today?.cost,
            todayRequests: today?.requests,
            todayTokens: today?.totalTokens ?? Self.sumTokens(today),
            totalActualCost: total?.actualCost ?? total?.cost,
            totalRequests: total?.requests,
            totalTokens: total?.totalTokens ?? Self.sumTokens(total),
            source: "API Key · /v1/usage"
        )
    }

    private static func sumTokens(_ block: GatewayUsageBlockDTO?) -> Int64? {
        guard let block else { return nil }
        let parts = [block.inputTokens, block.outputTokens, block.cacheCreationTokens, block.cacheReadTokens].compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        return parts.reduce(0, +)
    }

    // MARK: - Networking

    /// 可选能力探测：例如新版站点没有标价表/分组接口时返回 nil，不影响主数据同步。
    private func optionalGet<T: Decodable>(
        _ site: RelaySite,
        _ path: String,
        query: [String: String] = [:],
        accessToken: String,
        timeZone: TimeZone
    ) async -> T? {
        do {
            return try await get(site, path, query: query, accessToken: accessToken, timeZone: timeZone)
        } catch {
            return nil
        }
    }

    private func get<T: Decodable>(
        _ site: RelaySite,
        _ path: String,
        query: [String: String] = [:],
        accessToken: String,
        timeZone: TimeZone
    ) async throws -> T {
        let data = try await requestRaw(
            site: site,
            path: path,
            method: "GET",
            query: query,
            body: nil,
            accessToken: accessToken,
            timeZone: timeZone
        )
        return try decodeEnvelope(data, as: T.self)
    }

    private func requestRaw(
        site: RelaySite,
        path: String,
        method: String,
        query: [String: String],
        body: Data?,
        accessToken: String?,
        timeZone: TimeZone?
    ) async throws -> Data {
        guard var components = URLComponents(string: site.normalizedBaseURL + "/api/v1" + path) else {
            throw ProviderError.configuration("站点地址无效，请检查设置")
        }
        var items = components.queryItems ?? []
        for (key, value) in query {
            items.removeAll { $0.name == key }
            items.append(URLQueryItem(name: key, value: value))
        }
        if let timeZone, !items.contains(where: { $0.name == "timezone" }) {
            items.append(URLQueryItem(name: "timezone", value: timeZone.identifier))
        }
        components.queryItems = items.isEmpty ? nil : items
        guard let url = components.url else {
            throw ProviderError.configuration("无法生成请求地址")
        }

        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("RelaySentinel/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        if let accessToken, !accessToken.isEmpty {
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue("1", forHTTPHeaderField: "X-User-UI-Request")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw ProviderError.network("服务器响应异常")
            }
            guard (200..<300).contains(http.statusCode) else {
                let message = Self.extractErrorMessage(from: data) ?? "服务器返回错误（\(http.statusCode)）"
                if http.statusCode == 401 {
                    throw ProviderError.sessionExpired(message)
                }
                if http.statusCode == 429 {
                    throw ProviderError.server("请求过于频繁，请稍后再试")
                }
                throw ProviderError.server(message)
            }
            return data
        } catch let error as ProviderError {
            throw error
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet:
                throw ProviderError.network("当前没有网络连接")
            case .timedOut:
                throw ProviderError.network("请求超时，请稍后重试")
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                throw ProviderError.network("无法连接站点，请检查网址或网络")
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
                throw ProviderError.network("站点的 HTTPS 证书校验失败")
            default:
                throw ProviderError.network(error.localizedDescription)
            }
        } catch {
            throw ProviderError.network(error.localizedDescription)
        }
    }

    private func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    private struct Envelope<T: Decodable>: Decodable {
        let code: Int?
        let message: String?
        let data: T?
    }

    private func decodeEnvelope<T: Decodable>(_ data: Data, as type: T.Type) throws -> T {
        do {
            let envelope = try decoder().decode(Envelope<T>.self, from: data)
            if let code = envelope.code, code != 0 {
                throw ProviderError.server(envelope.message ?? "接口返回异常（\(code)）")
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

    // MARK: - Paginated endpoints

    private func fetchAllOrders(site: RelaySite, accessToken: String, timeZone: TimeZone) async throws -> [OrderDTO] {
        var all: [OrderDTO] = []
        let pageSize = 100
        var page = 1
        var seen = Set<Int>()
        while true {
            let dto: PagedOrdersDTO = try await get(
                site,
                "/payment/orders/my",
                query: [
                    "page": "\(page)",
                    "page_size": "\(pageSize)",
                    "status": "COMPLETED"
                ],
                accessToken: accessToken,
                timeZone: timeZone
            )
            guard let items = dto.items else { throw URLError(.cannotParseResponse) }
            for item in items {
                guard let id = item.id, seen.insert(id).inserted, item.payAmount != nil else {
                    throw URLError(.cannotParseResponse)
                }
            }
            all.append(contentsOf: items)
            if let total = dto.total, all.count >= total { break }
            if dto.total == nil, let pages = dto.pages, page >= pages { break }
            if dto.total == nil && dto.pages == nil && items.count < (dto.pageSize ?? pageSize) { break }
            guard !items.isEmpty else { throw URLError(.badServerResponse) }
            page += 1
        }
        return all
    }

    private func fetchAllKeys(site: RelaySite, accessToken: String, timeZone: TimeZone) async throws -> [APIKeyDTO] {
        var all: [APIKeyDTO] = []
        let pageSize = 100
        var page = 1
        while page <= 10 {
            let dto: PagedKeysDTO = try await get(
                site,
                "/keys",
                query: ["page": "\(page)", "page_size": "\(pageSize)"],
                accessToken: accessToken,
                timeZone: timeZone
            )
            let items = dto.items ?? []
            all.append(contentsOf: items)
            let total = dto.total ?? all.count
            let pages = dto.pages ?? max(1, Int(ceil(Double(total) / Double(pageSize))))
            if items.isEmpty || page >= pages { break }
            page += 1
        }
        return all
    }

    private func fetchTrend(site: RelaySite, accessToken: String, now: Date, timeZone: TimeZone) async throws -> TrendResponseDTO {
        let calendar = Self.calendar(timeZone)
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -13, to: today) ?? today
        return try await get(
            site,
            "/usage/dashboard/trend",
            query: [
                "start_date": Self.dayString(start, timeZone: timeZone),
                "end_date": Self.dayString(today, timeZone: timeZone),
                "granularity": "day"
            ],
            accessToken: accessToken,
            timeZone: timeZone
        )
    }

    private struct RangePayload {
        let stats: PeriodStats
        let models: [ModelUsage]
    }

    // MARK: - Capability-gated fetches

    private func fetchDashboardIfAvailable(site: RelaySite, accessToken: String, timeZone: TimeZone) async -> DashboardStatsDTO? {
        guard supports(.dashboard) else { return nil }
        return await optionalGet(site, "/usage/dashboard/stats", accessToken: accessToken, timeZone: timeZone)
    }

    private func fetchPricingIfAvailable(site: RelaySite, accessToken: String, timeZone: TimeZone) async -> PricingResponseDTO? {
        guard supports(.pricingCatalog) else { return nil }
        // 未探测站点或标价表可用时，接口异常仍可降级到 nil。
        return await optionalGet(site, "/pricing/models", accessToken: accessToken, timeZone: timeZone)
    }

    /// 并行拉取每个可用分组的模型报价。单个分组失败不影响其余分组。
    private func fetchGroupModelPricing(
        site: RelaySite,
        groupIds: [Int],
        accessToken: String,
        timeZone: TimeZone
    ) async -> [GroupPricingBundle] {
        guard !groupIds.isEmpty else { return [] }
        let uniqueIds = Array(Set(groupIds)).sorted()
        return await withTaskGroup(of: GroupPricingBundle?.self) { group in
            for id in uniqueIds {
                group.addTask {
                    do {
                        let dto: GroupModelPricingResponseDTO = try await self.get(
                            site,
                            "/groups/\(id)/model-pricing",
                            accessToken: accessToken,
                            timeZone: timeZone
                        )
                        return GroupPricingBundle(groupId: id, response: dto)
                    } catch {
                        return nil
                    }
                }
            }
            var result: [GroupPricingBundle] = []
            for await bundle in group {
                if let bundle { result.append(bundle) }
            }
            return result.sorted { $0.groupId < $1.groupId }
        }
    }

    private func fetchKeysIfAvailable(site: RelaySite, accessToken: String, timeZone: TimeZone) async -> [APIKeyDTO] {
        guard supports(.keys) else { return [] }
        return (try? await fetchAllKeys(site: site, accessToken: accessToken, timeZone: timeZone)) ?? []
    }

    private func fetchOrdersIfAvailable(site: RelaySite, accessToken: String, timeZone: TimeZone) async -> [OrderDTO]? {
        guard supports(.orders) else { return nil }
        return try? await fetchAllOrders(site: site, accessToken: accessToken, timeZone: timeZone)
    }

    private func fetchTrendIfAvailable(site: RelaySite, accessToken: String, now: Date, timeZone: TimeZone) async -> TrendResponseDTO? {
        guard supports(.usageTrend) else { return nil }
        return try? await fetchTrend(site: site, accessToken: accessToken, now: now, timeZone: timeZone)
    }

    private func fetchStatsIfAvailable(
        site: RelaySite,
        query: [String: String],
        accessToken: String,
        timeZone: TimeZone
    ) async -> StatsDTO? {
        guard supports(.usageStats) else { return nil }
        return await optionalGet(site, "/usage/stats", query: query, accessToken: accessToken, timeZone: timeZone)
    }

    private func fetchModelsIfAvailable(
        site: RelaySite,
        query: [String: String],
        accessToken: String,
        timeZone: TimeZone
    ) async -> ModelsResponseDTO? {
        guard supports(.usageModels) else { return nil }
        return await optionalGet(site, "/usage/dashboard/models", query: query, accessToken: accessToken, timeZone: timeZone)
    }

    private func fetchAllRanges(site: RelaySite, accessToken: String, now: Date, timeZone: TimeZone) async -> [String: RangePayload] {
        await withTaskGroup(of: (String, RangePayload).self) { group in
            for range in UsageRange.allCases {
                group.addTask {
                    let bounds = Self.dateBounds(for: range, now: now, timeZone: timeZone)
                    let query = ["start_date": bounds.start, "end_date": bounds.end]
                    async let statsTask: StatsDTO? = self.fetchStatsIfAvailable(
                        site: site,
                        query: query,
                        accessToken: accessToken,
                        timeZone: timeZone
                    )
                    async let modelsTask: ModelsResponseDTO? = self.fetchModelsIfAvailable(
                        site: site,
                        query: query,
                        accessToken: accessToken,
                        timeZone: timeZone
                    )
                    let (statsDTO, modelsDTO) = await (statsTask, modelsTask)
                    return (
                        range.rawValue,
                        RangePayload(
                            stats: statsDTO?.toPeriod() ?? .zero,
                            models: (modelsDTO?.models ?? []).map { $0.toDomain() }
                        )
                    )
                }
            }
            var result: [String: RangePayload] = [:]
            for await (key, payload) in group {
                result[key] = payload
            }
            return result
        }
    }

    // MARK: - Date helpers

    private static func calendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private static func dayString(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func dateBounds(for range: UsageRange, now: Date, timeZone: TimeZone) -> (start: String, end: String) {
        let calendar = calendar(timeZone)
        let today = calendar.startOfDay(for: now)
        let end = dayString(today, timeZone: timeZone)
        switch range {
        case .today:
            return (end, end)
        case .week:
            let start = calendar.date(byAdding: .day, value: -6, to: today) ?? today
            return (dayString(start, timeZone: timeZone), end)
        case .month:
            let start = calendar.date(byAdding: .day, value: -29, to: today) ?? today
            return (dayString(start, timeZone: timeZone), end)
        case .all:
            return ("2020-01-01", end)
        }
    }

    private static func dayDate(_ raw: String, timeZone: TimeZone) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: String(raw.prefix(10)))
    }

    static func parseServerDate(_ raw: String?) -> Date? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let normalized = raw.replacingOccurrences(
            of: #"(\.\d{3})\d+"#,
            with: "$1",
            options: .regularExpression
        )
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: normalized) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: normalized) { return date }
        let fallback = DateFormatter()
        fallback.locale = Locale(identifier: "en_US_POSIX")
        fallback.timeZone = .current
        fallback.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return fallback.date(from: raw)
    }

    // MARK: - Mapping helpers

    static func maskAccount(email: String?, username: String?) -> String {
        let trimmedName = username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedName.isEmpty { return trimmedName }
        guard let email = email?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty else {
            return "已登录账户"
        }
        guard let atIndex = email.firstIndex(of: "@") else { return email }
        let local = String(email[..<atIndex])
        let domain = String(email[email.index(after: atIndex)...])
        if local.allSatisfy({ $0.isNumber }) && local.count >= 7 {
            return "\(local.prefix(3))****\(local.suffix(4))@\(domain)"
        }
        if local.count <= 2 {
            return "\(local.prefix(1))***@\(domain)"
        }
        return "\(local.prefix(2))***\(local.suffix(1))@\(domain)"
    }

    static func apiBaseURL(for site: RelaySite) -> String {
        let base = site.normalizedBaseURL
        return base.hasSuffix("/v1") ? base : base + "/v1"
    }

    static func maskAPIKey(_ raw: String?) -> String {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return "—"
        }
        if raw.count <= 8 {
            return String(repeating: "•", count: max(4, raw.count))
        }
        let prefix = raw.hasPrefix("sk-") ? "sk-" : String(raw.prefix(3))
        return "\(prefix)••••\(raw.suffix(4))"
    }

    private static func buildKeySummaries(keys: [APIKeyDTO]) -> [APIKeySummary] {
        keys.compactMap { dto -> APIKeySummary? in
            guard let id = dto.id else { return nil }
            return APIKeySummary(
                id: id,
                name: (dto.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                maskedKey: maskAPIKey(dto.key),
                groupId: dto.groupId ?? dto.group?.id,
                groupName: (dto.group?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                platform: dto.group?.platform ?? "",
                rateMultiplier: dto.group?.rateMultiplier,
                status: dto.status ?? ""
            )
        }
        .sorted { lhs, rhs in
            if lhs.isActive != rhs.isActive { return lhs.isActive && !rhs.isActive }
            return lhs.id > rhs.id
        }
    }

    private static func buildUserGroups(
        keys: [APIKeyDTO],
        pricing: PricingResponseDTO,
        availableGroups: [AvailableGroupDTO] = [],
        groupRates: [String: Double] = [:]
    ) -> [UserGroup] {
        let pricingNames = Dictionary(uniqueKeysWithValues: (pricing.groups ?? []).map { ($0.id, $0) })
        let availableMap = Dictionary(uniqueKeysWithValues: availableGroups.map { ($0.id, $0) })
        var order: [Int] = []
        var names: [Int: String] = [:]
        var platforms: [Int: String] = [:]
        var rates: [Int: Double] = [:]
        var keyNames: [Int: [String]] = [:]

        let sortedKeys = keys.sorted { lhs, rhs in
            let lhsActive = (lhs.status ?? "") == "active"
            let rhsActive = (rhs.status ?? "") == "active"
            if lhsActive != rhsActive { return lhsActive && !rhsActive }
            return (lhs.id ?? 0) > (rhs.id ?? 0)
        }

        for key in sortedKeys {
            guard let groupId = key.groupId ?? key.group?.id else { continue }
            if names[groupId] == nil {
                order.append(groupId)
                let rawName = key.group?.name ?? pricingNames[groupId]?.name ?? availableMap[groupId]?.name ?? "分组 \(groupId)"
                names[groupId] = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                platforms[groupId] = key.group?.platform ?? pricingNames[groupId]?.platform ?? availableMap[groupId]?.platform ?? ""
                rates[groupId] = Self.resolveGroupRate(
                    groupId: groupId,
                    keyRate: key.group?.rateMultiplier,
                    pricingRate: pricingNames[groupId]?.effectiveRate,
                    availableRate: availableMap[groupId]?.effectiveRateMultiplier ?? availableMap[groupId]?.rateMultiplier,
                    groupRates: groupRates
                )
                keyNames[groupId] = []
            }
            if let name = key.name, !name.isEmpty {
                keyNames[groupId, default: []].append(name)
            }
            if rates[groupId] == nil {
                rates[groupId] = Self.resolveGroupRate(
                    groupId: groupId,
                    keyRate: key.group?.rateMultiplier,
                    pricingRate: pricingNames[groupId]?.effectiveRate,
                    availableRate: availableMap[groupId]?.effectiveRateMultiplier ?? availableMap[groupId]?.rateMultiplier,
                    groupRates: groupRates
                )
            }
        }

        return order.map { groupId in
            UserGroup(
                id: groupId,
                name: names[groupId] ?? "分组 \(groupId)",
                platform: platforms[groupId] ?? "",
                rateMultiplier: rates[groupId],
                keyNames: keyNames[groupId] ?? []
            )
        }
    }

    private static func resolveGroupRate(
        groupId: Int,
        keyRate: Double?,
        pricingRate: Double?,
        availableRate: Double?,
        groupRates: [String: Double]
    ) -> Double? {
        // 用户专属倍率（/groups/rates）优先；其后依次是 Key 分组、可用分组、标价表。
        groupRates[String(groupId)] ?? keyRate ?? availableRate ?? pricingRate
    }

    private static func buildPricingGroups(
        _ pricing: PricingResponseDTO,
        availableGroups: [AvailableGroupDTO] = [],
        groupRates: [String: Double] = [:]
    ) -> [PricingGroupInfo] {
        if let groups = pricing.groups, !groups.isEmpty {
            return groups.map {
                PricingGroupInfo(
                    id: $0.id,
                    name: ($0.name ?? "分组 \($0.id)").trimmingCharacters(in: .whitespacesAndNewlines),
                    platform: $0.platform ?? "",
                    effectiveRate: $0.effectiveRate
                )
            }
        }
        return availableGroups.map {
            PricingGroupInfo(
                id: $0.id,
                name: ($0.name ?? "分组 \($0.id)").trimmingCharacters(in: .whitespacesAndNewlines),
                platform: $0.platform ?? "",
                effectiveRate: groupRates[String($0.id)] ?? $0.effectiveRateMultiplier ?? $0.rateMultiplier
            )
        }
    }

    private static func buildPriceQuotes(
        pricing: PricingResponseDTO,
        userGroups: [UserGroup],
        pricingGroups: [PricingGroupInfo]
    ) -> [String: ModelPriceQuote] {
        let userGroupMap = Dictionary(uniqueKeysWithValues: userGroups.map { ($0.id, $0) })
        let pricingGroupMap = Dictionary(uniqueKeysWithValues: pricingGroups.map { ($0.id, $0) })
        let userGroupIds = Set(userGroups.map(\.id))
        var quotes: [String: ModelPriceQuote] = [:]

        for model in pricing.models ?? [] {
            let name = model.name ?? ""
            guard !name.isEmpty else { continue }
            let billingMode = model.billingMode ?? "token"
            let baseContainer = model.basePrices
            let baseToken = baseContainer?.tokenPrices?.base?.toQuote()
            let baseLongThreshold = baseContainer?.tokenPrices?.longContext?.thresholdTokens
            let baseLong = baseContainer?.tokenPrices?.longContext?.prices?.toQuote()
            let baseCall = baseContainer?.callPrices?.unitPrice
            let baseCallDescription = baseContainer?.callPrices?.callDescription

            var eligible: [GroupPriceOption] = []
            for groupPrice in model.groupPrices ?? [] {
                guard userGroupIds.contains(groupPrice.groupId) else { continue }
                let userGroup = userGroupMap[groupPrice.groupId]
                let pricingGroup = pricingGroupMap[groupPrice.groupId]
                let groupName = userGroup?.name ?? pricingGroup?.name ?? "分组 \(groupPrice.groupId)"
                let rate = groupPrice.effectiveRate ?? userGroup?.rateMultiplier ?? pricingGroup?.effectiveRate
                let container = groupPrice.actualPrices
                eligible.append(GroupPriceOption(
                    groupId: groupPrice.groupId,
                    groupName: groupName,
                    effectiveRate: rate,
                    token: container?.tokenPrices?.base?.toQuote(),
                    longContextThreshold: container?.tokenPrices?.longContext?.thresholdTokens,
                    longContext: container?.tokenPrices?.longContext?.prices?.toQuote(),
                    callUnitPrice: container?.callPrices?.unitPrice,
                    callDescription: container?.callPrices?.callDescription
                ))
            }
            eligible.sort { lhs, rhs in
                let l = lhs.effectiveRate ?? Double.greatestFiniteMagnitude
                let r = rhs.effectiveRate ?? Double.greatestFiniteMagnitude
                if l != r { return l < r }
                return lhs.groupId < rhs.groupId
            }
            let primary = eligible.first

            let quote = ModelPriceQuote(
                model: name,
                platform: model.platform ?? "",
                billingMode: billingMode,
                currency: model.currency ?? "USD",
                note: model.note ?? "",
                isBasePrice: primary == nil,
                groupId: primary?.groupId,
                groupName: primary?.groupName,
                effectiveRate: primary?.effectiveRate,
                token: primary?.token ?? (billingMode == "token" ? baseToken : nil),
                longContextThreshold: primary?.longContextThreshold ?? (billingMode == "token" ? baseLongThreshold : nil),
                longContext: primary?.longContext ?? (billingMode == "token" ? baseLong : nil),
                callUnitPrice: primary?.callUnitPrice ?? (billingMode == "token" ? nil : baseCall),
                callDescription: primary?.callDescription ?? (billingMode == "token" ? nil : baseCallDescription),
                baseToken: baseToken,
                baseLongContextThreshold: baseLongThreshold,
                baseLongContext: baseLong,
                baseCallUnitPrice: baseCall,
                baseCallDescription: baseCallDescription,
                alternateGroups: Array(eligible.dropFirst()),
                officialToken: nil,
                officialCurrency: nil
            )
            quotes[name] = quote
        }
        return quotes
    }

    // MARK: - 分组模型报价（新版 Sub2API）

    private struct ModelBasePricing {
        var token: TokenPriceQuote?
        var longContextThreshold: Int?
        var longContext: TokenPriceQuote?
        var callUnitPrice: Double?
        var callDescription: String?
        var officialToken: TokenPriceQuote?
        var officialCurrency: String?
    }

    private static func buildPriceQuotes(
        groupPricing: [GroupPricingBundle],
        userGroups: [UserGroup],
        pricingGroups: [PricingGroupInfo]
    ) -> [String: ModelPriceQuote] {
        let userGroupMap = Dictionary(uniqueKeysWithValues: userGroups.map { ($0.id, $0) })
        let pricingGroupMap = Dictionary(uniqueKeysWithValues: pricingGroups.map { ($0.id, $0) })
        let userGroupIds = Set(userGroups.map(\.id))

        var optionsByModel: [String: [GroupPriceOption]] = [:]
        var baseByModel: [String: ModelBasePricing] = [:]
        var metaByModel: [String: (platform: String, billingMode: String, note: String)] = [:]

        for bundle in groupPricing {
            let response = bundle.response
            let group = response.group
            let groupId = group?.id ?? bundle.groupId
            let available = pricingGroupMap[groupId]
            let userGroup = userGroupMap[groupId]
            let rawGroupName = group?.name ?? available?.name ?? userGroup?.name ?? "分组 \(groupId)"
            let groupName = rawGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
            // 与站点前端一致：优先分组响应里的个人生效倍率，其次 /groups/rates 或可用分组的费率；
            // 分组响应自带的 rate_multiplier 可能是公开基准倍率，放在后面兜底。
            let baseRate = group?.effectiveRateMultiplier ?? available?.effectiveRate
                ?? userGroup?.rateMultiplier ?? group?.rateMultiplier

            for model in response.models ?? [] {
                let name = (model.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                let rawBilling = (model.billingMode ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                let lowerName = name.lowercased()
                let isToken = rawBilling.isEmpty || rawBilling == "token"
                let looksVideo = rawBilling == "video" || isVideoModelName(lowerName)
                let looksImage = rawBilling == "image" || isImageModelName(lowerName)
                let nominalRate: Double? = {
                    if isToken { return baseRate }
                    if looksVideo, group?.videoRateIndependent == true {
                        return group?.videoRateMultiplier ?? baseRate
                    }
                    if looksImage, group?.imageRateIndependent == true {
                        return group?.imageRateMultiplier ?? baseRate
                    }
                    return baseRate
                }()

                // 没有倍率时照原价展示，不能把换算用的 1 当作站点声明的倍率。
                let rate = nominalRate ?? 1
                let platform = model.platform ?? group?.platform ?? available?.platform ?? ""
                let billingMode: String = {
                    if !rawBilling.isEmpty { return rawBilling }
                    return model.hasCallPrice ? "per_call" : "token"
                }()

                var base = baseByModel[name] ?? ModelBasePricing()

                if isToken {
                    let resolved = model.resolvedTokenPricing()
                    let actualToken = scaleTokenQuote(resolved.token, by: rate)
                    let actualLong = scaleTokenQuote(resolved.long, by: rate)
                    if actualToken != nil || actualLong != nil {
                        optionsByModel[name, default: []].append(GroupPriceOption(
                            groupId: groupId,
                            groupName: groupName,
                            effectiveRate: nominalRate,
                            token: actualToken,
                            longContextThreshold: resolved.threshold,
                            longContext: actualLong,
                            callUnitPrice: nil,
                            callDescription: nil
                        ))
                    }
                    mergeBase(
                        into: &base,
                        token: resolved.token,
                        threshold: resolved.threshold,
                        longContext: resolved.long,
                        call: nil,
                        callDescription: nil
                    )
                } else {
                    // 图片分档价（1K/2K/4K）优先取分组字段，缺失时回退模型自身的按次价。
                    let fallbackCall = model.resolvedCallUnitPrice()
                    let imageTiers: [(label: String, price: Double)] = looksImage
                        ? (group?.imagePriceTiers(fallback: fallbackCall) ?? [])
                        : []
                    let rawCall: Double?
                    let descriptionForRate: (Double) -> String?
                    if !imageTiers.isEmpty {
                        rawCall = imageTiers.first?.price ?? fallbackCall
                        descriptionForRate = { r in
                            let parts = imageTiers.map { tier in
                                "\(tier.label) \(MoneyFormat.price(tier.price * r, currency: "CNY"))"
                            }
                            return parts.joined(separator: " · ") + " / 次"
                        }
                    } else {
                        rawCall = fallbackCall
                        descriptionForRate = { r in model.callDescription(rate: r) }
                    }
                    let actualCall = rawCall.map { $0 * rate }
                    if actualCall != nil {
                        optionsByModel[name, default: []].append(GroupPriceOption(
                            groupId: groupId,
                            groupName: groupName,
                            effectiveRate: nominalRate,
                            token: nil,
                            longContextThreshold: nil,
                            longContext: nil,
                            callUnitPrice: actualCall,
                            callDescription: descriptionForRate(rate)
                        ))
                    }
                    mergeBase(
                        into: &base,
                        token: nil,
                        threshold: nil,
                        longContext: nil,
                        call: rawCall,
                        callDescription: descriptionForRate(1)
                    )
                }

                if base.officialToken == nil, let official = model.resolvedOfficialToken() {
                    base.officialToken = official
                    base.officialCurrency = "USD"
                }
                baseByModel[name] = base

                if metaByModel[name] == nil {
                    metaByModel[name] = (platform, billingMode, model.note ?? "")
                }
            }
        }

        var quotes: [String: ModelPriceQuote] = [:]
        let modelNames = Set(metaByModel.keys).union(baseByModel.keys).union(optionsByModel.keys)
        for name in modelNames {
            let meta = metaByModel[name] ?? ("", "token", "")
            var eligible = (optionsByModel[name] ?? []).filter { userGroupIds.contains($0.groupId) }
            eligible.sort { lhs, rhs in
                let l = lhs.effectiveRate ?? Double.greatestFiniteMagnitude
                let r = rhs.effectiveRate ?? Double.greatestFiniteMagnitude
                if l != r { return l < r }
                return lhs.groupId < rhs.groupId
            }
            let primary = eligible.first
            let base = baseByModel[name] ?? ModelBasePricing()
            let prefersToken = meta.billingMode.isEmpty || meta.billingMode == "token"
            let fallbackToken = prefersToken ? base.token : nil

            let quote = ModelPriceQuote(
                model: name,
                platform: meta.platform,
                billingMode: meta.billingMode,
                currency: "CNY",
                note: meta.note,
                isBasePrice: primary == nil,
                groupId: primary?.groupId,
                groupName: primary?.groupName,
                effectiveRate: primary?.effectiveRate,
                token: primary?.token ?? fallbackToken,
                longContextThreshold: primary?.longContextThreshold ?? (fallbackToken != nil ? base.longContextThreshold : nil),
                longContext: primary?.longContext ?? (fallbackToken != nil ? base.longContext : nil),
                callUnitPrice: primary?.callUnitPrice ?? (fallbackToken == nil ? base.callUnitPrice : nil),
                callDescription: primary?.callDescription ?? (fallbackToken == nil ? base.callDescription : nil),
                baseToken: base.token,
                baseLongContextThreshold: base.longContextThreshold,
                baseLongContext: base.longContext,
                baseCallUnitPrice: base.callUnitPrice,
                baseCallDescription: base.callDescription,
                alternateGroups: Array(eligible.dropFirst()),
                officialToken: base.officialToken,
                officialCurrency: base.officialCurrency
            )
            quotes[name] = quote
        }
        return quotes
    }

    private static func mergeBase(
        into base: inout ModelBasePricing,
        token: TokenPriceQuote?,
        threshold: Int?,
        longContext: TokenPriceQuote?,
        call: Double?,
        callDescription: String?
    ) {
        base.token = mergeTokenQuote(base.token, with: token)
        if base.longContextThreshold == nil, let threshold { base.longContextThreshold = threshold }
        base.longContext = mergeTokenQuote(base.longContext, with: longContext)
        if base.callUnitPrice == nil, let call {
            base.callUnitPrice = call
            base.callDescription = callDescription
        }
    }

    /// 合并不同分组返回的基准价：保留已有值，仅补齐缺失字段，避免先遍历到的精简分组覆盖完整报价。
    private static func mergeTokenQuote(_ current: TokenPriceQuote?, with incoming: TokenPriceQuote?) -> TokenPriceQuote? {
        guard let incoming, !incoming.isEmpty else { return current }
        guard var result = current, !result.isEmpty else { return incoming }
        if result.input == nil { result.input = incoming.input }
        if result.output == nil { result.output = incoming.output }
        if result.cacheRead == nil { result.cacheRead = incoming.cacheRead }
        if result.cacheWrite == nil { result.cacheWrite = incoming.cacheWrite }
        if result.cacheWrite1h == nil { result.cacheWrite1h = incoming.cacheWrite1h }
        return result
    }

    private static func scaleTokenQuote(_ quote: TokenPriceQuote?, by rate: Double) -> TokenPriceQuote? {
        guard let quote, !quote.isEmpty else { return nil }
        let scaled = TokenPriceQuote(
            input: quote.input.map { $0 * rate },
            output: quote.output.map { $0 * rate },
            cacheRead: quote.cacheRead.map { $0 * rate },
            cacheWrite: quote.cacheWrite.map { $0 * rate },
            cacheWrite1h: quote.cacheWrite1h.map { $0 * rate }
        )
        return scaled.isEmpty ? nil : scaled
    }

    private static func isImageModelName(_ lower: String) -> Bool {
        ["image", "dall-e", "imagen", "flux", "seedream", "midjourney", "mj_", "cogview", "nano-banana"]
            .contains { lower.contains($0) }
    }

    private static func isVideoModelName(_ lower: String) -> Bool {
        if ["-line", "-sec", "-job", "-official"].contains(where: { lower.contains($0) }) {
            return true
        }
        return ["video", "sora", "veo", "seedance", "kling", "runway", "hailuo"]
            .contains { lower.contains($0) }
    }

    private static func buildTrend(trendDTO: TrendResponseDTO?, now: Date, timeZone: TimeZone) -> [DailySpend] {
        let calendar = calendar(timeZone)
        let today = calendar.startOfDay(for: now)
        var byDay: [String: TrendPointDTO] = [:]
        for point in trendDTO?.trend ?? [] {
            if let raw = point.date {
                byDay[String(raw.prefix(10))] = point
            }
        }
        var result: [DailySpend] = []
        for offset in stride(from: 13, through: 0, by: -1) {
            guard let date = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
            let key = dayString(date, timeZone: timeZone)
            let point = byDay[key]
            result.append(DailySpend(
                date: calendar.startOfDay(for: date),
                standardCost: point?.cost ?? 0,
                actualCost: point?.actualCost ?? 0,
                requests: point?.requests ?? 0,
                totalTokens: point?.totalTokens ?? 0
            ))
        }
        return result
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
}

// MARK: - DTOs

private struct SessionDTO: Decodable {
    let accessToken: String?
    let refreshToken: String?
    let expiresIn: Int?
    let tokenType: String?
}

private struct ProfileDTO: Decodable {
    let id: Int?
    let email: String?
    let username: String?
    let role: String?
    let balance: Double?
    let frozenBalance: Double?
    let totalRecharged: Double?
    let createdAt: String?

    func toDomain() -> AccountProfile {
        AccountProfile(
            accountLabel: Sub2APIProvider.maskAccount(email: email, username: username),
            balance: balance ?? 0,
            frozenBalance: frozenBalance ?? 0,
            totalRecharged: totalRecharged ?? 0,
            createdAt: Sub2APIProvider.parseServerDate(createdAt)
        )
    }
}

private struct DashboardStatsDTO: Decodable {
    let totalRequests: Int?
    let totalInputTokens: Int64?
    let totalOutputTokens: Int64?
    let totalCacheCreationTokens: Int64?
    let totalCacheReadTokens: Int64?
    let totalTokens: Int64?
    let totalCost: Double?
    let totalActualCost: Double?
    let todayRequests: Int?
    let todayInputTokens: Int64?
    let todayOutputTokens: Int64?
    let todayTokens: Int64?
    let todayCost: Double?
    let todayActualCost: Double?

    func toDomain() -> UsageStats {
        UsageStats(
            totalRequests: totalRequests ?? 0,
            totalInputTokens: totalInputTokens ?? 0,
            totalOutputTokens: totalOutputTokens ?? 0,
            totalCacheCreationTokens: totalCacheCreationTokens ?? 0,
            totalCacheReadTokens: totalCacheReadTokens ?? 0,
            totalTokens: totalTokens ?? 0,
            totalCost: totalCost ?? 0,
            totalActualCost: totalActualCost ?? 0,
            todayRequests: todayRequests ?? 0,
            todayInputTokens: todayInputTokens ?? 0,
            todayOutputTokens: todayOutputTokens ?? 0,
            todayTokens: todayTokens ?? 0,
            todayCost: todayCost ?? 0,
            todayActualCost: todayActualCost ?? 0,
            hasTodayActualCost: todayActualCost != nil
        )
    }
}

private struct StatsDTO: Decodable {
    let totalRequests: Int?
    let totalInputTokens: Int64?
    let totalOutputTokens: Int64?
    let totalCacheCreationTokens: Int64?
    let totalCacheReadTokens: Int64?
    let totalTokens: Int64?
    let totalCost: Double?
    let totalActualCost: Double?

    func toPeriod() -> PeriodStats {
        PeriodStats(
            requests: totalRequests ?? 0,
            inputTokens: totalInputTokens ?? 0,
            outputTokens: totalOutputTokens ?? 0,
            cacheCreationTokens: totalCacheCreationTokens ?? 0,
            cacheReadTokens: totalCacheReadTokens ?? 0,
            totalTokens: totalTokens ?? 0,
            standardCost: totalCost ?? 0,
            actualCost: totalActualCost ?? 0,
            hasActualCost: totalActualCost != nil,
            hasCacheRead: totalCacheReadTokens != nil
        )
    }
}

private struct ModelsResponseDTO: Decodable {
    let models: [ModelUsageDTO]?
    let startDate: String?
    let endDate: String?
}

private struct ModelUsageDTO: Decodable {
    let model: String?
    let requests: Int?
    let inputTokens: Int64?
    let outputTokens: Int64?
    let cacheCreationTokens: Int64?
    let cacheReadTokens: Int64?
    let totalTokens: Int64?
    let cost: Double?
    let totalCost: Double?
    let actualCost: Double?

    func toDomain() -> ModelUsage {
        ModelUsage(
            model: model ?? "未知模型",
            requests: requests ?? 0,
            inputTokens: inputTokens ?? 0,
            outputTokens: outputTokens ?? 0,
            cacheCreationTokens: cacheCreationTokens ?? 0,
            cacheReadTokens: cacheReadTokens ?? 0,
            totalTokens: totalTokens ?? 0,
            // 旧版返回 cost，新版返回 total_cost；两者都缺失时才按 0 处理。
            standardCost: cost ?? totalCost ?? 0,
            actualCost: actualCost ?? 0,
            hasActualCost: actualCost != nil,
            hasCacheRead: cacheReadTokens != nil
        )
    }
}

private struct TrendResponseDTO: Decodable {
    let trend: [TrendPointDTO]?
    let startDate: String?
    let endDate: String?
    let granularity: String?
}

private struct TrendPointDTO: Decodable {
    let date: String?
    let requests: Int?
    let totalTokens: Int64?
    let cost: Double?
    let actualCost: Double?
}

private struct APIKeyDTO: Decodable {
    // `key` 仅在抓取期间短暂解码，用于写入本机凭证库与生成脱敏摘要；不进入快照缓存。
    let id: Int?
    let name: String?
    let key: String?
    let status: String?
    let groupId: Int?
    let group: APIKeyGroupDTO?
}

private struct APIKeyGroupDTO: Decodable {
    let id: Int?
    let name: String?
    let platform: String?
    let rateMultiplier: Double?
}

private struct PagedKeysDTO: Decodable {
    let items: [APIKeyDTO]?
    let total: Int?
    let page: Int?
    let pageSize: Int?
    let pages: Int?
}

private struct PagedOrdersDTO: Decodable {
    let items: [OrderDTO]?
    let total: Int?
    let page: Int?
    let pageSize: Int?
    let pages: Int?
}

private struct OrderDTO: Decodable {
    let id: Int?
    let amount: Double?
    let payAmount: Double?
    let feeRate: Double?
    let bonusAmount: Double?
    let currency: String?
    let paymentType: String?
    let outTradeNo: String?
    let status: String?
    let orderType: String?
    let createdAt: String?
    let expiresAt: String?
    let paidAt: String?
    let completedAt: String?
    let refundAmount: Double?

    func toDomain() -> RechargeOrder {
        let created = Sub2APIProvider.parseServerDate(createdAt) ?? Date(timeIntervalSince1970: 0)
        return RechargeOrder(
            id: id ?? 0,
            amount: amount ?? 0,
            payAmount: payAmount ?? 0,
            bonusAmount: bonusAmount ?? 0,
            currency: currency ?? "CNY",
            paymentType: paymentType ?? "",
            outTradeNo: outTradeNo ?? "—",
            status: status ?? "",
            createdAt: created,
            completedAt: Sub2APIProvider.parseServerDate(completedAt) ?? Sub2APIProvider.parseServerDate(paidAt),
            refundAmount: refundAmount ?? 0
        )
    }
}

private struct AvailableGroupDTO: Decodable {
    let id: Int
    let name: String?
    let description: String?
    let platform: String?
    let rateMultiplier: Double?
    let effectiveRateMultiplier: Double?
    let subscriptionType: String?
    let peakRateEnabled: Bool?
    let peakRateMultiplier: Double?
}

private struct PricingResponseDTO: Decodable {
    let description: String?
    let catalogUpdatedAt: String?
    let groups: [PricingGroupDTO]?
    let models: [PricingModelDTO]?
}

private struct PricingGroupDTO: Decodable {
    let id: Int
    let name: String?
    let platform: String?
    let effectiveRate: Double?
}

private struct PricingModelDTO: Decodable {
    let name: String?
    let platform: String?
    let billingMode: String?
    let currency: String?
    let note: String?
    let basePrices: PriceContainerDTO?
    let groupPrices: [GroupPriceDTO]?
}

private struct GroupPriceDTO: Decodable {
    let groupId: Int
    let effectiveRate: Double?
    let actualPrices: PriceContainerDTO?
}

private struct PriceContainerDTO: Decodable {
    let tokenPrices: TokenPricesDTO?
    let callPrices: CallPricesDTO?
}

private struct TokenPricesDTO: Decodable {
    let base: TokenPriceDTO?
    let longContext: LongContextPricesDTO?
}

private struct LongContextPricesDTO: Decodable {
    let thresholdTokens: Int?
    let prices: TokenPriceDTO?
}

private struct TokenPriceDTO: Decodable {
    let inputPrice: Double?
    let outputPrice: Double?
    let cacheInputPrice: Double?
    let cacheReadPrice: Double?
    let cacheCreatePrice: Double?
    let cacheCreatePrice1h: Double?

    func toQuote() -> TokenPriceQuote? {
        let quote = TokenPriceQuote(
            input: inputPrice,
            output: outputPrice,
            cacheRead: cacheInputPrice ?? cacheReadPrice,
            cacheWrite: cacheCreatePrice,
            cacheWrite1h: cacheCreatePrice1h
        )
        return quote.isEmpty ? nil : quote
    }
}

private struct CallPricesDTO: Decodable {
    let unitPrice: Double?
    let callDescription: String?
}

private struct GroupPricingBundle {
    let groupId: Int
    let response: GroupModelPricingResponseDTO
}

private struct GroupModelPricingResponseDTO: Decodable {
    let group: GroupModelPricingGroupDTO?
    let models: [GroupModelPricingModelDTO]?
}

private struct GroupModelPricingGroupDTO: Decodable {
    let id: Int?
    let name: String?
    let platform: String?
    let rateMultiplier: Double?
    let effectiveRateMultiplier: Double?
    let imageRateIndependent: Bool?
    let imageRateMultiplier: Double?
    let videoRateIndependent: Bool?
    let videoRateMultiplier: Double?
    let imagePrice1k: Double?
    let imagePrice2k: Double?
    let imagePrice4k: Double?

    /// 图片按分辨率分档价（1K/2K/4K），缺失档位用模型单次价补齐。
    func imagePriceTiers(fallback: Double?) -> [(label: String, price: Double)] {
        let candidates: [(String, Double?)] = [
            ("1K", imagePrice1k),
            ("2K", imagePrice2k),
            ("4K", imagePrice4k)
        ]
        return candidates.compactMap { label, value in
            guard let price = value ?? fallback, price > 0 else { return nil }
            return (label, price)
        }
    }
}

private struct GroupOfficialPricingDTO: Decodable {
    let inputPrice: Double?
    let outputPrice: Double?
    let cacheWritePrice: Double?
    let cacheReadPrice: Double?
    let cacheWrite1hPrice: Double?
    let cacheWrite12hPrice: Double?
    let intervals: [GroupModelPricingIntervalDTO]?

    func tokenQuote() -> TokenPriceQuote? {
        let quote = TokenPriceQuote(
            input: GroupModelPricingModelDTO.perMillion(inputPrice),
            output: GroupModelPricingModelDTO.perMillion(outputPrice),
            cacheRead: GroupModelPricingModelDTO.perMillion(cacheReadPrice),
            cacheWrite: GroupModelPricingModelDTO.perMillion(cacheWritePrice),
            cacheWrite1h: GroupModelPricingModelDTO.perMillion(cacheWrite1hPrice)
        )
        return quote.isEmpty ? nil : quote
    }
}

private struct GroupModelPricingIntervalDTO: Decodable {
    let minTokens: Int?
    let maxTokens: Int?
    let tierLabel: String?
    let inputPrice: Double?
    let outputPrice: Double?
    let cacheWritePrice: Double?
    let cacheReadPrice: Double?
    let cacheWrite1hPrice: Double?
    let cacheWrite12hPrice: Double?
    let perRequestPrice: Double?

    func tokenQuote() -> TokenPriceQuote? {
        let quote = TokenPriceQuote(
            input: GroupModelPricingModelDTO.perMillion(inputPrice),
            output: GroupModelPricingModelDTO.perMillion(outputPrice),
            cacheRead: GroupModelPricingModelDTO.perMillion(cacheReadPrice),
            cacheWrite: GroupModelPricingModelDTO.perMillion(cacheWritePrice),
            cacheWrite1h: GroupModelPricingModelDTO.perMillion(cacheWrite1hPrice)
        )
        return quote.isEmpty ? nil : quote
    }
}

private struct GroupModelPricingModelDTO: Decodable {
    let name: String?
    let platform: String?
    let billingMode: String?
    let inputPrice: Double?
    let outputPrice: Double?
    let cacheWritePrice: Double?
    let cacheReadPrice: Double?
    let cacheWrite1hPrice: Double?
    let cacheWrite12hPrice: Double?
    let hasIntervals: Bool?
    let intervals: [GroupModelPricingIntervalDTO]?
    let perRequestPrice: Double?
    let imageInputPrice: Double?
    let imageOutputPrice: Double?
    let officialPricing: GroupOfficialPricingDTO?
    let note: String?

    static func perMillion(_ perToken: Double?) -> Double? {
        perToken.map { $0 * 1_000_000 }
    }

    var hasCallPrice: Bool { resolvedCallUnitPrice() != nil }

    func resolvedCallUnitPrice() -> Double? {
        if let value = perRequestPrice, value > 0 { return value }
        if let value = imageOutputPrice, value > 0 { return value }
        if let intervalPrice = intervals?.compactMap({ $0.perRequestPrice }).first(where: { $0 > 0 }) {
            return intervalPrice
        }
        return nil
    }

    func callDescription(rate: Double) -> String? {
        if let intervals, !intervals.isEmpty {
            let parts = intervals.compactMap { interval -> String? in
                guard let price = interval.perRequestPrice, price > 0 else { return nil }
                let label = (interval.tierLabel ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let shown = MoneyFormat.price(price * rate, currency: "CNY")
                return label.isEmpty ? shown : "\(label) \(shown)"
            }
            if !parts.isEmpty { return parts.joined(separator: " · ") + " / 次" }
        }
        return nil
    }

    func resolvedTokenPricing() -> (token: TokenPriceQuote?, threshold: Int?, long: TokenPriceQuote?) {
        if hasIntervals != false, let intervals, !intervals.isEmpty {
            let base = intervals[0].tokenQuote()
            let longInterval = intervals.dropFirst().first(where: { ($0.minTokens ?? 0) > 0 })
                ?? intervals.dropFirst().first
            let long = longInterval?.tokenQuote()
            return (base, longInterval?.minTokens, long)
        }
        return (tokenQuote(), nil, nil)
    }

    func tokenQuote() -> TokenPriceQuote? {
        let quote = TokenPriceQuote(
            input: Self.perMillion(inputPrice),
            output: Self.perMillion(outputPrice),
            cacheRead: Self.perMillion(cacheReadPrice),
            cacheWrite: Self.perMillion(cacheWritePrice),
            cacheWrite1h: Self.perMillion(cacheWrite1hPrice)
        )
        return quote.isEmpty ? nil : quote
    }

    func resolvedOfficialToken() -> TokenPriceQuote? {
        guard let official = officialPricing else { return nil }
        if let quote = official.tokenQuote() { return quote }
        if let intervals = official.intervals, !intervals.isEmpty,
           let quote = intervals.first?.tokenQuote() {
            return quote
        }
        return nil
    }
}

private struct GatewayUsageDTO: Decodable {
    let mode: String?
    let isValid: Bool?
    let planName: String?
    let remaining: Double?
    let balance: Double?
    let unit: String?
    let usage: GatewayUsageDataDTO?
}

private struct GatewayUsageDataDTO: Decodable {
    let today: GatewayUsageBlockDTO?
    let total: GatewayUsageBlockDTO?
}

private struct GatewayUsageBlockDTO: Decodable {
    let requests: Int?
    let inputTokens: Int64?
    let outputTokens: Int64?
    let cacheCreationTokens: Int64?
    let cacheReadTokens: Int64?
    let totalTokens: Int64?
    let cost: Double?
    let actualCost: Double?
}
