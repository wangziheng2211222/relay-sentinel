import SwiftUI

struct CompareView: View {
    @EnvironmentObject private var model: AppModel
    @State private var range: UsageRange = .today
    @State private var filterText = ""
    @State private var showHelp = false
    @State private var showOfficialHelp = false

    private struct Row: Identifiable {
        let site: RelaySite
        let snapshot: SiteSnapshot?
        let cost: UsageCost?
        let models: [String: UsageCost]
        let status: String
        var id: String { site.id }
    }

    private var rows: [Row] {
        model.sites.map { site in
            let snapshot = model.snapshot(for: site.id)
            let status: String
            if model.needsLogin(for: site) { status = "需登录" }
            else if model.refreshingSiteIDs.contains(site.id) { status = "同步中…" }
            else if model.error(for: site.id) != nil { status = "同步失败" }
            else if let snapshot, range == .all || Calendar.current.isDateInToday(snapshot.fetchedAt) { status = "" }
            else { status = "待同步" }
            let valid = status.isEmpty ? snapshot : nil
            var models: [String: UsageCost] = [:]
            if let valid {
                for usage in valid.models(for: range) where valid.prices[usage.model]?.isPerCall != true {
                    models[usage.model] = valid.usageCost(range, settings: model.settings, usage: usage)
                }
            }
            return Row(site: site, snapshot: snapshot, cost: valid?.usageCost(range, settings: model.settings),
                       models: models, status: status)
        }.sorted {
            let lhs = $0.cost?.cnyPerMillion ?? .infinity
            let rhs = $1.cost?.cnyPerMillion ?? .infinity
            return lhs == rhs ? $0.site.name < $1.site.name : lhs < rhs
        }
    }

    var body: some View {
        let sites = rows
        let costs = sites.compactMap(\.cost).filter { $0.cnyPerMillion != nil }
        let refreshing = !model.refreshingSiteIDs.isEmpty
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageTopBar(title: "横向对比") {
                    HStack(spacing: 12) {
                        Button { model.refreshComparison(force: true) } label: {
                            Label(refreshing ? "同步中…" : "刷新全部", systemImage: "arrow.clockwise")
                        }.buttonStyle(SecondaryButtonStyle(compact: true)).disabled(refreshing)
                        Button { model.showAddSiteSheet = true } label: {
                            Label("添加中转站", systemImage: "plus")
                        }.buttonStyle(PrimaryButtonStyle(compact: true))
                    }
                }
                HStack {
                    RangePicker(selection: $range)
                    Spacer()
                    Button { showHelp.toggle() } label: {
                        Label("计算方式", systemImage: "questionmark.circle")
                    }.buttonStyle(.plain).font(.ui(12)).foregroundStyle(Theme.textSecondary)
                        .popover(isPresented: $showHelp) { helpPanel }
                }
                Panel(padding: 0, radius: 16) {
                    VStack(spacing: 0) {
                        HStack {
                            Text("每百万 Token 均价").font(.ui(15, .semibold))
                            Spacer()
                            Text("\(costs.count) 站加权均价").font(.ui(12)).foregroundStyle(Theme.textSecondary)
                            Text(MoneyFormat.price(UsageCost.weightedPrice(costs), currency: "CNY"))
                                .font(.number(19, .bold)).foregroundStyle(Theme.accent)
                        }.padding(18)
                        tableHeader
                        ForEach(sites) { row in
                            Divider().overlay(Theme.border.opacity(0.6))
                            siteRow(row, minimum: costs.count > 1 && !refreshing ? costs.first?.cnyPerMillion : nil)
                        }
                    }
                }
                if sites.count == 1 {
                    Button("添加一个站点，比较同模型单价") { model.showAddSiteSheet = true }
                        .buttonStyle(QuietButtonStyle(tint: Theme.accent))
                }
                matrix(sites, refreshing: refreshing)
                officialSubscription(costs)
            }
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 26).padding(.top, 16).padding(.bottom, 28)
        }
        .onAppear { model.refreshComparison() }
    }

    private var helpPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("计算方式").font(.ui(14, .bold))
            Text("均价 = 折合人民币的扣费 ÷ 总 Token × 100 万。跨站均价用合计扣费和合计用量计算。")
            Text("缓存读取占比 = 缓存读取 Token ÷ 总 Token。缓存优惠已反映在扣费里。")
            Text("实扣倍率 = 扣费 ÷ 站点标准价。橙色表示高于当前分组标称范围，历史调价或分组变化也会造成差异。")
            Text("整站均价包含混合计费。比较同一模型时，请同时看缓存、输入输出比例和用量。缺失数据不参与排名。")
            Text("官方订阅对比：官方不公布固定 Token 数；月额度按第三方实测周额度（API 等价）折算，Token 数按 GPT-6.2 Sol 混合用量估算，用不满时单价更高。")
            Button("调整汇率和充值折算") {
                showHelp = false
                model.selectedSection = .settings
            }.buttonStyle(QuietButtonStyle(tint: Theme.accent))
        }.font(.ui(12)).lineSpacing(3).padding(18).frame(width: 350)
    }

    private var tableHeader: some View {
        HStack(spacing: 10) {
            Text("中转站").frame(maxWidth: .infinity, alignment: .leading)
            Text("均价 ↑").frame(width: 114, alignment: .trailing)
            Text("实际扣费").frame(width: 92, alignment: .trailing)
            Text("Token").frame(width: 82, alignment: .trailing)
            Text("缓存读取占比").frame(width: 94, alignment: .trailing)
            Text("标称倍率").frame(width: 105, alignment: .trailing)
            Text("实扣倍率").frame(width: 84, alignment: .trailing)
        }
        .font(.ui(11, .medium)).foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 18).padding(.vertical, 10).background(Theme.cardMuted)
    }

    private func siteRow(_ row: Row, minimum: Double?) -> some View {
        let cost = row.cost
        let best = minimum != nil && cost?.cnyPerMillion == minimum
        return HStack(spacing: 10) {
            Button {
                if model.needsLogin(for: row.site) {
                    model.startLogin(for: row.site)
                } else {
                    model.selectSite(row.id)
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        if row.id == model.activeSiteID { Circle().fill(Theme.accent).frame(width: 6, height: 6) }
                        Text(row.site.name).font(.ui(13, .semibold)).lineLimit(1)
                    }
                    if row.status.isEmpty, let snapshot = row.snapshot {
                        Text("余额 " + MoneyFormat.usd(snapshot.profile.balance))
                            .font(.ui(11)).foregroundStyle(Theme.textSecondary)
                    } else {
                        Text(row.status).font(.ui(11)).foregroundStyle(Theme.orange)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(model.needsLogin(for: row.site) ? "登录" : "切换到 \(row.site.host)")
            VStack(alignment: .trailing, spacing: 3) {
                HStack(spacing: 4) {
                    if best { Text("最低").font(.ui(10, .bold)) }
                    Text(cost?.price ?? "—").font(.number(15, .bold))
                }.foregroundStyle(best ? Theme.accent : Theme.textPrimary)
                if let cost {
                    Text(cost.cnyPerMillion == nil ? "用量不足" : cost.conversion)
                        .font(.ui(10)).foregroundStyle(Theme.textSecondary)
                }
            }.frame(width: 114, alignment: .trailing)
            Text(cost?.stats.spendText ?? "—").frame(width: 92, alignment: .trailing)
            Text(cost.map { TokenFormat.compact($0.stats.totalTokens) } ?? "—").frame(width: 82, alignment: .trailing)
            VStack(alignment: .trailing, spacing: 5) {
                Text(cost?.cacheText ?? "—")
                if let share = cost?.cacheShare {
                    ShareBar(value: share, tint: Theme.blue, height: 4).frame(width: 64)
                }
            }.frame(width: 94, alignment: .trailing)
            Text(cost?.nominalText ?? "—").foregroundStyle(Theme.textSecondary)
                .frame(width: 105, alignment: .trailing)
            Text(LabelFormat.rate(cost?.realized)).foregroundStyle(cost?.aboveNominal == true ? Theme.orange : Theme.textPrimary)
                .frame(width: 84, alignment: .trailing)
                .help("实扣 ÷ 标准价 " + (cost.map { MoneyFormat.price($0.stats.standardCost) } ?? "—"))
        }
        .lineLimit(1).minimumScaleFactor(0.75).font(.number(12.5))
        .padding(.horizontal, 18).padding(.vertical, 14)
        .background(best ? Theme.accent.opacity(0.055) : Color.clear)
    }

    private func matrix(_ sites: [Row], refreshing: Bool) -> some View {
        let names = Set(sites.flatMap { $0.models.keys })
            .filter { filterText.isEmpty || $0.localizedCaseInsensitiveContains(filterText) }
            .sorted()
        return Panel(padding: 0, radius: 16) {
            VStack(spacing: 0) {
                HStack {
                    Text("同模型比价").font(.ui(15, .semibold))
                    Text("元 / 百万 Token").font(.ui(11)).foregroundStyle(Theme.textSecondary)
                    Spacer()
                    HStack {
                        Image(systemName: "magnifyingglass")
                        TextField("搜索模型", text: $filterText).textFieldStyle(.plain).frame(width: 138)
                    }.font(.ui(12)).padding(8).background(Theme.cardMuted, in: RoundedRectangle(cornerRadius: 8))
                }.padding(.horizontal, 18).padding(.vertical, 12)
                if names.isEmpty {
                    Text(filterText.isEmpty ? "暂无按 Token 计费的模型用量，可切换时间范围" : "没有匹配的模型")
                        .font(.ui(12)).foregroundStyle(Theme.textSecondary).padding(24)
                } else if sites.count > 3 {
                    ScrollView(.horizontal) {
                        matrixContents(sites, names: names, refreshing: refreshing)
                            .frame(width: 230 + CGFloat(sites.count) * 208)
                    }
                } else {
                    matrixContents(sites, names: names, refreshing: refreshing)
                }
            }
        }
    }

    private func matrixContents(_ sites: [Row], names: [String], refreshing: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("模型").frame(width: 182, alignment: .leading)
                ForEach(sites) { row in
                    Text(row.site.name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.font(.ui(12, .medium)).foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 18).padding(.vertical, 10).background(Theme.cardMuted)
            ForEach(names, id: \.self) { name in
                let prices = sites.compactMap { $0.models[name]?.cnyPerMillion }
                let minPrice = prices.count > 1 && !refreshing ? prices.min() : nil
                Divider().overlay(Theme.border.opacity(0.6))
                HStack(spacing: 12) {
                    Text(name).font(.ui(12.5, .semibold)).lineLimit(2).truncationMode(.middle)
                        .frame(width: 182, alignment: .leading).help(name)
                    ForEach(sites) { row in
                        modelCell(row, name: name, minimum: minPrice)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(.horizontal, 18).padding(.vertical, 12)
            }
        }
    }

    @ViewBuilder
    private func modelCell(_ row: Row, name: String, minimum: Double?) -> some View {
        if let cost = row.models[name] {
            let best = minimum != nil && minimum == cost.cnyPerMillion
            let report = model.verificationReports.first {
                $0.siteID == row.id && $0.model == name && $0.endpoint == model.apiBaseURL(for: row.id)
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(cost.price).font(.number(14, .bold)).foregroundStyle(best ? Theme.accent : Theme.textPrimary)
                    if best {
                        Pill("最低", color: Theme.accent)
                    } else if let price = cost.cnyPerMillion, let minimum, minimum > 0 {
                        Text(String(format: "+%.1f%%", (price / minimum - 1) * 100))
                            .font(.number(11)).foregroundStyle(Theme.textSecondary)
                    }
                }
                Text("\(TokenFormat.compact(cost.stats.totalTokens)) · 缓存读取 \(cost.cacheText)")
                    .font(.ui(11)).foregroundStyle(Theme.textSecondary)
                Button {
                    if row.id != model.activeSiteID { model.selectSite(row.id) }
                    if let report { model.selectVerificationReport(siteID: row.id, id: report.id) }
                    model.startVerification(for: name)
                } label: {
                    Label(report?.verdict.title ?? "去验真", systemImage: report?.verdict.symbol ?? "checkmark.shield")
                        .font(.ui(11, .medium))
                }.buttonStyle(.plain).foregroundStyle(report.map { VerificationPalette.color($0.verdict) } ?? Theme.blue)
                    .help(report.map { DateFormat.dayTime($0.testedAt) + " · " + $0.suite.title } ?? "打开验真配置")
            }
            .help("扣费 \(cost.stats.spendText) · 标称 \(cost.nominalText) · 实扣 \(LabelFormat.rate(cost.realized))\n输入 \(TokenFormat.compact(cost.stats.inputTokens)) · 输出 \(TokenFormat.compact(cost.stats.outputTokens))")
        } else if row.status.isEmpty, let quote = row.snapshot?.prices[name] {
            Text(quote.isPerCall ? "按次计费" : "未使用").font(.ui(11)).foregroundStyle(Theme.textSecondary)
                .help("目录价 · 输入 \(MoneyFormat.price(quote.token?.input, currency: quote.currency)) · 输出 \(MoneyFormat.price(quote.token?.output, currency: quote.currency))")
        } else {
            Text("—").foregroundStyle(Theme.textTertiary)
        }
    }

    // MARK: - 官方订阅对比

    private func officialSubscription(_ costs: [UsageCost]) -> some View {
        Panel(padding: 0, radius: 16) {
            VStack(spacing: 0) {
                officialHeaderBar
                officialTableHeader
                ForEach(OfficialPlans.plans) { plan in
                    Divider().overlay(Theme.border.opacity(0.6))
                    officialRow(plan)
                }
                Divider().overlay(Theme.border.opacity(0.6))
                if range == .month, !costs.isEmpty {
                    officialUserRow(costs)
                } else {
                    Text(range == .month ? "暂无可参与对比的站点用量（需要已同步且有实际扣费与 Token）。"
                                         : "切到「近 30 天」可按你的实际用量对比官方订阅。")
                        .font(.ui(11)).foregroundStyle(Theme.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 18).padding(.vertical, 11)
                }
            }
        }
    }

    private var officialHeaderBar: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Text("官方订阅对比").font(.ui(15, .semibold))
                    Pill("ChatGPT", color: Theme.green)
                }
                Text("官方只给用量百分比，不公布固定 Token 数；月额度按第三方实测周额度折算，Token 按 GPT-6.2 Sol 混合用量估算。")
                    .font(.ui(11)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button { showOfficialHelp.toggle() } label: {
                Label("折算口径", systemImage: "info.circle")
            }.buttonStyle(.plain).font(.ui(12)).foregroundStyle(Theme.textSecondary)
                .popover(isPresented: $showOfficialHelp) { officialHelpPanel }
        }.padding(.horizontal, 18).padding(.vertical, 14)
    }

    private var officialTableHeader: some View {
        HStack(spacing: 10) {
            Text("方案").frame(maxWidth: .infinity, alignment: .leading)
            Text("月费").frame(width: 54, alignment: .trailing)
            Text("月额度 · API 等价").frame(width: 142, alignment: .trailing)
            Text("约合 Token / 月").frame(width: 112, alignment: .trailing)
            Text("每百万 Token 均价").frame(width: 128, alignment: .trailing)
        }
        .font(.ui(11, .medium)).foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 18).padding(.vertical, 10).background(Theme.cardMuted)
    }

    private func officialRow(_ plan: OfficialPlan) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(plan.name).font(.ui(13, .semibold))
                    if plan.multipleOfPlus > 1 {
                        Pill("约 \(Int(plan.multipleOfPlus))× Plus", color: Theme.accent)
                    }
                }
                Text(plan.note).font(.ui(11)).foregroundStyle(Theme.textSecondary)
            }.frame(maxWidth: .infinity, alignment: .leading)

            Text(MoneyFormat.usd(plan.monthlyUSD, decimals: 0))
                .font(.number(13, .bold))
                .frame(width: 54, alignment: .trailing)
                .help("官方月费，按月计费")

            VStack(alignment: .trailing, spacing: 3) {
                Text("≈" + MoneyFormat.usd(plan.monthlyAPIUSD, decimals: 0)).font(.number(13, .bold))
                Text(String(format: "周 ≈$%.0f · %.1f× 月费", plan.weeklyAPIUSD, plan.valueMultiple))
                    .font(.ui(10)).foregroundStyle(Theme.textSecondary)
            }.frame(width: 142, alignment: .trailing)
                .help("月额度 = 周额度 × 52/12。周额度为第三方实测的 API 等价金额，用满才成立。")

            Text("≈" + TokenFormat.yi(plan.monthlyTokens))
                .font(.number(13, .bold))
                .frame(width: 112, alignment: .trailing)
                .help("按 GPT-6.2 Sol 混合口径：输入:输出 = 4:1，输入缓存命中 60%，折合 67.2 额度/百万 Token")

            Text("≈" + MoneyFormat.price(plan.usdPerMillion))
                .font(.number(13, .bold)).foregroundStyle(Theme.accent)
                .frame(width: 128, alignment: .trailing)
                .help("月费 ÷ 月 Token 数；用不满时实际单价更高")
        }
        .lineLimit(1).minimumScaleFactor(0.72)
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    @ViewBuilder
    private func officialUserRow(_ costs: [UsageCost]) -> some View {
        let tokens = costs.reduce(0.0) { $0 + Double($1.stats.totalTokens) }
        let spendUSD = costs.reduce(0.0) { $0 + $1.stats.actualCost }
        if let weighted = UsageCost.weightedPrice(costs), tokens > 0 {
            let plusCNY = OfficialPlans.plans[0].usdPerMillion * model.settings.cnyPerUSD
            let proCNY = OfficialPlans.plans[1].usdPerMillion * model.settings.cnyPerUSD
            let ratio = proCNY > 0 ? weighted / proCNY : 0
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("你的站点 · 近 30 天").font(.ui(13, .semibold))
                        Pill(ratio <= 1 ? "低于官方 Pro 折算" : String(format: "官方 Pro 折算的 %.1f×", ratio),
                             color: ratio <= 1 ? Theme.accent : Theme.orange)
                            .help("中转站加权均价覆盖全部模型；官方按 GPT-6.2 Sol 混合口径估算，模型结构不同，仅作量级参考。")
                    }
                    Text("\(costs.count) 站参与比价 · 共 \(TokenFormat.yi(tokens)) Token · 实付 \(MoneyFormat.usd(spendUSD))")
                        .font(.ui(11)).foregroundStyle(Theme.textSecondary)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 3) {
                    Text("加权均价 " + MoneyFormat.price(weighted, currency: "CNY") + " / 百万")
                        .font(.number(13, .bold))
                    Text("官方混合口径：Plus \(MoneyFormat.price(plusCNY, currency: "CNY")) · Pro \(MoneyFormat.price(proCNY, currency: "CNY")) / 百万")
                        .font(.ui(10)).foregroundStyle(Theme.textSecondary)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.72)
            .padding(.horizontal, 18).padding(.vertical, 12)
        }
    }

    private var officialHelpPanel: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("官方订阅怎么折算").font(.ui(14, .bold))
            Text("• 官方只在「设置 → 用量」显示百分比，不公布固定 Token 数或消息数。")
            Text("• 周额度（API 等价）：Plus 取第三方实测中位数 ≈$67（区间 $61–81）；Pro 100 / 200 / 500 按 OpenAI 10 月额度调整后的 10× / 20× / 50× Plus 估算，每月按 52/12 周折算。")
            Text("• 官方费率卡（标准速度，每百万 Token 额度）：GPT-6.2 Sol 输入 50 / 缓存 2.5 / 输出 250，Astra 200 / 10 / 1,000。1 额度 = $0.04（官方邮件：62,500 额度 = $2,500），与 API 标价同价。")
            Text("• 默认 Token 口径：GPT-6.2 Sol，输入:输出 = 4:1，输入缓存命中 60% → 每百万 Token 消耗 67.2 额度（≈$2.69）。全输出 ×0.27，全未缓存输入 ×1.34，Astra 混合 ×0.25。")
            Text("• 只有把额度用满才成立；用不满单价更高。Fast / Ultrafast 消耗更快（最高 8×）；即时模式下不限量的文字聊天不扣额度。")
            Divider()
            Text("来源").font(.ui(11, .semibold)).foregroundStyle(Theme.textSecondary)
            Link("OpenAI 费率卡（Plus / Pro）", destination: URL(string: "https://help.openai.com/zh-hans-cn/articles/12642688-chatgpt-rate-card-for-plus-pro-and-business")!)
            Link("OpenAI · ChatGPT Pro 方案档位", destination: URL(string: "https://help.openai.com/zh-hans-cn/articles/9793128-about-chatgpt-pro-tiers")!)
            Link("tibo-api · 订阅折算实测（2026-12-04）", destination: URL(string: "https://tibo-api.com/docs/tibo-api-vs-chatgpt-plans-20261204.pdf")!)
            Link("Enjoy · Plus vs Pro 倍数（2026-12-18）", destination: URL(string: "https://enjoy.dev/blog/chatgpt-plus-vs-pro-codex/")!)
        }
        .font(.ui(12)).foregroundStyle(Theme.textPrimary)
        .lineSpacing(2)
        .padding(18).frame(width: 440)
    }
}
