import AppKit
import SwiftUI

/// Lightweight status capsule with a colored dot and concise text label.
struct StatusBadge: View {
    enum Tone {
        case ready
        case attention
        case error
        case neutral

        var color: Color {
            switch self {
            case .ready: .green
            case .attention: .orange
            case .error: .red
            case .neutral: .secondary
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
                .font(.caption.weight(.medium))
                .foregroundStyle(tone == .neutral ? Color.secondary : tone.color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(tone.color.opacity(0.12), in: Capsule())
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
                .foregroundStyle(.secondary)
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
        case .dictate: .blue
        case .translate: .teal
        case .rewrite: .orange
        case .ask: .indigo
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
