import Foundation

struct ProviderSession {
    let accessToken: String
    let rotatedRefreshToken: String?
    let expiresIn: Int?
}

/// 网页登录完成后，从页面 localStorage 中读取的字段名。
/// 更换站点架构时，只需为新 Provider 提供对应的字段映射。
/// 若登录态保存在 HttpOnly Cookie 中（例如 New API 的 `new_api_refresh`），把 `cookieName` 填成该 Cookie 名，
/// 登录页会改为从 WebView 的 Cookie 存储里读取。
struct WebSessionKeys {
    var accessToken: String
    var refreshToken: String
    var expiresAt: String
    var user: String
    var cookieName: String? = nil
    /// 登录态在 Cookie 时，额外从 localStorage 的该键读取用户信息（Veloera 等面板要求携带用户 ID 头）。
    var localUserKey: String? = nil
    /// Cookie 是否一次性轮换（例如 New API 的 `new_api_refresh`）。会话 Cookie（`session`）为 false。
    var cookieIsRotating: Bool = true
    /// 手动导入 Cookie 时是否必须附带用户 ID（Veloera 的 `Veloera-User` 头强校验）。
    var localUserIDRequired: Bool = false
}

/// 会话 Cookie 家族的登录凭证（One API / One Hub / Done Hub / Veloera）。
/// 网页登录后由 WebLoginView 组装成 JSON 存入本机凭证库；手动导入时也可以粘贴纯 Cookie 值，
/// 或按 `Cookie 值|用户ID` 的形式一并提供用户 ID。
struct SessionCookieCredential: Codable, Equatable {
    var cookie: String
    var userId: Int?
    var username: String?

    init(cookie: String, userId: Int? = nil, username: String? = nil) {
        self.cookie = cookie
        self.userId = userId
        self.username = username
    }

    var encodedString: String {
        guard let data = try? JSONEncoder().encode(self),
              let text = String(data: data, encoding: .utf8) else { return cookie }
        return text
    }

    static func parse(_ raw: String) -> SessionCookieCredential? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("{"),
           let data = trimmed.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(SessionCookieCredential.self, from: data) {
            let cookie = decoded.cookie.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cookie.isEmpty else { return nil }
            return SessionCookieCredential(cookie: cookie, userId: decoded.userId, username: decoded.username)
        }
        // 手动导入：`Cookie 值|用户ID` 或纯 Cookie 值。
        let parts = trimmed.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let cookie = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cookie.isEmpty else { return nil }
        var userId: Int?
        if parts.count == 2 {
            userId = Int(parts[1].trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return SessionCookieCredential(cookie: cookie, userId: userId, username: nil)
    }
}

enum ProviderError: LocalizedError, Equatable {
    case sessionExpired(String)
    case network(String)
    case server(String)
    case decoding(String)
    case configuration(String)

    var errorDescription: String? {
        switch self {
        case .sessionExpired(let message):
            return message.isEmpty ? "登录已过期，请重新登录" : message
        case .network(let message):
            return message
        case .server(let message):
            return message
        case .decoding(let message):
            return "数据解析失败：\(message)"
        case .configuration(let message):
            return message
        }
    }

    var isSessionExpired: Bool {
        if case .sessionExpired = self { return true }
        return false
    }
}

/// 中转站适配器协议。
///
/// 接入新的站点架构时：
/// 1. 在 `ProviderType` 中增加类型；
/// 2. 新建类型实现 `RelayProvider`；
/// 3. 在 `ProviderRegistry.all` 注册，并在 `provider(for site:)` 把站点能力注入适配器。
/// 同一架构下的不同站点与不同版本变体由「站点能力探测」自动识别，无需写代码。
protocol RelayProvider {
    var type: ProviderType { get }
    var displayName: String { get }
    /// 网页登录页相对站点根地址的路径，例如 `/login`。
    var defaultLoginPath: String { get }
    /// 内嵌网页登录后，从 localStorage 提取会话所需的键名。
    var webSessionKeys: WebSessionKeys { get }

    /// 使用保存的长期凭证换取本次同步所需的访问令牌。
    /// 若服务端采用刷新令牌轮换，必须在 `rotatedRefreshToken` 返回新值，由调用方立即写入本机凭证库。
    func createSession(site: RelaySite, storedRefreshToken: String) async throws -> ProviderSession

    /// 拉取完整快照并归一化为统一的领域模型。
    /// 返回值同时携带抓取过程中发现的 API Key（用于写入本机凭证库）与 API Base URL（用于自动填充验真面板）。
    func fetchSnapshot(site: RelaySite, session: ProviderSession, now: Date, timeZone: TimeZone) async throws -> ProviderFetchResult

    /// 轻量余额检查：优先使用 API Key 调用站点的 `/v1/usage`（单请求、无需刷新登录会话），
    /// 不可用时再回退到账户资料接口。`apiKey` 与 `accessToken` 至少提供一个。
    func fetchQuickBalance(site: RelaySite, apiKey: String?, accessToken: String?) async throws -> QuickBalanceSnapshot
}

enum ProviderRegistry {
    static let all: [RelayProvider] = [
        Sub2APIProvider(),
        NewAPIProvider(),
        NewAPIProvider(type: .veloera),
        OneAPIProvider()
    ]

    static func provider(for type: ProviderType) -> RelayProvider? {
        guard type != .custom else { return nil }
        return all.first { $0.type == type }
    }

    /// 按站点保存的能力探测结果构造适配器，使同一架构可按接口集合与版本变体切换策略。
    static func provider(for site: RelaySite) -> RelayProvider? {
        switch site.providerType {
        case .sub2api:
            return Sub2APIProvider(capabilities: site.capabilities)
        case .newapi, .veloera:
            return NewAPIProvider(type: site.providerType, capabilities: site.capabilities)
        case .oneapi:
            return OneAPIProvider(capabilities: site.capabilities)
        case .custom:
            guard let adapter = site.customAdapter else { return nil }
            return CustomAdapterProvider(adapter: adapter)
        }
    }

    static var supportedTypes: [ProviderType] {
        all.map(\.type)
    }
}