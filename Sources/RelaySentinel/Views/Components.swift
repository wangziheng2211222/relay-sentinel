import SwiftUI
import AppKit

// MARK: - Brand & Marks

struct AuthorLink: View {
    private static let profile = URL(string: "https://www.xiaohongshu.com/user/profile/6337f9a80000000018029491")!
    private static let name = "子恒恒-AICG"

    var body: some View {
        Link(destination: Self.profile) {
            HStack(spacing: 5) {
                Text("作者")
                Text(verbatim: Self.name).fontWeight(.semibold)
                Spacer(minLength: 8)
                HStack(spacing: 3) {
                    Text("小红书")
                    Image(systemName: "arrow.up.right").font(.ui(10, .semibold))
                }
                .foregroundStyle(Theme.accent)
            }
            .font(.ui(11.5, .medium))
            .foregroundStyle(Theme.textSecondary)
            .frame(width: 188, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("作者 \(Self.name) 的小红书主页")
        .help("打开 \(Self.name) 的小红书主页")
    }
}

struct AppMark: View {
    var size: CGFloat = 34

    private var logoImage: NSImage? {
        Bundle.main.image(forResource: "BrandMark") ?? NSApplication.shared.applicationIconImage
    }

    var body: some View {
        Group {
            if let logoImage {
                Image(nsImage: logoImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: 0x2BB899), Color(hex: 0x0C4A41)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        Text("镖")
                            .font(.system(size: size * 0.5, weight: .heavy, design: .rounded))
                            .foregroundStyle(Color.white)
                    )
            }
        }
        .frame(width: size, height: size)
        .shadow(color: Color(hex: 0x0C4A41).opacity(0.24), radius: size * 0.18, x: 0, y: size * 0.08)
    }
}

struct PlatformMark: View {
    let platform: String
    var size: CGFloat = 28

    var body: some View {
        let color = Theme.platformColor(platform)
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.31, style: .continuous)
                .fill(color.opacity(0.13))
            RoundedRectangle(cornerRadius: size * 0.31, style: .continuous)
                .strokeBorder(color.opacity(0.22), lineWidth: 1)
            Text(Theme.platformInitials(platform))
                .font(.system(size: size * 0.32, weight: .heavy, design: .rounded))
                .foregroundStyle(color)
                .kerning(-0.2)
        }
        .frame(width: size, height: size)
    }
}

struct SoftIcon: View {
    let icon: String
    let tint: Color
    var size: CGFloat = 30
    var iconSize: CGFloat = 13

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
                .fill(tint.opacity(0.13))
            Image(systemName: icon)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(tint)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Basic Containers

struct Panel<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    var padding: CGFloat = 18
    var radius: CGFloat = 18
    let content: () -> Content

    init(padding: CGFloat = 18, radius: CGFloat = 18, @ViewBuilder content: @escaping () -> Content) {
        self.padding = padding
        self.radius = radius
        self.content = content
    }

    var body: some View {
        content()
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Theme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 1)
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.18 : 0.04),
                radius: colorScheme == .dark ? 10 : 14,
                x: 0,
                y: 4
            )
    }
}

struct Pill: View {
    let text: String
    var color: Color = Theme.accent
    var icon: String? = nil

    init(_ text: String, color: Color = Theme.accent, icon: String? = nil) {
        self.text = text
        self.color = color
        self.icon = icon
    }

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon).font(.system(size: 9.5, weight: .bold))
            }
            Text(text).font(.system(size: 10.5, weight: .semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(color.opacity(0.12), in: Capsule())
        .lineLimit(1)
    }
}

struct ShareBar: View {
    let value: Double
    var tint: Color = Theme.accent
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.border.opacity(0.7))
                Capsule()
                    .fill(tint)
                    .frame(width: max(0, min(1, value)) * geometry.size.width)
            }
        }
        .frame(height: height)
    }
}

// MARK: - Buttons

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var tint: Color = Theme.accent
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, compact ? 12 : 16)
            .padding(.vertical, compact ? 7 : 9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tint.opacity(configuration.isPressed ? 0.82 : 1))
            )
            .opacity(enabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .semibold))
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, compact ? 11 : 15)
            .padding(.vertical, compact ? 7 : 9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(configuration.isPressed ? Theme.hover : Theme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 1)
            )
            .opacity(enabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct QuietButtonStyle: ButtonStyle {
    var tint: Color = Theme.accent

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(tint.opacity(configuration.isPressed ? 0.65 : 1))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(configuration.isPressed ? tint.opacity(0.10) : Color.clear)
            )
            .contentShape(Rectangle())
    }
}

struct RefreshIconButton: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Button {
            model.refresh(manual: true)
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 32, height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.card)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Theme.border, lineWidth: 1)
                )
                .rotationEffect(.degrees(model.isRefreshing ? 360 : 0))
                .animation(
                    model.isRefreshing
                        ? .linear(duration: 0.9).repeatForever(autoreverses: false)
                        : .easeOut(duration: 0.2),
                    value: model.isRefreshing
                )
        }
        .buttonStyle(.plain)
        .disabled(model.isRefreshing)
        .help("立即刷新（⌘R）")
    }
}

struct QuickBalanceButton: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let active = model.quickRefreshingSiteIDs.contains(model.activeSiteID)
        Button {
            model.refreshQuickBalance(manual: true)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: active ? "bolt.fill" : "bolt")
                    .font(.system(size: 10.5, weight: .bold))
                Text(active ? "核对中…" : "快刷余额")
            }
        }
        .buttonStyle(SecondaryButtonStyle(compact: true))
        .disabled(active || model.isRefreshing || model.activeNeedsLogin)
        .help("只用 1 个轻量请求核对余额，不刷新完整用量")
    }
}

// MARK: - Headers & Pickers

struct PageTopBar<Trailing: View>: View {
    let title: String
    let subtitle: String
    let trailing: () -> Trailing

    init(title: String, subtitle: String = "", @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.ui(12.5)).foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer(minLength: 12)
            trailing()
        }
        .frame(minHeight: 44)
    }
}

struct RangePicker: View {
    @Binding var selection: UsageRange

    var body: some View {
        HStack(spacing: 2) {
            ForEach(UsageRange.allCases) { range in
                let selected = range == selection
                Button {
                    withAnimation(.easeOut(duration: 0.16)) { selection = range }
                } label: {
                    Text(range.title)
                        .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            Capsule()
                                .fill(selected ? Theme.card : Color.clear)
                                .shadow(color: Color.black.opacity(selected ? 0.08 : 0), radius: 3, x: 0, y: 1)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Theme.sidebar.opacity(0.95), in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
    }
}

struct LastUpdatedLabel: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            if let snapshot = model.activeSnapshot {
                Text(DateFormat.relativeUpdate(snapshot.fetchedAt, now: context.date))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
    }
}

// MARK: - Toast & Empty

struct ToastView: View {
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.accent)
            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(2)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.14), radius: 16, x: 0, y: 6)
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 10) {
            SoftIcon(icon: icon, tint: Theme.accent, size: 46, iconSize: 19)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 42)
    }
}

struct SummaryCell: View {
    let title: String
    let value: String
    let subtitle: String
    var valueColor: Color = Theme.textPrimary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
            Text(value)
                .font(.number(19, .bold))
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            Text(subtitle)
                .font(.system(size: 10.5, weight: .regular))
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
