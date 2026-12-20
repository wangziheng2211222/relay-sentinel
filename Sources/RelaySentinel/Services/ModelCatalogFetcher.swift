import Foundation

/// 从站点 OpenAI 兼容接口 `GET /v1/models` 获取当前 API Key 可用的模型列表。
/// 只读取模型 id，不发送推理请求，结果缓存在内存中由 AppModel 管理。
enum ModelCatalogFetcher {
    static func fetch(endpoint: String, apiKey: String) async throws -> [String] {
        let base = apiBase(from: endpoint)
        guard let url = URL(string: base + "/models") else {
            throw ModelCatalogError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("RelaySentinel/1.2 ModelCatalog (macOS)", forHTTPHeaderField: "User-Agent")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 35
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .timedOut:
                throw ModelCatalogError.network("获取模型列表超时")
            case .notConnectedToInternet:
                throw ModelCatalogError.network("当前没有网络连接")
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                throw ModelCatalogError.network("无法连接 API 地址，请检查地址或网络")
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
                throw ModelCatalogError.network("HTTPS 证书校验失败")
            default:
                throw ModelCatalogError.network(error.localizedDescription)
            }
        } catch {
            throw ModelCatalogError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw ModelCatalogError.network("服务器响应异常")
        }
        guard (200..<300).contains(http.statusCode) else {
            let message = apiErrorMessage(from: data)
            if http.statusCode == 401 || http.statusCode == 403 {
                throw ModelCatalogError.http(http.statusCode, message ?? "API Key 无效或没有读取模型列表的权限")
            }
            if http.statusCode == 404 {
                throw ModelCatalogError.http(http.statusCode, message ?? "站点未提供 /models 接口，可尝试从站点目录或用量记录中选择")
            }
            throw ModelCatalogError.http(http.statusCode, message ?? "请求失败")
        }

        let ids = parseModelIDs(from: data)
        guard !ids.isEmpty else {
            throw ModelCatalogError.empty
        }
        return ids
    }

    static func apiBase(from endpoint: String) -> String {
        var base = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        for suffix in ["/chat/completions", "/models"] where base.hasSuffix(suffix) {
            base = String(base.dropLast(suffix.count))
            break
        }
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/v1") { return base }
        return base + "/v1"
    }

    static func parseModelIDs(from data: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var rawIDs: [String] = []
        if let object = root as? [String: Any] {
            if let array = object["data"] as? [[String: Any]] {
                rawIDs = array.compactMap { $0["id"] as? String }
            } else if let array = object["data"] as? [String] {
                rawIDs = array
            } else if let array = object["models"] as? [[String: Any]] {
                rawIDs = array.compactMap { $0["id"] as? String ?? $0["name"] as? String }
            } else if let array = object["models"] as? [String] {
                rawIDs = array
            }
        } else if let array = root as? [[String: Any]] {
            rawIDs = array.compactMap { $0["id"] as? String }
        } else if let array = root as? [String] {
            rawIDs = array
        }

        var seen = Set<String>()
        var ids: [String] = []
        for raw in rawIDs {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            ids.append(id)
        }
        return ids.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private static func apiErrorMessage(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let error = object["error"] as? [String: Any], let message = error["message"] as? String, !message.isEmpty {
            return message
        }
        if let error = object["error"] as? String, !error.isEmpty { return error }
        if let message = object["message"] as? String, !message.isEmpty { return message }
        if let detail = object["detail"] as? String, !detail.isEmpty { return detail }
        return nil
    }
}

enum ModelCatalogError: LocalizedError {
    case invalidURL
    case network(String)
    case http(Int, String)
    case empty

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "API 地址格式无效"
        case .network(let message):
            return message
        case .http(let status, let message):
            return "HTTP \(status)：\(message)"
        case .empty:
            return "接口返回成功，但没有解析到任何模型"
        }
    }
}