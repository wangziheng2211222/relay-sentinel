import Foundation
import AppKit

/// 生成一段可直接粘贴给 Codex 的提示词：让它探测当前站点并输出一个可导入的 `.relayadapter.json` 适配文件。
/// 不需要 RelaySentinel 源码，也不需要修改或重新编译应用。
enum CodexSupportPrompt {
    // MARK: - Public

    static func make(site: RelaySite) -> String {
        make(
            siteName: site.name,
            baseURL: site.normalizedBaseURL,
            capabilities: site.capabilities,
            providerType: site.providerType
        )
    }

    static func make(
        siteName: String,
        baseURL: String,
        capabilities: SiteCapabilities?,
        providerType: ProviderType? = nil,
        probeMessage: String? = nil
    ) -> String {
        let name = siteName.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let total = SiteCapabilityKey.allCases.count

        var lines: [String] = []
        lines.append("请为 macOS 应用「中转站钱包保镖（RelaySentinel）」生成一个自定义适配文件（`.relayadapter.json`），让应用导入这个文件后就能读取下面这个中转站的余额、用量、模型价格和 API Key。")
        lines.append("")
        lines.append("**不需要 RelaySentinel 源码，不要修改或新建任何 Swift 项目文件，也不要尝试构建应用。** 你只需要做只读探测，然后把一个符合下方格式的 JSON 文件保存到工作区并告诉我路径。")
        lines.append("")
        lines.append("## 目标站点")
        lines.append("- 名称：\(name.isEmpty ? "（未命名）" : name)")
        lines.append("- 地址：\(url)")

        if let caps = capabilities {
            lines.append("- 当前探测结果：\(caps.architecture.displayName)（\(caps.isSupported ? "已识别" : "未识别 / 暂不支持")）")
            if let title = caps.siteTitle, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("- 站点标题：\(title)")
            }
            if let version = caps.version, !version.isEmpty {
                lines.append("- 站点版本：\(version)")
            }
            let supportedNames = SiteCapabilityKey.allCases.filter { caps.supported.contains($0) }.map(\.title)
            let missingNames = caps.missingKeys.map(\.title)
            lines.append("- 已探测可用接口（\(caps.supported.count)/\(total)）：\(supportedNames.isEmpty ? "无" : supportedNames.joined(separator: "、"))")
            lines.append("- 缺失或降级接口：\(missingNames.isEmpty ? "无" : missingNames.joined(separator: "、"))")
            if caps.warnings.isEmpty {
                lines.append("- 探测告警：无")
            } else {
                lines.append("- 探测告警：")
                for warning in caps.warnings {
                    lines.append("  - \(warning)")
                }
            }
            lines.append("- 登录页路径：\(caps.loginPath)")
        } else {
            lines.append("- 当前探测结果：尚未探测（没有能力信息）")
        }
        if let providerType {
            lines.append("- 当前保存的适配器类型：\(providerType.displayName)")
        }
        if let probeMessage = probeMessage?.trimmingCharacters(in: .whitespacesAndNewlines), !probeMessage.isEmpty {
            lines.append("- 探测返回消息：\(probeMessage)")
        }
        lines.append("")

        lines.append("## 工作流程")
        lines.append("1. 先检查工作区里是否已有这个站点的探测报告或响应样例（例如 `outputs/*probe-report*.md`、`*-probe-report.md`、`outputs/*.json`）。有就直接读取复用，不要重复探测。")
        lines.append("2. 只做只读探测：用 curl 或等价方式访问目标站点的公开接口和首页/前端 JS，确认公开路由。不要提交登录表单，不要读取/导出我的 Cookie、API Key 或 localStorage，也不要把任何密钥写进文件。")
        lines.append("3. 如果工作区里已有我提供的登录态（Cookie、令牌）或脱敏后的接口响应样例，可以用它们只读调用接口来确认登录后的字段结构；如果拿不到登录后响应，不要猜测字段：只把已经确认的能力写进 `capabilities`，并在最终回复里明确列出还缺哪些接口的响应样例（例如余额、用量、模型价格、Token 列表），等我补充后再更新文件。")
        lines.append("4. 把适配文件保存为 `outputs/<id>.relayadapter.json`（UTF-8 JSON），用 `python3 -m json.tool` 或等价方式确认是合法 JSON，并尽量用 `node` 或 JavaScript 核心（如果本机有）检查 `mapping` 是合法 JavaScript、`typeof map === 'function'`。")
        lines.append("")

        lines.append("## 适配文件格式（schemaVersion = 1）")
        lines.append("```json")
        lines.append("{")
        lines.append("  \"schemaVersion\": 1,")
        lines.append("  \"id\": \"site-slug\",")
        lines.append("  \"name\": \"站点显示名\",")
        lines.append("  \"description\": \"可选说明\",")
        lines.append("  \"match\": { \"hosts\": [\"example.com\"], \"titleContains\": \"可选\" },")
        lines.append("  \"auth\": {")
        lines.append("    \"type\": \"cookie\",              // cookie（默认）| bearer | header")
        lines.append("    \"cookieName\": \"session_id\",     // type=cookie 时必填")
        lines.append("    \"loginPath\": \"/auth/login\",")
        lines.append("    \"localUserKey\": \"user\",         // 可选：登录后 localStorage 里用户 JSON 的键名")
        lines.append("    \"userIdHeaders\": [\"X-User-Id\"], // 可选：把 user.id 带到这些请求头")
        lines.append("    \"cookieIsRotating\": false,")
        lines.append("    \"localUserIDRequired\": false,")
        lines.append("    \"tokenStorageKey\": \"token\",     // type=bearer/header 时：localStorage 键名")
        lines.append("    \"headerName\": \"Authorization\",  // type=bearer/header 时：请求头名")
        lines.append("    \"headerPrefix\": \"Bearer \"      // type=bearer 默认 \"Bearer \"，type=header 默认空")
        lines.append("  },")
        lines.append("  \"headers\": { \"X-Example\": \"value\" }, // 可选：所有请求的静态头，不要写 Cookie/Authorization")
        lines.append("  \"apiBaseURL\": \"/v1\",             // 可选：验真面板的 OpenAI 兼容地址，默认 站点地址+/v1")
        lines.append("  \"capabilities\": [\"profile\", \"usageStats\", \"usageModels\", \"usageTrend\", \"keys\", \"pricingCatalog\", \"availableGroups\", \"groupRates\", \"orders\"],")
        lines.append("  \"requests\": {")
        lines.append("    \"profile\": {")
        lines.append("      \"method\": \"GET\",")
        lines.append("      \"path\": \"/api/user/developer-dashboard\",")
        lines.append("      \"query\": { \"since\": \"{{monthStart}}\" }, // 可选；值可用字符串/数字/布尔")
        lines.append("      \"headers\": { \"X-Custom\": \"1\" },     // 可选")
        lines.append("      \"body\": \"{\\\"page\\\":1}\",           // 可选 POST JSON 文本")
        lines.append("      \"requiresAuth\": true,               // 默认 true")
        lines.append("      \"required\": false,                  // 默认 false；true 时失败直接中止同步")
        lines.append("      \"quick\": true,                      // 可选：轻量余额快刷只请求带 quick 的请求")
        lines.append("      \"forEach\": {                        // 可选：对另一个请求返回的列表逐项请求")
        lines.append("        \"source\": \"tokens\",")
        lines.append("        \"arrayPath\": \"data.items\",")
        lines.append("        \"keyField\": \"id\"                 // 默认 id；path/query/body 里用 {{item}} 引用")
        lines.append("      },")
        lines.append("      \"pagination\": {                     // 可选：自动翻页并把每页列表合并成数组")
        lines.append("        \"pageParam\": \"page\", \"start\": 1,")
        lines.append("        \"sizeParam\": \"page_size\", \"size\": 100,")
        lines.append("        \"maxPages\": 10, \"itemsPath\": \"data.items\"")
        lines.append("      }")
        lines.append("    }")
        lines.append("  },")
        lines.append("  \"mapping\": \"function map(responses, ctx) { return { profile: { balance: 0 } }; }\"")
        lines.append("}")
        lines.append("```")
        lines.append("字段说明（下面示例里的 `//` 注释只用于说明，生成文件时请写合法 JSON、不要带注释）：")
        lines.append("- `requests` 里的每个请求都会被应用执行；`responses.<请求名>` 传给 `map`：成功是 `{ok:true, status:200, data:<解析后的 JSON 或字符串>}`，HTTP 失败是 `{ok:false, status:错误码, error:\"消息\", data:...}`；返回 401 时应用会自动当作登录失效处理。")
        lines.append("- 带 `pagination` 的请求，`data` 是合并后的数组，另外带 `truncated`、`pages`；带 `forEach` 的请求，`data` 是数组：`[{item:<id>, ok, status, data, error}]`。")
        lines.append("- URL / query / body 可使用模板变量：`{{now}}`、`{{nowMs}}`、`{{todayStart}}`、`{{weekStart}}`、`{{monthStart}}`、`{{todayStartMs}}`、`{{monthStartMs}}`、`{{nowISO}}`、`{{todayISO}}`、`{{monthStartISO}}`、`{{todayDate}}`、`{{monthStartDate}}`、`{{timeZone}}`，以及 forEach 里的 `{{item}}`。`weekStart` 是近 7 天起点（今天往前 6 天），`monthStart` 是近 30 天起点（今天往前 29 天）。")
        lines.append("- `mapping` 必须定义 `function map(responses, ctx) { ... }` 并返回一个 JSON 对象。脚本在系统 JavaScriptCore 中本地运行，没有网络、文件或系统 API，不能使用 `fetch`/`XMLHttpRequest`；所有网络请求只能写在 `requests` 里。")
        lines.append("- 可用全局辅助函数：`rsPick(obj, 'a.b[0].c', default)`、`rsNum(v, default)`、`rsInt(v, default)`、`rsStr(v, default)`、`rsBool(v, default)`、`rsArr(v)`、`rsDateMs(v)`。`ctx` 包含 `now`/`nowMs`/`todayStart`/`weekStart`/`monthStart`/`nowISO`/`todayISO`/`monthStartISO`/`todayDate`/`monthStartDate`/`timeZone`/`site{id,name,baseURL,host}`。")
        lines.append("- `capabilities` 必须包含 `\"profile\"`；只声明确实能读到数据的能力，不支持的能力不要声明且映射结果里不要返回对应字段。")
        lines.append("")

        lines.append("## `map(responses, ctx)` 必须返回的归一化结构")
        lines.append("```js")
        lines.append("{")
        lines.append("  profile: {")
        lines.append("    accountLabel: \"用户名或邮箱（可选）\",")
        lines.append("    balance: 12.34,                 // 必填数字，单位 USD/站点余额")
        lines.append("    frozenBalance: 0,               // 可选")
        lines.append("    totalRecharged: 0,              // 可选")
        lines.append("    createdAt: \"2026-01-01T00:00:00Z\" // 可选，ISO 字符串或时间戳")
        lines.append("  },")
        lines.append("  usage: {                            // 有 usageStats / usageModels / usageTrend 时返回")
        lines.append("    allTime: { requests: 0, inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0, totalTokens: 0, standardCost: 0, actualCost: 0 },")
        lines.append("    today: { /* 同上字段 */ },")
        lines.append("    ranges: { \"today\": {/*同上*/}, \"week\": {...}, \"month\": {...}, \"all\": {...} },")
        lines.append("    models: { \"today\": [{ model: \"gpt-4o\", requests: 0, inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0, totalTokens: 0, standardCost: 0, actualCost: 0 }], \"week\": [], \"month\": [], \"all\": [] },")
        lines.append("    trend: [{ date: \"2026-12-20\", standardCost: 0, actualCost: 0, requests: 0, totalTokens: 0 }]")
        lines.append("  },")
        lines.append("  prices: [{                          // 有 pricingCatalog 时返回")
        lines.append("    model: \"gpt-4o\", platform: \"openai\", billingMode: \"token\", currency: \"USD\",")
        lines.append("    isBasePrice: true, groupId: 1, groupName: \"default\", effectiveRate: 1,")
        lines.append("    input: 2.5, output: 10, cacheRead: 0.25, cacheWrite: 0, cacheWrite1h: 0,")
        lines.append("    longContextThreshold: null, longContext: null,")
        lines.append("    callUnitPrice: null, callDescription: null, note: \"\"")
        lines.append("  }],                                 // input/output 等必须是 USD / 1M tokens；按次计费用 callUnitPrice")
        lines.append("  pricingGroups: [{ id: 1, name: \"default\", platform: \"\", effectiveRate: 1 }], // 可选")
        lines.append("  userGroups: [{ id: 1, name: \"default\", platform: \"\", rateMultiplier: 1, keyNames: [] }], // 可选")
        lines.append("  keys: [{                            // 有 keys 时返回")
        lines.append("    id: 1, name: \"我的 Key\", rawKey: \"sk-...\", maskedKey: \"sk-****1234\",")
        lines.append("    groupId: 1, groupName: \"default\", platform: \"\", rateMultiplier: 1, status: \"active\"")
        lines.append("  }],                                 // rawKey 只在站点接口确实返回明文 Key 时填，否则省略")
        lines.append("  orders: [{                          // 有 orders 时返回；没有订单接口就省略整个字段")
        lines.append("    id: 1, amount: 10, payAmount: 10, bonusAmount: 0, currency: \"CNY\",")
        lines.append("    paymentType: \"alipay\", outTradeNo: \"...\", status: \"COMPLETED\",")
        lines.append("    createdAt: \"2026-12-01T10:00:00Z\", completedAt: \"2026-12-01T10:01:00Z\", refundAmount: 0")
        lines.append("  }]")
        lines.append("}")
        lines.append("```")
        lines.append("注意：")
        lines.append("- 金额统一换算：如果接口返回的是站点额度/quota/credits，先换算成 USD 再填 `balance`/`actualCost` 等（例如 quota ÷ 500000，或按站点公开的汇率；换算规则写在 `description` 里）。")
        lines.append("- 标记了 `quick: true` 的请求在轻量余额快刷时可能单独执行，此时其他 `responses` 不存在；`map` 里对可选 response 必须先用 `responses.xxx && responses.xxx.ok` 判断。如果不想处理，就不要写 `quick: true`。")
        lines.append("- 不要编造字段值；接口返回 401/403 的字段先不要声明对应能力。")
        lines.append("")

        lines.append("## 约束")
        lines.append("- 只读公开探测 + 使用我明确提供的登录态样例；不修改任何系统文件，不安装依赖，不提交登录表单。")
        lines.append("- 不把任何 Cookie、Token、API Key 明文写进适配文件或报告；`rawKey` 必须来自接口运行时返回的明文 Key。")
        lines.append("- 适配文件必须能通过：合法 JSON、`schemaVersion: 1`、`id` 只含字母数字点和下划线连字符、`capabilities` 含 `profile`、`function map(responses, ctx)` 可解析。")
        lines.append("")

        lines.append("## 完成后回复")
        lines.append("第一行固定为：`适配文件=<保存的绝对路径>`；然后简短写：")
        lines.append("- 站点实际架构与确认到的公开 / 登录后接口；")
        lines.append("- 适配文件启用了哪些能力（对应 `capabilities`），哪些能力未启用或待确认；")
        lines.append("- 如果无法确认登录后字段：明确列出需要我补充的脱敏响应样例或登录方式；不要猜测后声称已完成；")
        lines.append("- 我在应用里的操作：设置页 → 接口详情 → 导入适配文件 → 重新登录（如需要）。")
        return lines.joined(separator: "\n")
    }

    /// 复制到系统剪贴板。调用方自行提示（Toast）。
    @MainActor
    @discardableResult
    static func copyToPasteboard(site: RelaySite) -> String {
        let prompt = make(site: site)
        copyToPasteboard(prompt: prompt)
        return prompt
    }

    @MainActor
    static func copyToPasteboard(
        siteName: String,
        baseURL: String,
        capabilities: SiteCapabilities?,
        providerType: ProviderType? = nil,
        probeMessage: String? = nil
    ) {
        let prompt = make(
            siteName: siteName,
            baseURL: baseURL,
            capabilities: capabilities,
            providerType: providerType,
            probeMessage: probeMessage
        )
        copyToPasteboard(prompt: prompt)
    }

    @MainActor
    private static func copyToPasteboard(prompt: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(prompt, forType: .string)
    }
}