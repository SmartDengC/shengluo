import AppKit
import SwiftUI

/// Returns a color that automatically adapts between crisp high-contrast Light Mode
/// and luminous Dark Mode values without requiring view environment plumbing.
enum AdaptivePalette {
    static func color(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let rgb = isDark ? dark : light
            return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1.0)
        })
    }

    static let ready = color(light: (0.07, 0.45, 0.21), dark: (0.30, 0.85, 0.48))       // Deep forest green / mint green
    static let readyTint = color(light: (0.11, 0.56, 0.27), dark: (0.28, 0.82, 0.46))
    static let attention = color(light: (0.68, 0.34, 0.02), dark: (1.0, 0.68, 0.25))    // Deep amber / warm orange
    static let error = color(light: (0.72, 0.11, 0.11), dark: (1.0, 0.42, 0.42))        // Deep crimson / soft red
    static let secondaryText = color(light: (0.28, 0.28, 0.30), dark: (0.72, 0.72, 0.76))

    static let dictate = color(light: (0.08, 0.36, 0.78), dark: (0.42, 0.68, 1.0))
    static let translate = color(light: (0.04, 0.46, 0.48), dark: (0.34, 0.82, 0.82))
    static let rewrite = color(light: (0.68, 0.34, 0.02), dark: (1.0, 0.68, 0.25))
    static let ask = color(light: (0.28, 0.24, 0.74), dark: (0.60, 0.58, 1.0))

    static let sidebarBackground = color(light: (0.945, 0.948, 0.956), dark: (0.118, 0.122, 0.136))
    static let detailBackground = color(light: (0.972, 0.974, 0.980), dark: (0.092, 0.096, 0.110))
    static let cardBackground = color(light: (1.0, 1.0, 1.0), dark: (0.138, 0.143, 0.162))
    static let cardBorder = color(light: (0.0, 0.0, 0.0), dark: (1.0, 1.0, 1.0))
    static let sidebarSelection = color(light: (0.875, 0.892, 0.925), dark: (0.220, 0.232, 0.268))
}

/// Shared obsidian-glass surface tokens for the floating voice capsule and result cards.
enum FloatingPalette {
    static let shadowPadding: CGFloat = 28
    static let surfaceTop = Color(red: 0.080, green: 0.092, blue: 0.130)
    static let surfaceBottom = Color(red: 0.028, green: 0.035, blue: 0.055)
    static let cardSurface = Color(red: 0.075, green: 0.084, blue: 0.110)

    static func accent(for action: VoiceAction?) -> Color {
        switch action {
        case .translate: Color(red: 0.23, green: 0.51, blue: 0.96)   // Sapphire blue
        case .rewrite: Color(red: 0.96, green: 0.62, blue: 0.04)     // Warm amber
        case .ask: Color(red: 0.55, green: 0.36, blue: 0.96)         // Nebula violet
        case .dictate, .none: Color(red: 0.18, green: 0.90, blue: 0.74) // Jade-mint signature
        }
    }

    static func secondaryAccent(for action: VoiceAction?) -> Color {
        switch action {
        case .translate: Color(red: 0.13, green: 0.83, blue: 0.93)   // Electric cyan
        case .rewrite: Color(red: 0.98, green: 0.45, blue: 0.09)     // Tangerine
        case .ask: Color(red: 0.93, green: 0.28, blue: 0.60)         // Magenta glow
        case .dictate, .none: Color(red: 0.22, green: 0.74, blue: 0.97) // Sky cyan
        }
    }
}

/// Subtle elevated container matching native macOS Settings aesthetics in both Light and Dark Mode.
struct SettingsCard<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(padding)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AdaptivePalette.cardBackground)
                .shadow(color: .black.opacity(0.045), radius: 3, y: 1)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(AdaptivePalette.cardBorder.opacity(0.075), lineWidth: 0.75)
        }
    }
}

/// Tactile micro-scale feedback for borderless circular and pill buttons.
struct PressScaleButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.93

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? 0.90 : 1.0)
            .animation(.easeOut(duration: 0.11), value: configuration.isPressed)
    }
}

@MainActor
@discardableResult
func copyText(_ text: String) -> Bool {
    let clipboard = NSPasteboard.general
    clipboard.clearContents()
    return clipboard.setString(text, forType: .string)
}

/// Lightweight status capsule with a colored dot and concise text label.
struct StatusBadge: View {
    enum Tone {
        case ready
        case attention
        case error
        case neutral

        var color: Color {
            switch self {
            case .ready: AdaptivePalette.ready
            case .attention: AdaptivePalette.attention
            case .error: AdaptivePalette.error
            case .neutral: AdaptivePalette.secondaryText
            }
        }

        var backgroundColor: Color {
            switch self {
            case .ready: AdaptivePalette.readyTint.opacity(0.13)
            case .attention: AdaptivePalette.attention.opacity(0.13)
            case .error: AdaptivePalette.error.opacity(0.12)
            case .neutral: Color.primary.opacity(0.07)
            }
        }
    }

    let text: String
    let tone: Tone

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(tone.color)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tone.color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(tone.backgroundColor, in: Capsule())
    }
}

/// Renders a shortcut label (e.g. "⌥⇧D") as compact macOS-style keycaps.
struct KeycapRow: View {
    let label: String

    private var tokens: [String] {
        let modifiers: Set<Character> = ["⌘", "⌥", "⌃", "⇧"]
        var result: [String] = []
        var remainder = ""
        for char in label {
            if modifiers.contains(char) {
                if !remainder.isEmpty {
                    result.append(remainder)
                    remainder = ""
                }
                result.append(String(char))
            } else {
                remainder.append(char)
            }
        }
        if !remainder.isEmpty {
            result.append(remainder)
        }
        return result.isEmpty ? [label] : result
    }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                Text(token)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                    .frame(minWidth: 20, minHeight: 20)
                    .padding(.horizontal, token.count > 1 ? 5 : 0)
                    .background(.quaternary.opacity(0.7), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(.primary.opacity(0.14), lineWidth: 0.75)
                    }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}

/// Interactive 5-star rating control. Clicking the currently selected star clears the rating.
struct StarRatingControl: View {
    let rating: Int?
    let onChange: (Int?) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { star in
                let filled = (rating ?? 0) >= star
                Button {
                    onChange(rating == star ? nil : star)
                } label: {
                    Image(systemName: filled ? "star.fill" : "star")
                        .font(.caption)
                        .foregroundStyle(filled ? Color.orange : Color.secondary.opacity(0.55))
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .help(rating == star ? "取消评分" : "评为 \(star) 分")
                .accessibilityLabel(filled ? "已评 \(star) 分" : "评为 \(star) 分")
            }
        }
    }
}

/// Consistent section/page header displaying a concise title and optional subtitle.
struct TabHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.headline)
            Text(subtitle)
                .font(.callout)
                .foregroundStyle(AdaptivePalette.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Displays the native macOS application icon for a bundle identifier, falling back to an SF Symbol.
struct AppIconView: View {
    let bundleID: String
    var size: CGFloat = 22

    private var icon: NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    var body: some View {
        if let icon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: size * 0.72))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }
}

/// Maps VoiceAction to a consistent SF Symbol and short user-facing description.
extension VoiceAction {
    var symbolName: String {
        switch self {
        case .dictate: "mic.fill"
        case .translate: "globe"
        case .rewrite: "wand.and.stars"
        case .ask: "sparkles"
        }
    }

    var summary: String {
        switch self {
        case .dictate: "说话自动补标点并填入当前输入框"
        case .translate: "说出内容后自动翻译为目标语言"
        case .rewrite: "选中文字后口述修改、总结或解释要求"
        case .ask: "口述提问或语音发起网页搜索"
        }
    }

    var tintColor: Color {
        switch self {
        case .dictate: AdaptivePalette.dictate
        case .translate: AdaptivePalette.translate
        case .rewrite: AdaptivePalette.rewrite
        case .ask: AdaptivePalette.ask
        }
    }
}

/// A compact, rounded search bar with a clear button for filtering local lists.
struct SearchFieldBar: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.callout)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.primary.opacity(0.08), lineWidth: 0.75)
        }
    }
}
