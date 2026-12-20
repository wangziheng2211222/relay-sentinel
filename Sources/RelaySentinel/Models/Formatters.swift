import Foundation

enum MoneyFormat {
    private static func decimalFormatter(decimals: Int) -> NumberFormatter {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = decimals
        formatter.maximumFractionDigits = decimals
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.groupingSize = 3
        return formatter
    }

    static func number(_ value: Double, decimals: Int = 2) -> String {
        decimalFormatter(decimals: decimals).string(from: NSNumber(value: value))
            ?? String(format: "%.\(decimals)f", value)
    }

    static func usd(_ value: Double, decimals: Int = 2) -> String {
        (value < 0 ? "-$" : "$") + number(abs(value), decimals: decimals)
    }

    static func cny(_ value: Double) -> String {
        "¥" + number(value, decimals: 2)
    }

    static func currencySymbol(_ code: String) -> String {
        switch code.uppercased() {
        case "CNY", "RMB": return "¥"
        case "USD": return "$"
        case "HKD": return "HK$"
        case "EUR": return "€"
        case "JPY": return "¥"
        default: return code.uppercased() + " "
        }
    }

    static func money(_ value: Double, currency: String) -> String {
        currencySymbol(currency) + number(value, decimals: 2)
    }

    /// 单价格式化：至少两位小数，小金额保留更多有效位，最多六位。
    static func price(_ value: Double?, currency: String = "USD") -> String {
        guard let value, value.isFinite else { return "—" }
        let symbol = currencySymbol(currency)
        if value == 0 { return symbol + "0.00" }
        let magnitude = abs(value)
        let decimals: Int
        if magnitude >= 1 {
            decimals = 2
        } else if magnitude >= 0.01 {
            decimals = 3
        } else if magnitude >= 0.0001 {
            decimals = 4
        } else {
            decimals = 6
        }
        var text = number(value, decimals: decimals)
        if decimals > 2 {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
            let fractionCount = text.split(separator: ".").last.map { String($0).count } ?? 0
            if fractionCount == 0 { text += ".00" }
            else if fractionCount == 1 { text += "0" }
        }
        return symbol + text
    }

    static func compactUSD(_ value: Double) -> String {
        let magnitude = abs(value)
        if magnitude >= 1000 { return "$" + number(value / 1000, decimals: 1) + "k" }
        if magnitude >= 100 { return "$" + number(value, decimals: 0) }
        if magnitude >= 10 { return "$" + number(value, decimals: 1) }
        if magnitude == 0 { return "$0" }
        return "$" + number(value, decimals: 2)
    }
}

enum TokenFormat {
    private static func trimmed(_ value: Double, decimals: Int) -> String {
        var text = String(format: "%.\(decimals)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }

    static func compact(_ value: Int64) -> String {
        let amount = Double(value)
        if amount >= 1_000_000_000 { return trimmed(amount / 1_000_000_000, decimals: 2) + "B" }
        if amount >= 1_000_000 {
            let millions = amount / 1_000_000
            return trimmed(millions, decimals: millions >= 100 ? 1 : 2) + "M"
        }
        if amount >= 1_000 { return trimmed(amount / 1_000, decimals: 1) + "K" }
        return "\(value)"
    }

    /// 中文数量级（用于官方订阅等大数：1.08 亿、54.0 亿）。
    static func yi(_ value: Double) -> String {
        if value >= 100_000_000 { return trimmed(value / 100_000_000, decimals: 2) + " 亿" }
        if value >= 10_000 { return trimmed(value / 10_000, decimals: 1) + " 万" }
        return trimmed(value, decimals: 0)
    }

    static func exact(_ value: Int64) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = ","
        formatter.usesGroupingSeparator = true
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }
}

enum DateFormat {
    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = format
        return formatter
    }

    static func dayTime(_ date: Date) -> String {
        formatter("yyyy-MM-dd HH:mm").string(from: date)
    }

    static func dateOnly(_ date: Date) -> String {
        formatter("yyyy-MM-dd").string(from: date)
    }

    static func timeOnly(_ date: Date) -> String {
        formatter("HH:mm").string(from: date)
    }

    static func monthDay(_ date: Date) -> String {
        formatter("MM-dd").string(from: date)
    }

    static func shortDayTime(_ date: Date) -> String {
        formatter("MM-dd HH:mm").string(from: date)
    }

    static func relativeUpdate(_ date: Date, now: Date = Date()) -> String {
        let interval = now.timeIntervalSince(date)
        if interval < 45 { return "刚刚更新" }
        if interval < 3600 { return "\(Int(interval / 60)) 分钟前更新" }
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) {
            return "今天 \(timeOnly(date)) 更新"
        }
        return shortDayTime(date) + " 更新"
    }
}

extension SiteSnapshot {
    var estimatedRemainingLabel: String {
        guard let days = estimatedDaysRemaining else { return "—" }
        if days >= 365 { return "1 年以上" }
        if days >= 10 { return "约 \(Int(days.rounded())) 天" }
        if days >= 1 { return String(format: "约 %.1f 天", days) }
        let hours = max(1, Int((days * 24).rounded()))
        return "约 \(hours) 小时"
    }
}

enum LabelFormat {
    static func shortGroupName(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let noise = ["(推荐✨)", "（推荐✨）", "(推荐)", "（推荐）", "✨"]
        for item in noise {
            value = value.replacingOccurrences(of: item, with: "")
        }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? raw : value
    }

    static func rate(_ value: Double?) -> String {
        guard let value else { return "—" }
        var text = String(format: "%.3f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + "×"
    }

    static func paymentMethod(_ raw: String) -> String {
        switch raw.lowercased() {
        case "alipay": return "支付宝"
        case "wechat", "wxpay", "wechatpay": return "微信支付"
        case "stripe": return "Stripe"
        case "airwallex": return "Airwallex"
        default: return raw.isEmpty ? "—" : raw
        }
    }

    static func orderStatus(_ raw: String) -> String {
        switch raw.uppercased() {
        case "COMPLETED": return "已完成"
        case "PENDING": return "待支付"
        case "FAILED": return "失败"
        case "REFUNDED": return "已退款"
        case "EXPIRED": return "已过期"
        case "CANCELLED", "CANCELED": return "已取消"
        default: return raw
        }
    }

    static func platformName(_ raw: String) -> String {
        switch raw.lowercased() {
        case "openai": return "OpenAI"
        case "anthropic": return "Anthropic"
        case "gemini", "google": return "Gemini"
        case "deepseek": return "DeepSeek"
        case "zhipu", "glm": return "智谱 GLM"
        case "kimi", "moonshot": return "Kimi"
        case "minimax": return "MiniMax"
        case "": return "其他"
        default: return raw.prefix(1).uppercased() + raw.dropFirst()
        }
    }

    static func billingMode(_ raw: String) -> String {
        switch raw.lowercased() {
        case "token": return "按 Token 计费"
        case "per_call", "per_request": return "按次计费"
        case "image": return "按图片计费"
        case "video": return "按视频计费"
        default: return raw
        }
    }
}