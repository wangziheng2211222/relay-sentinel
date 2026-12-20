import Foundation
import JavaScriptCore

// MARK: - JavaScript 映射环境

final class CustomAdapterExceptionBox {
    var message: String?
}

enum CustomAdapterScripting {
    /// 注入到映射脚本前的辅助函数（纯计算，不暴露网络 / 文件能力）。
    private static let prelude = #"""
function rsPick(obj, path, fallback) {
  if (obj === null || obj === undefined) return fallback;
  if (path === null || path === undefined || path === '') return obj;
  var text = String(path);
  if (text.charAt(0) === '$') text = text.substring(1);
  if (text.charAt(0) === '.') text = text.substring(1);
  text = text.replace(/\[(\d+)\]/g, '.$1');
  var parts = text.split('.');
  var cur = obj;
  for (var i = 0; i < parts.length; i++) {
    var key = parts[i];
    if (key === '') continue;
    if (cur === null || cur === undefined) return fallback;
    cur = cur[key];
  }
  return (cur === undefined || cur === null) ? fallback : cur;
}
function rsNum(v, fallback) {
  if (typeof v === 'number' && isFinite(v)) return v;
  if (typeof v === 'string') {
    var n = Number(v.replace(/,/g, '').trim());
    if (!isNaN(n) && isFinite(n)) return n;
  }
  return fallback;
}
function rsInt(v, fallback) {
  var n = rsNum(v, NaN);
  return isNaN(n) ? fallback : Math.round(n);
}
function rsStr(v, fallback) {
  if (v === null || v === undefined) return fallback;
  return String(v);
}
function rsBool(v, fallback) {
  if (typeof v === 'boolean') return v;
  if (typeof v === 'number') return v !== 0;
  if (typeof v === 'string') {
    var s = v.toLowerCase();
    if (s === 'true' || s === '1' || s === 'yes') return true;
    if (s === 'false' || s === '0' || s === 'no') return false;
  }
  return fallback;
}
function rsArr(v) {
  if (Array.isArray(v)) return v;
  if (v === null || v === undefined) return [];
  if (typeof v === 'object') {
    return Object.keys(v).map(function (k) { return v[k]; });
  }
  return [];
}
function rsDateMs(v) {
  if (typeof v === 'number' && isFinite(v)) {
    return v > 100000000000 ? v : v * 1000;
  }
  if (typeof v === 'string') {
    var s = v.trim();
    if (/^\d+$/.test(s)) {
      var n = Number(s);
      return n > 100000000000 ? n : n * 1000;
    }
    var t = Date.parse(s);
    if (!isNaN(t)) return t;
  }
  return null;
}
"""#

    private static let entryScript = #"""
function __relayEntry(responsesJSON, ctxJSON) {
  var responses = JSON.parse(responsesJSON);
  var ctx = JSON.parse(ctxJSON);
  var result = map(responses, ctx);
  if (result === undefined || result === null) {
    throw new Error('map(responses, ctx) 没有返回归一化对象');
  }
  return JSON.stringify(result);
}
"""#

    static func validateMapping(_ mapping: String) -> String? {
        let made = makeContext(mapping: mapping)
        if let error = made.error { return error }
        guard made.context != nil else { return "无法初始化 JavaScript 运行环境" }
        return nil
    }

    private static func makeContext(mapping: String) -> (context: JSContext?, box: CustomAdapterExceptionBox?, error: String?) {
        guard let context = JSContext() else {
            return (nil, nil, "无法初始化 JavaScript 运行环境")
        }
        let box = CustomAdapterExceptionBox()
        context.exceptionHandler = { _, exception in
            if box.message == nil {
                box.message = exception?.toString() ?? "未知脚本错误"
            }
        }
        context.evaluateScript(prelude + "\n" + mapping + "\n" + entryScript)
        if let message = box.message ?? context.exception?.toString() {
            return (nil, box, message)
        }
        let mapType = context.evaluateScript("typeof map")?.toString() ?? ""
        guard mapType == "function" else {
            return (nil, box, "mapping 必须定义 function map(responses, ctx) { ... }")
        }
        let entryType = context.evaluateScript("typeof __relayEntry")?.toString() ?? ""
        guard entryType == "function" else {
            return (nil, box, "映射入口函数初始化失败")
        }
        return (context, box, nil)
    }

    static func runMapping(mapping: String, responses: [String: Any], contextObject: [String: Any]) throws -> Any {
        let made = makeContext(mapping: mapping)
        guard let context = made.context else {
            throw ProviderError.configuration("适配器映射脚本错误：\(made.error ?? "未知错误")")
        }
        let box = made.box
        guard let entry = context.objectForKeyedSubscript("__relayEntry"), entry.isObject else {
            throw ProviderError.configuration("适配器映射脚本缺少 map(responses, ctx) 函数")
        }
        let responsesData: Data
        let contextData: Data
        do {
            responsesData = try JSONSerialization.data(withJSONObject: responses)
            contextData = try JSONSerialization.data(withJSONObject: contextObject)
        } catch {
            throw ProviderError.configuration("适配器上下文无法序列化：\(error.localizedDescription)")
        }
        guard let responsesJSON = String(data: responsesData, encoding: .utf8),
              let contextJSON = String(data: contextData, encoding: .utf8) else {
            throw ProviderError.configuration("适配器上下文编码失败")
        }
        let result = entry.call(withArguments: [responsesJSON, contextJSON])
        if let message = box?.message ?? context.exception?.toString() {
            throw ProviderError.configuration("适配器映射脚本执行失败：\(message)")
        }
        guard let jsonText = result?.toString(), !jsonText.isEmpty, let data = jsonText.data(using: .utf8) else {
            throw ProviderError.configuration("适配器映射脚本没有返回有效的 JSON")
        }
        do {
            return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw ProviderError.decoding("适配器映射结果不是有效 JSON：\(error.localizedDescription)")
        }
    }
}

// MARK: - 适配器运行时上下文

private struct CustomAdapterContext {
    let now: Date
    let timeZone: TimeZone
    let todayStart: Date
    let weekStart: Date
    let monthStart: Date
    let site: RelaySite

    init(now: Date, timeZone: TimeZone, site: RelaySite) {
        self.now = now
        self.timeZone = timeZone
        self.site = site
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now)
        self.todayStart = today
        self.weekStart = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        self.monthStart = calendar.date(byAdding: .day, value: -29, to: today) ?? today
    }

    private var isoNow: String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: now)
    }

    private var dateFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    var replacements: [String: String] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let fmt = dateFormatter
        return [
            "now": String(Int(now.timeIntervalSince1970)),
            "nowMs": String(Int64(now.timeIntervalSince1970 * 1000)),
            "todayStart": String(Int(todayStart.timeIntervalSince1970)),
            "weekStart": String(Int(weekStart.timeIntervalSince1970)),
            "monthStart": String(Int(monthStart.timeIntervalSince1970)),
            "todayStartMs": String(Int64(todayStart.timeIntervalSince1970 * 1000)),
            "monthStartMs": String(Int64(monthStart.timeIntervalSince1970 * 1000)),
            "nowISO": iso.string(from: now),
            "todayISO": iso.string(from: todayStart),
            "monthStartISO": iso.string(from: monthStart),
            "todayDate": fmt.string(from: todayStart),
            "monthStartDate": fmt.string(from: monthStart),
            "timeZone": timeZone.identifier
        ]
    }

    var jsObject: [String: Any] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let fmt = dateFormatter
        let siteObject: [String: Any] = [
            "id": site.id,
            "name": site.name,
            "baseURL": site.normalizedBaseURL,
            "host": site.host
        ]
        return [
            "now": Int(now.timeIntervalSince1970),
            "nowMs": Int64(now.timeIntervalSince1970 * 1000),
            "todayStart": Int(todayStart.timeIntervalSince1970),
            "weekStart": Int(weekStart.timeIntervalSince1970),
            "monthStart": Int(monthStart.timeIntervalSince1970),
            "todayStartMs": Int64(todayStart.timeIntervalSince1970 * 1000),
            "monthStartMs": Int64(monthStart.timeIntervalSince1970 * 1000),
            "nowISO": iso.string(from: now),
            "todayISO": iso.string(from: todayStart),
            "monthStartISO": iso.string(from: monthStart),
            "todayDate": fmt.string(from: todayStart),
            "monthStartDate": fmt.string(from: monthStart),
            "timeZone": timeZone.identifier,
            "site": siteObject
        ]
    }

    func substitute(_ text: String, extra: [String: String] = [:]) -> String {
        var values = replacements
        for (key, value) in extra { values[key] = value }
        var result = text
        for (key, value) in values {
            result = result.replacingOccurrences(of: "{{\(key)}}", with: value)
        }
        return result
    }
}

private struct CustomAdapterHTTPResult {
    let status: Int
    let data: Data
}

// MARK: - Provider

/// 自定义适配器：按导入的 `.relayadapter.json` 发起请求，再用内嵌 JavaScript 把原始响应映射为统一快照。
struct CustomAdapterProvider: RelayProvider {
    let adapter: CustomAdapterDefinition

    var type: ProviderType { .custom }
    var displayName: String { adapter.name }
    var defaultLoginPath: String { adapter.resolvedLoginPath }

    var webSessionKeys: WebSessionKeys {
        let auth = adapter.auth ?? CustomAdapterAuth()
        if adapter.resolvedAuthType == "cookie" {
            return WebSessionKeys(
                accessToken: "",
                refreshToken: "",
                expiresAt: "",
                user: "user",
                cookieName: auth.cookieName ?? "session",
                localUserKey: auth.localUserKey,
                cookieIsRotating: auth.cookieIsRotating ?? false,
                localUserIDRequired: auth.localUserIDRequired ?? false
            )
        }
        return WebSessionKeys(
            accessToken: "",
            refreshToken: auth.tokenStorageKey ?? "token",
            expiresAt: "",
            user: "user",
            cookieName: nil,
            localUserKey: nil,
            cookieIsRotating: false,
            localUserIDRequired: false
        )
    }

    // MARK: Session

    func createSession(site: RelaySite, storedRefreshToken: String) async throws -> ProviderSession {
        let raw = storedRefreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            throw ProviderError.sessionExpired("登录会话已失效，请重新登录")
        }
        if adapter.resolvedAuthType == "cookie" {
            guard let credential = SessionCookieCredential.parse(raw) else {
                throw ProviderError.sessionExpired("登录会话已失效，请重新登录")
            }
            return ProviderSession(accessToken: credential.encodedString, rotatedRefreshToken: nil, expiresIn: nil)
        }
        return ProviderSession(accessToken: raw, rotatedRefreshToken: nil, expiresIn: nil)
    }

    // MARK: Quick balance

    func fetchQuickBalance(site: RelaySite, apiKey: String?, accessToken: String?) async throws -> QuickBalanceSnapshot {
        guard let accessToken = accessToken?.trimmingCharacters(in: .whitespacesAndNewlines), !accessToken.isEmpty else {
            // 自定义适配器默认通过登录会话读取账户资料；没有会话时由调用方回退到登录会话路径。
            throw ProviderError.configuration("自定义适配器需要通过登录会话核对余额")
        }
        let session = ProviderSession(accessToken: accessToken, rotatedRefreshToken: nil, expiresIn: nil)
        let now = Date()
        let hasQuick = adapter.requests.values.contains { $0.quick == true }
        var result: ProviderFetchResult?
        if hasQuick {
            do {
                result = try await performFetch(site: site, session: session, now: now, timeZone: .current, quickOnly: true)
            } catch {
                result = nil
            }
        }
        if result == nil {
            result = try await fetchSnapshot(site: site, session: session, now: now, timeZone: .current)
        }
        guard let snapshot = result?.snapshot else {
            throw ProviderError.configuration("自定义适配器没有返回账户数据")
        }
        return QuickBalanceSnapshot(
            balance: snapshot.profile.balance,
            todayActualCost: snapshot.allTime.hasTodayActualCost == true ? snapshot.allTime.todayActualCost : nil,
            todayRequests: snapshot.allTime.todayRequests,
            todayTokens: snapshot.allTime.todayTokens,
            totalActualCost: snapshot.allTime.totalActualCost,
            totalRequests: snapshot.allTime.totalRequests,
            totalTokens: snapshot.allTime.totalTokens,
            source: "自定义适配器 · \(adapter.name)"
        )
    }

    // MARK: Snapshot

    func fetchSnapshot(site: RelaySite, session: ProviderSession, now: Date, timeZone: TimeZone) async throws -> ProviderFetchResult {
        try await performFetch(site: site, session: session, now: now, timeZone: timeZone, quickOnly: false)
    }

    private func performFetch(site: RelaySite, session: ProviderSession, now: Date, timeZone: TimeZone, quickOnly: Bool) async throws -> ProviderFetchResult {
        guard let mapping = adapter.mapping, !mapping.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ProviderError.configuration("适配文件缺少 mapping 脚本，请重新导入适配文件")
        }
        let context = CustomAdapterContext(now: now, timeZone: timeZone, site: site)
        let accessToken = session.accessToken
        var results: [String: Any] = [:]

        let normalNames = adapter.requests.keys.filter { name in
            guard let spec = adapter.requests[name] else { return false }
            guard spec.forEach == nil else { return false }
            if quickOnly { return spec.quick == true }
            return true
        }.sorted()

        for name in normalNames {
            guard let spec = adapter.requests[name] else { continue }
            results[name] = try await execute(named: name, spec: spec, site: site, accessToken: accessToken, context: context, results: results)
        }

        if !quickOnly {
            let forEachNames = adapter.requests.keys.filter { adapter.requests[$0]?.forEach != nil }.sorted()
            for name in forEachNames {
                guard let spec = adapter.requests[name] else { continue }
                results[name] = try await execute(named: name, spec: spec, site: site, accessToken: accessToken, context: context, results: results)
            }
        }

        let normalizedRaw = try CustomAdapterScripting.runMapping(mapping: mapping, responses: results, contextObject: context.jsObject)
        guard let normalized = normalizedRaw as? [String: Any] else {
            throw ProviderError.decoding("适配器 map(responses, ctx) 必须返回 JSON 对象")
        }
        let apiBase = adapter.resolvedAPIBaseURL(siteBaseURL: site.normalizedBaseURL)
        return try CustomAdapterSnapshotMapper.map(
            normalized: normalized,
            site: site,
            adapter: adapter,
            now: now,
            timeZone: timeZone,
            apiBaseURL: apiBase
        )
    }

    // MARK: Request execution

    private func execute(named name: String, spec: CustomAdapterRequest, site: RelaySite, accessToken: String, context: CustomAdapterContext, results: [String: Any]) async throws -> [String: Any] {
        if let forEach = spec.forEach {
            guard let sourceEnvelope = results[forEach.source] as? [String: Any],
                  (sourceEnvelope["ok"] as? Bool) == true,
                  let sourceData = sourceEnvelope["data"] else {
                return ["ok": false, "status": 0, "error": "forEach 依赖的请求「\(forEach.source)」没有可用响应", "data": [Any]()]
            }
            let sourceValue = CustomAdapterValue.value(in: sourceData, path: forEach.arrayPath ?? "")
            let items = sourceValue as? [Any] ?? []
            var entries: [[String: Any]] = []
            for item in items {
                guard let keyValue = CustomAdapterValue.value(in: item, path: forEach.keyField ?? "id"),
                      !(keyValue is NSNull),
                      let rendered = CustomAdapterValue.scalarString(keyValue) else { continue }
                let envelope = try await executeSingle(
                    spec: spec,
                    site: site,
                    accessToken: accessToken,
                    context: context,
                    templateExtra: ["item": rendered]
                )
                var entry = envelope
                entry["item"] = keyValue
                entries.append(entry)
            }
            return ["ok": true, "status": 200, "data": entries]
        }
        if let pagination = spec.pagination {
            return try await executePaginated(spec: spec, pagination: pagination, site: site, accessToken: accessToken, context: context)
        }
        return try await executeSingle(spec: spec, site: site, accessToken: accessToken, context: context)
    }

    private func executePaginated(spec: CustomAdapterRequest, pagination: CustomAdapterPagination, site: RelaySite, accessToken: String, context: CustomAdapterContext) async throws -> [String: Any] {
        let pageParam = pagination.pageParam ?? "page"
        let startPage = pagination.start ?? 1
        let maxPages = min(max(pagination.maxPages ?? 10, 1), 50)
        let itemsPath = pagination.itemsPath ?? ""
        var merged: [Any] = []
        var lastStatus = 200
        var pagesFetched = 0
        var truncated = false

        for index in 0..<maxPages {
            let page = startPage + index
            var queryExtra: [(String, String)] = [(pageParam, String(page))]
            if let sizeParam = pagination.sizeParam, let size = pagination.size {
                queryExtra.append((sizeParam, String(size)))
            }
            let envelope = try await executeSingle(
                spec: spec,
                site: site,
                accessToken: accessToken,
                context: context,
                queryExtra: queryExtra
            )
            pagesFetched += 1
            lastStatus = (envelope["status"] as? Int) ?? lastStatus
            if (envelope["ok"] as? Bool) != true {
                if index == 0 { return envelope }
                truncated = true
                return [
                    "ok": true,
                    "status": lastStatus,
                    "data": merged,
                    "truncated": true,
                    "pages": pagesFetched,
                    "error": envelope["error"] ?? "后续分页请求失败"
                ]
            }
            let data = envelope["data"] ?? NSNull()
            let pageValue = CustomAdapterValue.value(in: data, path: itemsPath)
            guard let pageItems = pageValue as? [Any] else {
                if index == 0 { return envelope }
                truncated = true
                break
            }
            merged.append(contentsOf: pageItems)
            if pageItems.isEmpty { break }
            if let size = pagination.size, pageItems.count < size { break }
            if index == maxPages - 1 { truncated = true }
        }
        return ["ok": true, "status": lastStatus, "data": merged, "truncated": truncated, "pages": pagesFetched]
    }

    private func executeSingle(spec: CustomAdapterRequest, site: RelaySite, accessToken: String, context: CustomAdapterContext, queryExtra: [(String, String)] = [], templateExtra: [String: String] = [:]) async throws -> [String: Any] {
        let method = (spec.method ?? "GET").uppercased()
        let path = context.substitute(spec.path, extra: templateExtra)
        var queryItems: [(String, String)] = []
        if let query = spec.query {
            for key in query.keys.sorted() {
                guard let value = query[key] else { continue }
                queryItems.append((key, context.substitute(value.description, extra: templateExtra)))
            }
        }
        for (key, value) in queryExtra {
            let substituted = context.substitute(value, extra: templateExtra)
            queryItems.removeAll { $0.0 == key }
            queryItems.append((key, substituted))
        }
        let headers = buildHeaders(spec: spec, accessToken: accessToken, context: context, templateExtra: templateExtra)
        let body = spec.body.map { context.substitute($0, extra: templateExtra) }
        let response = try await performHTTP(site: site, method: method, path: path, queryItems: queryItems, headers: headers, body: body)
        if response.status == 401 {
            let message = CustomAdapterValue.extractErrorMessage(from: response.data) ?? "登录会话已失效，请重新登录"
            throw ProviderError.sessionExpired(message)
        }
        let ok = (200..<300).contains(response.status)
        let parsed: Any
        if response.data.isEmpty {
            parsed = NSNull()
        } else if let json = try? JSONSerialization.jsonObject(with: response.data, options: [.fragmentsAllowed]) {
            parsed = json
        } else {
            parsed = String(data: response.data, encoding: .utf8) ?? ""
        }
        if ok {
            return ["ok": true, "status": response.status, "data": parsed]
        }
        let message = CustomAdapterValue.extractErrorMessage(from: response.data) ?? "HTTP \(response.status)"
        if spec.required == true {
            throw ProviderError.server("请求「\(path)」失败：\(message)（HTTP \(response.status)）")
        }
        return ["ok": false, "status": response.status, "error": message, "data": parsed]
    }

    private func buildHeaders(spec: CustomAdapterRequest, accessToken: String, context: CustomAdapterContext, templateExtra: [String: String]) -> [String: String] {
        var headers: [String: String] = [:]
        for (key, value) in adapter.headers ?? [:] {
            headers[key] = context.substitute(value, extra: templateExtra)
        }
        for (key, value) in spec.headers ?? [:] {
            headers[key] = context.substitute(value, extra: templateExtra)
        }
        let requiresAuth = spec.requiresAuth ?? true
        guard requiresAuth, !accessToken.isEmpty else { return headers }
        let auth = adapter.auth ?? CustomAdapterAuth()
        if adapter.resolvedAuthType == "cookie" {
            let credential = SessionCookieCredential.parse(accessToken) ?? SessionCookieCredential(cookie: accessToken)
            let cookieName = auth.cookieName ?? "session"
            let rawCookie = credential.cookie.trimmingCharacters(in: .whitespacesAndNewlines)
            headers["Cookie"] = rawCookie.hasPrefix(cookieName + "=") ? rawCookie : "\(cookieName)=\(rawCookie)"
            if let userId = credential.userId {
                for header in auth.userIdHeaders ?? [] {
                    headers[header] = String(userId)
                }
            }
        } else {
            let headerName = auth.headerName ?? "Authorization"
            let defaultPrefix = adapter.resolvedAuthType == "bearer" ? "Bearer " : ""
            let prefix = auth.headerPrefix ?? defaultPrefix
            let token: String
            if accessToken.hasPrefix("{"), let credential = SessionCookieCredential.parse(accessToken) {
                token = credential.cookie
            } else {
                token = accessToken
            }
            headers[headerName] = prefix + token
        }
        return headers
    }

    private func performHTTP(site: RelaySite, method: String, path: String, queryItems: [(String, String)], headers: [String: String], body: String?) async throws -> CustomAdapterHTTPResult {
        let base = site.normalizedBaseURL
        let combined = base + (path.hasPrefix("/") ? path : "/" + path)
        guard var components = URLComponents(string: combined) else {
            throw ProviderError.configuration("请求地址无效：\(combined)")
        }
        if !queryItems.isEmpty {
            var items = components.queryItems ?? []
            for (name, value) in queryItems where !name.isEmpty {
                items.removeAll { $0.name == name }
                items.append(URLQueryItem(name: name, value: value))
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
        request.setValue("RelaySentinel/custom-adapter (macOS)", forHTTPHeaderField: "User-Agent")
        var hasContentType = false
        for (name, value) in headers {
            if name.lowercased() == "content-type" { hasContentType = true }
            request.setValue(value, forHTTPHeaderField: name)
        }
        if method != "GET" {
            let payload = body ?? "{}"
            request.httpBody = Data(payload.utf8)
            if !hasContentType {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw ProviderError.network("服务器响应异常")
            }
            return CustomAdapterHTTPResult(status: http.statusCode, data: data)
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
}

// MARK: - JSON 取值辅助

enum CustomAdapterValue {
    static func value(in object: Any, path: String) -> Any? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "$" { return object }
        var text = trimmed
        if text.hasPrefix("$") { text.removeFirst() }
        if text.hasPrefix(".") { text.removeFirst() }
        text = text.replacingOccurrences(of: "[", with: ".")
        text = text.replacingOccurrences(of: "]", with: "")
        let parts = text.split(separator: ".").map(String.init).filter { !$0.isEmpty }
        var current: Any = object
        for part in parts {
            if current is NSNull { return nil }
            if let dict = current as? [String: Any] {
                guard let next = dict[part] else { return nil }
                current = next
            } else if let array = current as? [Any], let index = Int(part), index >= 0, index < array.count {
                current = array[index]
            } else {
                return nil
            }
        }
        return current
    }

    static func scalarString(_ value: Any?) -> String? {
        guard let value else { return nil }
        if value is NSNull { return nil }
        if let string = value as? String { return string }
        if let number = value as? NSNumber {
            if isBool(number) { return number.boolValue ? "true" : "false" }
            return number.stringValue
        }
        return nil
    }

    static func isBool(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    static func extractErrorMessage(from data: Data) -> String? {
        if let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            if let dict = object as? [String: Any] {
                for key in ["message", "msg", "error", "detail"] {
                    if let string = dict[key] as? String {
                        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { return trimmed }
                    }
                    if let nested = dict[key] as? [String: Any], let string = nested["message"] as? String {
                        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { return trimmed }
                    }
                    if let list = dict[key] as? [Any], let first = list.first {
                        if let string = first as? String, !string.isEmpty { return string }
                        if let firstDict = first as? [String: Any], let string = firstDict["msg"] as? String, !string.isEmpty { return string }
                    }
                }
            }
            if let string = object as? String {
                let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return String(trimmed.prefix(200)) }
            }
            return nil
        }
        if let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            if text.lowercased().contains("<html") { return nil }
            return String(text.prefix(200))
        }
        return nil
    }
}