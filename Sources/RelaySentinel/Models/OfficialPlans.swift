import Foundation

/// ChatGPT 官方订阅档位与估算口径。
///
/// 官方只在「设置 → 用量」展示每周用量百分比，不公布固定的 Token 数或消息数。
/// 这里用第三方实测的 API 标价等价周额度，结合 OpenAI 费率卡的每百万 Token
/// 额度费率，估算每月可用 Token 与每百万 Token 均价。
struct OfficialPlan: Identifiable, Equatable {
    let id: String
    let name: String
    /// 官方月费（USD）
    let monthlyUSD: Double
    /// 周额度（API 标价等价美元）
    let weeklyAPIUSD: Double
    /// 额度相对 Plus 的倍数
    let multipleOfPlus: Double
    /// 档位限制说明
    let note: String

    /// 月额度（API 标价等价美元）
    var monthlyAPIUSD: Double { weeklyAPIUSD * OfficialPlans.weeksPerMonth }
    /// 月额度（OpenAI 用量额度，1 额度 = $0.04）
    var monthlyCredits: Double { monthlyAPIUSD / OfficialPlans.usdPerCredit }
    /// 按默认混合口径（GPT-6.2 Sol）估算的月 Token 数
    var monthlyTokens: Double {
        monthlyCredits / OfficialPlans.solMixCreditsPerMillion * 1_000_000
    }
    /// 按默认混合口径估算的每百万 Token 均价（USD）
    var usdPerMillion: Double {
        guard monthlyTokens > 0 else { return 0 }
        return monthlyUSD / monthlyTokens * 1_000_000
    }
    /// 月额度相对月费的倍数
    var valueMultiple: Double { monthlyAPIUSD / monthlyUSD }
}

enum OfficialPlans {
    static let weeksPerMonth = 52.0 / 12.0

    /// 官方邮件「62,500 用量额度 = 价值 $2,500」→ 1 额度 = $0.04；
    /// 与官方费率卡 × API 标价逐行吻合（GPT-6.2 Sol 输入 50 额度 ↔ $2.00/百万）。
    static let usdPerCredit = 0.04

    /// 默认混合口径：GPT-6.2 Sol（标准速度），输入:输出 = 4:1，输入缓存命中 60%。
    static let solInputCreditsPerMillion = 50.0
    static let solCachedInputCreditsPerMillion = 2.5
    static let solOutputCreditsPerMillion = 250.0

    static let solMixCreditsPerMillion: Double = {
        let inputShare = 0.8
        let cacheShare = 0.6
        return inputShare * ((1 - cacheShare) * solInputCreditsPerMillion + cacheShare * solCachedInputCreditsPerMillion)
            + (1 - inputShare) * solOutputCreditsPerMillion
    }()

    static let solMixUSDPerMillion = solMixCreditsPerMillion * usdPerCredit

    /// 第三方实测：Plus 周额度中位数 $67（近 7 周区间 $61–81）。
    static let plusWeeklyUSD = 67.0

    /// Pro 档倍数按 OpenAI 2026 年 10 月调整后的口径估算：Pro 100 与 Pro 500 翻倍、
    /// Pro 200 恢复较高档 → Plus 的 10× / 20× / 50×（官方页面未公布绝对数字）。
    static let plans: [OfficialPlan] = [
        OfficialPlan(id: "plus", name: "ChatGPT Plus", monthlyUSD: 20,
                     weeklyAPIUSD: plusWeeklyUSD, multipleOfPlus: 1,
                     note: "5 小时 + 每周双限额"),
        OfficialPlan(id: "pro100", name: "ChatGPT Pro 100", monthlyUSD: 100,
                     weeklyAPIUSD: plusWeeklyUSD * 10, multipleOfPlus: 10,
                     note: "仅每周限额 · 无 5 小时限制"),
        OfficialPlan(id: "pro200", name: "ChatGPT Pro 200", monthlyUSD: 200,
                     weeklyAPIUSD: plusWeeklyUSD * 20, multipleOfPlus: 20,
                     note: "仅每周限额 · GPT-6.2 Sol 支持极速"),
        OfficialPlan(id: "pro500", name: "ChatGPT Pro 500", monthlyUSD: 500,
                     weeklyAPIUSD: plusWeeklyUSD * 50, multipleOfPlus: 50,
                     note: "仅每周限额 · 最多 4 个模型支持极速"),
    ]

    /// 其他常见口径相对默认混合口径的 Token 数系数（用于说明）。
    static let pureInputFactor = solMixCreditsPerMillion / solInputCreditsPerMillion
    static let pureOutputFactor = solMixCreditsPerMillion / solOutputCreditsPerMillion
}