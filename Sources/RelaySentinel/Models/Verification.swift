import Foundation

/// 验真套件：快速档只做最关键的连通性、模型字段、身份与 Token 计费检查；
/// 标准档额外做流式响应、JSON 输出、工具调用与推理探针。
enum VerificationSuite: String, Codable, CaseIterable, Identifiable {
    case quick
    case standard

    var id: String { rawValue }

    var title: String {
        switch self {
        case .quick: return "快速"
        case .standard: return "标准"
        }
    }

    var detail: String {
        switch self {
        case .quick: return "约 5 个请求 · 查身份 / 模型字段 / Token 计费"
        case .standard: return "约 10 个请求 · 增加流式、JSON、工具与推理探针"
        }
    }
}

enum ProbeStatus: String, Codable, CaseIterable {
    case pass, warn, fail, skip, error

    var title: String {
        switch self {
        case .pass: return "通过"
        case .warn: return "注意"
        case .fail: return "异常"
        case .skip: return "跳过"
        case .error: return "失败"
        }
    }

    var symbol: String {
        switch self {
        case .pass: return "checkmark.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .fail: return "xmark.octagon.fill"
        case .skip: return "minus.circle"
        case .error: return "wifi.exclamationmark"
        }
    }
}

enum VerificationVerdict: String, Codable {
    case authentic, suspicious, likelyFake, inconclusive

    var title: String {
        switch self {
        case .authentic: return "未发现异常"
        case .suspicious: return "存在可疑信号"
        case .likelyFake: return "高风险：疑似掺水"
        case .inconclusive: return "无法判定"
        }
    }

    var symbol: String {
        switch self {
        case .authentic: return "checkmark.shield.fill"
        case .suspicious: return "exclamationmark.shield.fill"
        case .likelyFake: return "xmark.shield.fill"
        case .inconclusive: return "questionmark.circle.fill"
        }
    }

    var shortExplanation: String {
        switch self {
        case .authentic: return "核心协议、模型身份与 Token 计费探针均未发现明显异常"
        case .suspicious: return "部分探针未通过或偏离预期，建议复测或对比其他站点"
        case .likelyFake: return "发现模型字段不一致、异源指纹、身份不符或计费异常等高风险证据"
        case .inconclusive: return "请求未完成或站点返回错误，未能收集到足够证据"
        }
    }
}

struct VerificationCheck: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var status: ProbeStatus
    var summary: String
    var evidence: [String]
    var weight: Double
    var critical: Bool
    var latencyMs: Int?
}

struct ModelVerificationReport: Codable, Identifiable, Equatable {
    var id: String
    var siteID: String
    var siteName: String
    var model: String
    var endpoint: String
    var keyLabel: String
    var suite: VerificationSuite
    var testedAt: Date
    var verdict: VerificationVerdict
    var score: Int
    var summary: String
    var checks: [VerificationCheck]
    var totalLatencyMs: Int
    var modelReturned: String?
    var promptTokens: Int?
    var completionTokens: Int?
    var totalTokens: Int?
    var note: String
}

struct VerificationProgress: Equatable {
    var step: Int
    var total: Int
    var title: String
    var detail: String
}

struct VerificationConfig {
    var endpoint: String
    var apiKey: String
    var model: String
    var siteID: String
    var siteName: String
    var keyLabel: String
    var suite: VerificationSuite
}

/// 验真表单草稿：按站点持久化到 UserDefaults。
/// 不会保存 API Key 明文；手动填写的 Key 只在本次运行内保存在内存中。
struct VerificationDraft: Codable, Equatable {
    var endpoint: String = ""
    var model: String = ""
    var suite: VerificationSuite = .standard
    var selectedKeyID: Int?
    var isManualKey: Bool = false
}

/// 正在运行的验真任务；提升到 AppModel 持有，切换菜单或页面不会中断。
struct VerificationRun: Identifiable, Equatable {
    var id: String
    var siteID: String
    var siteName: String
    var endpoint: String
    var model: String
    var keyLabel: String
    var suite: VerificationSuite
    var progress: VerificationProgress
    var startedAt: Date

    var total: Int { suite == .standard ? 8 : 4 }
}

/// 自动从 `/v1/models` 获取的模型列表状态（内存缓存）。
struct VerificationModelCatalog: Equatable {
    var models: [String] = []
    var endpoint: String = ""
    var keyIdentity: String = ""
    var fetchedAt: Date?
    var isLoading: Bool = false
    var error: String?
}

/// 已从本机凭证库解析出的验真 API Key；keyID 用于避免把旧 Key 当成新选中的 Key。
struct VerificationResolvedKey: Equatable {
    var keyID: Int
    var value: String
}
