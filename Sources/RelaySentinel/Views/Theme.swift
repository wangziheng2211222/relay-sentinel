import SwiftUI
import AppKit

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        let red = CGFloat((hex >> 16) & 0xFF) / 255.0
        let green = CGFloat((hex >> 8) & 0xFF) / 255.0
        let blue = CGFloat(hex & 0xFF) / 255.0
        self.init(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(nsColor: NSColor(hex: hex, alpha: CGFloat(alpha)))
    }

    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light)
        })
    }
}

enum Theme {
    // Surfaces
    static let background = Color(light: 0xF3F6F3, dark: 0x0F1213)
    static let sidebar = Color(light: 0xEBEFEA, dark: 0x15191B)
    static let card = Color(light: 0xFFFFFF, dark: 0x1A1E21)
    static let cardMuted = Color(light: 0xF7F9F7, dark: 0x202529)
    static let hover = Color(light: 0xF2F7F4, dark: 0x232A2D)
    static let border = Color(light: 0xE0E7E2, dark: 0x2A3034)
    static let borderStrong = Color(light: 0xCFD9D3, dark: 0x384046)

    // Text
    static let textPrimary = Color(light: 0x14201C, dark: 0xF2F6F4)
    static let textSecondary = Color(light: 0x62716B, dark: 0x97A6A0)
    static let textTertiary = Color(light: 0x71817B, dark: 0x879690)

    // Brand
    static let accent = Color(light: 0x0E8C73, dark: 0x41C7A6)
    static let accentSoft = Color(light: 0xE1F2EC, dark: 0x12332C)
    static let accentDeep = Color(hex: 0x0B342F)
    static let accentMid = Color(hex: 0x0F5A4D)
    static let accentBright = Color(hex: 0x1E9C80)
    static let sidebarSelection = Color(light: 0xDCEAE3, dark: 0x1D3A32)

    // Semantic
    static let orange = Color(light: 0xD9791F, dark: 0xF0A24A)
    static let red = Color(light: 0xD34B4B, dark: 0xF07777)
    static let blue = Color(light: 0x3E6FDE, dark: 0x6E96F5)
    static let purple = Color(light: 0x7A5FD3, dark: 0xA18AF0)
    static let green = Color(light: 0x1E9060, dark: 0x4BCB93)
    static let yellow = Color(light: 0xC49524, dark: 0xE8BF57)

    static let heroGradient = LinearGradient(
        colors: [Color(hex: 0x0A302B), Color(hex: 0x0F574A), Color(hex: 0x1A8C72)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static func platformColor(_ platform: String) -> Color {
        switch platform.lowercased() {
        case "openai": return Color(hex: 0x15A383)
        case "anthropic": return Color(hex: 0xD97757)
        case "gemini", "google": return Color(hex: 0x4C7CF3)
        case "deepseek": return Color(hex: 0x5669F2)
        case "zhipu", "glm": return Color(hex: 0x8B6FE8)
        case "kimi", "moonshot": return Color(hex: 0x2E3A59)
        case "minimax": return Color(hex: 0xE0679A)
        default: return Theme.accent
        }
    }

    static func platformInitials(_ platform: String) -> String {
        switch platform.lowercased() {
        case "openai": return "OA"
        case "anthropic": return "AN"
        case "gemini", "google": return "GM"
        case "deepseek": return "DS"
        case "zhipu", "glm": return "GL"
        case "kimi", "moonshot": return "KM"
        case "minimax": return "MM"
        default:
            let cleaned = platform.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.isEmpty { return "AI" }
            return String(cleaned.prefix(2)).uppercased()
        }
    }
}

extension Font {
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    static func number(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded).monospacedDigit()
    }
}