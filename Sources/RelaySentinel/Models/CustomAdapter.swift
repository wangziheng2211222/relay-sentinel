import Foundation

// MARK: - 自定义适配文件（免源码适配新中转站）

/// 由 `Codex` 等外部工具生成的 `.relayadapter.json` 适配文件。
/// 应用导入后不需要重新编译，直接按文件里的请求定义与 `mapping` 脚本读取站点数据。
struct CustomAdapterDefinition: Codable, Equatable, Hashable {
    var schemaVersion: Int?
    var id: String
    var name: String
    var description: String?
    var match: CustomAdapterMatch?
    var auth: CustomAdapterAuth?
    /// 所有请求都会带上的静态请求头（不要写 Cookie / Authorization，登录凭证由应用从本机凭证库注入）。
    var headers: [String: String]?
    /// OpenAI 兼容 API 地址：可写绝对地址，或相对站点根地址的路径（如 `/v1`）。留空时默认 `站点地址 + /v1`。
    var apiBaseURL: String?
    /// 声明本适配文件支持的能力；至少包含 `profile`。
    var capabilities: [SiteCapabilityKey]?
    var requests: [String: CustomAdapterRequest]
    /// JavaScript 映射函数：必须定义 `function map(responses, ctx) { ... return 归一化对象; }`。
    var mapping: String?

    var resolvedAuthType: String {
        (auth?.type ?? "cookie").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var resolvedLoginPath: String {
        let raw = (auth?.loginPath ?? "/login").trimmingCharacters(in: .whitespacesAndNewlines)
        let path = raw.isEmpty ? "/login" : raw
        return path.hasPrefix("/") ? path : "/" + path
    }

    var declaredCapabilities: [SiteCapabilityKey] {
        var result: [SiteCapabilityKey] = []
        for key in capabilities ?? [] where !result.contains(key) {
            result.append(key)
        }
        return result
    }

    var normalizedHosts: [String] {
        (match?.hosts ?? []).compactMap { raw -> String? in
            var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let range = value.range(of: "://") {
                value = String(value[range.upperBound...])
            }
            if let slash = value.firstIndex(of: "/") { value = String(value[..<slash]) }
            if let colon = value.firstIndex(of: ":") { value = String(value[..<colon]) }
            return value.isEmpty ? nil : value
        }
    }

    func matches(baseURL: String) -> Bool {
        guard let host = URL(string: baseURL)?.host?.lowercased() else { return false }
        return normalizedHosts.contains { candidate in
            host == candidate || host.hasSuffix("." + candidate)
        }
    }

    /// 生成用于保存到 `RelaySite.capabilities` 的能力快照。
    func makeCapabilities(siteTitle: String? = nil, probedAt: Date = Date(), latencyMs: Int? = nil) -> SiteCapabilities {
        let keys = Set(declaredCapabilities)
        var warnings: [String] = []
        if !keys.contains(.profile) {
            warnings.append("适配文件没有声明 profile 能力，无法读取余额。")
        }
        let title = (siteTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) ? name : siteTitle
        return SiteCapabilities(
            architecture: .custom,
            siteTitle: title,
            version: nil,
            loginPath: resolvedLoginPath,
            apiPrefix: "",
            supported: keys,
            warnings: warnings,
            probedAt: probedAt,
            latencyMs: latencyMs
        )
    }

    func resolvedAPIBaseURL(siteBaseURL: String) -> String {
        let base = siteBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let raw = (apiBaseURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return base + "/v1" }
        if raw.lowercased().hasPrefix("http://") || raw.lowercased().hasPrefix("https://") {
            return raw.hasSuffix("/") ? String(raw.dropLast()) : raw
        }
        if raw.hasPrefix("/") {
            let joined = base + raw
            return joined.hasSuffix("/") ? String(joined.dropLast()) : joined
        }
        let joined = base + "/" + raw
        return joined.hasSuffix("/") ? String(joined.dropLast()) : joined
    }
}

struct CustomAdapterMatch: Codable, Equatable, Hashable {
    var hosts: [String]?
    var titleContains: String?
}

struct CustomAdapterAuth: Codable, Equatable, Hashable {
    /// `cookie`（默认，服务端会话 Cookie）/ `bearer` / `header`。
    var type: String?
    /// type = cookie 时，从 WebView 读取的 Cookie 名。
    var cookieName: String?
    var loginPath: String?
    /// type = cookie 时，可额外从 localStorage 的该键读取用户 JSON（`user.id` / `user.username`）。
    var localUserKey: String?
    /// 把 localUser 的 id 作为这些请求头发送（例如 `New-Api-User`）。
    var userIdHeaders: [String]?
    var cookieIsRotating: Bool?
    var localUserIDRequired: Bool?
    /// type = bearer / header 时，从 localStorage 读取的令牌键名（默认 `token`）。
    var tokenStorageKey: String?
    /// type = bearer / header 时的请求头名（bearer 默认 `Authorization`）。
    var headerName: String?
    /// type = bearer / header 时的值前缀（bearer 默认 `"Bearer "`）。
    var headerPrefix: String?
}

struct CustomAdapterRequest: Codable, Equatable, Hashable {
    var method: String?
    var path: String
    var query: [String: CustomAdapterScalar]?
    var headers: [String: String]?
    /// JSON 文本（可包含模板变量，例如 `"{\"start\":\"{{monthStart}}\"}"`）。
    var body: String?
    var requiresAuth: Bool?
    /// 为 true 时，接口失败会终止整次同步；默认 false，把失败结果交给映射脚本处理。
    var required: Bool?
    /// 标记为轻量余额快刷只需要请求它；映射脚本需要容错其余 response 缺失。
    var quick: Bool?
    var forEach: CustomAdapterForEach?
    var pagination: CustomAdapterPagination?
}

struct CustomAdapterForEach: Codable, Equatable, Hashable {
    /// 依赖的请求名，其响应 `data` 中应包含列表。
    var source: String
    /// 列表在 source 响应 `data` 里的路径，例如 `data.items`；留空表示 source 的 data 本身就是数组。
    var arrayPath: String?
    /// 列表项中作为 `{{item}}` 值的字段路径，默认 `id`。
    var keyField: String?
}

struct CustomAdapterPagination: Codable, Equatable, Hashable {
    var pageParam: String?
    var start: Int?
    var sizeParam: String?
    var size: Int?
    var maxPages: Int?
    /// 每页列表在响应 `data` 里的路径，例如 `data.items`。
    var itemsPath: String?
}

/// 适配文件 query 参数值：字符串 / 数字 / 布尔都接受。
enum CustomAdapterScalar: Codable, Equatable, Hashable, CustomStringConvertible {
    case string(String)
    case number(Double)
    case bool(Bool)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else {
            throw DecodingError.typeMismatch(
                CustomAdapterScalar.self,
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "query 参数只支持字符串、数字或布尔值")
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        }
    }

    var description: String {
        switch self {
        case .string(let value): return value
        case .bool(let value): return value ? "true" : "false"
        case .number(let value):
            if value.isFinite, value.rounded() == value, abs(value) < 1e15 {
                return String(Int(value))
            }
            return String(value)
        }
    }
}

// MARK: - Parsing & Validation

struct CustomAdapterValidationError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

extension CustomAdapterDefinition {
    static let supportedSchemaVersion = 1

    static func parse(data: Data) throws -> CustomAdapterDefinition {
        let decoded: CustomAdapterDefinition
        do {
            decoded = try JSONDecoder().decode(CustomAdapterDefinition.self, from: data)
        } catch let error as DecodingError {
            throw CustomAdapterValidationError(message: describeDecodingError(error))
        } catch {
            throw CustomAdapterValidationError(message: "JSON 解析失败：\(error.localizedDescription)")
        }
        return try decoded.validated()
    }

    static func parse(fileURL: URL) throws -> CustomAdapterDefinition {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw CustomAdapterValidationError(message: "无法读取文件：\(error.localizedDescription)")
        }
        return try parse(data: data)
    }

    func validated() throws -> CustomAdapterDefinition {
        var copy = self
        copy.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let description = copy.description {
            let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.description = trimmed.isEmpty ? nil : trimmed
        }
        let allowedID = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard !copy.id.isEmpty, copy.id.unicodeScalars.allSatisfy({ allowedID.contains($0) }) else {
            throw CustomAdapterValidationError(message: "id 必填，且只能包含字母、数字、点、下划线和连字符（例如 my-site）")
        }
        guard !copy.name.isEmpty else {
            throw CustomAdapterValidationError(message: "name 必填（用于界面显示的适配器名称）")
        }
        let version = copy.schemaVersion ?? Self.supportedSchemaVersion
        guard version == Self.supportedSchemaVersion else {
            throw CustomAdapterValidationError(message: "不支持的 schemaVersion：\(version)，当前仅支持 \(Self.supportedSchemaVersion)")
        }
        copy.schemaVersion = version

        let authType = copy.resolvedAuthType
        guard ["cookie", "bearer", "header"].contains(authType) else {
            throw CustomAdapterValidationError(message: "auth.type 只支持 cookie、bearer 或 header，当前为「\(authType)」")
        }
        if authType == "cookie" {
            let cookieName = (copy.auth?.cookieName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cookieName.isEmpty else {
                throw CustomAdapterValidationError(message: "auth.type = cookie 时，auth.cookieName 必填（例如 session_id）")
            }
            var auth = copy.auth ?? CustomAdapterAuth()
            auth.cookieName = cookieName
            copy.auth = auth
        } else {
            var auth = copy.auth ?? CustomAdapterAuth()
            let tokenKey = (auth.tokenStorageKey ?? "token").trimmingCharacters(in: .whitespacesAndNewlines)
            auth.tokenStorageKey = tokenKey.isEmpty ? "token" : tokenKey
            if authType == "header" {
                let headerName = (auth.headerName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !headerName.isEmpty else {
                    throw CustomAdapterValidationError(message: "auth.type = header 时，auth.headerName 必填")
                }
                auth.headerName = headerName
            }
            copy.auth = auth
        }
        if var auth = copy.auth {
            auth.loginPath = copy.resolvedLoginPath
            if let headers = auth.userIdHeaders {
                let cleaned = headers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                auth.userIdHeaders = cleaned.isEmpty ? nil : cleaned
            }
            copy.auth = auth
        }
        if let headers = copy.headers {
            copy.headers = headers.reduce(into: [String: String]()) { result, pair in
                let key = pair.key.trimmingCharacters(in: .whitespacesAndNewlines)
                if !key.isEmpty { result[key] = pair.value }
            }
            if copy.headers?.isEmpty == true { copy.headers = nil }
        }

        guard !copy.requests.isEmpty else {
            throw CustomAdapterValidationError(message: "requests 不能为空，至少需要定义读取账户资料的请求")
        }
        var normalizedRequests: [String: CustomAdapterRequest] = [:]
        for (rawName, rawRequest) in copy.requests {
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                throw CustomAdapterValidationError(message: "requests 中存在空的请求名")
            }
            var request = rawRequest
            let method = (request.method ?? "GET").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard ["GET", "POST", "PUT", "PATCH", "DELETE"].contains(method) else {
                throw CustomAdapterValidationError(message: "请求「\(name)」的 method 不支持：\(method)")
            }
            request.method = method
            request.path = request.path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !request.path.isEmpty else {
                throw CustomAdapterValidationError(message: "请求「\(name)」缺少 path")
            }
            if let forEach = request.forEach {
                guard !forEach.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw CustomAdapterValidationError(message: "请求「\(name)」的 forEach.source 不能为空")
                }
                let source = forEach.source.trimmingCharacters(in: .whitespacesAndNewlines)
                guard source != name else {
                    throw CustomAdapterValidationError(message: "请求「\(name)」的 forEach.source 不能指向自己")
                }
                guard copy.requests[source] != nil else {
                    throw CustomAdapterValidationError(message: "请求「\(name)」的 forEach.source「\(source)」不存在于 requests 中")
                }
                guard request.path.contains("{{item}}") || (request.query ?? [:]).values.contains(where: { $0.description.contains("{{item}}") })
                    || (request.body ?? "").contains("{{item}}") else {
                    throw CustomAdapterValidationError(message: "请求「\(name)」声明了 forEach，但 path / query / body 中没有使用 {{item}} 占位符")
                }
                if request.pagination != nil {
                    throw CustomAdapterValidationError(message: "请求「\(name)」不能同时使用 forEach 与 pagination")
                }
                var cleaned = forEach
                cleaned.source = source
                cleaned.arrayPath = cleaned.arrayPath?.trimmingCharacters(in: .whitespacesAndNewlines)
                if cleaned.keyField?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                    cleaned.keyField = "id"
                }
                request.forEach = cleaned
            }
            if let pagination = request.pagination {
                var cleaned = pagination
                let pageParam = (cleaned.pageParam ?? "page").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !pageParam.isEmpty else {
                    throw CustomAdapterValidationError(message: "请求「\(name)」的 pagination.pageParam 不能为空")
                }
                cleaned.pageParam = pageParam
                let start = cleaned.start ?? 1
                let maxPages = cleaned.maxPages ?? 10
                guard maxPages >= 1, maxPages <= 50 else {
                    throw CustomAdapterValidationError(message: "请求「\(name)」的 pagination.maxPages 需在 1–50 之间")
                }
                if let size = cleaned.size, size <= 0 {
                    throw CustomAdapterValidationError(message: "请求「\(name)」的 pagination.size 必须大于 0")
                }
                cleaned.start = start
                cleaned.maxPages = maxPages
                cleaned.sizeParam = cleaned.sizeParam?.trimmingCharacters(in: .whitespacesAndNewlines)
                if cleaned.sizeParam?.isEmpty == true { cleaned.sizeParam = nil }
                guard let itemsPath = cleaned.itemsPath?.trimmingCharacters(in: .whitespacesAndNewlines), !itemsPath.isEmpty else {
                    throw CustomAdapterValidationError(message: "请求「\(name)」的 pagination.itemsPath 必填（例如 data.items）")
                }
                cleaned.itemsPath = itemsPath
                request.pagination = cleaned
            }
            normalizedRequests[name] = request
        }
        copy.requests = normalizedRequests

        let declared = copy.declaredCapabilities
        guard !declared.isEmpty else {
            throw CustomAdapterValidationError(message: "capabilities 不能为空，至少声明 profile（可选：usageStats、usageModels、usageTrend、keys、orders、pricingCatalog、availableGroups、groupRates 等）")
        }
        guard declared.contains(.profile) else {
            throw CustomAdapterValidationError(message: "capabilities 必须包含 profile（账户余额）")
        }
        copy.capabilities = declared

        if let hosts = copy.match?.hosts {
            var cleaned: [String] = []
            for raw in hosts {
                var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if let range = value.range(of: "://") { value = String(value[range.upperBound...]) }
                if let slash = value.firstIndex(of: "/") { value = String(value[..<slash]) }
                if let colon = value.firstIndex(of: ":") { value = String(value[..<colon]) }
                if !value.isEmpty, !cleaned.contains(value) { cleaned.append(value) }
            }
            if !cleaned.isEmpty { copy.match?.hosts = cleaned }
        }

        let mapping = (copy.mapping ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !mapping.isEmpty else {
            throw CustomAdapterValidationError(message: "mapping 不能为空：需要定义 function map(responses, ctx) { ... }")
        }
        copy.mapping = mapping
        if let error = CustomAdapterScripting.validateMapping(mapping) {
            throw CustomAdapterValidationError(message: "mapping 脚本校验失败：\(error)")
        }
        return copy
    }

    private static func describeDecodingError(_ error: DecodingError) -> String {
        var message: String
        switch error {
        case .keyNotFound(let key, let context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            message = "缺少字段「\(path.isEmpty ? key.stringValue : path + "." + key.stringValue)」"
        case .typeMismatch(_, let context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            message = "字段类型不匹配（\(path.isEmpty ? "根对象" : path)）：\(context.debugDescription)"
        case .valueNotFound(_, let context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            message = "字段值缺失（\(path.isEmpty ? "根对象" : path)）：\(context.debugDescription)"
        case .dataCorrupted(let context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            message = "JSON 格式错误（\(path.isEmpty ? "根对象" : path)）：\(context.debugDescription)"
        @unknown default:
            message = error.localizedDescription
        }
        if message.contains("SiteCapabilityKey") || message.contains("capabilities") {
            let allowed = SiteCapabilityKey.allCases.map(\.rawValue).joined(separator: "、")
            message += "。capabilities 只能使用这些值：\(allowed)"
        }
        return "适配文件格式错误：\(message)"
    }
}