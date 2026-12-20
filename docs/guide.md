# 中转站钱包保镖使用与开发指南

## 它能做什么

- **全站汇总**：在总览底部展开「累计统计」，切换到「全部站点」，可按币种查看已完成充值的实付，扣除订单已记录的退款，赠送额度不计入实付。总消费按各站累计实际扣费相加。各消费站点均有可用人民币充值记录时，另显示按各站实付与到账比例折算的人民币估算值。两项分别显示覆盖站数，可点「刷新全部」同步已登录站点。
- **当前余额**：菜单栏常驻余额，主窗口总览展示余额、今日已用、近 7 天日均、预计可用天数、今日/近 7 天/近 30 天/全部区间消耗。
- **历史充值**：只统计状态为 `COMPLETED`（已完成）的充值订单，汇总实付金额、到账金额、赠送金额，并列出每笔充值记录。
- **累计消费**：累计实际消耗、标准价、累计请求数、总 Tokens，以及近 14 天每日消耗趋势。
- **模型消费与单价**：按今日 / 近 7 天 / 近 30 天 / 全部查看每个模型的实际花费、占比、请求次数、Tokens、综合单价；表格直接展示当前**每百万 Token 的输入 / 输出 / 缓存读单价**，按次计费模型显示单次价格；价格按站点标价币种显示（USD / CNY）。点击任意模型行可查看你的分组价、基准价、官方参考价、长上下文价和其他可用分组，并可一键「验真此模型」。
- **模型验真**：输入（或自动填入）API 请求地址和 Key，通过黑盒探针检测模型是否被替换、降智、后端异源或虚报 Token 计费；结果保存为本地报告。
- **余额快刷**：默认每 1 分钟用自动发现的 API Key 发一个轻量请求核对余额；不刷新完整用量、不轮换登录会话。
- **多站横向对比**：把多个中转站按实测每百万 Token 成本排序，比较「标称倍率」与「实际扣费率」，并提供 ChatGPT 官方订阅对比（Plus / Pro 100 / Pro 200 / Pro 500 的月额度、月 Token 与每百万 Token 均价）和同模型跨站矩阵。
- **余额预警**：低于阈值时发系统通知（同一站点 6 小时内不重复提醒），并在应用内提示；完整同步频率可选 1 / 5 / 15 / 30 / 60 分钟或仅手动。
- **站点能力探测 + 适配器**：添加或配置站点时自动探测站点架构（Sub2API 经典版 / 新版、New API、Veloera、One API / One Hub / Done Hub）与 11 项接口能力；适配器按探测结果选择端点、字段映射与降级策略。旧版保存的站点启动后会自动补探测，设置页可查看能力清单并随时重新探测。遇到未识别或接口读不了的站点，可点击「复制 Codex 提示词」，让 Codex 只读探测站点并生成 `.relayadapter.json` 适配文件，回到应用点「导入适配文件」即可适配，不需要源码或重新编译；提示词也兼容源码项目，可让 Codex 直接补上该站点的探测与适配器。
- **自定义适配文件**：添加站点时可选择 `.relayadapter.json` 预加载（自动填充地址和名称并跳过公共探测）；已有站点在设置页能力面板点「导入适配文件」即可切换为自定义适配器。适配文件定义登录方式、请求、分页 / 批量请求和字段映射，应用本地执行映射并归一化到统一的余额、用量、模型价格、API Key 和订单模型。
- **多站点基座**：`RelayProvider` 协议把「站点认证 + 数据抓取 + 归一化模型 + 轻量余额检查」隔离；同架构站点只需在「站点与设置」里填写站点地址，无需写代码；接入全新架构只需新增一个适配器并补探测指纹。

## 安装与首次使用

1. 按[下载与安装](../README.md#下载与安装)获取 ZIP，解压后把「中转站钱包保镖」拖到「应用程序」。
2. 应用是本地 ad-hoc 签名（未做 Apple 公证），首次打开如被拦截，前往「系统设置 → 隐私与安全性」，点击「仍要打开」。
3. 打开后点击 **「添加中转站」**，填入站点网址并保存，应用会自动识别站点架构并打开站点的登录页；登录成功后窗口会自动关闭并开始同步。完整同步会同时做三件事：拉取余额 / 用量 / 模型 / 订单 / 价格，从 `/keys` 自动发现你的 API Key 并只写入本机凭证库，推导 OpenAI 兼容的 API 地址（`站点根地址 + /v1`）供模型验真自动填入。
4. 之后余额会显示在菜单栏，快速余额检查会按设定的频率自动核对。

> 站点的 `refresh_token` 是一次性轮换的：每次换取 access token 都会换新令牌。中转站钱包保镖使用独立的应用内登录会话（非持久化 WKWebView），并把最新 `refresh_token` 存在本机应用数据目录的凭证库中（仅当前用户可读），不会去动你浏览器里的登录状态。应用会复用未过期的 access token，只有过期或接口返回 401 时才刷新一次，尽量减少令牌轮换。请不要把应用内的令牌复制给其他客户端同时使用，否则可能互相踢下线。
>
> 如果登录页无法加载，可在登录窗口底部点「手动导入 Token」，按提示从浏览器开发者工具中读取 `localStorage.refresh_token` 临时兜底；导入后浏览器端的旧 refresh token 会失效，浏览器里可能需要重新登录。

## v1.2 新功能：站点能力探测 + 适配器

### 1. 自动探测站点架构与能力

- 在「添加中转站」输入站点地址后，自动并行探测公开配置、首页标题与 11 项业务接口；不需要先填 Key，也不会读取或上传登录凭证。
- 探测只根据 HTTP 响应判断：`2xx` 或 `400/401/403/405/429` 视为接口存在，`404/410/501` 视为缺失，`5xx` 或超时会在设置页列出告警。
- 架构识别：
  - **Sub2API 经典版**：`/api/v1/settings/public` 符合 Sub2API 特征，且 `/pricing/models` 存在；
  - **Sub2API 新版**：同属 Sub2API 家族，但 `/pricing/models` 不存在，分组倍率改由 `/groups/available` 与 `/groups/rates` 提供；若检测到 `/groups/{id}/model-pricing`，则按可用分组读取模型目录与实付价；
  - **New API**：`GET /api/status` 返回 New API 特征字段（`quota_per_unit`、`quota_display_type`、`usd_exchange_rate`、`log_max_range_days`、`server_address` 等）；账户资料走 `/api/user/self`，用量走 `/api/data/self`，标价与分组倍率走 `/api/pricing`，登录态用 HttpOnly Cookie `new_api_refresh` 换取访问令牌；
  - **Veloera**：`/api/status` 只带 New API 家族基础字段，但命中 Veloera 独有字段（`min_topup`、`check_in_enabled`、`enable_online_topup`、`idcflare_oauth` 等）；与 New API 共用账户 / 用量 / 标价接口，但登录态是 `session` Cookie，并且每个请求都要带与登录用户一致的 `Veloera-User` 用户 ID 头；Token 列表直接返回明文 Key；
  - **One Hub / Done Hub**：命中 One API 分支独有字段（One Hub 的 `PaymentUSDRate`、`UserInvoiceMonth`、`UptimeDomain` 等；Done Hub 的 `max_log_query_days`、`quota_remind_threshold`、`builtin_chat_enabled` 等），或字段无法区分时通过 `/api/available_model` 探测确认；用量来自 `/api/log/self`，标价与分组倍率走 `/api/available_model` 与 `/api/user_group_map`；
  - **原版 One API**：`/api/status` 仅有基础字段，且没有 New API 的 `POST /api/user/auth/refresh`、也没有 `/api/available_model`；登录态是 `session` Cookie，用量来自 `/api/log/self`，没有标价、分组倍率与订单接口；
  - **未识别架构**：不符合已支持特征；仍允许保存并打开登录页，但设置页会明确提示，需等待后续适配器支持。
- 名称可选，默认使用检测到的站点标题或域名。保存登录后，可在「站点与设置」底部展开接口详情。

### 2. 适配器按能力选择端点与降级

- `RelayProvider` / `ProviderRegistry.provider(for site:)` 会把站点保存的能力探测结果注入适配器；探测过能力的站点只请求确实存在的接口，未探测的旧站点保留全能力 + 可选接口容错路径。
- 新版 Sub2API 缺失标价表时自动跳过 `/pricing/models`，改用分组接口补齐分组名称与用户专属倍率；如果站点提供 `/groups/{id}/model-pricing`，则并发读取各可用分组的模型报价，按 `effective_rate_multiplier`（图片 / 视频独立倍率优先）计算实付价，并保留官方参考价（USD）与长上下文阶梯。
- 可选接口降级：
  - 总览接口缺失 → 用区间用量兜底总览与今日数据；
  - 区间用量 / 模型明细接口各自缺失 → 只降级对应字段；
  - Key 列表、订单、趋势接口缺失 → 对应区域为空，仍不影响余额与消耗同步；
  - 未识别架构 → 同步前直接给出配置错误，不再发出无效业务请求。
- 站点配置在 `relay.sites.v1` 中以可选 `capabilities` 字段持久化，旧版 JSON 可直接解码为 `nil`，启动后后台自动补探测；设置页新增「站点能力探测」面板，展示架构、适配器、探测时间、接口矩阵与全部降级说明，并支持「重新探测」。
- **New API 适配说明**（v1.5.0）：
  - 登录：应用内网页登录后从 WebView 的 Cookie 存储读取 `new_api_refresh`（HttpOnly，形如 `会话ID.密钥`），调用 `POST /api/user/auth/refresh` 换取 `access_token`；服务端每次刷新都会轮换 Cookie，新值自动回写本机凭证库。也支持在登录窗口「手动导入 Token」里粘贴该 Cookie 值兜底。
  - 用量：`GET /api/data/self` 返回按小时、按模型汇总的 quota 数据（含请求数、Token、缓存读/写），但普通用户单次查询区间受 `/api/status` 的 `log_max_range_days` 限制（具体天数由站点配置），适配器会把近 30 天自动切成多个窗口分批并发拉取，再聚合出今日 / 近 7 天 / 近 30 天统计与近 14 天趋势。该接口不区分输入与输出 Token，两者显示为 0，总量与缓存读写正常。
  - 额度与金额：余额 = `quota / quota_per_unit`（美元基准）；「全部」区间用账户资料里的 `used_quota` 与 `request_count`；「标准价」按当前分组倍率折算（实际扣费 ÷ 分组倍率），与 Sub2API 的「标称倍率」口径对齐。
  - 报价：`/api/pricing` 的 `model_ratio` 按「1 倍率 = $2 / 1M tokens」换算输入价，输出价乘 `completion_ratio`，缓存读乘 `cache_ratio`（默认 1.0），缓存写乘 `create_cache_ratio`（默认 1.25）；按次计费模型用 `model_price`（USD/次）。只有你的分组可用且倍率已知的模型才显示实付分组价，其余保留为基准价。
  - 充值订单：`GET /api/user/topup/self` 只保留 `success` 状态的订单，`amount` 为到账金额、`money` 为实付金额，币种按支付方式推断（stripe/creem/waffo → USD，epay/alipay/wxpay → CNY）。
  - 快速余额：New API 没有可由 API Key 直接查询钱包余额的稳定接口，快刷会回退到缓存的登录会话调 `/api/user/self` + `/api/status`，不轮换会话。
- **One API 系适配说明**（v1.7.0）：
  - 登录：One API / One Hub / Done Hub 的登录态保存在服务端会话 Cookie `session` 中，没有刷新接口。应用内网页登录后读取该 Cookie（以及 `localStorage.user` 里的用户 ID）组装凭证，每个请求同时携带 `Cookie: session=…` 与兼容的用户 ID 头（`New-Api-User` / `New-API-User` / `User-id` / `Veloera-User`）。也支持在登录窗口「手动导入 Token」粘贴 Session Cookie 值。
  - 账户与余额：`GET /api/user/self` 返回剩余 `quota`、累计 `used_quota`、累计 `request_count` 与当前分组；余额 = `quota / quota_per_unit`（`quota_per_unit` 取自 `/api/status`，默认 500000）。原版 One API 与 One Hub / Done Hub 没有充值订单接口，充值区域留空。
  - 用量：`GET /api/log/self` 拉取近 30 天消费日志（`type` / `log_type` = 2），按本地自然日聚合今日 / 近 7 天 / 近 30 天统计、模型消费与近 14 天趋势。原版 One API 使用 `p`（0 起始）分页且日志没有 `id`，按日期 + 模型 + quota + Token 数组合去重，分页被截断时用 `/api/log/self/stat` 的区间消费总额校准；One Hub / Done Hub 使用 `page`（1 起始）+ `size` 分页。
  - 标价与分组：One Hub / Done Hub 通过 `/api/available_model` 与 `/api/user_group_map` 读取模型报价与分组倍率：`price.type = tokens` 时 `input` / `output` 是相对基准倍率（1 倍率 = $2 / 1M tokens），`times` 时单次美元价 = `input × 0.002`，再乘以分组倍率得到实付价。原版 One API 没有标价接口，模型只显示用量与消耗，不显示单价。
  - API Key：`GET /api/token/` 直接返回明文 Key（自动补 `sk-` 前缀并脱敏展示、写入本机凭证库），状态按 `status`（1 启用 / 2 禁用 / 3 过期 / 4 耗尽）与 `expired_time` 判断。

### 3. 扩展新架构

**优先：导入 `.relayadapter.json` 自定义适配文件（v1.8.0，无需源码）**

- 在「站点与设置 → 站点能力探测」点「复制 Codex 提示词」，或在「添加中转站」窗口点同名按钮；把提示词粘贴给 Codex。Codex 只需要只读探测站点并输出一个 `.relayadapter.json`，不需要 RelaySentinel 源码，也不修改 Swift 代码。
- 添加站点时可直接点「导入适配文件（可选）」，导入后自动用文件里的 `match.hosts[0]` 填充站点地址、用 `name` 填充名称，并跳过公共探测；已有站点在设置页点「导入适配文件」即可切换为自定义适配器，导入后自动重建能力、清理旧缓存，并在已有登录凭证时立即刷新。若文件匹配的域名与当前站点不一致会弹出提示，但仍允许确认使用。
- 适配文件（`schemaVersion: 1`）包含：站点匹配 `match.hosts`、认证方式（`cookie` / `bearer` / `header`，含登录路径、Cookie 名、用户 ID 请求头等）、请求列表（方法 / 路径 / 查询参数 / 请求头 / JSON body）、分页与 `forEach` 批量请求，以及内嵌 JavaScript `function map(responses, ctx)` 归一化映射；支持 `{{monthStart}}`、`{{todayStart}}`、`{{now}}` 等时间占位符。
- 安全与容错：JS 由系统 `JavaScriptCore` 本地执行，不提供网络、文件或系统 API；网络请求由应用按 `requests` 定义发出，401 统一转为「登录已过期」。无法确认的登录后字段应写为可选并降级，不能猜测；文件校验失败会弹出完整中文错误，不会破坏已有站点配置。
- 如果 Codex 拿不到登录后的响应字段，它会在适配文件或回复里列出待补的脱敏响应样例；把实际接口返回样例提供给 Codex 再生成一版即可，不需要交出源码。

**源码层面扩展**：接入新站点架构时，在 `ProviderType` 增加枚举 → 新建类型实现 `RelayProvider` → 在 `ProviderRegistry.all` 注册并在 `provider(for site:)` 注入能力 → 在 `SiteCapabilityProbe` 增加该架构的公开配置指纹。余额、模型消费、验真、横向对比与充值记录等界面继续复用统一领域模型。也可以把「复制 Codex 提示词」的提示词粘贴到包含源码的项目里，让 Codex 直接完成探测指纹与适配器实现，并跑通构建。

## v1.1 新功能详解

### 1. 模型验真

入口：左侧导航「模型验真」，或在「模型消费」里点任意模型 → 弹窗右上角「验真此模型」。

**自动填入**
- 请求地址：自动填当前站点的 API Base URL，例如 `https://example.com/v1`（在站点根地址后追加 `/v1`；若根地址已以 `/v1` 结尾则不再重复追加）。
- API Key：完整同步时从站点 `/keys` 接口取回全部 Key，明文只保存进本机凭证库；验真面板会列出已发现的 Key（显示为 `sk-••••xxxx`），并按当前模型的价格分组自动选中对应 Key（优先匹配该模型最低分组价所在的 Key 分组），可点右侧「切换 Key」换成其他 Key；也可以选「手动填写 Key」。
- 模型：自动带入从模型消费页点进来的模型名，或从当前站点模型列表里选择。

**检测套件**

| 套件 | 请求数 | 包含探针 |
| --- | --- | --- |
| 快速档 | 约 5 个请求 | 模型列表、基础连通与模型字段一致性、后端特征指纹、厂商身份、Token 计费一致性 |
| 标准档（默认） | 约 10 个请求 | 快速档全部 + 流式 / 非流式一致性、JSON 结构化输出、工具调用、两道推理题 |

**探针说明**
1. **模型列表**：`GET /models`，检查站点是否声明该模型（缺失仅提示，不作为高风险）。
2. **基础连通性**：低 token 的 `POST /chat/completions`，校验 HTTP 状态、JSON 结构、`model` / `choices` / `usage`。
3. **模型字段一致性**（关键）：响应里的 `model` 是否与请求一致；兼容日期后缀、别名、前缀匹配。明显被换成其他模型会直接判高风险。
4. **后端特征指纹**（关键）：检查 usage 字段命名和推理字段是否与声明厂商一致。例如请求 OpenAI 模型却返回 Anthropic 的 `cache_creation_input_tokens` / `input_tokens` / `output_tokens` 或 thinking signature；请求 Anthropic 模型却出现 OpenAI 的 `reasoning_content`。协议转换网关可能只触发「注意」。
5. **身份探针**（关键）：直接询问「Which company created you?」，将回答映射到 OpenAI / Anthropic / Google / DeepSeek / 阿里 / xAI / Meta 等厂商；明确回答为其他厂商判异常，含糊或拒答仅提示。
6. **Token 计费一致性**（关键）：先发一条短 prompt，再发一条尾部追加 80 个 ` apple` 的长 prompt，比较两次 `prompt_tokens` 的增量。增量小于 30 或大于 240 判异常（低报、恒定计费或明显乱报），30–44 或 131–240 提示注意，45–130 视为常见范围；同时校验 `total_tokens = prompt_tokens + completion_tokens`。
7. **流式响应一致性**（关键）：以 SSE 请求同一个问题，对比非流式内容；如果请求 `stream: true` 却返回普通 JSON（假流式）判异常，流式与非流式内容不一致判高风险。部分兼容网关不返回流式 usage 只提示注意。
8. **JSON 结构化输出**：`response_format: json_object` + 随机 nonce，检查能否返回合法 JSON 并准确复述 nonce。
9. **工具调用**：尝试要求模型调用 `lookup_weather(city="Shanghai")`，检查是否返回合法 `tool_calls` 与参数（拒绝/不支持判异常，但非关键）。
10. **推理能力探针**：两道经典题（球拍与球 5、MISSISSIPPI 重排 34650），答错只作为降智/能力异常信号，重映射模型也可能答对，因此不是单独定案依据。

**判定与评分**
- 每个探针有权重（6 / 8 / 10 / 12 / 14），通过得 100%、提示得 55%、异常/失败得 0%，加权得到 0–100 分。
- **高风险：疑似掺水**：任一关键探针（模型字段一致性、后端特征指纹、身份、Token 计费、流式一致性、基础连通性）判异常。
- **存在可疑信号**：非关键探针异常，或综合得分低于 80。
- **未发现异常**：核心探针均通过或仅提示，且得分 ≥ 80。
- **无法判定**：基础请求失败（API Key 错误、地址不通等）或可用证据不足；此时界面显示 0 分，不给出真伪结论。
- 兼容性回退：若站点因不支持 `max_completion_tokens` 返回 400，会自动改用 `max_tokens` 重试；若因 `stream_options` 报错，会移除后重试。

**成本与限制**
- 一次快速档约 5 个低 token 请求，标准档约 10 个，会在你的中转站账户产生少量实际费用。
- 所有探针都是**黑盒行为证据**：模型自述厂商、字段命名、回答风格都可能被刻意伪装或经协议转换网关改写；结果不能作为模型权重的密码学证明。发现异常时建议隔一段时间复测，并在另一个中转站用同一模型做对照。
- **安全提醒**：自动填入的 API Key 属于当前站点。如果你把请求地址手动改成另一个站点的主机，请同时切换或粘贴目标站点的 Key，避免把当前站点的 Key 发到其他主机。

**调研参考（GitHub 公开项目）**
- [`canarybyte/veridrop`](https://github.com/canarybyte/veridrop)：主要参考对象，思路包括基础请求、`model` 字段一致性、function calling、structured output、流式 / 非流式一致性、`token_billing` 短长 prompt 增量与 usage 算术校验、`token_parity`、Claude thinking signature 检查、异源 usage 指纹等。该项目为 AGPL-3.0，**本项目未复制其代码**，探针与评分逻辑为独立实现。
- [`toby-bridges/api-relay-audit`](https://github.com/toby-bridges/api-relay-audit)：面向本地的中转站安全审计工具，关注模型替换信号、工具调用改写、流完整性、prompt injection 等；本项目借鉴其威胁模型分类。
- [`anthropics/FlashProve`](https://github.com/anthropics/FlashProve)：基于 zkSNARK 的推理证明研究原型，需要模型提供方配合，普通中转站无法直接使用，未集成。
- 其他检索到但未集成的项目：[`yoo-code/apibang-llm-check`](https://github.com/yoo-code/apibang-llm-check)、[`LuisHF1998/truthprobe-python`](https://github.com/LuisHF1998/truthprobe-python)、[`zhyouhh/llm-fingerprint`](https://github.com/zhyouhh/llm-fingerprint)、[`xiaomaozjj666/relay-audit`](https://github.com/xiaomaozjj666/relay-audit)、[`zing-audit`](https://pypi.org/project/zing-audit/0.3.0/)、[`ekte`](https://pypi.org/project/ekte/)、[`llm-verify`](https://crates.io/crates/llm-verify/0.5.0)、[`token-difr`](https://pypi.org/project/token-difr/)。

### 2. 更轻量的余额快刷

- 优先用自动发现的 API Key 直接请求网关：`GET {API Base}/v1/usage?days=1&timezone=...`，一个 HTTP 请求即可拿到钱包余额、今日 / 累计实际消耗、请求数与 Tokens。
- 只接受钱包模式（`mode` 为 `unrestricted` / `wallet`，或响应中明确有 `balance` / `remaining` 字段）的返回；遇到 `quota_limited` 或订阅制响应不会把额度当余额，而是回退用缓存的 access token 请求 `/user/profile` 读取账户余额。
- 会话路径遇到 401 会强制刷新一次 access token 再重试，不会因为一次过期就误判登录失效。
- 快刷只更新余额、`balanceCheckedAt` 与 `balanceSource`，不改动完整用量统计；今日消耗等明细仍由完整同步更新。
- 频率：默认每 1 分钟，可在「站点与设置」选关闭 / 1 / 2 / 5 / 10 分钟；总览顶栏「快刷余额」、余额卡右上角闪电按钮、设置页「立即快刷余额」都可以手动触发，并显示耗时（毫秒）。
- access token 在内存中缓存到过期前 60 秒，减少刷新令牌轮换与多客户端互踢的概率。
- 如果当前 key 属于按量钱包，快刷来源显示 `API Key · /v1/usage`；如果回退到账户资料接口，会显示 `账户资料接口`，方便判断口径。

### 3. 多中转站横向对比

打开「横向对比」默认查看今日数据，支持切换到近 7 天、近 30 天或全部。页面会同步超过 60 秒未更新的已登录站点，点击「刷新全部」可手动同步。

- **每百万 Token 均价**按站点返回的实际扣费折算成人民币，除以该区间总 Token，再乘 100 万。跨站使用合计扣费和合计用量加权计算。未同步、缺少扣费或没有 Token 的站点不参与排名。
- **人民币折算**默认沿用「站点与设置」里的参考汇率。开启「优先按充值均价折算」后，每站用历史已完成的人民币订单实付合计除以到账合计估算。缺少有效订单、币种不符或存在退款时回退到参考汇率。历史均价可能与今天购买余额的价格不同。
- **缓存读取占比**用缓存读取 Token 除以总 Token。扣费已经反映缓存优惠，无需再次乘折扣。
- **实扣倍率**用实际扣费除以站点标准价。超出当前标称倍率范围上限时标橙。分组变化和不同的标准价口径都会影响结果，单凭偏差无法确认暗中调价。
- **同模型比价**按模型名并排显示每站均价、用量、缓存读取占比和已有验真结论。可直接进入该站的验真配置，点击「开始验真」才会启动检测。整站均价含混合计费，已知按次计费模型不进入同模型排名。
- **官方订阅对比**：列出 ChatGPT Plus / Pro 100 / Pro 200 / Pro 500 的月费、API 等价月额度（周额度 × 52/12）、按 GPT-6.2 Sol 混合口径估算的月 Token 数与每百万 Token 均价；切到「近 30 天」时在表底追加一行，把站点加权均价与官方折算直接对比（仅作量级参考）。官方不公布固定 Token 数，估算依据与来源见面板右上角「折算口径」。

## 界面说明

- **总览**和菜单栏均可在「今日均价」下选择今天用过的模型。按站点记住上次选择，重启后恢复。所选模型当天还没有明细时保留选择，均价显示「—」，可随时切回全部模型。均价旁展示实扣倍率（实际扣费 ÷ 站点标准价），数据不足时不显示倍率。均价、今日 Token、缓存读取占比和倍率随选择变化，余额与今日已用始终统计全站。已知按次计费的模型单独显示人民币每次均价。
- **保镖说**根据当前站点今日明细在本地生成总结。最常用模型按全站请求次数判断，缺少次数时按 Token 用量展示。倍率优先对照所选模型的分组报价，多种倍率展示区间判断，缺少数据时不推断是否一致。
- **模型消费**：区间汇总条 + 模型表格。单价来自站点价格目录，按你 API Key 所属分组匹配折扣后的价格，单位 USD / 1M tokens；同一模型在多个可用分组都有报价时列表显示最低价，点击行可查看其他分组价、基准价与长上下文价，并可「验真此模型」；分组无报价时回退显示基准价并标记「基准价」。
- **模型验真**：验真配置面板（地址 / 模型 / Key / 快速或标准档）、自动获取模型列表（`GET /models`，可搜索选择，并与站点目录 / 用量记录合并）、进度条、报告卡（结论、评分、元数据、逐项探针证据）、当前站点历史记录（可查看 / 删除）。验真任务由 AppModel 在后台持有，切换菜单或切换站点不会中断；每个站点上次填写的模型、套件、地址与 Key 选择会持久化保存（草稿不包含 Key 明文，自动发现的 Key 单独保存在本机凭证库）。
- **横向对比**：站点成本横评、同模型每百万 Token 实际成本（最低价与高出幅度）、ChatGPT 官方订阅对比；顶栏与侧边栏均有醒目的「添加中转站」入口，只有 1 个站点时显示引导横幅。
- **充值记录**：三张汇总卡（累计实付充值 / 累计到账余额 / 累计赠送金额）+ 已完成订单表。
- **站点与设置**：站点管理（添加 / 切换 / 移除，显示各站余额与已发现 Key 数量）、自动刷新频率、余额快刷频率与状态、余额预警开关与阈值、横向对比参考价（汇率）、通知测试、清除本机登录会话。
- **菜单栏**默认跟随当前站。到「站点与设置 → 菜单栏余额」可隐藏单站名称，或勾选多个站点固定显示。点击弹窗左上角站名可切换查看的站点。切换不会改变外部客户端的请求地址。
- **⌘R**：立即完整刷新；**⌘,**：打开站点与设置。

### 关于金额与对账

- Token 单价统一按 **每百万（1,000,000）Token** 口径展示（行业惯例）；如果按每 100 Token 理解，数值需除以 10,000。
- 充值订单的实付金额按订单支付币种显示（例如人民币）；到账金额与赠送金额按站点余额口径显示（通常为美元）。
- 余额与累计消耗以站点实时接口为准，应用**不强行用「到账 − 余额」对账**：赠送、过期、退款、兑换比例或其他调整都可能造成差额。
- 站点接口返回的已完成订单实付合计与到账合计可能不等于「余额 + 累计消耗」，这是正常现象。

## 数据与隐私

- 1.2.6 起，登录 `refresh_token` 与自动发现的 API Key 改存到**本机凭证库文件**：`~/Library/Application Support/RelaySentinel/credentials.json`。目录权限 `0700`、文件权限 `0600`，只有当前 macOS 用户可读；该目录不在 iCloud 云盘或项目文件夹里，不会随项目同步。不再调用 macOS Keychain，因此不会反复弹出钥匙串授权框。
- 若在登录窗口勾选「记住账号和密码，下次自动登录」，该站点的登录账号与密码会以 `login.<站点ID>` 条目保存在同一个 `credentials.json` 中（同样是 `0600` 权限，仅当前用户可读），只用于该站点登录页的自动填入与自动提交；取消勾选或点「清除会话」会删除。**密码为可自动填入需要会保存在本机文件中，请确保 macOS 账户有锁屏密码并开启 FileVault。**
- 凭证文件中的 key 为站点 ID（添加站点时生成的 UUID）、`login.<站点ID>` 或 `apikey.<站点ID>`；后者以 `{keyID: "sk-..."}` 的 JSON 形式保存，只用于余额快刷和模型验真。明文保存在本机凭证库中，发起认证请求时按所用接口的要求传给目标站点。
- 缓存文件：`~/Library/Application Support/RelaySentinel/cache/<站点ID>.json`，只保存归一化后的余额 / 用量 / 模型 / 价格 / 订单快照与**脱敏**的 Key 摘要（`sk-••••xxxx`），不包含凭证或 Key 明文。
- 验真记录保存在本机 UserDefaults（`relay.verifications.v1`），包含站点、模型、请求地址、Key 名称与脱敏摘要、逐项证据；不保存明文 Key。全部站点合计最多保留 80 条。
- 模型验真时，Key 只用于向你在面板中填写的请求地址发起探针请求。请勿在保留当前站点 Key 的情况下把请求地址改成其他主机。
- 账户快照和验真记录保存在这台 Mac 上。同步会请求你添加的站点，模型验真会请求配置中指定的 API 地址。删除站点或点「清除会话」会同时删除本机凭证库中对应的登录凭证与 API Key、已选 Key 偏好以及缓存快照。
- 1.2.6 之前的版本曾把凭证存在 macOS 登录钥匙串（service `com.wzzz.relaysentinel`）。升级后应用不再读取这些旧条目，旧的钥匙串条目可以手动在“钥匙串访问”中删除。

## 扩展基座

```
Sources/RelaySentinel/
├── Models/
│   ├── Domain.swift          # 归一化数据模型（余额、用量、模型、价格、订单、API Key 摘要、快照、对比指标）
│   ├── CustomAdapter.swift   # .relayadapter.json 模型、解析与校验
│   └── Verification.swift    # 验真套件、探针结果、报告模型
├── Providers/
│   ├── RelayProvider.swift   # RelayProvider 协议 + ProviderRegistry + WebSessionKeys + SessionCookieCredential
│   ├── Sub2APIProvider.swift # Sub2API 完整同步 + 单请求余额快刷 + API Key 发现
│   ├── NewAPIProvider.swift  # New API / Veloera（new-api 面板）完整同步 + Cookie 会话刷新 + 报价 / 订单 / Key 发现
│   ├── OneAPIProvider.swift  # One API 系（One API / One Hub / Done Hub）完整同步 + session Cookie + 日志用量聚合 + 报价 / Key 发现
│   └── CustomAdapterProvider.swift # 自定义适配器运行时：按适配文件发请求、JavaScriptCore 映射、分页与 forEach
├── Services/
│   ├── AppModel.swift        # 状态 / 会话缓存 / 刷新 / 快刷 / 本机凭证库 / 通知
│   ├── CustomAdapterSnapshotMapper.swift # 适配映射结果 → SiteSnapshot
│   ├── CodexSupportPrompt.swift # 生成 .relayadapter.json 的 Codex 提示词
│   ├── ModelVerifier.swift   # 黑盒验真引擎（5 / 10 个左右请求、评分与判定）
│   ├── SecretStore.swift
│   ├── SnapshotStore.swift
│   └── ...
├── Views/
│   ├── ...                   # 总览 / 模型 / 充值 / 设置 / 登录 / 菜单栏 / 欢迎页
│   ├── VerificationView.swift# 模型验真页
│   └── CompareView.swift     # 横向对比页
└── RelaySentinelApp.swift
```

- **同架构新站点**：在「站点与设置」点「+ 添加中转站」，或在侧边栏 / 横向对比页点「添加中转站」，填名称和站点根地址（HTTPS，本机调试可用 localhost），登录即可。不同站点会各自保存登录会话、API Key、缓存和预警节流状态；横向对比会自动汇总所有已缓存站点。
- **新架构新站点**：
  1. 在 `Models/Domain.swift` 的 `ProviderType` 中新增一个 case 与显示名；
  2. 新建一个类型实现 `RelayProvider`：
     - `createSession`：换取访问令牌，并返回轮换后的 refresh token；
     - `fetchSnapshot`：抓取并归一化数据，返回 `ProviderFetchResult`（快照 + 发现的明文 Key 摘要 + API Base URL）；
     - `fetchQuickBalance`：至少提供一种轻量余额查询路径（推荐 API Key 单请求，其次账户资料接口）；
  3. 在 `Providers/RelayProvider.swift` 的 `ProviderRegistry.all` 中注册；
  4. 界面、刷新、缓存、通知、横向对比都复用 `SiteSnapshot`，无需改视图。
- 模型价格用 `ModelPriceQuote` / `TokenPriceQuote` 表达，支持 `token` 与 `per_call` 两种计费模式、长上下文阶梯价、分组折扣价与基准价。
- 横向对比用的派生指标都在 `SiteSnapshot` 上：`actualPerMillion(for:)`、`standardPerMillion(for:)`、`realizedRate(for:)`，新 Provider 只要填好 `rangeStats` 就能直接参与对比。

## 从源码构建

需要 macOS 14+、Apple Silicon（arm64）以及一份可用的 Swift 5.9+ 工具链（Xcode 或 Command Line Tools）。

```bash
bash scripts/build_app.sh
```

脚本会编译 `Sources/RelaySentinel` 下所有 Swift 文件，生成 `dist/中转站钱包保镖.app`（ad-hoc 签名）并打包为 `dist/中转站钱包保镖-macOS-arm64.zip`。可选环境变量：

```bash
RELAY_CONFIG=debug bash scripts/build_app.sh          # 调试构建（-Onone）
RELAY_SWIFTC=/path/to/swiftc RELAY_SDK=/path/to/SDK.sdk bash scripts/build_app.sh
```

> 1.2.6 起凭证保存在本机应用数据目录，不再使用系统钥匙串；重新编译不会触发钥匙串授权弹窗。仅首次从旧版升级时需要重新登录一次站点（旧版钥匙串凭证不会被自动读取，以免再次弹窗）。

## 常见问题

- **显示「登录已过期」/ 需要登录**：refresh token 失效或已被其他客户端轮换。点右上角或横幅里的「重新登录」，在应用内重新登录一次即可。
- **看不到数据 / 刷新失败**：检查网络和站点状态；右上角刷新按钮可手动重试，错误会保留在横幅或提示中，旧缓存仍可查看。
- **模型验真提示「未发现 API Key」**：先让应用完整同步一次（右上角刷新按钮，或在设置里点「立即快刷余额」旁边的完整刷新）；如果站点 `/keys` 不返回明文 Key，验真面板可手动粘贴 Key。
- **验真结果里的「未发现异常」能证明是真模型吗？** 不能。黑盒探针只能发现常见替换、协议异源、身份不符和 token 计费异常等风险证据；高仿或带协议转换的网关可能绕过部分探针。重要用途建议复测并跨站对照。
- **官方订阅对比的 Token 数是官方数字吗？** 不是。官方只显示用量百分比，不公布固定 Token 数；应用用第三方实测的 API 等价周额度（Plus ≈$67/周，Pro 档按 10× / 20× / 50× Plus 估算）和 OpenAI 费率卡折算，默认按 GPT-6.2 Sol、输入:输出 4:1、输入缓存命中 60% 估算，只有把额度用满才成立，用不满时实际单价更高。点面板右上角「折算口径」可以看公式与来源。
- **为什么实测折扣和标称倍率不一致？** 实测折扣 = 实际扣费 ÷ 站点标准价，来自站点用量接口；标称倍率来自你的 API Key 分组。两者口径可能因缓存命中、分组、长上下文、按次计费或站点自己的标准价定义而不同；跨站比较请以实测 `$/1M` 和同模型矩阵为主。
- **没有余额预警通知**：到「站点与设置 → 系统通知」点「测试通知」；若被系统拦截，到「系统设置 → 通知 → 中转站钱包保镖」开启允许通知。
- **为什么以前反复弹出“想访问钥匙串”的授权框？现在还弹吗？** 旧版把每个站点的登录刷新令牌和 API Key 存在 macOS 登录钥匙串里；本项目是本地 ad-hoc 签名，每次重新构建后应用指纹（cdhash）都会变化，macOS 会把它当成一个“新应用”，于是对每个钥匙串条目重新询问授权，点「始终允许」也只对当前那次构建有效。**1.2.6 起已改用应用自管的本机凭证库文件**（`~/Library/Application Support/RelaySentinel/credentials.json`，权限 `0600`），不再调用系统钥匙串，因此不会再弹这类授权框。权衡是凭证不再由 Keychain 的 ACL 保护，而是依赖你的 macOS 账户与 FileVault 磁盘加密；如果在意，请确保 FileVault 已开启。升级到 1.2.6 后需要重新登录一次站点，因为应用不会主动读取旧钥匙串条目（那会再次触发授权弹窗）。
- **没有价格或显示「基准价」**：站点价格目录中没有该模型，或你的 API Key 所属分组没有对应报价；消耗与 Tokens 统计仍然来自真实接口数据。

## 版本

- 1.8.1 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 精简新用户欢迎页：没有任何预置站点、示例站点或演示数据，只显示应用标志、「添加中转站」标题和一个「添加中转站」按钮
  - 移除展示虚构余额、模型和价格的预览卡片，确保新用户首次打开不会看到任何默认中转站名称或模拟信息

- 1.8.0 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 新增「自定义适配文件」：Codex 只读探测站点并输出 `.relayadapter.json`，应用导入后无需源码、无需重新编译即可读取该站余额、用量、模型价格、API Key、订单等数据
  - 新增 `CustomAdapterProvider` 运行时与 `JavaScriptCore` 映射引擎：支持 cookie / bearer / header 认证、请求模板、分页、`forEach` 批量请求、时间占位符与能力降级；原生站点探测对自定义站点自动跳过
  - 添加站点支持预先导入适配文件并自动填充地址 / 名称；设置页能力面板与未识别引导卡片新增「导入适配文件」，校验失败弹出完整错误
  - 「复制 Codex 提示词」改为输出适配文件契约（schema、请求、映射输出结构与待补样例），不再要求 Codex 查找或修改源码

- 1.7.2 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 优化「复制 Codex 提示词」：新增「先确认源码（开始前必做）」段落，要求 Codex 先在当前目录及常见位置定位包含 `Sources/RelaySentinel/` 与 `scripts/build_app.sh` 的源码根目录；找不到源码时必须在回复第一行写明「未修改代码」并索要源码目录，不能把只输出探测报告当成完成
  - 工作区已有探测报告（如 `outputs/*probe-report*.md`）时要求直接读取复用、不重复探测；汇报第一行固定输出 `源码目录 / 已修改代码 / 构建状态`
  - 提示词会注明：应用从 `dist` 目录运行时记录的源码路径若在当前机器访问不到，同样按「先确认源码」流程处理

- 1.7.1 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 站点能力探测新增兜底：「复制 Codex 提示词」按钮（设置页始终可见；未识别架构的提示区与添加站点识别失败时也会出现）
  - 提示词自动带上站点地址、当前探测结果、可用 / 缺失接口、探测告警、项目说明与适配约束（登录方式、接口契约、需要修改的文件、构建与验证要求），粘贴给 Codex 即可让它为这个项目补上该站点的探测指纹与适配器
  - 剪贴板写入后应用内 Toast 提示，不影响现有站点保存、探测与同步

- 1.7.0 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 新增 **Veloera** 与 **One API 系**（原版 One API / One Hub / Done Hub）适配器：`/api/status` 字段指纹 + 刷新路由 / `/api/available_model` 轻量探测区分四种 New API 家族分支，不再把它们误判成普通 New API 后因拿不到 `new_api_refresh` 而登录失败
  - Veloera：`session` Cookie + `Veloera-User` 用户 ID 头（网页登录时自动从 `localStorage.user` 捕获用户 ID，手动导入支持 `Cookie 值|用户ID`）；复用 New API 的账户 / 用量 / 标价 / 分组接口与近 30 天日志分片，Token 列表直接返回明文 Key
  - One API 系：`session` Cookie 登录；`/api/user/self` 读余额与累计用量，`/api/log/self` 聚合今日 / 7 天 / 30 天 / 模型消费与 14 天趋势（原版用 `p` 0 基分页并按内容去重，One Hub / Done Hub 用 `page` / `size` 分页）；One Hub / Done Hub 通过 `/api/available_model` 与 `/api/user_group_map` 生成分组实付价；原版无标价与订单接口时自动降级留空
  - 登录窗口「手动导入」文案按架构区分轮换 Cookie 与会话 Cookie；设置页站点能力矩阵的接口提示按实际架构显示探测前缀与路径

- 1.6.0 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 横向对比新增「官方订阅对比」：ChatGPT Plus / Pro 100 / Pro 200 / Pro 500 的月费、API 等价月额度、月 Token 估算与每百万 Token 均价；切到「近 30 天」时对比站点加权均价与官方折算
  - 折算依据：OpenAI 官方费率卡（GPT-6.2 Sol 输入 50 / 缓存 2.5 / 输出 250 额度/百万 Token，1 额度 = $0.04）+ 第三方实测周额度（Plus ≈$67/周，Pro 档按 10× / 20× / 50× Plus 估算）；面板内「折算口径」展示公式与来源链接
  - 移除「站点与设置」里的单一「官方订阅 $/月」输入项；历史设置自动忽略

- 1.5.0 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 新增 **New API** 适配器（QuantumNous/new-api 面板）：站点能力探测识别 `/api/status` 指纹；网页登录从 Cookie `new_api_refresh` 读取登录态并自动轮换；支持账户余额、用量统计（按 `log_max_range_days` 分片拉取近 30 天并聚合今日 / 7 天 / 30 天 / 全部与 14 天趋势）、模型报价与分组倍率、API Key 自动发现、充值订单与余额快刷
  - 之前保存过但曾被判为「未识别架构」的站点，启动后会自动重新探测并切换到 New API 适配器，无需删除重建；登录窗口的「手动导入」文案会按站点架构改为引导读取对应 Cookie
  - 站点设置页能力矩阵的接口提示按架构显示真实路径（New API 前缀为 `/api`）

- 1.4.0 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 支持菜单栏固定显示多个站点余额，新增今日人民币均价、充值折算、缓存读取占比和同模型验真入口。精简添加站点、总览、对比和设置界面。

- 1.3.2 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 去掉各页面顶栏的「切换中转站」下拉按钮，中转站切换统一保留在左侧边栏「当前中转站」卡片与站点胶囊中，顶栏只保留页面自身操作
- 1.3.1 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 修复部分新版 Sub2API 站点读不到「模型报价」的问题：新增站点能力「分组模型报价」，适配新版 `/api/v1/groups/{id}/model-pricing`，并发读取可用分组报价并按分组倍率合成每百万 Token 实付价（支持 Token 阶梯、按次 / 图片 / 视频计费、图片与视频独立倍率）
  - 模型详情新增「官方参考价」卡片（USD / 1M tokens）；价格按站点标价币种显示（CNY 用 ¥，USD 用 $），不再把人民币报价误标为美元
- 1.3.0 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 登录窗口新增「记住账号和密码，下次自动登录」勾选框：默认不勾选；勾选后登录成功时保存该站点的账号密码，下次打开登录页自动填入并点击登录（验证码按钮禁用时会等验证完成后再提交）
  - 记住的账号密码存放在本机凭证库 `credentials.json` 的 `login.<站点ID>` 条目中，仅当前用户可读，不上传；取消勾选或点「清除会话」会同时删除
- 1.2.8 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 按产品名与人物设定重做 Logo：小嫂子改为成年男性形象——蓬松栗棕短发、修整短胡茬与小胡子、酒红眼影与上扬眼线、珊瑚腮红与水光唇、金色圈耳环、翡翠绿立领盘扣上衣，俏皮眨眼；保留薄荷绿与金色中转循环箭头、右下角盾牌钱包，应用图标与界面 AppMark 同步更新
- 1.2.7 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 更换「中转小嫂子」品牌 Logo 与应用图标：翡翠绿底色 + 盘发丸子头、眨眼微笑的小嫂子头像，环绕薄荷绿与金色中转循环箭头，右下角盾牌钱包呼应「你的钱包守护者」；应用内 AppMark 同步使用新图标
- 1.2.6 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 彻底取消 macOS 钥匙串依赖：登录凭证与自动发现的 API Key 改存本机应用数据目录的 `credentials.json`（目录 0700 / 文件 0600，仅当前用户可读，不进 iCloud 或项目目录），不再反复触发钥匙串授权弹窗
  - 升级后需重新登录一次站点；旧钥匙串条目不再读取，可手动删除
- 1.2.5 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 应用更名为「中转小嫂子」，Slogan 改为「你的钱包守护者」（欢迎页、侧边栏、窗口标题、系统通知与文档同步更新）
  - 保留原 Bundle ID、钥匙串 service 与本地数据目录，已有站点、登录凭证和缓存无需重新配置
- 1.2.4 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 继续强化中转站切换入口：侧边栏在站点卡片下方新增可直接点击的站点胶囊（当前站点高亮，点一下立即切换，无需展开菜单）；所有页面顶栏右侧新增统一的「切换中转站」下拉入口，显示当前站点名称，菜单包含全部站点、添加与管理入口
- 1.2.3 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 中转站切换入口更明显：侧边栏新增「当前中转站」分组标签与「共 N 个 · 可切换」提示；站点卡片改为强调色卡片，右侧加入醒目的「切换」胶囊按钮；下拉菜单标出当前站点，并显示其他站点主机名
- 1.2.2 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 修复模型验真切换菜单后检测「暂停」：验真任务与进度状态提升到 AppModel 持有，切换菜单或切换站点继续在后台执行，完成后保存报告并提示；侧边栏「模型验真」显示检测中
  - 修复模型验真表单不保存：按站点持久化上次的模型、请求地址、检测套件与 Key 选择（手动 Key 仅保存在内存，不落盘）
  - 新增自动获取模型列表：自动用当前 API Key 请求 `GET /models`，提供可搜索的模型选择器，并与站点价格目录 / 历史用量中的模型合并；可手动刷新或重试，获取失败时给出原因
  - 请求地址与 API Key 自动填入后自动获取列表；模型列表为空时自动选择第一个可用模型，不再需要每次手填
- 1.2.1 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 减少钥匙串访问与授权弹窗：存在性检查不再读取密文；refresh token 与 API Key 明文在本次运行内缓存于内存，余额快刷与模型验真不再反复读钥匙串；完整同步未变化的 Key 不再重写钥匙串
  - 「添加中转站」入口更明显：横向对比页顶栏新增主按钮与单站提示横幅，空状态增加按钮；侧边栏固定显示「＋ 添加中转站」；设置页按钮同步改名
  - 强化横向对比重点：同模型「每百万 Token 实际成本」表上移到官方订阅对比之前，新增相对最低价的「+X%」提示（≥20% 橙色预警）；官方订阅对比文案明确“高于订阅等效单价则直接订阅更划算”
- 1.2.0 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 新增「站点能力探测 + 适配器」：添加站点时自动探测 Sub2API 经典版 / 新版与 11 项接口能力，并持久化探测结果
  - 适配器按能力选择端点、字段映射与降级策略：新版缺失标价表时跳过 `/pricing/models` 并改用分组倍率；可选接口缺失不再拖垮整次同步
  - 旧版站点启动后自动补探测；设置页新增能力探测面板（接口矩阵、降级说明与重新探测），添加站点窗口展示探测结果与告警
- 1.1.1 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 兼容新版 Sub2API 站点：`/pricing/models` 不存在时自动降级，改用 `/groups/available` 与 `/groups/rates` 补齐分组倍率，并兼容模型用量的 `total_cost` 字段（修复部分新版站点已登录但同步失败）
  - 设置页同步失败时直接显示具体错误原因
- 1.1.0 · macOS 14.0+ · arm64 · ad-hoc 本地签名
  - 新增模型验真（自动填入请求地址与 Key、快速 / 标准两档黑盒探针、本地报告历史）
  - 新增 API Key 自动发现（Keychain 保存明文、缓存仅脱敏摘要）与余额快刷（默认每分钟、单请求 `/v1/usage`、回退账户资料接口）
  - 新增横向对比（站点成本横评、标称 vs 实测扣费率、官方订阅参考、同模型跨站矩阵）
  - 新增 access token 缓存与 401 重试，减少 refresh token 轮换
- 1.0.0 · 初始版本（余额、用量、模型单价、充值记录、预警、多站点基座）