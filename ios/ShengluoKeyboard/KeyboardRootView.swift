import SwiftUI

struct KeyboardRootView: View {
    private enum VoiceMode { case dictate, translate }

    @ObservedObject var model: KeyboardViewModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var voiceMode: VoiceMode = .dictate

    let onDictate: () -> Void
    let onTranslate: () -> Void
    let onEndSession: () -> Void
    let onInsertPending: () -> Void
    let onUndoLast: () -> Void
    let onBackspace: () -> Void
    let onSpace: () -> Void
    let onReturn: () -> Void
    let onNextKeyboard: () -> Void

    private var isDark: Bool { colorScheme == .dark }
    private var primarySurface: Color {
        isDark ? Color(red: 0.16, green: 0.22, blue: 0.23) : .white.opacity(0.85)
    }
    private var secondarySurface: Color {
        accentSurface
    }
    private var activeSegmentSurface: Color {
        accent.opacity(isDark ? 0.24 : 0.14)
    }
    private var micFill: Color {
        Color(red: 0.07, green: 0.33, blue: 0.30)
    }
    private var micForeground: Color {
        .white
    }
    private var accent: Color {
        isDark ? Color(red: 0.60, green: 0.88, blue: 0.81) : Color(red: 0.06, green: 0.35, blue: 0.32)
    }
    private var accentSurface: Color {
        accent.opacity(isDark ? 0.13 : 0.09)
    }
    private var hairline: Color {
        accent.opacity(isDark ? 0.18 : 0.12)
    }

    var body: some View {
        VStack(spacing: 10) {
            header

            if !model.hasFullAccess {
                fullAccessNotice
            } else if let pending = model.pendingFill {
                pendingButton(pending)
            }

            centerHero
            bottomControls
        }
        .frame(maxWidth: 560)
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "waveform")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)

                Text("声落")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.primary)
            }

            Spacer(minLength: 4)

            if model.hasFullAccess {
                modeSegmentedPill
            }
        }
        .frame(minHeight: 40)
    }

    private var modeSegmentedPill: some View {
        HStack(spacing: 2) {
            Button {
                voiceMode = .dictate
            } label: {
                Image(systemName: "waveform")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(voiceMode == .dictate ? accent : .secondary)
                    .frame(width: 40, height: 32)
                    .background(voiceMode == .dictate ? activeSegmentSurface : .clear, in: Capsule())
            }
            .buttonStyle(KeyboardPressStyle())
            .accessibilityLabel("听写模式")
            .accessibilityAddTraits(voiceMode == .dictate ? .isSelected : [])

            Button {
                voiceMode = .translate
            } label: {
                Text("译")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(voiceMode == .translate ? accent : .secondary)
                    .frame(width: 36, height: 32)
                    .background(voiceMode == .translate ? activeSegmentSurface : .clear, in: Capsule())
            }
            .buttonStyle(KeyboardPressStyle())
            .accessibilityLabel("翻译模式")
            .accessibilityAddTraits(voiceMode == .translate ? .isSelected : [])

            languageMenu
        }
        .padding(3)
        .background(primarySurface, in: Capsule())
        .overlay {
            Capsule().strokeBorder(hairline)
        }
    }

    private var shortLanguageCode: String {
        switch model.selectedLanguage {
        case .english: "EN"
        case .chinese: "中"
        case .japanese: "JA"
        case .korean: "KO"
        case .french: "FR"
        case .german: "DE"
        case .spanish: "ES"
        }
    }

    private var languageMenu: some View {
        Menu {
            Picker("翻译目标语言", selection: Binding(
                get: { model.selectedLanguage },
                set: {
                    model.selectLanguage($0)
                    voiceMode = .translate
                }
            )) {
                ForEach(model.targetLanguages) { language in
                    Text(language.title).tag(language)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Text(shortLanguageCode)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(minWidth: 34, minHeight: 32)
                .padding(.horizontal, 4)
                .contentShape(Capsule())
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .accessibilityLabel("翻译目标语言")
        .accessibilityValue(model.selectedLanguage.title)
    }

    private var statusText: String {
        if !model.hasFullAccess {
            return "开启完全访问后使用"
        }
        if let notice = model.voiceNotice {
            return notice
        }
        switch model.voiceState {
        case .idle:
            if !model.sessionAvailable {
                return "在声落首页开启键盘听写后使用"
            }
            return voiceMode == .translate ? "点击说话 · 译为\(model.selectedLanguage.title)" : "点击说话"
        case .starting:
            return "正在准备"
        case .recording:
            return "停止录音"
        case .processing:
            return "正在转写"
        }
    }

    private var centerHero: some View {
        VStack(spacing: 12) {
            if model.hasFullAccess {
                HStack(spacing: 6) {
                    Text(statusText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    if model.sessionAvailable && model.voiceState == .idle {
                        Button("关闭会话", action: onEndSession)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                    }
                }
            }

            ZStack {
                Button(action: handlePrimaryVoiceTap) {
                    Group {
                        if model.voiceState == .starting || model.voiceState == .processing {
                            ProgressView()
                                .tint(micForeground)
                                .scaleEffect(1.05)
                        } else {
                            Image(systemName: model.voiceState == .recording ? "stop.fill" : "mic.fill")
                                .font(.system(size: model.voiceState == .recording ? 22 : 26, weight: .semibold))
                                .foregroundStyle(micForeground)
                        }
                    }
                    .frame(width: 136, height: 62)
                    .background(micFill, in: Capsule())
                    .opacity(model.hasFullAccess ? 1 : 0.45)
                }
                .buttonStyle(KeyboardPressStyle())
                .disabled(!model.hasFullAccess || model.voiceState == .starting || model.voiceState == .processing)
                .accessibilityLabel(voiceButtonAccessibilityLabel)

                HStack {
                    Spacer()
                    circularKey("删除", symbol: "delete.left", background: secondarySurface, foreground: accent, bordered: true, action: onBackspace)
                        .offset(y: 12)
                }
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 8)
    }

    private var voiceButtonAccessibilityLabel: String {
        switch model.voiceState {
        case .idle: voiceMode == .translate ? "语音翻译" : "听写"
        case .starting: "正在准备"
        case .recording: "停止录音"
        case .processing: "正在转写"
        }
    }

    private func handlePrimaryVoiceTap() {
        if model.voiceState == .recording || voiceMode == .dictate {
            onDictate()
        } else {
            onTranslate()
        }
    }

    private var bottomControls: some View {
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                if model.lastInsertedLength > 0 {
                    circularKey("撤回刚填入的文字", symbol: "arrow.uturn.backward", background: primarySurface, foreground: .primary, bordered: true, action: onUndoLast)
                } else {
                    circularKey(
                        voiceMode == .translate ? "切换到听写模式" : "切换到翻译模式",
                        symbol: voiceMode == .translate ? "waveform" : "character.bubble",
                        background: primarySurface,
                        foreground: accent,
                        bordered: true
                    ) {
                        voiceMode = voiceMode == .translate ? .dictate : .translate
                    }
                }

                Spacer(minLength: 4)

                Button(action: onReturn) {
                    Text("换行")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(width: 112, height: 46)
                        .background(primarySurface, in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(hairline)
                        }
                }
                .buttonStyle(KeyboardPressStyle())
                .accessibilityLabel("换行")

                Spacer(minLength: 4)

                Button(action: onSpace) {
                    Text("空格")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .frame(width: 46, height: 46)
                        .background(secondarySurface, in: Circle())
                        .overlay {
                            Circle().strokeBorder(hairline)
                        }
                }
                .buttonStyle(KeyboardPressStyle())
                .accessibilityLabel("空格")
            }

            if model.needsInputModeSwitchKey {
                HStack {
                    Button(action: onNextKeyboard) {
                        Image(systemName: "globe")
                            .font(.system(size: 20, weight: .regular))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(KeyboardPressStyle())
                    .accessibilityLabel("切换键盘")
                    Spacer()
                }
            }
        }
    }

    private var fullAccessNotice: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lock")
                .font(.caption.weight(.semibold))
                .foregroundStyle(accent)
                .accessibilityHidden(true)

            Text("在系统设置的「声落」键盘中开启「允许完全访问」，即可回填录音结果。")
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(accentSurface, in: RoundedRectangle(cornerRadius: 12))
    }

    private func pendingButton(_ pending: KeyboardPendingFill) -> some View {
        Button(action: onInsertPending) {
            HStack(spacing: 8) {
                Image(systemName: "text.insert")
                    .foregroundStyle(accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(pending.text)
                        .lineLimit(1)
                        .foregroundStyle(.primary)
                    Text(pending.reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
                Spacer(minLength: 0)
                Text("填入")
                    .fixedSize()
                    .fontWeight(.semibold)
                    .foregroundStyle(accent)
            }
            .font(.subheadline)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(accentSurface, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(KeyboardPressStyle())
        .accessibilityLabel("填入录音结果")
        .accessibilityValue(pending.text)
        .accessibilityHint(pending.reason)
    }

    private func circularKey(
        _ title: String,
        symbol: String,
        background: Color,
        foreground: Color,
        bordered: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(foreground)
                .frame(width: 46, height: 46)
                .background(background, in: Circle())
                .overlay {
                    if bordered {
                        Circle().strokeBorder(hairline)
                    }
                }
        }
        .buttonStyle(KeyboardPressStyle())
        .accessibilityLabel(title)
    }
}

private struct KeyboardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.72 : 1)
    }
}
