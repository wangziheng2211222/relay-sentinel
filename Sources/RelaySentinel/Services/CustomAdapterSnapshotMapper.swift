import Foundation

/// 把自定义适配器 `map(responses, ctx)` 返回的归一化对象转换为 `SiteSnapshot`。
enum CustomAdapterSnapshotMapper {
    static func map(
        normalized: [String: Any],
        site: RelaySite,
        adapter: CustomAdapterDefinition,
        now: Date,
        timeZone: TimeZone,
        apiBaseURL: String
    ) throws -> ProviderFetchResult {
        guard let profileObject = normalized["profile"] as? [String: Any] else {
            throw ProviderError.decoding("适配器的 map 没有返回 profile 对象")
        }
        guard let balance = number(profileObject["balance"]) else {
            throw ProviderError.decoding("适配器返回的 profile.balance 不是数字")
        }
        let accountLabelRaw = text(profileObject["accountLabel"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let accountLabel = accountLabelRaw.isEmpty ? site.name : accountLabelRaw
        let profile = AccountProfile(
            accountLabel: accountLabel,
            balance: balance,
            frozenBalance: number(profileObject["frozenBalance"]) ?? 0,
            totalRecharged: number(profileObject["totalRecharged"]) ?? 0,
            createdAt: date(profileObject["createdAt"], timeZone: timeZone)
        )

        // MARK: Usage

        var allTime = UsageStats.zero
        var rangeStats: [String: PeriodStats] = [:]
        var rangeModels: [String: [ModelUsage]] = [:]
        var trend: [DailySpend] = []
        var lifetimeCostAvailable: Bool? = nil

        if let usageObject = normalized["usage"] as? [String: Any] {
            let rangesObject = usageObject["ranges"] as? [String: Any]
            let allRaw = usageObject["allTime"] as? [String: Any] ?? rangesObject?["all"] as? [String: Any]
            let todayRaw = usageObject["today"] as? [String: Any] ?? rangesObject?["today"] as? [String: Any]
            let allPeriod = parsePeriod(allRaw)
            let todayPeriod = parsePeriod(todayRaw)

            for range in UsageRange.allCases {
                let raw: [String: Any]?
                switch range {
                case .today:
                    raw = todayRaw
                case .week, .month:
                    raw = rangesObject?[range.rawValue] as? [String: Any]
                case .all:
                    raw = allRaw
                }
                rangeStats[range.rawValue] = raw == nil ? .zero : parsePeriod(raw)
            }

            if let modelsObject = usageObject["models"] as? [String: Any] {
                for (rangeKey, value) in modelsObject {
                    guard let rows = value as? [Any] else { continue }
                    var parsed: [ModelUsage] = []
                    for row in rows {
                        guard let rowObject = row as? [String: Any], let item = parseModelUsage(rowObject) else { continue }
                        parsed.append(item)
                    }
                    rangeModels[rangeKey] = parsed
                }
            }

            if let trendRows = usageObject["trend"] as? [Any] {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = timeZone
                for row in trendRows {
                    guard let rowObject = row as? [String: Any],
                          let rawDate = date(rowObject["date"], timeZone: timeZone) else { continue }
                    let actual = number(rowObject["actualCost"]) ?? number(rowObject["cost"]) ?? number(rowObject["standardCost"]) ?? 0
                    let standard = number(rowObject["standardCost"]) ?? number(rowObject["cost"]) ?? actual
                    trend.append(DailySpend(
                        date: calendar.startOfDay(for: rawDate),
                        standardCost: standard,
                        actualCost: actual,
                        requests: int(rowObject["requests"]) ?? 0,
                        totalTokens: int64(rowObject["totalTokens"]) ?? int64(rowObject["tokens"]) ?? 0
                    ))
                }
                trend.sort { $0.date < $1.date }
            }

            allTime = UsageStats(
                totalRequests: allPeriod.requests,
                totalInputTokens: allPeriod.inputTokens,
                totalOutputTokens: allPeriod.outputTokens,
                totalCacheCreationTokens: allPeriod.cacheCreationTokens,
                totalCacheReadTokens: allPeriod.cacheReadTokens,
                totalTokens: allPeriod.totalTokens,
                totalCost: allPeriod.standardCost,
                totalActualCost: allPeriod.actualCost,
                todayRequests: todayPeriod.requests,
                todayInputTokens: todayPeriod.inputTokens,
                todayOutputTokens: todayPeriod.outputTokens,
                todayTokens: todayPeriod.totalTokens,
                todayCost: todayPeriod.standardCost,
                todayActualCost: todayPeriod.actualCost,
                hasTodayActualCost: todayPeriod.hasActualCost
            )
            if allRaw != nil {
                lifetimeCostAvailable = true
            }
        }

        // MARK: Prices & groups

        var prices: [String: ModelPriceQuote] = [:]
        if let priceRows = normalized["prices"] as? [Any] {
            for row in priceRows {
                guard let object = row as? [String: Any],
                      let modelName = text(object["model"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !modelName.isEmpty else { continue }
                mergePrice(object, modelName: modelName, into: &prices, isFirst: prices[modelName] == nil)
            }
        } else if let priceMap = normalized["prices"] as? [String: Any] {
            for (modelName, value) in priceMap {
                guard let object = value as? [String: Any], !modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                var mutable = object
                if mutable["model"] == nil { mutable["model"] = modelName }
                mergePrice(mutable, modelName: modelName, into: &prices, isFirst: prices[modelName] == nil)
            }
        }

        var pricingGroups: [PricingGroupInfo] = []
        if let rows = normalized["pricingGroups"] as? [Any] {
            for (index, row) in rows.enumerated() {
                guard let object = row as? [String: Any] else { continue }
                let id = int(object["id"]) ?? (index + 1)
                let name = text(object["name"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                pricingGroups.append(PricingGroupInfo(
                    id: id,
                    name: name.isEmpty ? "分组 \(id)" : name,
                    platform: text(object["platform"]) ?? "",
                    effectiveRate: number(object["effectiveRate"])
                ))
            }
        }

        var userGroups: [UserGroup] = []
        if let rows = normalized["userGroups"] as? [Any] {
            for (index, row) in rows.enumerated() {
                guard let object = row as? [String: Any] else { continue }
                let id = int(object["id"]) ?? (index + 1)
                let name = text(object["name"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let keyNames = (object["keyNames"] as? [Any])?.compactMap { text($0) } ?? []
                userGroups.append(UserGroup(
                    id: id,
                    name: name.isEmpty ? "分组 \(id)" : name,
                    platform: text(object["platform"]) ?? "",
                    rateMultiplier: number(object["rateMultiplier"]),
                    keyNames: keyNames
                ))
            }
        }

        // MARK: Orders

        var orders: [RechargeOrder] = []
        var ordersAvailable: Bool? = nil
        var ordersSummary = RechargeSummary.empty
        if let orderRows = normalized["orders"] as? [Any] {
            ordersAvailable = true
            for (index, row) in orderRows.enumerated() {
                guard let object = row as? [String: Any] else { continue }
                let id = int(object["id"]) ?? (index + 1)
                let amount = number(object["amount"]) ?? 0
                let payAmount = number(object["payAmount"]) ?? amount
                let createdAt = date(object["createdAt"], timeZone: timeZone) ?? Date(timeIntervalSince1970: 0)
                orders.append(RechargeOrder(
                    id: id,
                    amount: amount,
                    payAmount: payAmount,
                    bonusAmount: number(object["bonusAmount"]) ?? 0,
                    currency: (text(object["currency"])?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "CNY",
                    paymentType: text(object["paymentType"]) ?? "",
                    outTradeNo: text(object["outTradeNo"]) ?? "",
                    status: text(object["status"]) ?? "",
                    createdAt: createdAt,
                    completedAt: date(object["completedAt"], timeZone: timeZone),
                    refundAmount: number(object["refundAmount"]) ?? 0
                ))
            }
            orders.sort { $0.effectiveDate > $1.effectiveDate }
            ordersSummary = summarize(orders: orders)
        }

        // MARK: API keys

        var keySummaries: [APIKeySummary] = []
        var discoveredKeys: [DiscoveredAPIKey] = []
        var keysProvided: Bool? = nil
        if let keyRows = normalized["keys"] as? [Any] {
            keysProvided = true
            for row in keyRows {
                guard let object = row as? [String: Any] else { continue }
                let id: Int
                if let parsedID = int(object["id"]) {
                    id = parsedID
                } else {
                    id = keySummaries.count + 1
                }
                let rawKey = text(object["rawKey"])?.trimmingCharacters(in: .whitespacesAndNewlines)
                let fullKey = (rawKey?.isEmpty ?? true) ? nil : rawKey
                let maskedRaw = text(object["maskedKey"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let masked: String
                if let fullKey {
                    masked = Sub2APIProvider.maskAPIKey(fullKey)
                } else if !maskedRaw.isEmpty {
                    masked = maskedRaw
                } else {
                    masked = "—"
                }
                let name = text(object["name"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let groupName = text(object["groupName"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let statusRaw = text(object["status"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let summary = APIKeySummary(
                    id: id,
                    name: name,
                    maskedKey: masked,
                    groupId: int(object["groupId"]),
                    groupName: groupName,
                    platform: text(object["platform"]) ?? "",
                    rateMultiplier: number(object["rateMultiplier"]),
                    status: statusRaw.isEmpty ? "active" : statusRaw
                )
                keySummaries.append(summary)
                if let fullKey {
                    discoveredKeys.append(DiscoveredAPIKey(id: id, rawKey: fullKey, summary: summary))
                }
            }
            keySummaries.sort { lhs, rhs in
                if lhs.isActive != rhs.isActive { return lhs.isActive && !rhs.isActive }
                return lhs.id > rhs.id
            }
        }

        let snapshot = SiteSnapshot(
            siteID: site.id,
            fetchedAt: now,
            profile: profile,
            allTime: allTime,
            rangeStats: rangeStats,
            rangeModels: rangeModels,
            trend: trend,
            prices: prices,
            pricingGroups: pricingGroups,
            userGroups: userGroups,
            orders: orders,
            ordersSummary: ordersSummary,
            ordersAvailable: ordersAvailable,
            lifetimeCostAvailable: lifetimeCostAvailable,
            apiKeys: keysProvided == true ? keySummaries : nil,
            apiBaseURL: apiBaseURL,
            balanceCheckedAt: nil,
            balanceSource: nil
        )
        return ProviderFetchResult(snapshot: snapshot, discoveredKeys: discoveredKeys, apiBaseURL: apiBaseURL)
    }

    // MARK: - Period parsing

    private static func parsePeriod(_ raw: [String: Any]?) -> PeriodStats {
        guard let raw, !raw.isEmpty else { return .zero }
        let input = int64(raw["inputTokens"]) ?? 0
        let output = int64(raw["outputTokens"]) ?? 0
        let cacheCreation = int64(raw["cacheCreationTokens"]) ?? 0
        let cacheRead = int64(raw["cacheReadTokens"]) ?? 0
        let total = int64(raw["totalTokens"]) ?? (input + output + cacheCreation + cacheRead)
        let actualRaw = number(raw["actualCost"]) ?? number(raw["cost"])
        let standardRaw = number(raw["standardCost"])
        let actual = actualRaw ?? standardRaw ?? 0
        let standard = standardRaw ?? actualRaw ?? 0
        let hasActual: Bool? = (actualRaw != nil || standardRaw != nil) ? true : nil
        let hasCacheRead: Bool? = raw.keys.contains("cacheReadTokens") ? true : nil
        return PeriodStats(
            requests: int(raw["requests"]) ?? 0,
            inputTokens: input,
            outputTokens: output,
            cacheCreationTokens: cacheCreation,
            cacheReadTokens: cacheRead,
            totalTokens: total,
            standardCost: standard,
            actualCost: actual,
            hasActualCost: hasActual,
            hasCacheRead: hasCacheRead
        )
    }

    private static func parseModelUsage(_ raw: [String: Any]) -> ModelUsage? {
        let modelName = text(raw["model"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !modelName.isEmpty else { return nil }
        let period = parsePeriod(raw)
        return ModelUsage(
            model: modelName,
            requests: period.requests,
            inputTokens: period.inputTokens,
            outputTokens: period.outputTokens,
            cacheCreationTokens: period.cacheCreationTokens,
            cacheReadTokens: period.cacheReadTokens,
            totalTokens: period.totalTokens,
            standardCost: period.standardCost,
            actualCost: period.actualCost,
            hasActualCost: period.hasActualCost,
            hasCacheRead: period.hasCacheRead
        )
    }

    // MARK: - Pricing parsing

    private static func parseTokenQuote(_ object: [String: Any]) -> TokenPriceQuote? {
        let quote = TokenPriceQuote(
            input: number(object["input"]),
            output: number(object["output"]),
            cacheRead: number(object["cacheRead"]),
            cacheWrite: number(object["cacheWrite"]),
            cacheWrite1h: number(object["cacheWrite1h"])
        )
        return quote.isEmpty ? nil : quote
    }

    private static func mergePrice(_ object: [String: Any], modelName: String, into prices: inout [String: ModelPriceQuote], isFirst: Bool) {
        let tokenSource = object["token"] as? [String: Any] ?? object
        let token = parseTokenQuote(tokenSource)
        let longContextObject = object["longContext"] as? [String: Any]
        let longContext = longContextObject.flatMap { parseTokenQuote($0) }
        let callPrice = number(object["callUnitPrice"]) ?? number(object["callPrice"])
        let callDescription = text(object["callDescription"])
        let billingRaw = text(object["billingMode"])?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let billingMode = billingRaw.isEmpty ? ((callPrice != nil && token == nil) ? "per_call" : "token") : billingRaw
        let currency = text(object["currency"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "USD"
        let platform = text(object["platform"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let note = text(object["note"]) ?? ""
        let groupId = int(object["groupId"])
        let groupName = text(object["groupName"])?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveRate = number(object["effectiveRate"])
        let longContextThreshold = int(object["longContextThreshold"])
        let requestedBase = bool(object["isBasePrice"])
        let baseFlag = requestedBase ?? isFirst

        let quote = ModelPriceQuote(
            model: modelName,
            platform: platform,
            billingMode: billingMode,
            currency: currency.isEmpty ? "USD" : currency,
            note: note,
            isBasePrice: baseFlag,
            groupId: groupId,
            groupName: (groupName?.isEmpty ?? true) ? nil : groupName,
            effectiveRate: effectiveRate,
            token: token,
            longContextThreshold: longContextThreshold,
            longContext: longContext,
            callUnitPrice: callPrice,
            callDescription: callDescription,
            baseToken: baseFlag ? token : nil,
            baseLongContextThreshold: baseFlag ? longContextThreshold : nil,
            baseLongContext: baseFlag ? longContext : nil,
            baseCallUnitPrice: baseFlag ? callPrice : nil,
            baseCallDescription: baseFlag ? callDescription : nil,
            alternateGroups: [],
            officialToken: nil,
            officialCurrency: nil
        )

        guard var existing = prices[modelName] else {
            prices[modelName] = quote
            return
        }

        if baseFlag && !existing.isBasePrice {
            let previousOption = GroupPriceOption(
                groupId: existing.groupId ?? 0,
                groupName: existing.groupName ?? "默认",
                effectiveRate: existing.effectiveRate,
                token: existing.token,
                longContextThreshold: existing.longContextThreshold,
                longContext: existing.longContext,
                callUnitPrice: existing.callUnitPrice,
                callDescription: existing.callDescription
            )
            var replacement = quote
            replacement.alternateGroups = [previousOption] + existing.alternateGroups
            prices[modelName] = replacement
        } else {
            let option = GroupPriceOption(
                groupId: groupId ?? (existing.alternateGroups.count + 1),
                groupName: (groupName?.isEmpty ?? true) ? "分组 \(groupId ?? (existing.alternateGroups.count + 1))" : groupName!,
                effectiveRate: effectiveRate,
                token: token,
                longContextThreshold: longContextThreshold,
                longContext: longContext,
                callUnitPrice: callPrice,
                callDescription: callDescription
            )
            existing.alternateGroups.append(option)
            prices[modelName] = existing
        }
    }

    // MARK: - Summary

    private static func summarize(orders: [RechargeOrder]) -> RechargeSummary {
        let completed = orders.filter { $0.status.uppercased() == "COMPLETED" }
        let currency = completed.first?.currency ?? orders.first?.currency ?? "CNY"
        return RechargeSummary(
            count: completed.count,
            totalPaid: completed.reduce(0) { $0 + $1.payAmount },
            totalCredited: completed.reduce(0) { $0 + $1.amount },
            totalBonus: completed.reduce(0) { $0 + $1.bonusAmount },
            currency: currency
        )
    }

    // MARK: - Value coercion

    private static func text(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        if let string = value as? String { return string }
        if let number = value as? NSNumber {
            if CustomAdapterValue.isBool(number) { return number.boolValue ? "true" : "false" }
            return number.stringValue
        }
        return nil
    }

    private static func number(_ value: Any?) -> Double? {
        guard let value, !(value is NSNull) else { return nil }
        if let number = value as? NSNumber {
            if CustomAdapterValue.isBool(number) { return nil }
            let result = number.doubleValue
            return result.isFinite ? result : nil
        }
        if let string = value as? String {
            let normalized = string.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let parsed = Double(normalized), parsed.isFinite { return parsed }
        }
        return nil
    }

    private static func int(_ value: Any?) -> Int? {
        guard let number = number(value) else { return nil }
        return Int(number.rounded())
    }

    private static func int64(_ value: Any?) -> Int64? {
        guard let number = number(value) else { return nil }
        return Int64(number.rounded())
    }

    private static func bool(_ value: Any?) -> Bool? {
        guard let value, !(value is NSNull) else { return nil }
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String {
            let lower = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["true", "1", "yes"].contains(lower) { return true }
            if ["false", "0", "no"].contains(lower) { return false }
        }
        return nil
    }

    private static func date(_ value: Any?, timeZone: TimeZone) -> Date? {
        guard let value, !(value is NSNull) else { return nil }
        if let number = value as? NSNumber {
            if CustomAdapterValue.isBool(number) { return nil }
            let raw = number.doubleValue
            guard raw.isFinite, raw > 0 else { return nil }
            return Date(timeIntervalSince1970: raw > 100_000_000_000 ? raw / 1000 : raw)
        }
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let numeric = Double(trimmed), numeric.isFinite, numeric > 0 {
            return Date(timeIntervalSince1970: numeric > 100_000_000_000 ? numeric / 1000 : numeric)
        }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = fractional.date(from: trimmed) { return parsed }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let parsed = iso.date(from: trimmed) { return parsed }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd", "yyyy/MM/dd", "yyyy/MM/dd HH:mm:ss"] {
            formatter.dateFormat = format
            if let parsed = formatter.date(from: trimmed) { return parsed }
        }
        return nil
    }
}