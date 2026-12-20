import Foundation

/// 站点能力探测：在不接触用户 Key / 令牌的前提下，用公开配置接口与各业务接口的 HTTP 状态码识别站点架构与可用能力。
///
/// 判定规则：
/// - `GET /api/v1/settings/public` 返回包含站点配置字段的 200 JSON → Sub2API 家族；
/// - 业务接口返回 2xx / 400 / 401 / 403 / 405 / 429 → 接口存在（需要登录或参数）；
/// - 返回 404 / 410 / 501 → 接口缺失，由适配器走降级路径；
/// - `/pricing/models` 存在 → 经典版；缺失但有分组/用量接口 → 新版（分组倍率接口）。
enum SiteCapabilityProbe {
    static let timeout: TimeInterval = 8

    private struct HTTPProbeResponse {
        let status: Int
        let data: Data

        var text: String { String(data: data, encoding: .utf8) ?? "" }
        var isSuccess: Bool { (200..<300).contains(status) }

        /// 只要不是明确的“接口不存在”，都视为接口存在。401/403 说明需要登录，接口本身是存在的。
        var endpointExists: Bool {
            if isSuccess { return true }
            if status == 404 || status == 410 || status == 501 { return false }
            // 400/401/403/405/406/415/422/429 等都说明路由存在；5xx 视为暂时异常，不标记为可用。
            return (400..<500).contains(status)
        }
    }

    private struct SettingsInfo {
        var isSub2API = false
        var siteName: String?
        var version: String?
        var loginPath: String?
    }

    /// New API 家族 `GET /api/status` 返回的公开站点信息。
    private struct NewAPIStatusInfo {
        var systemName: String?
        var version: String?
        var quotaDisplayType: String?
        var logMaxRangeDays: Int?
        var enableDataExport: Bool?
        /// 根据 `/api/status` 字段指纹给出的架构线索；nil 表示需要在探测阶段进一步区分。
        var architectureHint: SiteArchitecture?
    }

    // MARK: - Public entry

    static func probe(baseURL: String, timeout: TimeInterval = SiteCapabilityProbe.timeout) async -> SiteProbeReport {
        let started = Date()
        guard let base = normalizeBaseURL(baseURL) else {
            return SiteProbeReport.unreachable("站点地址无效，请填写完整的 https:// 地址")
        }
        let session = makeSession(timeout: timeout)

        // 并行获取公共配置、首页标题与 New API 状态接口，用于识别站点架构与展示站点名称。
        async let settingsTask = get(session, url: base + "/api/v1/settings/public")
        async let homeTask = get(session, url: base)
        async let statusTask = get(session, url: base + "/api/status")
        let settingsResponse = await settingsTask
        let homeResponse = await homeTask
        let statusResponse = await statusTask

        let reachable = settingsResponse != nil || homeResponse != nil || (statusResponse != nil && statusResponse?.status != 404)
        guard reachable else {
            return SiteProbeReport.unreachable("无法连接站点，请检查地址、网络或 HTTPS 证书是否有效")
        }

        let settings = parseSettings(settingsResponse)
        let homeTitle = homeResponse.flatMap { extractTitle(from: $0.text) }
        var detectedAsSub2API = settings.isSub2API
        var settingsUnavailable = false

        if !detectedAsSub2API {
            // 少数站点可能关闭或改写了公共配置接口，再用账户资料接口的响应特征兜底识别。
            let profileResponse = await get(session, url: base + "/api/v1/user/profile")
            if let profileResponse, looksLikeSub2APIProfile(profileResponse) {
                detectedAsSub2API = true
                settingsUnavailable = true
            }
        } else if settingsResponse == nil {
            settingsUnavailable = true
        }

        // 非 Sub2API 时尝试识别 New API 家族（New API / Veloera / One API / One Hub / Done Hub）。
        if !detectedAsSub2API, let status = parseNewAPIStatus(statusResponse) {
            let architecture = await resolveNewAPIFamilyArchitecture(session: session, baseURL: base, status: status)
            return await probeNewAPI(
                session: session,
                baseURL: base,
                status: status,
                architecture: architecture,
                homeTitle: homeTitle,
                started: started
            )
        }

        guard detectedAsSub2API else {
            var unknownWarnings = ["公共配置接口 /api/v1/settings/public、/api/status 与账户资料接口的响应均不符合 Sub2API / New API / One API 系特征。"]
            if homeTitle == nil && settings.siteName == nil {
                unknownWarnings.append("未能读取站点标题，请确认地址指向中转站首页而不是子页面。")
            }
            let capabilities = SiteCapabilities(
                architecture: .unknown,
                siteTitle: settings.siteName ?? homeTitle,
                version: settings.version,
                loginPath: "/login",
                apiPrefix: "/api/v1",
                supported: [],
                warnings: unknownWarnings,
                probedAt: Date(),
                latencyMs: elapsedMs(since: started)
            )
            return SiteProbeReport(
                capabilities: capabilities,
                providerType: nil,
                reachable: true,
                isRecognized: false,
                message: "未识别为已支持的 Sub2API / New API / One API 系站点；当前版本支持 Sub2API 家族、New API、Veloera 与 One API 系（One API / One Hub / Done Hub）。"
            )
        }

        // 已知为 Sub2API 家族后，并行探测所有业务接口。
        let responses = await probeEndpoints(session: session, baseURL: base)
        var supported = Set<SiteCapabilityKey>()
        var warnings: [String] = []
        var failedPaths: [String] = []
        var timeoutPaths: [String] = []
        var serverErrorPaths: [String] = []

        for key in SiteCapabilityKey.allCases {
            guard let response = responses[key] else {
                timeoutPaths.append(key.path)
                continue
            }
            if response.endpointExists {
                supported.insert(key)
            } else if response.status >= 500 {
                serverErrorPaths.append("\(key.path)（HTTP \(response.status)）")
            } else {
                failedPaths.append(key.path)
            }
        }

        let architecture: SiteArchitecture
        if supported.contains(.pricingCatalog) {
            architecture = .sub2apiClassic
        } else {
            architecture = .sub2apiModern
        }

        if settingsUnavailable {
            warnings.append("公共配置接口 /api/v1/settings/public 不可用，已按接口响应特征识别为 Sub2API 兼容站点。")
        }
        appendWarnings(
            to: &warnings,
            supported: supported,
            architecture: architecture,
            failedPaths: failedPaths,
            timeoutPaths: timeoutPaths,
            serverErrorPaths: serverErrorPaths
        )

        let loginPath = sanitizeLoginPath(settings.loginPath) ?? "/login"
        let capabilities = SiteCapabilities(
            architecture: architecture,
            siteTitle: settings.siteName ?? homeTitle,
            version: settings.version,
            loginPath: loginPath,
            apiPrefix: "/api/v1",
            supported: supported,
            warnings: warnings,
            probedAt: Date(),
            latencyMs: elapsedMs(since: started)
        )
        return SiteProbeReport(
            capabilities: capabilities,
            providerType: architecture.providerType,
            reachable: true,
            isRecognized: architecture.isSupported,
            message: warnings.first
        )
    }

    // MARK: - New API probe

    /// 解析 `GET /api/status`：New API 家族（New API / Veloera / One API / One Hub / Done Hub）的公开状态接口，
    /// 返回 `{success, data:{system_name, version, quota_per_unit, ...}}`。
    private static func parseNewAPIStatus(_ response: HTTPProbeResponse?) -> NewAPIStatusInfo? {
        guard let response, response.isSuccess,
              let root = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else { return nil }
        if let success = root["success"] as? Bool, success == false { return nil }
        guard let payload = root["data"] as? [String: Any] else { return nil }
        // 至少命中一个 New API 家族特征字段，避免把任意带 data 的接口误判成 New API。
        let strongKeys: Set<String> = [
            "quota_per_unit", "quota_display_type", "log_max_range_days", "server_address",
            "display_in_currency", "usd_exchange_rate", "enable_data_export",
            "min_topup", "PaymentUSDRate", "max_log_query_days", "oidc_auth", "oidc"
        ]
        guard !Set(payload.keys).isDisjoint(with: strongKeys) || payload["system_name"] != nil else { return nil }

        var info = NewAPIStatusInfo()
        if let name = payload["system_name"] as? String {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { info.systemName = trimmed }
        }
        if let version = payload["version"] as? String {
            let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { info.version = trimmed }
        }
        info.quotaDisplayType = payload["quota_display_type"] as? String
        if let days = payload["log_max_range_days"] as? Int {
            info.logMaxRangeDays = days
        } else if let days = payload["log_max_range_days"] as? Double {
            info.logMaxRangeDays = Int(days)
        }
        if let flag = payload["enable_data_export"] as? Bool { info.enableDataExport = flag }
        info.architectureHint = classifyNewAPIFamilyArchitecture(payload)
        return info
    }

    /// 根据 `/api/status` 的字段组合区分同源面板：
    /// Veloera / Done Hub / One Hub / New API 各有独有的状态字段；没有命中时返回 nil，
    /// 由 `resolveNewAPIFamilyArchitecture` 再探测登录刷新路由与 `/api/available_model` 区分原版 One API 与旧版 New API。
    private static func classifyNewAPIFamilyArchitecture(_ payload: [String: Any]) -> SiteArchitecture? {
        let keys = Set(payload.keys)
        // Veloera：`min_topup`（充值最低金额）、`check_in_enabled`、`enable_online_topup`、`idcflare_oauth` 等。
        let veloeraKeys: Set<String> = [
            "min_topup", "check_in_enabled", "enable_online_topup", "log_chat_content_enabled",
            "idcflare_oauth", "idcflare_client_id", "aff_enabled"
        ]
        if !keys.isDisjoint(with: veloeraKeys) { return .veloera }
        // Done Hub：日志区间限制 `max_log_query_days`、额度提醒阈值、内置聊天、语言切换提示等。
        let doneHubKeys: Set<String> = [
            "max_log_query_days", "quota_remind_threshold", "builtin_chat_enabled",
            "language_switch_prompt_enabled", "invite_code_register", "user_agreement_enabled"
        ]
        if !keys.isDisjoint(with: doneHubKeys) { return .donehub }
        // One Hub：`PaymentUSDRate`、`UptimeDomain`、`EnableSafe`、`RechargeDiscount`、`chat_links` 等。
        let oneHubKeys: Set<String> = [
            "PaymentUSDRate", "UserInvoiceMonth", "UptimeDomain", "RechargeDiscount",
            "EnableSafe", "chat_links", "PaymentMinAmount"
        ]
        if !keys.isDisjoint(with: oneHubKeys) { return .onehub }
        // 新版 New API：`quota_display_type`、`usd_exchange_rate`、`register_enabled`、`discord_oauth` 等。
        let newAPIKeys: Set<String> = [
            "quota_display_type", "usd_exchange_rate", "custom_currency_symbol", "custom_currency_exchange_rate",
            "register_enabled", "password_login_enabled", "discord_oauth"
        ]
        if !keys.isDisjoint(with: newAPIKeys) { return .newapi }
        return nil
    }

    /// 字段指纹不足以区分时做两次轻量探测：`POST /api/user/auth/refresh` 只存在于 New API；
    /// `/api/available_model` 只存在于 One Hub / Done Hub；两者都不存在则归类为原版 One API。
    private static func resolveNewAPIFamilyArchitecture(
        session: URLSession,
        baseURL: String,
        status: NewAPIStatusInfo
    ) async -> SiteArchitecture {
        if let hint = status.architectureHint { return hint }
        if let refresh = await postEmptyJSON(session, url: baseURL + "/api/user/auth/refresh"),
           looksLikeJSONEndpoint(refresh) {
            return .newapi
        }
        if let models = await get(session, url: baseURL + "/api/available_model"),
           looksLikeJSONEndpoint(models) {
            return .onehub
        }
        return .oneapi
    }

    /// 判断响应是否像一个真实存在的 JSON 接口（排除前端路由 catch-all 返回的 200 HTML）。
    private static func looksLikeJSONEndpoint(_ response: HTTPProbeResponse) -> Bool {
        guard response.endpointExists else { return false }
        let trimmed = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("{") || trimmed.hasPrefix("[")
    }

    private static func probeNewAPI(
        session: URLSession,
        baseURL: String,
        status: NewAPIStatusInfo,
        architecture: SiteArchitecture,
        homeTitle: String?,
        started: Date
    ) async -> SiteProbeReport {
        let responses = await probeNewAPIEndpoints(session: session, baseURL: baseURL, architecture: architecture)
        var supported = Set<SiteCapabilityKey>()
        var warnings: [String] = []
        var failedPaths: [String] = []
        var seenFailedPaths = Set<String>()
        var timeoutPaths: [String] = []
        var serverErrorPaths: [String] = []

        for key in SiteCapabilityKey.allCases {
            let path = "/api" + key.path(for: architecture)
            guard let response = responses[key] else {
                if !timeoutPaths.contains(path) { timeoutPaths.append(path) }
                continue
            }
            if response.endpointExists {
                supported.insert(key)
            } else if response.status >= 500 {
                let entry = "\(path)（HTTP \(response.status)）"
                if !serverErrorPaths.contains(entry) { serverErrorPaths.append(entry) }
            } else if seenFailedPaths.insert(path).inserted {
                // 多个能力可能共用同一接口路径（如 /pricing），只提示一次。
                failedPaths.append(path)
            }
        }

        let usesDataSelf = architecture == .newapi || architecture == .veloera
        let isLegacyFamily = architecture == .oneapi || architecture == .onehub || architecture == .donehub

        if !supported.contains(.profile) {
            warnings.append("缺少账户资料接口（/api/user/self），无法读取余额，站点暂不可用。")
        }
        if !supported.contains(.usageStats) {
            if usesDataSelf {
                warnings.append("缺少用量统计接口（/api/data/self），用量与趋势将为空。")
            } else {
                warnings.append("缺少用量日志接口（/api/log/self），用量与趋势将为空。")
            }
        }
        if !supported.contains(.keys) {
            warnings.append("缺少 API Key 列表接口（/api/token/），无法自动发现 Key 与自动填入验真信息。")
        }
        if !supported.contains(.orders), !isLegacyFamily {
            warnings.append("缺少充值订单接口（/api/user/topup/self），历史充值记录将为空。")
        }
        if !supported.contains(.pricingCatalog) {
            switch architecture {
            case .newapi, .veloera:
                warnings.append("缺少模型标价接口（/api/pricing），模型报价与分组倍率表将不可用。")
            case .onehub, .donehub:
                warnings.append("缺少模型标价接口（/api/available_model），模型报价与分组倍率表将不可用。")
            default:
                break // 原版 One API 本身没有标价接口
            }
        }
        if !supported.contains(.groupRates) {
            switch architecture {
            case .newapi, .veloera:
                warnings.append("缺少用户分组倍率接口（/api/user/self/groups），分组倍率将回退到 /api/pricing 的 group_ratio。")
            case .onehub, .donehub:
                warnings.append("缺少分组倍率接口（/api/user_group_map），分组倍率将按 1 计算。")
            default:
                break // 原版 One API 没有分组倍率接口
            }
        }
        if architecture == .newapi {
            if status.enableDataExport == false {
                warnings.append("站点已关闭用量数据导出（enable_data_export = false），按小时汇总的用量数据可能为空。")
            }
            if let days = status.logMaxRangeDays, days > 0, days < 30 {
                let windows = Int((30.0 / Double(days)).rounded(.up))
                warnings.append("站点限制单次用量查询区间为 \(days) 天，近 30 天数据将自动分 \(windows) 个窗口拉取。")
            }
        }
        if !timeoutPaths.isEmpty {
            warnings.append("以下接口探测超时：\(timeoutPaths.joined(separator: "、"))。")
        }
        if !serverErrorPaths.isEmpty {
            warnings.append("以下接口返回服务端异常，已按不可用处理：\(serverErrorPaths.joined(separator: "、"))。")
        }
        if !failedPaths.isEmpty && warnings.isEmpty {
            warnings.append("部分接口不存在：\(failedPaths.joined(separator: "、"))。")
        }

        let capabilities = SiteCapabilities(
            architecture: architecture,
            siteTitle: status.systemName ?? homeTitle,
            version: status.version,
            loginPath: "/login",
            apiPrefix: "/api",
            supported: supported,
            warnings: warnings,
            probedAt: Date(),
            latencyMs: elapsedMs(since: started)
        )
        return SiteProbeReport(
            capabilities: capabilities,
            providerType: architecture.providerType,
            reachable: true,
            isRecognized: architecture.isSupported,
            message: warnings.first
        )
    }

    /// New API 家族下多个能力共用同一个接口路径（如 /data/self、/log/self），按去重后的路径探测后回填给各能力。
    private static func probeNewAPIEndpoints(
        session: URLSession,
        baseURL: String,
        architecture: SiteArchitecture
    ) async -> [SiteCapabilityKey: HTTPProbeResponse] {
        var uniquePaths: [String] = []
        for key in SiteCapabilityKey.allCases {
            let path = key.path(for: architecture)
            if !uniquePaths.contains(path) { uniquePaths.append(path) }
        }
        return await withTaskGroup(of: (String, HTTPProbeResponse?).self) { group in
            for path in uniquePaths {
                let url = baseURL + architecture.probePathPrefix + path
                group.addTask {
                    let response = await get(session, url: url)
                    return (path, response)
                }
            }
            var pathResponses: [String: HTTPProbeResponse] = [:]
            for await (path, response) in group {
                if let response { pathResponses[path] = response }
            }
            var result: [SiteCapabilityKey: HTTPProbeResponse] = [:]
            for key in SiteCapabilityKey.allCases {
                let path = key.path(for: architecture)
                if let response = pathResponses[path] {
                    result[key] = response
                }
            }
            return result
        }
    }

    // MARK: - Warnings

    private static func appendWarnings(
        to warnings: inout [String],
        supported: Set<SiteCapabilityKey>,
        architecture: SiteArchitecture,
        failedPaths: [String],
        timeoutPaths: [String],
        serverErrorPaths: [String]
    ) {
        if !supported.contains(.profile) {
            warnings.append("缺少账户资料接口（/user/profile），无法读取余额，站点暂不可用。")
        }
        if !supported.contains(.dashboard) {
            warnings.append("缺少总览统计接口（/usage/dashboard/stats），将用区间用量兜底。")
        }
        if !supported.contains(.usageStats) {
            warnings.append("缺少区间用量接口（/usage/stats），区间统计可能为 0。")
        }
        if !supported.contains(.usageModels) {
            warnings.append("缺少模型明细接口（/usage/dashboard/models），模型消费页将为空。")
        }
        if !supported.contains(.usageTrend) {
            warnings.append("缺少趋势接口（/usage/dashboard/trend），近 14 天趋势将为空。")
        }
        if !supported.contains(.keys) {
            warnings.append("缺少 API Key 列表接口（/keys），无法自动发现 Key 与自动填入验真信息。")
        }
        if !supported.contains(.orders) {
            warnings.append("缺少充值订单接口（/payment/orders/my），历史充值记录将为空。")
        }
        if architecture == .sub2apiModern {
            if !supported.contains(.groupModelPricing) {
                warnings.append("站点未提供模型标价表（/pricing/models）或分组模型报价接口，将按实际消耗计算每百万 Token 单价，基准价与分组价表不可用。")
            }
            if !supported.contains(.availableGroups) && !supported.contains(.groupRates) {
                warnings.append("分组倍率接口也不可用，标称倍率与分组名称可能缺失。")
            } else {
                if !supported.contains(.availableGroups) {
                    warnings.append("缺少可用分组接口（/groups/available），分组名称与标称倍率可能缺失。")
                }
                if !supported.contains(.groupRates) {
                    warnings.append("缺少用户分组倍率接口（/groups/rates），将回退到 Key 携带的倍率。")
                }
            }
        }
        if !timeoutPaths.isEmpty {
            warnings.append("以下接口探测超时：\(timeoutPaths.joined(separator: "、"))。")
        }
        if !serverErrorPaths.isEmpty {
            warnings.append("以下接口返回服务端异常，已按不可用处理：\(serverErrorPaths.joined(separator: "、"))。")
        }
        if failedPaths.isEmpty == false && warnings.isEmpty && !failedPaths.isEmpty {
            warnings.append("部分接口不存在：\(failedPaths.joined(separator: "、"))。")
        }
    }

    // MARK: - HTTP

    private static func makeSession(timeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = max(timeout * 2, 12)
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = [
            "Accept": "application/json, text/html;q=0.9, */*;q=0.5",
            "Accept-Language": "zh-CN,zh;q=0.9",
            "User-Agent": "RelaySentinel/1.2 (macOS)"
        ]
        return URLSession(configuration: configuration)
    }

    private static func get(_ session: URLSession, url: String?, timeout: TimeInterval? = nil) async -> HTTPProbeResponse? {
        guard let urlString = url, let target = URL(string: urlString) else { return nil }
        var request = URLRequest(url: target, timeoutInterval: timeout ?? SiteCapabilityProbe.timeout)
        request.httpMethod = "GET"
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            return HTTPProbeResponse(status: http.statusCode, data: data)
        } catch {
            return nil
        }
    }

    /// 发送一个空 JSON `POST` 请求，仅用于探测路由是否存在（例如 `/api/user/auth/refresh`）。
    private static func postEmptyJSON(_ session: URLSession, url: String?, timeout: TimeInterval? = nil) async -> HTTPProbeResponse? {
        guard let urlString = url, let target = URL(string: urlString) else { return nil }
        var request = URLRequest(url: target, timeoutInterval: timeout ?? SiteCapabilityProbe.timeout)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            return HTTPProbeResponse(status: http.statusCode, data: data)
        } catch {
            return nil
        }
    }

    private static func probeEndpoints(session: URLSession, baseURL: String) async -> [SiteCapabilityKey: HTTPProbeResponse] {
        await withTaskGroup(of: (SiteCapabilityKey, HTTPProbeResponse?).self) { group in
            for key in SiteCapabilityKey.allCases {
                let url = baseURL + "/api/v1" + key.path
                group.addTask {
                    let response = await get(session, url: url)
                    return (key, response)
                }
            }
            var result: [SiteCapabilityKey: HTTPProbeResponse] = [:]
            for await (key, response) in group {
                if let response { result[key] = response }
            }
            return result
        }
    }

    // MARK: - Parsing

    private static func parseSettings(_ response: HTTPProbeResponse?) -> SettingsInfo {
        var info = SettingsInfo()
        guard let response, response.isSuccess else { return info }
        guard let root = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else { return info }
        if let code = root["code"] as? Int, code != 0 { return info }
        guard let payload = root["data"] as? [String: Any] else { return info }

        let fingerprintKeys: Set<String> = [
            "site_name", "site_subtitle", "registration_enabled", "email_verify_enabled",
            "turnstile_enabled", "api_base_url", "server_timezone", "login_path", "custom_login_path"
        ]
        let keys = Set(payload.keys)
        guard !keys.isDisjoint(with: fingerprintKeys) else { return info }

        info.isSub2API = true
        if let title = payload["site_name"] as? String, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            info.siteName = title.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let version = payload["version"] as? String, !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            info.version = version.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let path = (payload["login_path"] as? String) ?? (payload["custom_login_path"] as? String),
           sanitizeLoginPath(path) != nil {
            info.loginPath = path
        }
        return info
    }

    private static func looksLikeSub2APIProfile(_ response: HTTPProbeResponse) -> Bool {
        let text = response.text
        if response.status == 401 {
            return text.contains("UNAUTHORIZED") || text.contains("Authorization header is required")
        }
        if response.isSuccess,
           let root = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
           let code = root["code"] as? Int, code == 0,
           root["data"] is [String: Any] {
            return true
        }
        return false
    }

    private static func sanitizeLoginPath(_ path: String?) -> String? {
        guard let raw = path?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        guard raw.hasPrefix("/"), !raw.hasPrefix("//") else { return nil }
        return raw
    }

    private static func extractTitle(from html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "<title[^>]*>(.*?)</title>", options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return nil
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        guard let match = regex.firstMatch(in: html, options: [], range: range),
              match.numberOfRanges > 1,
              let titleRange = Range(match.range(at: 1), in: html) else {
            return nil
        }
        let title = html[titleRange]
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }

    // MARK: - Helpers

    static func normalizeBaseURL(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if !value.lowercased().hasPrefix("http://") && !value.lowercased().hasPrefix("https://") {
            value = "https://" + value
        }
        while value.hasSuffix("/") { value.removeLast() }
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty else {
            return nil
        }
        return value
    }

    private static func elapsedMs(since start: Date) -> Int {
        max(1, Int(Date().timeIntervalSince(start) * 1000))
    }
}