import Foundation

// MARK: - Site & Provider

enum ProviderType: String, Codable, CaseIterable, Identifiable {
    case sub2api
    case newapi
    case veloera
    case oneapi
    /// 由导入的 `.relayadapter.json` 适配文件驱动的自定义适配器。
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .sub2api: return "Sub2API"
        case .newapi: return "New API"
        case .veloera: return "Veloera"
        case .oneapi: return "One API 系"
        case .custom: return "自定义适配器"
        }
    }

    var shortName: String {
        switch self {
        case .sub2api: return "Sub2API"
        case .newapi: return "New API"
        case .veloera: return "Veloera"
        case .oneapi: return "One API 系"
        case .custom: return "自定义"
        }
    }
}

struct RelaySite: Codable, Identifiable, Equatable, Hashable {
    var id: String
    var name: String
    var baseURL: String
    var providerType: ProviderType
    var createdAt: Date
    /// 最近一次站点能力探测结果；旧版本保存的站点没有该字段，解码为 nil。
    var capabilities: SiteCapabilities? = nil
    /// 导入的自定义适配文件（仅 providerType == .custom 时存在）。
    var customAdapter: CustomAdapterDefinition? = nil

    /// 还没有添加任何站点时的空占位，不携带任何站点信息。
    static let empty = RelaySite(
        id: "",
        name: "",
        baseURL: "",
        providerType: .sub2api,
        createdAt: .distantPast
    )

    var normalizedBaseURL: String {
        var value = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    var origin: URL? { URL(string: normalizedBaseURL) }
    var host: String { origin?.host ?? normalizedBaseURL }
    var displayHost: String { host.replacingOccurrences(of: "www.", with: "") }

    var loginURL: URL? {
        let fallbackPath = ProviderRegistry.provider(for: providerType)?.defaultLoginPath ?? "/login"
        let loginPath = capabilities?.loginPath ?? fallbackPath
        return URL(string: normalizedBaseURL + (loginPath.hasPrefix("/") ? loginPath : "/" + loginPath))
    }
}

// MARK: - Preferences

struct AppSettings: Codable, Equatable {
    var refreshMinutes: Int = 5
    var lowBalanceAlertEnabled: Bool = true
    var lowBalanceThreshold: Double = 5.0
    /// 快速余额检查频率（只请求单个余额接口）；0 表示关闭。
    var fastBalanceMinutes: Int = 1
    /// 人民币参考汇率，用于把 USD 单价折算成约合人民币。
    var cnyPerUSD: Double = 7.2

    /// 空集合跟随当前站点，非空时固定显示选中的站点。
    var menuSiteIDs: Set<String> = []
    var showMenuSiteName = true
    var useRechargeRate = false

    init() {}

    enum CodingKeys: String, CodingKey {
        case refreshMinutes, lowBalanceAlertEnabled, lowBalanceThreshold
        case menuSiteIDs, showMenuSiteName, useRechargeRate
        case fastBalanceMinutes, cnyPerUSD
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        menuSiteIDs = try container.decodeIfPresent(Set<String>.self, forKey: .menuSiteIDs) ?? []
        showMenuSiteName = try container.decodeIfPresent(Bool.self, forKey: .showMenuSiteName) ?? true
        useRechargeRate = try container.decodeIfPresent(Bool.self, forKey: .useRechargeRate) ?? false
        refreshMinutes = try container.decodeIfPresent(Int.self, forKey: .refreshMinutes) ?? 5
        lowBalanceAlertEnabled = try container.decodeIfPresent(Bool.self, forKey: .lowBalanceAlertEnabled) ?? true
        lowBalanceThreshold = try container.decodeIfPresent(Double.self, forKey: .lowBalanceThreshold) ?? 5.0
        fastBalanceMinutes = try container.decodeIfPresent(Int.self, forKey: .fastBalanceMinutes) ?? 1
        cnyPerUSD = try container.decodeIfPresent(Double.self, forKey: .cnyPerUSD) ?? 7.2
    }

    static let refreshOptions: [Int] = [0, 1, 5, 15, 30, 60]
    static let fastRefreshOptions: [Int] = [0, 1, 2, 5, 10]

    static func refreshLabel(_ minutes: Int) -> String {
        switch minutes {
        case 0: return "仅手动"
        case 1: return "每 1 分钟"
        case 60: return "每 1 小时"
        default: return "每 \(minutes) 分钟"
        }
    }

    static func fastRefreshLabel(_ minutes: Int) -> String {
        switch minutes {
        case 0: return "关闭"
        case 1: return "每 1 分钟"
        default: return "每 \(minutes) 分钟"
        }
    }
}

enum UsageRange: String, CaseIterable, Identifiable, Codable {
    case today, week, month, all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: return "今日"
        case .week: return "近 7 天"
        case .month: return "近 30 天"
        case .all: return "全部"
        }
    }
}

// MARK: - Normalized Account Data

struct AccountProfile: Codable, Equatable {
    var accountLabel: String
    var balance: Double
    var frozenBalance: Double
    var totalRecharged: Double
    var createdAt: Date?
}

struct UsageStats: Codable, Equatable {
    var totalRequests: Int
    var totalInputTokens: Int64
    var totalOutputTokens: Int64
    var totalCacheCreationTokens: Int64
    var totalCacheReadTokens: Int64
    var totalTokens: Int64
    var totalCost: Double
    var totalActualCost: Double
    var todayRequests: Int
    var todayInputTokens: Int64
    var todayOutputTokens: Int64
    var todayTokens: Int64
    var todayCost: Double
    var todayActualCost: Double
    var hasTodayActualCost: Bool? = nil

    static let zero = UsageStats(
        totalRequests: 0, totalInputTokens: 0, totalOutputTokens: 0,
        totalCacheCreationTokens: 0, totalCacheReadTokens: 0, totalTokens: 0,
        totalCost: 0, totalActualCost: 0, todayRequests: 0, todayInputTokens: 0,
        todayOutputTokens: 0, todayTokens: 0, todayCost: 0, todayActualCost: 0
    )
}

struct PeriodStats: Codable, Equatable {
    var requests: Int
    var inputTokens: Int64
    var outputTokens: Int64
    var cacheCreationTokens: Int64
    var cacheReadTokens: Int64
    var totalTokens: Int64
    var standardCost: Double
    var actualCost: Double
    var hasActualCost: Bool? = nil
    var hasCacheRead: Bool? = nil

    static let zero = PeriodStats(
        requests: 0, inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0,
        cacheReadTokens: 0, totalTokens: 0, standardCost: 0, actualCost: 0
    )

    var blendedPerMillion: Double? {
        guard totalTokens > 0, hasActualCost ?? (actualCost > 0) else { return nil }
        return actualCost / Double(totalTokens) * 1_000_000
    }
}

struct ModelUsage: Codable, Identifiable, Equatable {
    var model: String
    var requests: Int
    var inputTokens: Int64
    var outputTokens: Int64
    var cacheCreationTokens: Int64
    var cacheReadTokens: Int64
    var totalTokens: Int64
    var standardCost: Double
    var actualCost: Double

    var hasActualCost: Bool? = nil
    var hasCacheRead: Bool? = nil

    var id: String { model }

    var blendedPerMillion: Double? {
        guard totalTokens > 0, hasActualCost ?? (actualCost > 0) else { return nil }
        return actualCost / Double(totalTokens) * 1_000_000
    }

    var averagePerRequest: Double? {
        guard requests > 0, hasActualCost ?? (actualCost > 0) else { return nil }
        return actualCost / Double(requests)
    }
}

struct DailySpend: Codable, Identifiable, Equatable {
    var date: Date
    var standardCost: Double
    var actualCost: Double
    var requests: Int
    var totalTokens: Int64

    var id: Date { date }
}

struct TokenPriceQuote: Codable, Equatable {
    var input: Double?
    var output: Double?
    var cacheRead: Double?
    var cacheWrite: Double?
    var cacheWrite1h: Double?

    var isEmpty: Bool {
        input == nil && output == nil && cacheRead == nil && cacheWrite == nil && cacheWrite1h == nil
    }
}

struct GroupPriceOption: Codable, Equatable, Identifiable {
    var groupId: Int
    var groupName: String
    var effectiveRate: Double?
    var token: TokenPriceQuote?
    var longContextThreshold: Int?
    var longContext: TokenPriceQuote?
    var callUnitPrice: Double?
    var callDescription: String?

    var id: Int { groupId }
}

struct ModelPriceQuote: Codable, Equatable {
    var model: String
    var platform: String
    var billingMode: String
    var currency: String
    var note: String
    var isBasePrice: Bool
    var groupId: Int?
    var groupName: String?
    var effectiveRate: Double?
    var token: TokenPriceQuote?
    var longContextThreshold: Int?
    var longContext: TokenPriceQuote?
    var callUnitPrice: Double?
    var callDescription: String?
    var baseToken: TokenPriceQuote?
    var baseLongContextThreshold: Int?
    var baseLongContext: TokenPriceQuote?
    var baseCallUnitPrice: Double?
    var baseCallDescription: String?
    var alternateGroups: [GroupPriceOption]
    /// 站点给出的官方参考价（通常为 USD / 1M tokens），没有则为 nil。
    var officialToken: TokenPriceQuote?
    var officialCurrency: String?

    var isPerCall: Bool {
        billingMode == "per_call" || (callUnitPrice != nil && token == nil)
    }
}

struct UserGroup: Codable, Identifiable, Equatable {
    var id: Int
    var name: String
    var platform: String
    var rateMultiplier: Double?
    var keyNames: [String]
}

struct PricingGroupInfo: Codable, Identifiable, Equatable {
    var id: Int
    var name: String
    var platform: String
    var effectiveRate: Double?
}

struct RechargeOrder: Codable, Identifiable, Equatable {
    var id: Int
    var amount: Double
    var payAmount: Double
    var bonusAmount: Double
    var currency: String
    var paymentType: String
    var outTradeNo: String
    var status: String
    var createdAt: Date
    var completedAt: Date?
    var refundAmount: Double

    var effectiveDate: Date { completedAt ?? createdAt }
}

struct GlobalFinanceSummary {
    private var paid: [String: Double] = [:]
    private(set) var orderCount = 0
    private(set) var paidSites = 0
    private(set) var costSites = 0
    private var cost = 0.0
    private var estimate = 0.0
    private var pricedSites = 0

    init(_ snapshots: [SiteSnapshot]) {
        for snapshot in snapshots {
            let orders = snapshot.orders.filter { $0.status.uppercased() == "COMPLETED" }
            let available = snapshot.ordersAvailable ?? !orders.isEmpty
            if available {
                paidSites += 1
                orderCount += orders.count
                for order in orders {
                    let code = order.currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    let currency = code == "RMB" ? "CNY" : (code.isEmpty ? "未知币种" : code)
                    paid[currency, default: 0] += max(0, order.payAmount - max(0, order.refundAmount))
                }
            }
            let actual = snapshot.allTime.totalActualCost
            guard snapshot.lifetimeCostAvailable ?? (actual > 0), actual.isFinite else { continue }
            costSites += 1
            cost += actual
            if available, !orders.isEmpty, orders.allSatisfy({
                ["CNY", "RMB"].contains($0.currency.uppercased()) && $0.refundAmount == 0 && $0.amount > 0 && $0.payAmount > 0
            }) {
                estimate += actual * orders.reduce(0) { $0 + $1.payAmount } / orders.reduce(0) { $0 + $1.amount }
                pricedSites += 1
            }
        }
    }

    var paidText: String {
        guard paidSites > 0 else { return "—" }
        if paid.isEmpty { return MoneyFormat.cny(0) }
        return paid.keys.sorted().map {
            $0 == "JPY" ? "JPY " + MoneyFormat.number(paid[$0] ?? 0) : MoneyFormat.money(paid[$0] ?? 0, currency: $0)
        }.joined(separator: "  ·  ")
    }

    var costText: String { costSites > 0 ? MoneyFormat.usd(cost) : "—" }
    var estimateText: String? {
        pricedSites == costSites && costSites > 0 ? "按充值均价约 " + MoneyFormat.cny(estimate) : nil
    }
}

struct RechargeSummary: Codable, Equatable {
    var count: Int
    var totalPaid: Double
    var totalCredited: Double
    var totalBonus: Double
    var currency: String

    static let empty = RechargeSummary(count: 0, totalPaid: 0, totalCredited: 0, totalBonus: 0, currency: "CNY")
}

// MARK: - API Key 自动发现

/// 展示用的 API Key 摘要（脱敏）。明文 Key 只保存在本机凭证库，绝不进入快照缓存。
struct APIKeySummary: Codable, Identifiable, Equatable, Hashable {
    var id: Int
    var name: String
    var maskedKey: String
    var groupId: Int?
    var groupName: String
    var platform: String
    var rateMultiplier: Double?
    var status: String

    var isActive: Bool {
        status.lowercased() == "active"
    }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "Key #\(id)" : trimmed
        let group = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
        return group.isEmpty ? base : "\(base) · \(group)"
    }
}

/// Provider 抓取时发现的明文 Key，只用于即时写入本机凭证库，不进入快照。
struct DiscoveredAPIKey: Equatable {
    var id: Int
    var rawKey: String
    var summary: APIKeySummary
}

/// 轻量余额刷新结果：优先来自 API Key 的 `/v1/usage`，其次来自账户资料接口。
struct QuickBalanceSnapshot: Equatable {
    var balance: Double
    var todayActualCost: Double?
    var todayRequests: Int?
    var todayTokens: Int64?
    var totalActualCost: Double?
    var totalRequests: Int?
    var totalTokens: Int64?
    var source: String
}

struct ProviderFetchResult {
    var snapshot: SiteSnapshot
    var discoveredKeys: [DiscoveredAPIKey]
    var apiBaseURL: String?
}

// MARK: - Snapshot

struct SiteSnapshot: Codable, Equatable {
    var siteID: String
    var fetchedAt: Date
    var profile: AccountProfile
    var allTime: UsageStats
    var rangeStats: [String: PeriodStats]
    var rangeModels: [String: [ModelUsage]]
    var trend: [DailySpend]
    var prices: [String: ModelPriceQuote]
    var pricingGroups: [PricingGroupInfo]
    var userGroups: [UserGroup]
    var orders: [RechargeOrder]
    var ordersSummary: RechargeSummary
    var ordersAvailable: Bool?
    var lifetimeCostAvailable: Bool?
    /// 自动从站点 `/keys` 发现的 Key 摘要（已脱敏）。
    var apiKeys: [APIKeySummary]?
    /// 自动推导的 OpenAI 兼容 API 地址，例如 `https://站点域名/v1`。
    var apiBaseURL: String?
    /// 最近一次快速余额核对的时间与来源。
    var balanceCheckedAt: Date?
    var balanceSource: String?

    var apiKeyList: [APIKeySummary] {
        apiKeys ?? []
    }

    func stats(for range: UsageRange) -> PeriodStats {
        if range == .today && !Calendar.current.isDateInToday(fetchedAt) { return .zero }
        let period = rangeStats[range.rawValue] ?? .zero
        if range == .today, period.blendedPerMillion == nil,
           allTime.todayTokens > 0, allTime.hasTodayActualCost ?? (allTime.todayActualCost > 0) {
            return PeriodStats(requests: allTime.todayRequests, inputTokens: allTime.todayInputTokens,
                               outputTokens: allTime.todayOutputTokens, cacheCreationTokens: 0,
                               cacheReadTokens: 0, totalTokens: allTime.todayTokens,
                               standardCost: allTime.todayCost, actualCost: allTime.todayActualCost,
                               hasActualCost: true, hasCacheRead: false)
        }
        return period
    }

    func models(for range: UsageRange) -> [ModelUsage] {
        if range == .today && !Calendar.current.isDateInToday(fetchedAt) { return [] }
        return (rangeModels[range.rawValue] ?? []).sorted { lhs, rhs in
            if lhs.actualCost != rhs.actualCost { return lhs.actualCost > rhs.actualCost }
            return lhs.totalTokens > rhs.totalTokens
        }
    }

    var last7DaysAverage: Double {
        stats(for: .week).actualCost / 7.0
    }

    /// 按近 7 天日均消耗估算的剩余可用天数；消耗极低时返回 nil。
    var estimatedDaysRemaining: Double? {
        let daily = last7DaysAverage
        guard daily > 0.01 else { return nil }
        return max(0, profile.balance) / daily
    }

}
