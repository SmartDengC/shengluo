import SwiftUI

/// Fixed-width listening bar. Preparing and recording share this frame so the panel does not resize.
struct OperatingCapsuleStack: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let action: VoiceAction?
    let level: Double
    let startedAt: Date?
    let silenceCountdown: Int?
    let statusTitle: String
    let language: TranslationLanguage?
    let languages: [TranslationLanguage]
    let languageTitle: (TranslationLanguage) -> String
    let selectLanguage: (TranslationLanguage) -> Void
    let finish: () -> Void
    let cancel: () -> Void

    private let barWidth: CGFloat = 520
    private let barHeight: CGFloat = 46

    private var isRecording: Bool { startedAt != nil }
    private var showsListeningChrome: Bool { isRecording || statusTitle.hasPrefix("正在准备") }

    private var title: String {
        guard showsListeningChrome else { return statusTitle.isEmpty ? "处理中…" : statusTitle }
        return switch action {
        case .translate: "正在翻译"
        case .rewrite: "正在改写"
        case .ask: "正在问答"
        case .dictate, .none: "正在听写"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            cancelButton

            if showsListeningChrome {
                ListeningWaveform(level: isRecording ? level : 0, reduceMotion: reduceMotion)
            } else if reduceMotion {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .frame(width: 28, height: 28)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .colorScheme(.dark)
                    .frame(width: 28, height: 28)
            }

            if showsListeningChrome, let language {
                languageBadge(language)
            }

            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.72))
                .lineLimit(1)

            Spacer(minLength: 8)

            if showsListeningChrome {
                timer
                finishButton
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 8)
        .frame(width: barWidth, height: barHeight)
        .background(barBackground)
        .animation(nil, value: showsListeningChrome)
    }

    private var timer: some View {
        TimelineView(.periodic(from: startedAt ?? .now, by: 0.25)) { context in
            let elapsed = startedAt.map { max(0, Int(context.date.timeIntervalSince($0))) } ?? 0
            Text(silenceCountdown.map { "\($0)s" } ?? String(format: "%d:%02d", elapsed / 60, elapsed % 60))
                .font(.system(size: 15, weight: .medium, design: .monospaced))
                .foregroundStyle(silenceCountdown == nil ? Color.white.opacity(0.55) : Color.yellow)
                .monospacedDigit()
                .frame(width: 52, alignment: .trailing)
        }
        .accessibilityLabel(timerAccessibilityLabel)
    }

    private var finishButton: some View {
        Button(action: finish) {
            Image(systemName: "checkmark")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color.black.opacity(isRecording ? 0.88 : 0.35))
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color(red: 0.96, green: 0.76, blue: 0.22).opacity(isRecording ? 1 : 0.35)))
        }
        .buttonStyle(.plain)
        .disabled(!isRecording)
        .help(isRecording ? "完成录音" : "正在准备")
        .accessibilityLabel("完成录音")
    }

    private var cancelButton: some View {
        Button(action: cancel) {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.88))
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .help("取消 (Esc)")
        .accessibilityLabel("取消")
    }

    private var barBackground: some View {
        Capsule()
            .fill(Color(red: 0.16, green: 0.18, blue: 0.21))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8))
            .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
    }

    private func languageBadge(_ language: TranslationLanguage) -> some View {
        Menu {
            ForEach(languages) { item in
                Button {
                    selectLanguage(item)
                } label: {
                    if item == language {
                        Label(languageTitle(item), systemImage: "checkmark")
                    } else {
                        Text(languageTitle(item))
                    }
                }
            }
        } label: {
            Text(language.asrCode.uppercased())
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(.black)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.white))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("翻译为\(languageTitle(language))")
    }

    private var timerAccessibilityLabel: String {
        if let silenceCountdown {
            return "静默自动结束还剩 \(silenceCountdown) 秒"
        }
        guard let startedAt else { return "已录音 0 分 0 秒" }
        let elapsed = max(0, Int(Date.now.timeIntervalSince(startedAt)))
        return "已录音 \(elapsed / 60) 分 \(elapsed % 60) 秒"
    }
}

/// Short row of gray dots. Speech lifts the center dots into bars.
private struct ListeningWaveform: View {
    let level: Double
    let reduceMotion: Bool

    private let barCount = 9

    var body: some View {
        Canvas { context, size in
            let amplitude = min(max(level, 0), 1)
            let midY = size.height / 2
            let center = Double(barCount - 1) / 2
            for index in 0..<barCount {
                let distance = abs(Double(index) - center) / center
                let weight = 1 - distance * 0.35
                let value = amplitude < 0.04 ? 0 : amplitude * weight
                let height = 4 + CGFloat(value) * 16
                let x = 2 + CGFloat(index) * 7
                let rect = CGRect(x: x, y: midY - height / 2, width: 4, height: height)
                let opacity = value > 0.01 ? 0.45 + 0.5 * value : 0.38
                context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(.white.opacity(opacity)))
            }
        }
        .frame(width: 66, height: 28)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: level)
        .accessibilityHidden(true)
    }
}
