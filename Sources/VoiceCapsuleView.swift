import SwiftUI

/// Concept A — Dynamic Stage floating voice capsule with rotating prism rim,
/// 17-bar high-energy waveform, pulsing mode chip, and live elapsed timer.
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

    private var isRecording: Bool { startedAt != nil }
    private var primaryAccent: Color { FloatingPalette.accent(for: action) }
    private var secondaryAccent: Color { FloatingPalette.secondaryAccent(for: action) }

    private var chipLabel: String {
        if isRecording {
            return switch action {
            case .translate: "翻译为"
            case .rewrite: "改写"
            case .ask: "问答"
            case .dictate, .none: "听写"
            }
        }
        return statusTitle.isEmpty ? "处理中…" : statusTitle
    }

    var body: some View {
        VStack(spacing: 9) {
            topStatusChip
            prismCapsule
        }
        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82), value: isRecording)
        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.84), value: language)
    }

    private var topStatusChip: some View {
        HStack(spacing: 7) {
            PulsingLiveDot(color: primaryAccent, active: isRecording && !reduceMotion)

            Text(chipLabel)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.92))
                .lineLimit(1)

            if let language {
                if isRecording {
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
                        languageSelectorLabel(languageTitle(language), interactive: true)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                } else {
                    languageSelectorLabel(languageTitle(language), interactive: false)
                }
            }

            if let startedAt {
                Group {
                    if let silenceCountdown {
                        Text("静默 \(silenceCountdown) 秒")
                            .foregroundStyle(.white)
                            .accessibilityLabel("静默自动结束还剩 \(silenceCountdown) 秒")
                    } else {
                        TimelineView(.periodic(from: startedAt, by: 0.25)) { context in
                            let elapsed = max(0, Int(context.date.timeIntervalSince(startedAt)))
                            Text(String(format: "%02d:%02d", elapsed / 60, elapsed % 60))
                                .foregroundStyle(Color.white.opacity(0.68))
                        }
                    }
                }
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .frame(width: 64, alignment: .trailing)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, language != nil && isRecording ? 6 : 12)
        .padding(.vertical, 4.5)
        .background(
            Capsule()
                .fill(
                    LinearGradient(
                        colors: [FloatingPalette.surfaceTop.opacity(0.96), FloatingPalette.surfaceBottom.opacity(0.98)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        )
        .overlay {
            Capsule()
                .strokeBorder(primaryAccent.opacity(0.42), lineWidth: 0.85)
        }
        .shadow(color: .black.opacity(0.38), radius: 9, y: 3)
        .shadow(color: primaryAccent.opacity(0.20), radius: 10, y: 1)
    }

    private func languageSelectorLabel(_ title: String, interactive: Bool) -> some View {
        HStack(spacing: 3.5) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.white.opacity(interactive ? 0.96 : 0.78))
            if interactive {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.62))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2.5)
        .background(Color.white.opacity(interactive ? 0.14 : 0.08), in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.65)
        }
    }

    private var prismCapsule: some View {
        let reactiveBoost = isRecording && !reduceMotion ? min(max(level, 0), 1) : 0
        let scale = 1.0 + reactiveBoost * 0.04

        let transition: AnyTransition = reduceMotion ? .identity : .scale(scale: 0.80).combined(with: .opacity)

        return TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            let degreesPerSecond = isRecording ? 80.0 : 265.0
            let angle = (t * degreesPerSecond).truncatingRemainder(dividingBy: 360.0)

            HStack(spacing: 14) {
                CapsuleCircleButton(
                    systemImage: "xmark",
                    iconSize: 11.0,
                    isPrimary: false,
                    accent: primaryAccent,
                    helpText: "取消 (Esc)",
                    accessibilityText: "取消",
                    action: cancel
                )

                PrismWaveformView(
                    level: level,
                    time: t,
                    isRecording: isRecording,
                    reduceMotion: reduceMotion,
                    primaryAccent: primaryAccent,
                    secondaryAccent: secondaryAccent
                )
                .frame(width: 118, height: 34)

                if isRecording {
                    CapsuleCircleButton(
                        systemImage: "checkmark",
                        iconSize: 11.5,
                        isPrimary: true,
                        accent: primaryAccent,
                        helpText: "完成录音",
                        accessibilityText: "完成录音",
                        action: finish
                    )
                    .transition(transition)
                } else {
                    ZStack {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [Color.white, Color(white: 0.90)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: 34, height: 34)
                            .shadow(color: primaryAccent.opacity(0.45), radius: 8, y: 1)
                        if reduceMotion {
                            Image(systemName: "ellipsis")
                                .foregroundStyle(Color.black)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.76)
                                .colorScheme(.light)
                        }
                    }
                    .accessibilityLabel("正在处理")
                    .transition(transition)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 52)
            .background {
                ZStack {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [FloatingPalette.surfaceTop.opacity(0.97), FloatingPalette.surfaceBottom.opacity(0.99)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    Capsule()
                        .fill(
                            RadialGradient(
                                colors: [
                                    primaryAccent.opacity(isRecording ? 0.34 + reactiveBoost * 0.20 : 0.30),
                                    Color.clear
                                ],
                                center: .bottom,
                                startRadius: 4,
                                endRadius: 96
                            )
                        )
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.16), Color.clear],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                        .padding(.horizontal, 12)
                        .padding(.top, 1)
                }
            }
            .clipShape(Capsule())
            .padding(2.2)
            .background {
                Capsule()
                    .fill(
                        AngularGradient(
                            gradient: Gradient(stops: [
                                .init(color: .clear, location: 0.00),
                                .init(color: primaryAccent, location: 0.18),
                                .init(color: .white, location: 0.29),
                                .init(color: secondaryAccent, location: 0.44),
                                .init(color: .clear, location: 0.62),
                                .init(color: primaryAccent.opacity(0.92), location: 0.82),
                                .init(color: .clear, location: 1.00)
                            ]),
                            center: .center,
                            angle: .degrees(angle)
                        )
                    )
            }
            .scaleEffect(scale)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: level)
            .shadow(color: .black.opacity(0.46), radius: 14, y: 7)
            .shadow(color: primaryAccent.opacity(isRecording ? 0.26 + reactiveBoost * 0.22 : 0.24), radius: 16, y: 2)
        }
    }
}

private struct PulsingLiveDot: View {
    let color: Color
    let active: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !active)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let pulse = active ? (0.5 + 0.5 * sin(t * 4.8)) : 1.0
            Circle()
                .fill(color)
                .frame(width: 6.5, height: 6.5)
                .opacity(0.48 + 0.52 * pulse)
                .scaleEffect(0.80 + 0.26 * pulse)
                .shadow(color: color.opacity(0.9), radius: 4.5)
        }
        .accessibilityHidden(true)
    }
}

/// Tactile circular button inside the Dynamic Stage capsule.
private struct CapsuleCircleButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let systemImage: String
    let iconSize: CGFloat
    let isPrimary: Bool
    let accent: Color
    let helpText: String
    let accessibilityText: String
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                if isPrimary {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.white, Color(red: 0.92, green: 0.98, blue: 0.97)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .shadow(color: accent.opacity(isHovering ? 0.55 : 0.36), radius: isHovering ? 9 : 6, y: 1)
                } else {
                    Circle()
                        .fill(Color.white.opacity(isHovering ? 0.24 : 0.12))
                        .overlay {
                            Circle()
                                .strokeBorder(Color.white.opacity(isHovering ? 0.30 : 0.18), lineWidth: 0.8)
                        }
                }
                Image(systemName: systemImage)
                    .font(.system(size: iconSize, weight: .bold))
                    .foregroundStyle(isPrimary ? Color(red: 0.05, green: 0.07, blue: 0.09) : Color.white.opacity(0.92))
            }
            .frame(width: 34, height: 34)
            .scaleEffect(isHovering && !reduceMotion ? 1.06 : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: isHovering)
        }
        .buttonStyle(PressScaleButtonStyle(pressedScale: reduceMotion ? 1 : 0.90))
        .onHover { isHovering = $0 }
        .help(helpText)
        .accessibilityLabel(accessibilityText)
    }
}

/// Renders 17 luminous tapered soundwave bars responding dramatically to microphone amplitude.
/// When Reduce Motion is enabled, decorative time-based wave oscillation stops while live
/// microphone amplitude metering remains active as functional recording feedback.
private struct PrismWaveformView: View {
    let level: Double
    let time: Double
    let isRecording: Bool
    let reduceMotion: Bool
    let primaryAccent: Color
    let secondaryAccent: Color

    private let barCount = 17

    var body: some View {
        HStack(spacing: 4.0) {
            ForEach(0..<barCount, id: \.self) { index in
                let p = barProfile(index: index)
                let height = barHeight(index: index, profile: p)
                let opacity = barOpacity(index: index)
                let isCenter = abs(Double(index) - Double(barCount - 1) / 2.0) / (Double(barCount - 1) / 2.0) < 0.45
                let glowing = isRecording && height > 12

                Capsule()
                    .fill(
                        LinearGradient(
                            stops: isCenter
                                ? [
                                    .init(color: .white.opacity(opacity), location: 0.0),
                                    .init(color: primaryAccent.opacity(opacity), location: 0.62),
                                    .init(color: secondaryAccent.opacity(opacity), location: 1.0)
                                ]
                                : [
                                    .init(color: .white.opacity(opacity), location: 0.0),
                                    .init(color: primaryAccent.opacity(opacity), location: 1.0)
                                ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 3.0, height: height)
                    .shadow(color: glowing ? primaryAccent.opacity(0.75) : .clear, radius: glowing ? 4.5 : 0)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.07), value: level)
        .accessibilityHidden(true)
    }

    private func barProfile(index: Int) -> Double {
        let half = Double(barCount - 1) / 2.0
        let x = (Double(index) - half) / half
        return max(0.20, cos(x * .pi * 0.46))
    }

    private func barHeight(index: Int, profile: Double) -> CGFloat {
        if isRecording {
            guard level > 0.035 else {
                if reduceMotion {
                    return CGFloat(3.5 + 2.5 * profile)
                }
                let breathe = 0.5 + 0.5 * sin(time * 2.8 + Double(index) * 0.38)
                return CGFloat(3.5 + breathe * 3.2 * profile)
            }
            let wave = reduceMotion
                ? (0.72 + 0.28 * abs(cos(Double(index) * 1.15)))
                : abs(0.65 + 0.35 * sin(time * 12.5 + Double(index) * 0.72) * cos(time * 4.1 - Double(index) * 0.30) + 0.35)
            let amp = min(max(level * 1.25, 0.14), 1.0)
            return CGFloat(min(32.0, 4.0 + amp * 28.0 * profile * wave))
        } else {
            if reduceMotion {
                return CGFloat(4.0 + 7.5 * profile)
            }
            let sweep = max(0.0, sin(time * 6.5 - Double(index) * 0.42))
            return CGFloat(3.5 + sweep * 18.0 * profile)
        }
    }

    private func barOpacity(index: Int) -> Double {
        if isRecording {
            return level > 0.035 ? 0.98 : 0.65
        } else {
            if reduceMotion {
                return 0.55
            }
            let sweep = max(0.0, sin(time * 6.5 - Double(index) * 0.42))
            return 0.35 + 0.65 * sweep
        }
    }
}
