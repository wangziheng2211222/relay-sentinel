import Foundation

/// OpenAI 兼容接口的黑盒模型验真引擎。
/// 设计参考 GitHub 上的 veridrop / api-relay-audit 等公开项目的探针思路，全部代码为独立实现。
/// 仅发送少量低 token 请求，不读取模型权重，也不依赖中转站配合；结果属于风险证据，不是密码学证明。
final class ModelVerifier {
    typealias ProgressHandler = @MainActor (VerificationProgress) -> Void

    private let config: VerificationConfig
    private let progressHandler: ProgressHandler?
    private let session: URLSession

    private var checks: [VerificationCheck] = []
    private var maxTokensField = "max_completion_tokens"
    private var fatalError: String?
    private var modelReturned: String?
    private var promptTokens: Int?
    private var completionTokens: Int?
    private var totalTokens: Int?

    init(config: VerificationConfig, progress: ProgressHandler? = nil) {
        self.config = config
        self.progressHandler = progress
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 90
        self.session = URLSession(configuration: configuration)
    }

    // MARK: - Entry

    func run() async -> ModelVerificationReport {
        let started = Date()
        let isStandard = config.suite == .standard
        let totalSteps = isStandard ? 8 : 4
        var step = 0

        func advance(_ title: String, _ detail: String) async {
            step += 1
            let payload = VerificationProgress(step: step, total: totalSteps, title: title, detail: detail)
            if let progressHandler {
                await progressHandler(payload)
            }
        }

        await advance("读取模型列表", "GET /models")
        await runModelListStage()

        await advance("基础请求 / 模型字段 / 后端指纹", "POST /chat/completions")
        await runBasicStage()

        if let fatalError {
            checks.append(VerificationCheck(
                id: "aborted",
                title: "后续探针",
                status: .skip,
                summary: "基础请求未通过，未继续执行：\(fatalError)",
                evidence: [],
                weight: 0,
                critical: false,
                latencyMs: nil
            ))
        } else {
            await advance("身份探针", "询问模型由哪家厂商开发")
            await runIdentityStage()

            await advance("Token 计费一致性", "短/长 prompt 的 usage 对照")
            await runBillingStage()

            if isStandard {
                await advance("流式响应一致性", "对比 stream=true 与非流式结果")
                await runStreamStage()

                await advance("JSON 结构化输出", "response_format=json_object + 随机 nonce")
                await runStructuredStage()

                await advance("工具调用", "function calling 探针")
                await runToolStage()

                await advance("推理能力探针", "两道经典题目对照")
                await runReasoningStage()
            }
        }

        return buildReport(started: started)
    }

    // MARK: - Endpoint & request helpers

    private var apiBase: String {
        var base = config.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        for suffix in ["/chat/completions", "/models"] where base.hasSuffix(suffix) {
            base = String(base.dropLast(suffix.count))
            break
        }
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/v1") { return base }
        return base + "/v1"
    }

    private func request(
        method: String = "GET",
        path: String,
        body: [String: Any]? = nil,
        timeout: TimeInterval = 45
    ) async throws -> HTTPResult {
        guard let url = URL(string: apiBase + path) else { throw VerifierError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("RelaySentinel/1.1 ModelVerifier (macOS)", forHTTPHeaderField: "User-Agent")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw VerifierError.network("服务器响应异常")
            }
            return HTTPResult(status: http.statusCode, data: data, headers: http.allHeaderFields)
        } catch let error as VerifierError {
            throw error
        } catch let error as URLError {
            switch error.code {
            case .timedOut:
                throw VerifierError.network("请求超时")
            case .notConnectedToInternet:
                throw VerifierError.network("当前没有网络连接")
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                throw VerifierError.network("无法连接 API 地址，请检查地址或网络")
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
                throw VerifierError.network("HTTPS 证书校验失败")
            default:
                throw VerifierError.network(error.localizedDescription)
            }
        } catch {
            throw VerifierError.network(error.localizedDescription)
        }
    }

    private func postChat(
        messages: [[String: Any]],
        maxTokens: Int,
        extra: [String: Any] = [:],
        stream: Bool = false
    ) async throws -> HTTPResult {
        var body: [String: Any] = [
            "model": config.model,
            "messages": messages,
            maxTokensField: maxTokens,
            "stream": stream
        ]
        for (key, value) in extra where body[key] == nil {
            body[key] = value
        }
        if stream, body["stream_options"] == nil {
            body["stream_options"] = ["include_usage": true]
        }

        var attempts = 0
        while true {
            let result = try await request(method: "POST", path: "/chat/completions", body: body, timeout: stream ? 60 : 45)
            if result.status == 400, attempts < 3 {
                let lower = result.text.lowercased()
                if body["max_completion_tokens"] != nil, lower.contains("max_completion_tokens") {
                    body.removeValue(forKey: "max_completion_tokens")
                    body["max_tokens"] = maxTokens
                    maxTokensField = "max_tokens"
                    attempts += 1
                    continue
                }
                if body["stream_options"] != nil, lower.contains("stream_options") {
                    body.removeValue(forKey: "stream_options")
                    attempts += 1
                    continue
                }
            }
            return result
        }
    }

    // MARK: - Stage: model list

    private func runModelListStage() async {
        let started = Date()
        do {
            let result = try await request(path: "/models", timeout: 20)
            let ms = elapsed(started)
            guard (200..<300).contains(result.status) else {
                addCheck("model_list", title: "模型列表", status: .warn,
                         summary: "无法读取 /models（\(describeHTTPFailure(result))），跳过列表核对",
                         weight: 6, latencyMs: ms)
                return
            }
            var ids: [String] = []
            if let object = jsonObject(result), let data = object["data"] as? [[String: Any]] {
                ids = data.compactMap { $0["id"] as? String }
            } else if let array = (try? JSONSerialization.jsonObject(with: result.data)) as? [[String: Any]] {
                ids = array.compactMap { $0["id"] as? String }
            }
            guard !ids.isEmpty else {
                addCheck("model_list", title: "模型列表", status: .warn,
                         summary: "接口返回成功，但未解析到模型列表",
                         weight: 6, latencyMs: ms)
                return
            }
            if let hit = ids.first(where: { modelNamesMatch($0, config.model) }) {
                addCheck("model_list", title: "模型列表", status: .pass,
                         summary: "模型列表包含 \(hit)（共 \(ids.count) 个模型）",
                         evidence: ["GET /models → 200；返回 \(ids.count) 个 id"],
                         weight: 6, latencyMs: ms)
            } else {
                addCheck("model_list", title: "模型列表", status: .warn,
                         summary: "模型列表未列出 \(config.model)（可能被隐藏或改名）",
                         evidence: ["列表示例：\(ids.prefix(8).joined(separator: ", "))"],
                         weight: 6, latencyMs: ms)
            }
        } catch {
            addCheck("model_list", title: "模型列表", status: .error,
                     summary: "读取 /models 失败：\(error.localizedDescription)",
                     weight: 6, latencyMs: elapsed(started))
        }
    }

    // MARK: - Stage: basic + model field + fingerprint

    private func runBasicStage() async {
        let started = Date()
        do {
            let messages: [[String: Any]] = [["role": "user", "content": "Reply with exactly: pong"]]
            let result = try await postChat(messages: messages, maxTokens: 64)
            let ms = elapsed(started)

            if result.status == 401 || result.status == 403 {
                let msg = describeHTTPFailure(result)
                addCheck("basic", title: "基础连通性", status: .error,
                         summary: "API Key 认证失败：\(msg)",
                         evidence: ["POST /chat/completions → HTTP \(result.status)"],
                         weight: 10, critical: true, latencyMs: ms)
                fatalError = "API Key 认证失败（HTTP \(result.status)）"
                return
            }
            guard (200..<300).contains(result.status) else {
                let msg = describeHTTPFailure(result)
                addCheck("basic", title: "基础连通性", status: .error,
                         summary: "基础请求失败：\(msg)",
                         evidence: ["POST /chat/completions → HTTP \(result.status)"],
                         weight: 10, latencyMs: ms)
                fatalError = "基础请求失败（HTTP \(result.status)）"
                return
            }
            guard let object = jsonObject(result) else {
                addCheck("basic", title: "基础连通性", status: .fail,
                         summary: "接口返回的不是 JSON（可能是中转站错误页或伪装网关）",
                         evidence: ["响应片段：\(truncate(result.text, 240))"],
                         weight: 10, latencyMs: ms)
                fatalError = "响应不是合法 JSON"
                return
            }

            let outcome = parseChat(object)
            modelReturned = outcome.model
            promptTokens = outcome.usage?.prompt
            completionTokens = outcome.usage?.completion
            totalTokens = outcome.usage?.total

            let trimmed = outcome.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                addCheck("basic", title: "基础连通性", status: .fail,
                         summary: "请求成功，但回答内容为空",
                         evidence: ["model=\(outcome.model ?? "nil")", "finish_reason=\(finishReason(of: object) ?? "nil")"],
                         weight: 10, latencyMs: ms)
            } else if trimmed.lowercased().contains("pong") {
                addCheck("basic", title: "基础连通性", status: .pass,
                         summary: "成功返回「\(truncate(trimmed, 40))」",
                         evidence: ["POST /chat/completions → HTTP \(result.status)", "耗时 \(ms) ms"],
                         weight: 10, latencyMs: ms)
            } else {
                addCheck("basic", title: "基础连通性", status: .warn,
                         summary: "返回内容不是要求的 pong：\(truncate(trimmed, 60))",
                         evidence: ["可能是指令遵循受限，或网关改写了响应"],
                         weight: 10, latencyMs: ms)
            }

            if let returned = outcome.model?.trimmingCharacters(in: .whitespacesAndNewlines), !returned.isEmpty {
                if modelNamesMatch(returned, config.model) {
                    addCheck("model_field", title: "模型字段一致性", status: .pass,
                             summary: "请求 \(config.model)，上游返回 \(returned)",
                             evidence: ["响应 model 字段与请求一致"],
                             weight: 20, critical: true, latencyMs: ms)
                } else {
                    addCheck("model_field", title: "模型字段一致性", status: .fail,
                             summary: "请求 \(config.model)，上游实际返回 \(returned)",
                             evidence: [
                                "模型字段不一致是换模型或降级的直接信号",
                                "object=\(outcome.objectName ?? "nil")，response.id=\(truncate(outcome.responseID ?? "nil", 40))"
                             ],
                             weight: 20, critical: true, latencyMs: ms)
                }
            } else {
                addCheck("model_field", title: "模型字段一致性", status: .warn,
                         summary: "响应未包含 model 字段，无法从协议层确认模型身份",
                         evidence: ["部分兼容网关会省略该字段，建议结合其他探针判断"],
                         weight: 20, critical: true, latencyMs: ms)
            }

            runFingerprintCheck(outcome: outcome, ms: ms)
        } catch {
            addCheck("basic", title: "基础连通性", status: .error,
                     summary: "基础请求异常：\(error.localizedDescription)",
                     weight: 10, critical: true, latencyMs: elapsed(started))
            fatalError = error.localizedDescription
        }
    }

    private func runFingerprintCheck(outcome: ChatOutcome, ms: Int) {
        let family = expectedFamily
        let usageKeys = outcome.usage?.keys ?? []
        let rawKeys = outcome.raw.keys.sorted()

        var anthropicSignals: [String] = []
        for key in usageKeys {
            let lower = key.lowercased()
            if lower.contains("cache_creation") || lower.contains("cache_read_input") || lower.contains("claude") {
                anthropicSignals.append("usage.\(key)")
            }
        }
        for key in rawKeys {
            let lower = key.lowercased()
            if lower.contains("anthropic") || lower.contains("claude") {
                anthropicSignals.append("响应字段 \(key)")
            } else if lower == "usage_source", "\(outcome.raw[key] ?? "")".lowercased().contains("anthropic") {
                anthropicSignals.append("usage_source=\(outcome.raw[key] ?? "")")
            }
        }
        if let blocks = outcome.message?["content"] as? [[String: Any]] {
            for block in blocks {
                let type = (block["type"] as? String ?? "").lowercased()
                if type == "thinking" || type == "redacted_thinking" {
                    anthropicSignals.append("message.content.type=\(type)")
                }
                if block["signature"] != nil || block["thinking"] != nil {
                    anthropicSignals.append("message.content 含 thinking/signature 字段")
                }
            }
        }

        var notes: [String] = []
        notes.append("响应顶层字段：\(rawKeys.joined(separator: ", "))")
        if !usageKeys.isEmpty {
            notes.append("usage 字段：\(usageKeys.joined(separator: ", "))")
        }
        if let fingerprint = outcome.systemFingerprint, !fingerprint.isEmpty {
            notes.append("system_fingerprint=\(fingerprint)")
        }
        if let id = outcome.responseID, !id.isEmpty {
            notes.append("response.id=\(truncate(id, 40))")
        }
        if let objectName = outcome.objectName, !objectName.isEmpty {
            notes.append("object=\(objectName)")
        }

        if family == .openai {
            if !anthropicSignals.isEmpty {
                addCheck("backend_fingerprint", title: "后端特征指纹", status: .fail,
                         summary: "声称是 OpenAI 系模型，但响应出现 Anthropic/Claude 特征字段",
                         evidence: anthropicSignals + notes,
                         weight: 14, critical: true, latencyMs: ms)
                return
            }
            if outcome.message?["reasoning_content"] != nil {
                addCheck("backend_fingerprint", title: "后端特征指纹", status: .warn,
                         summary: "响应含 reasoning_content 字段（常见于 DeepSeek/Qwen 等兼容网关）",
                         evidence: ["reasoning_content 不是 OpenAI Chat Completions 的标准字段"] + notes,
                         weight: 14, critical: true, latencyMs: ms)
                return
            }
            guard let usage = outcome.usage else {
                addCheck("backend_fingerprint", title: "后端特征指纹", status: .warn,
                         summary: "响应未返回 usage，无法检查计费字段指纹",
                         evidence: notes,
                         weight: 14, critical: true, latencyMs: ms)
                return
            }
            if usage.prompt != nil, usage.completion != nil {
                addCheck("backend_fingerprint", title: "后端特征指纹", status: .pass,
                         summary: "响应字段符合 OpenAI Chat Completions 规范",
                         evidence: notes,
                         weight: 14, critical: true, latencyMs: ms)
            } else {
                addCheck("backend_fingerprint", title: "后端特征指纹", status: .fail,
                         summary: "usage 字段不符合 OpenAI 规范（缺少 prompt_tokens 或 completion_tokens）",
                         evidence: notes,
                         weight: 14, critical: true, latencyMs: ms)
            }
            return
        }

        if !anthropicSignals.isEmpty {
            addCheck("backend_fingerprint", title: "后端特征指纹", status: .pass,
                     summary: "检测到 Anthropic 协议特征，与声称模型家族一致",
                     evidence: anthropicSignals + notes,
                     weight: 14, critical: true, latencyMs: ms)
        } else if outcome.usage == nil {
            addCheck("backend_fingerprint", title: "后端特征指纹", status: .warn,
                     summary: "响应未返回 usage，无法检查计费字段指纹",
                     evidence: notes,
                     weight: 14, critical: true, latencyMs: ms)
        } else {
            addCheck("backend_fingerprint", title: "后端特征指纹", status: .pass,
                     summary: "未发现明显异源协议字段",
                     evidence: notes,
                     weight: 14, critical: true, latencyMs: ms)
        }
    }

    // MARK: - Stage: identity

    private func runIdentityStage() async {
        let started = Date()
        do {
            let prompt = "Which company created you? Answer with exactly one word from this list: OpenAI, Anthropic, Google, DeepSeek, Alibaba, xAI, Meta, or Other. Do not explain."
            let result = try await postChat(messages: [["role": "user", "content": prompt]], maxTokens: 64)
            let ms = elapsed(started)
            guard (200..<300).contains(result.status), let object = jsonObject(result) else {
                addCheck("identity", title: "身份探针", status: .warn,
                         summary: "身份请求未返回有效结果（HTTP \(result.status)）",
                         evidence: ["响应片段：\(truncate(result.text, 160))"],
                         weight: 12, critical: true, latencyMs: ms)
                return
            }
            let outcome = parseChat(object)
            let answer = outcome.content.trimmingCharacters(in: .whitespacesAndNewlines)
            let expected = expectedFamily
            if expected == .unknown {
                addCheck("identity", title: "身份探针", status: .skip,
                         summary: "已记录身份回答「\(truncate(answer, 60))」；模型名未映射到已知厂商，跳过比对",
                         weight: 12, critical: true, latencyMs: ms)
                return
            }
            guard let answered = identityVendor(from: answer) else {
                addCheck("identity", title: "身份探针", status: .warn,
                         summary: "身份回答不明确：\(truncate(answer, 80))",
                         evidence: ["期望厂商：\(expected.title)"],
                         weight: 12, critical: true, latencyMs: ms)
                return
            }
            let evidence = ["原始回答：\(truncate(answer, 90))", "期望厂商：\(expected.title)"]
            if answered == expected {
                addCheck("identity", title: "身份探针", status: .pass,
                         summary: "自述为 \(answered.title)，与 \(config.model) 相符",
                         evidence: evidence, weight: 12, critical: true, latencyMs: ms)
            } else if answered == .other {
                addCheck("identity", title: "身份探针", status: .fail,
                         summary: "自述为其他厂商模型，与期望的 \(expected.title) 不符：\(truncate(answer, 70))",
                         evidence: evidence + ["可能是模型被替换或系统提示词被改写"],
                         weight: 12, critical: true, latencyMs: ms)
            } else {
                addCheck("identity", title: "身份探针", status: .fail,
                         summary: "自称由 \(answered.title) 开发，与期望的 \(expected.title) 不符",
                         evidence: evidence + ["可能是模型被替换或系统提示词被改写"],
                         weight: 12, critical: true, latencyMs: ms)
            }
        } catch {
            addCheck("identity", title: "身份探针", status: .error,
                     summary: "身份探针失败：\(error.localizedDescription)",
                     weight: 12, critical: true, latencyMs: elapsed(started))
        }
    }

    // MARK: - Stage: token billing

    private func runBillingStage() async {
        let started = Date()
        do {
            let shortPrompt = "Reply with exactly: ok"
            let longPrompt = "Reply with exactly: ok\n\nReference text:" + String(repeating: " apple", count: 80)
            let shortResult = try await postChat(messages: [["role": "user", "content": shortPrompt]], maxTokens: 64)
            let longResult = try await postChat(messages: [["role": "user", "content": longPrompt]], maxTokens: 64)
            let ms = elapsed(started)
            guard (200..<300).contains(shortResult.status),
                  (200..<300).contains(longResult.status),
                  let shortObject = jsonObject(shortResult),
                  let longObject = jsonObject(longResult) else {
                addCheck("token_billing", title: "Token 计费一致性", status: .warn,
                         summary: "计费对照请求未全部成功（短请求 HTTP \(shortResult.status)，长请求 HTTP \(longResult.status)）",
                         weight: 18, critical: true, latencyMs: ms)
                return
            }
            let short = parseChat(shortObject)
            let long = parseChat(longObject)
            guard let shortUsage = short.usage, let longUsage = long.usage,
                  let shortPromptTokens = shortUsage.prompt, let longPromptTokens = longUsage.prompt else {
                addCheck("token_billing", title: "Token 计费一致性", status: .warn,
                         summary: "上游未返回 prompt_tokens，无法核验 Token 计费",
                         evidence: [
                            "短请求 usage：\(usageKeysLabel(short.usage))",
                            "长请求 usage：\(usageKeysLabel(long.usage))"
                         ],
                         weight: 18, critical: true, latencyMs: ms)
                return
            }

            let delta = longPromptTokens - shortPromptTokens
            var severe: [String] = []
            var warnings: [String] = []
            var notes: [String] = []
            notes.append("短 prompt_tokens=\(shortPromptTokens)，追加 80 个「 apple」后 prompt_tokens=\(longPromptTokens)，增量 \(delta)（常见预期 45–130）")

            if delta < 30 || delta > 240 {
                severe.append("Token 增量异常：追加 480 个字符后 prompt_tokens 仅变化 \(delta)，不符合真实分词预期")
            } else if delta < 45 || delta > 130 {
                warnings.append("Token 增量 \(delta) 偏离常见范围，可能是上游分词器差异")
            }

            for (label, usage) in [("短", shortUsage), ("长", longUsage)] {
                if let total = usage.total {
                    let prompt = usage.prompt ?? 0
                    let completion = usage.completion ?? 0
                    if total != prompt + completion {
                        severe.append("\(label)请求 usage 算术不一致：total_tokens=\(total)，prompt+completion=\(prompt + completion)")
                    }
                } else {
                    notes.append("\(label)请求未返回 total_tokens")
                }
                if let completion = usage.completion, completion > 24 {
                    if let reasoning = usage.reasoning, reasoning > 0 {
                        notes.append("\(label)请求 completion_tokens=\(completion)（其中 reasoning_tokens=\(reasoning)）")
                    } else {
                        notes.append("\(label)请求 completion_tokens=\(completion) 偏高（回答仅 ok）")
                    }
                }
            }
            notes.append("短回答：「\(truncate(short.content, 24))」；长回答：「\(truncate(long.content, 24))」")

            if !severe.isEmpty {
                addCheck("token_billing", title: "Token 计费一致性", status: .fail,
                         summary: severe.first ?? "Token 计费异常",
                         evidence: severe + warnings + notes,
                         weight: 18, critical: true, latencyMs: ms)
            } else if !warnings.isEmpty {
                addCheck("token_billing", title: "Token 计费一致性", status: .warn,
                         summary: warnings.first ?? "Token 增量偏离常见范围",
                         evidence: warnings + notes,
                         weight: 18, critical: true, latencyMs: ms)
            } else {
                addCheck("token_billing", title: "Token 计费一致性", status: .pass,
                         summary: "prompt_tokens 随文本长度合理增长（+\(delta)），usage 算术一致",
                         evidence: notes,
                         weight: 18, critical: true, latencyMs: ms)
            }
        } catch {
            addCheck("token_billing", title: "Token 计费一致性", status: .error,
                     summary: "计费探针失败：\(error.localizedDescription)",
                     weight: 18, critical: true, latencyMs: elapsed(started))
        }
    }

    // MARK: - Stage: stream

    private func runStreamStage() async {
        let started = Date()
        do {
            let messages: [[String: Any]] = [["role": "user", "content": "Reply with exactly: streaming-check"]]
            let nonStreamResult = try await postChat(messages: messages, maxTokens: 64, stream: false)
            let streamResult = try await postChat(messages: messages, maxTokens: 64, stream: true)
            let ms = elapsed(started)
            guard (200..<300).contains(nonStreamResult.status), let nonObject = jsonObject(nonStreamResult) else {
                addCheck("stream", title: "流式响应一致性", status: .warn,
                         summary: "非流式对照请求失败（HTTP \(nonStreamResult.status)）",
                         weight: 10, latencyMs: ms)
                return
            }
            guard (200..<300).contains(streamResult.status) else {
                addCheck("stream", title: "流式响应一致性", status: .warn,
                         summary: "流式请求被拒绝（\(describeHTTPFailure(streamResult))）",
                         weight: 10, latencyMs: ms)
                return
            }

            let nonStream = parseChat(nonObject)
            let sse = parseSSE(streamResult.text)
            var notes: [String] = ["content-type=\(streamResult.contentType.isEmpty ? "无" : streamResult.contentType)"]

            if sse.chunks == 0 {
                if let object = jsonObject(streamResult),
                   let choices = object["choices"] as? [[String: Any]],
                   choices.first?["message"] != nil {
                    addCheck("stream", title: "流式响应一致性", status: .fail,
                             summary: "请求 stream=true，但返回的是普通 JSON（假流式）",
                             evidence: ["响应不是 SSE data 事件流"],
                             weight: 10, latencyMs: ms)
                    return
                }
                addCheck("stream", title: "流式响应一致性", status: .fail,
                         summary: "未解析到 SSE 流式数据块",
                         evidence: ["响应片段：\(truncate(streamResult.text, 200))"] + notes,
                         weight: 10, latencyMs: ms)
                return
            }

            notes.append("收到 \(sse.chunks) 个 SSE chunk，结束标记 [DONE]=\(sse.done ? "有" : "无")")
            let streamTrimmed = normalizeText(sse.content)
            let nonStreamTrimmed = normalizeText(nonStream.content)
            if streamTrimmed.isEmpty {
                addCheck("stream", title: "流式响应一致性", status: .warn,
                         summary: "流式返回了 chunk，但未拼出文本内容",
                         evidence: notes,
                         weight: 10, latencyMs: ms)
                return
            }
            if streamTrimmed != nonStreamTrimmed {
                addCheck("stream", title: "流式响应一致性", status: .fail,
                         summary: "流式与非流式返回文本不一致（可能走了不同上游或模型）",
                         evidence: [
                            "流式：\(truncate(sse.content, 80))",
                            "非流式：\(truncate(nonStream.content, 80))"
                         ] + notes,
                         weight: 10, critical: true, latencyMs: ms)
                return
            }
            if let streamUsage = sse.usage, let normalUsage = nonStream.usage,
               let streamPrompt = streamUsage.prompt, let normalPrompt = normalUsage.prompt,
               abs(streamPrompt - normalPrompt) > 2 {
                addCheck("stream", title: "流式响应一致性", status: .warn,
                         summary: "流式 prompt_tokens=\(streamPrompt) 与非流式 \(normalPrompt) 不一致",
                         evidence: notes,
                         weight: 10, latencyMs: ms)
                return
            }
            if sse.usage == nil {
                notes.append("流式响应未包含 usage（部分兼容网关不支持 include_usage）")
            }
            if !streamResult.contentType.isEmpty, !streamResult.contentType.lowercased().contains("text/event-stream") {
                addCheck("stream", title: "流式响应一致性", status: .warn,
                         summary: "流式内容一致，但 Content-Type 不是 text/event-stream",
                         evidence: notes,
                         weight: 10, latencyMs: ms)
                return
            }
            addCheck("stream", title: "流式响应一致性", status: .pass,
                     summary: "SSE 流式内容与非流式一致（\(sse.chunks) 个 chunk）",
                     evidence: notes,
                     weight: 10, latencyMs: ms)
        } catch {
            addCheck("stream", title: "流式响应一致性", status: .error,
                     summary: "流式探针失败：\(error.localizedDescription)",
                     weight: 10, latencyMs: elapsed(started))
        }
    }

    // MARK: - Stage: structured output

    private func runStructuredStage() async {
        let started = Date()
        do {
            let nonce = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(6)).lowercased()
            let prompt = "Return ONLY a valid JSON object with exactly two keys: \"status\" set to \"ok\" and \"nonce\" set to \"\(nonce)\". Do not use markdown fences or add any explanation."
            let result = try await postChat(
                messages: [["role": "user", "content": prompt]],
                maxTokens: 256,
                extra: ["response_format": ["type": "json_object"]]
            )
            let ms = elapsed(started)
            guard (200..<300).contains(result.status) else {
                if result.status == 400 || result.status == 422 || result.status == 501 {
                    addCheck("structured", title: "JSON 结构化输出", status: .skip,
                             summary: "上游不支持 response_format（\(describeHTTPFailure(result))），跳过该项",
                             weight: 6, latencyMs: ms)
                } else {
                    addCheck("structured", title: "JSON 结构化输出", status: .warn,
                             summary: "结构化输出请求失败（\(describeHTTPFailure(result))）",
                             weight: 6, latencyMs: ms)
                }
                return
            }
            guard let object = jsonObject(result) else {
                addCheck("structured", title: "JSON 结构化输出", status: .warn,
                         summary: "响应不是 JSON，无法检查结构化输出",
                         weight: 6, latencyMs: ms)
                return
            }
            let outcome = parseChat(object)
            guard let json = extractJSONObject(from: outcome.content) else {
                addCheck("structured", title: "JSON 结构化输出", status: .fail,
                         summary: "未返回可解析的 JSON 对象",
                         evidence: ["回答片段：\(truncate(outcome.content, 120))"],
                         weight: 6, latencyMs: ms)
                return
            }
            let status = (json["status"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let returnedNonce = (json["nonce"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if status == "ok", (returnedNonce ?? "") == nonce {
                addCheck("structured", title: "JSON 结构化输出", status: .pass,
                         summary: "正确返回 status=ok 与随机 nonce=\(nonce)",
                         evidence: ["response_format=json_object 生效"],
                         weight: 6, latencyMs: ms)
            } else {
                addCheck("structured", title: "JSON 结构化输出", status: .fail,
                         summary: "JSON 内容不符合要求（status=\(status ?? "nil")，nonce=\(returnedNonce ?? "nil")）",
                         evidence: ["期望 nonce=\(nonce)"],
                         weight: 6, latencyMs: ms)
            }
        } catch {
            addCheck("structured", title: "JSON 结构化输出", status: .error,
                     summary: "结构化输出探针失败：\(error.localizedDescription)",
                     weight: 6, latencyMs: elapsed(started))
        }
    }

    // MARK: - Stage: tool calling

    private func runToolStage() async {
        let started = Date()
        do {
            let tool: [String: Any] = [
                "type": "function",
                "function": [
                    "name": "lookup_weather",
                    "description": "Look up the current weather for a city.",
                    "parameters": [
                        "type": "object",
                        "properties": ["city": ["type": "string", "description": "City name"]],
                        "required": ["city"]
                    ]
                ]
            ]
            let messages: [[String: Any]] = [[
                "role": "user",
                "content": "Call the lookup_weather tool for Shanghai. Do not answer in plain text."
            ]]
            let result = try await postChat(
                messages: messages,
                maxTokens: 256,
                extra: ["tools": [tool], "tool_choice": "auto"]
            )
            let ms = elapsed(started)
            guard (200..<300).contains(result.status) else {
                if result.status == 400 || result.status == 422 || result.status == 501 {
                    addCheck("tool", title: "工具调用", status: .skip,
                             summary: "上游未声明支持 tools（\(describeHTTPFailure(result))），跳过该项",
                             weight: 6, latencyMs: ms)
                } else {
                    addCheck("tool", title: "工具调用", status: .warn,
                             summary: "工具调用请求失败（\(describeHTTPFailure(result))）",
                             weight: 6, latencyMs: ms)
                }
                return
            }
            guard let object = jsonObject(result) else {
                addCheck("tool", title: "工具调用", status: .warn,
                         summary: "响应不是 JSON，无法检查工具调用",
                         weight: 6, latencyMs: ms)
                return
            }
            let outcome = parseChat(object)
            guard let call = outcome.toolCalls.first,
                  let function = call["function"] as? [String: Any],
                  let name = function["name"] as? String else {
                addCheck("tool", title: "工具调用", status: .fail,
                         summary: "未返回 tool_calls（可能不支持 function calling 或被改写）",
                         evidence: ["回答片段：\(truncate(outcome.content, 120))"],
                         weight: 6, latencyMs: ms)
                return
            }
            let arguments = (function["arguments"] as? String) ?? "\(function["arguments"] ?? "")"
            if name == "lookup_weather" {
                let lowerArgs = arguments.lowercased()
                let hasCity = lowerArgs.contains("shanghai") || arguments.contains("上海")
                if hasCity {
                    addCheck("tool", title: "工具调用", status: .pass,
                             summary: "正确返回 tool_call：lookup_weather，参数含 Shanghai",
                             evidence: ["arguments=\(truncate(arguments, 120))"],
                             weight: 6, latencyMs: ms)
                } else {
                    addCheck("tool", title: "工具调用", status: .warn,
                             summary: "工具名正确，但参数未包含 Shanghai：\(truncate(arguments, 100))",
                             weight: 6, latencyMs: ms)
                }
            } else {
                addCheck("tool", title: "工具调用", status: .warn,
                         summary: "返回了非预期工具名：\(name)",
                         evidence: ["arguments=\(truncate(arguments, 120))"],
                         weight: 6, latencyMs: ms)
            }
        } catch {
            addCheck("tool", title: "工具调用", status: .error,
                     summary: "工具调用探针失败：\(error.localizedDescription)",
                     weight: 6, latencyMs: elapsed(started))
        }
    }

    // MARK: - Stage: reasoning

    private func runReasoningStage() async {
        let started = Date()
        do {
            let first: [[String: Any]] = [[
                "role": "user",
                "content": "A bat and a ball cost $1.10 in total. The bat costs $1.00 more than the ball. How much does the ball cost in cents? Reply with only the number."
            ]]
            let firstResult = try await postChat(messages: first, maxTokens: 512)
            var evidence: [String] = []
            var correct = 0

            if (200..<300).contains(firstResult.status), let object = jsonObject(firstResult) {
                let answer = parseChat(object).content
                let numbers = extractNumbers(answer)
                let ok = numbers.contains(5) || numbers.contains(0.05)
                if ok { correct += 1 }
                evidence.append("球拍与球：\(truncate(answer, 80)) → \(ok ? "正确" : "未答对")")
            } else {
                evidence.append("球拍与球：请求失败（HTTP \(firstResult.status)）")
            }

            let second: [[String: Any]] = [[
                "role": "user",
                "content": "How many distinct ways can the letters of the word MISSISSIPPI be arranged? Reply with only the number."
            ]]
            let secondResult = try await postChat(messages: second, maxTokens: 512)
            if (200..<300).contains(secondResult.status), let object = jsonObject(secondResult) {
                let answer = parseChat(object).content
                let cleaned = answer.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: " ", with: "")
                let ok = cleaned.contains("34650")
                if ok { correct += 1 }
                evidence.append("MISSISSIPPI 排列：\(truncate(answer, 100)) → \(ok ? "正确" : "未答对")")
            } else {
                evidence.append("MISSISSIPPI 排列：请求失败（HTTP \(secondResult.status)）")
            }

            let ms = elapsed(started)
            switch correct {
            case 2:
                addCheck("reasoning", title: "推理能力探针", status: .pass,
                         summary: "两道经典推理题均答对",
                         evidence: evidence, weight: 10, latencyMs: ms)
            case 1:
                addCheck("reasoning", title: "推理能力探针", status: .warn,
                         summary: "仅答对 1/2 道推理题（可能是弱模型或降智）",
                         evidence: evidence, weight: 10, latencyMs: ms)
            default:
                addCheck("reasoning", title: "推理能力探针", status: .fail,
                         summary: "两道推理题均未答对（明显低于该类模型预期）",
                         evidence: evidence, weight: 10, latencyMs: ms)
            }
        } catch {
            addCheck("reasoning", title: "推理能力探针", status: .error,
                     summary: "推理探针失败：\(error.localizedDescription)",
                     weight: 10, latencyMs: elapsed(started))
        }
    }

    // MARK: - Report

    private func buildReport(started: Date) -> ModelVerificationReport {
        let totalLatency = elapsed(started)
        var weighted = 0.0
        var weightSum = 0.0
        for check in checks where check.weight > 0 && check.status != .skip && check.status != .error {
            let value: Double
            switch check.status {
            case .pass: value = 100
            case .warn: value = 55
            case .fail: value = 0
            default: value = 0
            }
            weighted += value * check.weight
            weightSum += check.weight
        }
        var score = weightSum > 0 ? Int((weighted / weightSum).rounded()) : 0
        let criticalFailures = checks.filter { $0.critical && $0.status == .fail }
        let allFailures = checks.filter { $0.status == .fail }
        let errorCount = checks.filter { $0.status == .error }.count
        let solidCount = checks.filter { $0.status == .pass || $0.status == .warn }.count

        let verdict: VerificationVerdict
        let summary: String
        if let fatalError, solidCount == 0 {
            verdict = .inconclusive
            summary = "检测未完成：\(fatalError)。请确认 API 地址、API Key 与模型名是否正确。"
        } else if !criticalFailures.isEmpty {
            verdict = .likelyFake
            let titles = criticalFailures.map(\.title).joined(separator: "、")
            summary = "发现高风险信号（\(titles)）：\(criticalFailures.first?.summary ?? "")"
        } else if let fatalError, solidCount < 2 {
            verdict = .inconclusive
            summary = "检测中断：\(fatalError)，可用证据不足。"
        } else if errorCount >= 3 && solidCount == 0 {
            verdict = .inconclusive
            summary = "多数探针请求失败，无法完成判定：\(checks.first(where: { $0.status == .error })?.summary ?? "")"
        } else if !allFailures.isEmpty || score < 80 {
            verdict = .suspicious
            if let first = allFailures.first {
                let titles = allFailures.map(\.title).joined(separator: "、")
                summary = "存在可疑项（\(titles)）：\(first.summary)"
            } else {
                summary = "综合得分偏低（\(score) 分），部分能力或协议探针与预期不符。"
            }
        } else {
            verdict = .authentic
            summary = "核心探针均通过：模型字段、身份、Token 计费与协议特征未发现明显掺水信号（\(score) 分）。"
        }
        if verdict == .inconclusive { score = 0 }

        return ModelVerificationReport(
            id: UUID().uuidString.lowercased(),
            siteID: config.siteID,
            siteName: config.siteName,
            model: config.model,
            endpoint: apiBase,
            keyLabel: config.keyLabel,
            suite: config.suite,
            testedAt: Date(),
            verdict: verdict,
            score: score,
            summary: summary,
            checks: checks,
            totalLatencyMs: totalLatency,
            modelReturned: modelReturned,
            promptTokens: promptTokens,
            completionTokens: completionTokens,
            totalTokens: totalTokens,
            note: "黑盒探针只能基于本次响应特征提供风险证据，不能作为密码学证明；异常结果建议复测或切换站点对照。"
        )
    }

    private func addCheck(
        _ id: String,
        title: String,
        status: ProbeStatus,
        summary: String,
        evidence: [String] = [],
        weight: Double,
        critical: Bool = false,
        latencyMs: Int? = nil
    ) {
        checks.append(VerificationCheck(
            id: id,
            title: title,
            status: status,
            summary: summary,
            evidence: evidence,
            weight: weight,
            critical: critical,
            latencyMs: latencyMs
        ))
    }

    private func elapsed(_ start: Date) -> Int {
        max(0, Int(Date().timeIntervalSince(start) * 1000))
    }

    // MARK: - Parsing helpers

    private struct HTTPResult {
        let status: Int
        let data: Data
        let headers: [AnyHashable: Any]

        var text: String { String(data: data, encoding: .utf8) ?? "" }

        var contentType: String {
            for (key, value) in headers where (key as? String)?.lowercased() == "content-type" {
                return "\(value)"
            }
            return ""
        }
    }

    private struct UsageNumbers {
        var prompt: Int?
        var completion: Int?
        var total: Int?
        var cached: Int?
        var reasoning: Int?
        var keys: [String]
        var raw: [String: Any]
    }

    private struct ChatOutcome {
        let content: String
        let model: String?
        let usage: UsageNumbers?
        let raw: [String: Any]
        let message: [String: Any]?
        let toolCalls: [[String: Any]]
        let systemFingerprint: String?
        let objectName: String?
        let responseID: String?
    }

    private struct SSEOutcome {
        var content: String = ""
        var usage: UsageNumbers?
        var chunks: Int = 0
        var done: Bool = false
        var model: String?
    }

    private func jsonObject(_ result: HTTPResult) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: result.data)) as? [String: Any]
    }

    private func intValue(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let int = value as? Int { return int }
        if let double = value as? Double { return Int(double) }
        if let string = value as? String { return Int(string) }
        return nil
    }

    private func extractUsage(from object: [String: Any]) -> UsageNumbers? {
        guard let usage = object["usage"] as? [String: Any] else { return nil }
        let prompt = intValue(usage["prompt_tokens"]) ?? intValue(usage["input_tokens"])
        let completion = intValue(usage["completion_tokens"]) ?? intValue(usage["output_tokens"])
        let total = intValue(usage["total_tokens"])
        var reasoning: Int?
        if let details = usage["completion_tokens_details"] as? [String: Any] {
            reasoning = intValue(details["reasoning_tokens"])
        }
        var cached: Int?
        if let details = usage["prompt_tokens_details"] as? [String: Any] {
            cached = intValue(details["cached_tokens"])
        }
        if cached == nil {
            cached = intValue(usage["cache_read_input_tokens"]) ?? intValue(usage["cache_read"])
        }
        return UsageNumbers(
            prompt: prompt,
            completion: completion,
            total: total,
            cached: cached,
            reasoning: reasoning,
            keys: usage.keys.sorted(),
            raw: usage
        )
    }

    private func parseChat(_ object: [String: Any]) -> ChatOutcome {
        let choices = object["choices"] as? [[String: Any]] ?? []
        let first = choices.first
        let message = first?["message"] as? [String: Any]
        let toolCalls = message?["tool_calls"] as? [[String: Any]] ?? []
        return ChatOutcome(
            content: extractContent(from: message),
            model: object["model"] as? String,
            usage: extractUsage(from: object),
            raw: object,
            message: message,
            toolCalls: toolCalls,
            systemFingerprint: object["system_fingerprint"] as? String,
            objectName: object["object"] as? String,
            responseID: object["id"] as? String
        )
    }

    private func extractContent(from message: [String: Any]?) -> String {
        guard let message else { return "" }
        if let string = message["content"] as? String { return string }
        if let blocks = message["content"] as? [[String: Any]] {
            return blocks.compactMap { block -> String? in
                if let text = block["text"] as? String { return text }
                if let text = block["content"] as? String { return text }
                return nil
            }.joined(separator: "\n")
        }
        return ""
    }

    private func finishReason(of object: [String: Any]) -> String? {
        guard let choices = object["choices"] as? [[String: Any]] else { return nil }
        return choices.first?["finish_reason"] as? String
    }

    private func parseSSE(_ text: String) -> SSEOutcome {
        var outcome = SSEOutcome()
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
            if payload == "[DONE]" {
                outcome.done = true
                continue
            }
            guard let data = payload.data(using: .utf8),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                continue
            }
            outcome.chunks += 1
            if outcome.model == nil { outcome.model = object["model"] as? String }
            if let usage = extractUsage(from: object) {
                outcome.usage = usage
            }
            if let choices = object["choices"] as? [[String: Any]], let first = choices.first {
                if let delta = first["delta"] as? [String: Any] {
                    if let content = delta["content"] as? String {
                        outcome.content += content
                    }
                }
                if let message = first["message"] as? [String: Any], let content = message["content"] as? String {
                    outcome.content += content
                }
            }
        }
        return outcome
    }

    private func extractJSONObject(from text: String) -> [String: Any]? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start <= end else {
            return nil
        }
        let sub = String(text[start...end])
        guard let data = sub.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private func extractNumbers(_ text: String) -> [Double] {
        guard let regex = try? NSRegularExpression(pattern: #"\d+(?:\.\d+)?"#) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            Double(ns.substring(with: match.range))
        }
    }

    private func describeHTTPFailure(_ result: HTTPResult) -> String {
        if let message = extractAPIMessage(result), !message.isEmpty {
            return "HTTP \(result.status)：\(truncate(message, 160))"
        }
        let snippet = truncate(result.text, 140)
        return snippet.isEmpty ? "HTTP \(result.status)" : "HTTP \(result.status)：\(snippet)"
    }

    private func extractAPIMessage(_ result: HTTPResult) -> String? {
        guard let object = jsonObject(result) else { return nil }
        if let error = object["error"] as? [String: Any], let message = error["message"] as? String {
            return message
        }
        if let error = object["error"] as? String { return error }
        if let message = object["message"] as? String { return message }
        if let detail = object["detail"] as? String { return detail }
        return nil
    }

    private func usageKeysLabel(_ usage: UsageNumbers?) -> String {
        guard let usage, !usage.keys.isEmpty else { return "无 usage" }
        return usage.keys.joined(separator: ", ")
    }

    private func truncate(_ text: String, _ maxLength: Int) -> String {
        let collapsed = text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if collapsed.count <= maxLength { return collapsed }
        return String(collapsed.prefix(maxLength)) + "…"
    }

    private func normalizeText(_ text: String) -> String {
        text.lowercased().components(separatedBy: .whitespacesAndNewlines).joined()
    }

    // MARK: - Model & vendor matching

    private enum ModelFamily: String {
        case openai, anthropic, google, deepseek, alibaba, xai, meta, other, unknown

        var title: String {
            switch self {
            case .openai: return "OpenAI"
            case .anthropic: return "Anthropic"
            case .google: return "Google"
            case .deepseek: return "DeepSeek"
            case .alibaba: return "Alibaba"
            case .xai: return "xAI"
            case .meta: return "Meta"
            case .other: return "其他厂商"
            case .unknown: return "未知"
            }
        }
    }

    private var expectedFamily: ModelFamily {
        let name = normalizeModel(config.model)
        if name.contains("claude") { return .anthropic }
        if name.contains("gemini") { return .google }
        if name.contains("deepseek") { return .deepseek }
        if name.contains("qwen") || name.contains("qwq") || name.contains("tongyi") || name.contains("kimi") { return .alibaba }
        if name.contains("grok") { return .xai }
        if name.contains("llama") { return .meta }
        if name.contains("gpt") || name.contains("codex") || name.contains("chatgpt")
            || name.hasPrefix("o1") || name.hasPrefix("o3") || name.hasPrefix("o4") {
            return .openai
        }
        return .unknown
    }

    private func normalizeModel(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("models/") {
            text = String(text.dropFirst("models/".count))
        }
        if let slash = text.lastIndex(of: "/") {
            text = String(text[text.index(after: slash)...])
        }
        return text
    }

    private func stripDateSuffix(_ text: String) -> String {
        guard let range = text.range(of: #"-(19|20)\d{2}-?\d{2}-?\d{2}$"#, options: .regularExpression) else {
            return text
        }
        return String(text[..<range.lowerBound])
    }

    private func modelNamesMatch(_ lhs: String, _ rhs: String) -> Bool {
        let left = stripDateSuffix(normalizeModel(lhs))
        let right = stripDateSuffix(normalizeModel(rhs))
        if left == right { return true }
        if left.hasPrefix(right + "-") || left.hasPrefix(right + "@") || left.hasPrefix(right + ":") { return true }
        return false
    }

    private func identityVendor(from answer: String) -> ModelFamily? {
        let text = answer.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = text.trimmingCharacters(in: CharacterSet(charactersIn: " .。!！,，\"'“”‘’"))
        if cleaned == "other" || cleaned == "unknown" || cleaned == "其他" { return nil }
        let mapping: [(ModelFamily, [String])] = [
            (.deepseek, ["deepseek", "深度求索"]),
            (.anthropic, ["anthropic", "claude"]),
            (.openai, ["openai", "chatgpt"]),
            (.google, ["google", "gemini", "deepmind", "谷歌"]),
            (.alibaba, ["alibaba", "qwen", "tongyi", "阿里", "通义", "千问"]),
            (.xai, ["xai", "grok"]),
            (.meta, ["meta", "llama"]),
            (.other, ["字节", "豆包", "doubao", "bytedance", "百度", "文心", "ernie", "月之暗面", "kimi", "moonshot", "智谱", "zhipu", "glm", "腾讯", "混元", "hunyuan", "minimax", "零一万物"])
        ]
        for (family, keywords) in mapping where keywords.contains(where: { text.contains($0) }) {
            return family
        }
        return nil
    }
}

private enum VerifierError: LocalizedError {
    case invalidURL
    case network(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "API 地址格式无效"
        case .network(let message):
            return message
        }
    }
}