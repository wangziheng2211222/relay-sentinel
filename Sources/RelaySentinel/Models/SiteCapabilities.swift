import Foundation

// MARK: - Architecture & Capabilities

/// 站点探测识别出的具体架构变体。ProviderType 决定用哪个适配器，SiteArchitecture 决定同一适配器内的路径与字段策略。
enum SiteArchitecture: String, Codable, CaseIterable, Hashable {
    case sub2apiClassic = "sub2api-classic"
    case sub2apiModern = "sub2api-modern"
    case newapi = "newapi"
    case veloera = "veloera"
    case oneapi = "oneapi"
    case onehub = "onehub"
    case donehub = "donehub"
    case custom = "custom"
    case unknown = "unknown"

    var displayName: String {
        switch self {
        case .sub2apiClassic: return "Sub2API 经典版"
        case .sub2apiModern: return "Sub2API 新版"
        case .newapi: return "New API"
        case .veloera: return "Veloera"
        case .oneapi: return "One API"
        case .onehub: return "One Hub"
        case .donehub: return "Done Hub"
        case .custom: return "自定义适配器"
        case .unknown: return "未识别架构"
        }
    }

    var shortName: String {
        switch self {
        case .sub2apiClassic: return "Sub2API 经典"
        case .sub2apiModern: return "Sub2API 新版"
        case .newapi: return "New API"
        case .veloera: return "Veloera"
        case .oneapi: return "One API"
        case .onehub: return "One Hub"
        case .donehub: return "Done Hub"
        case .custom: return "自定义"
        case .unknown: return "未知架构"
        }
    }

    var detail: String {
        switch self {
        case .sub2apiClassic:
            return "提供 /pricing/models 标价表，同时兼容新版分组接口"
        case .sub2apiModern:
            return "已移除 /pricing/models，分组倍率由 /groups/available 与 /groups/rates 提供，模型报价走 /groups/{id}/model-pricing"
        case .newapi:
            return "QuantumNous/new-api 面板：账户资料走 /api/user/self，用量走 /api/data/self，标价与倍率走 /api/pricing，登录会话用 new_api_refresh Cookie 换取访问令牌"
        case .veloera:
            return "Veloera 面板（New API 分支）：登录态是 session Cookie 并要求 Veloera-User 头，资料/用量/标价走 /api/user/self、/api/data/self、/api/pricing，Token 列表直接返回 Key"
        case .oneapi:
            return "原版 One API 面板：登录态是 session Cookie，资料走 /api/user/self，用量来自 /api/log/self，Token 列表直接返回 Key；没有标价与订单接口"
        case .onehub:
            return "One Hub 面板（One API 分支）：登录态是 session Cookie，用量来自 /api/log/self，标价与分组倍率走 /api/available_model 与 /api/user_group_map"
        case .donehub:
            return "Done Hub 面板（New API 分支）：登录态是 session Cookie，用量来自 /api/log/self，标价与分组倍率走 /api/available_model 与 /api/user_group_map"
        case .custom:
            return "由导入的适配文件（.relayadapter.json）提供请求路径、登录方式与字段映射，无需修改源码或重新编译"
        case .unknown:
            return "公共配置与接口响应都不符合当前已支持的 Sub2API / New API / One API 系特征"
        }
    }

    var icon: String {
        switch self {
        case .sub2apiClassic: return "square.stack.3d.layer1"
        case .sub2apiModern: return "square.stack.3d.layer2"
        case .newapi: return "server.rack"
        case .veloera: return "bolt.horizontal.circle"
        case .oneapi: return "circle.hexagongrid"
        case .onehub: return "square.grid.3x3"
        case .donehub: return "checkmark.rectangle.stack"
        case .custom: return "puzzlepiece.extension.fill"
        case .unknown: return "questionmark.square.dashed"
        }
    }

    var isSupported: Bool { self != .unknown }

    /// 站点探测时拼接接口路径使用的前缀。
    var probePathPrefix: String {
        switch self {
        case .sub2apiClassic, .sub2apiModern, .unknown: return "/api/v1"
        case .custom: return ""
        default: return "/api"
        }
    }

    var providerType: ProviderType? {
        switch self {
        case .sub2apiClassic, .sub2apiModern: return .sub2api
        case .newapi: return .newapi
        case .veloera: return .veloera
        case .oneapi, .onehub, .donehub: return .oneapi
        case .custom: return .custom
        case .unknown: return nil
        }
    }
}

/// 探测到的单个接口能力。适配器只请求站点真正提供的接口，缺失时走降级策略。
enum SiteCapabilityKey: String, Codable, CaseIterable, Hashable {
    case profile
    case dashboard
    case usageStats
    case usageModels
    case usageTrend
    case keys
    case orders
    case pricingCatalog
    case availableGroups
    case groupRates
    case groupModelPricing

    var title: String {
        switch self {
        case .profile: return "账户余额"
        case .dashboard: return "总览统计"
        case .usageStats: return "区间用量"
        case .usageModels: return "模型明细"
        case .usageTrend: return "消耗趋势"
        case .keys: return "API Key 发现"
        case .orders: return "充值订单"
        case .pricingCatalog: return "模型标价表"
        case .availableGroups: return "可用分组"
        case .groupRates: return "用户分组倍率"
        case .groupModelPricing: return "分组模型报价"
        }
    }

    var path: String {
        switch self {
        case .profile: return "/user/profile"
        case .dashboard: return "/usage/dashboard/stats"
        case .usageStats: return "/usage/stats"
        case .usageModels: return "/usage/dashboard/models"
        case .usageTrend: return "/usage/dashboard/trend"
        case .keys: return "/keys"
        case .orders: return "/payment/orders/my"
        case .pricingCatalog: return "/pricing/models"
        case .availableGroups: return "/groups/available"
        case .groupRates: return "/groups/rates"
        // 只探测路由是否存在：真实分组 ID 在拉取快照时由 /groups/available 给出。
        case .groupModelPricing: return "/groups/1/model-pricing"
        }
    }

    /// New API（QuantumNous/new-api）架构下对应的接口路径（不含 `/api` 前缀）。
    var newAPIPath: String {
        switch self {
        case .profile: return "/user/self"
        case .dashboard, .usageStats, .usageModels, .usageTrend: return "/data/self"
        case .keys: return "/token/"
        case .orders: return "/user/topup/self"
        case .pricingCatalog, .groupModelPricing: return "/pricing"
        case .availableGroups: return "/user/groups"
        case .groupRates: return "/user/self/groups"
        }
    }

    /// One API 系（One API / One Hub / Done Hub）架构下对应的接口路径（不含 `/api` 前缀）。
    func oneAPIFamilyPath(for architecture: SiteArchitecture) -> String {
        switch self {
        case .profile: return "/user/self"
        case .dashboard: return "/user/dashboard"
        case .usageStats, .usageModels, .usageTrend: return "/log/self"
        case .keys: return "/token/"
        case .orders: return "/user/topup/self"
        case .pricingCatalog:
            return architecture == .oneapi ? "/pricing" : "/available_model"
        case .availableGroups, .groupRates:
            return architecture == .oneapi ? "/user/self/groups" : "/user_group_map"
        case .groupModelPricing: return "/pricing"
        }
    }

    /// 按站点架构给出接口路径（Sub2API 用 `/api/v1` 前缀，New API 家族与 One API 系用 `/api`）。
    func path(for architecture: SiteArchitecture) -> String {
        switch architecture {
        case .newapi, .veloera:
            return newAPIPath
        case .oneapi, .onehub, .donehub:
            return oneAPIFamilyPath(for: architecture)
        case .custom:
            return ""
        default:
            return path
        }
    }

    var icon: String {
        switch self {
        case .profile: return "wallet.pass"
        case .dashboard: return "gauge.with.dots.needle.50percent"
        case .usageStats: return "chart.bar.xaxis"
        case .usageModels: return "cpu"
        case .usageTrend: return "chart.xyaxis.line"
        case .keys: return "key"
        case .orders: return "creditcard"
        case .pricingCatalog: return "tag"
        case .availableGroups: return "square.grid.2x2"
        case .groupRates: return "percent"
        case .groupModelPricing: return "list.bullet.rectangle.portrait"
        }
    }

    /// 缺少这些接口时，主流程仍可运行（会降级或显示空数据）。
    var isCore: Bool {
        switch self {
        case .profile, .dashboard, .usageStats, .usageModels:
            return true
        default:
            return false
        }
    }
}

struct SiteCapabilities: Codable, Equatable, Hashable {
    var architecture: SiteArchitecture
    var siteTitle: String?
    var version: String?
    var loginPath: String
    var apiPrefix: String
    var supported: Set<SiteCapabilityKey>
    var warnings: [String]
    var probedAt: Date
    var latencyMs: Int?

    init(
        architecture: SiteArchitecture,
        siteTitle: String? = nil,
        version: String? = nil,
        loginPath: String = "/login",
        apiPrefix: String = "/api/v1",
        supported: Set<SiteCapabilityKey> = [],
        warnings: [String] = [],
        probedAt: Date = Date(),
        latencyMs: Int? = nil
    ) {
        self.architecture = architecture
        self.siteTitle = siteTitle
        self.version = version
        self.loginPath = loginPath
        self.apiPrefix = apiPrefix
        self.supported = supported
        self.warnings = warnings
        self.probedAt = probedAt
        self.latencyMs = latencyMs
    }

    func supports(_ key: SiteCapabilityKey) -> Bool {
        supported.contains(key)
    }

    var providerType: ProviderType? { architecture.providerType }
    var isSupported: Bool { architecture.isSupported }

    var displayTitle: String {
        if let siteTitle, !siteTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return siteTitle
        }
        return architecture.displayName
    }

    var capabilitySummary: String {
        let names = SiteCapabilityKey.allCases.filter { supported.contains($0) }.map(\.title)
        return names.isEmpty ? "未发现可用接口" : names.joined(separator: " · ")
    }

    var missingKeys: [SiteCapabilityKey] {
        SiteCapabilityKey.allCases.filter { !supported.contains($0) }
    }

    static let unknown = SiteCapabilities(
        architecture: .unknown,
        warnings: ["尚未完成站点能力探测"]
    )
}

/// 一次站点探测的结果：UI 直接使用它展示架构、能力与告警，保存站点时把 capabilities 持久化。
struct SiteProbeReport: Equatable {
    var capabilities: SiteCapabilities
    var providerType: ProviderType?
    var reachable: Bool
    var isRecognized: Bool
    var message: String?

    static func unreachable(_ message: String) -> SiteProbeReport {
        var caps = SiteCapabilities.unknown
        caps.warnings = [message]
        caps.probedAt = Date()
        return SiteProbeReport(
            capabilities: caps,
            providerType: nil,
            reachable: false,
            isRecognized: false,
            message: message
        )
    }
}