import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct LanguagePillFrameKey: PreferenceKey {
    static let defaultValue: [TranslationLanguage: CGRect] = [:]

    static func reduce(value: inout [TranslationLanguage: CGRect], nextValue: () -> [TranslationLanguage: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct MicFrameKey: PreferenceKey {
    static let defaultValue = CGRect.null

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

enum KeyboardPage {
    case voice, english

    func pageAfterSwipe(_ movement: CGSize, minimumDistance: CGFloat = 40) -> KeyboardPage? {
        let dx = movement.width
        guard abs(dx) >= minimumDistance, abs(dx) > abs(movement.height) * 1.4 else { return nil }
        switch self {
        case .voice: return dx < 0 ? .english : nil
        case .english: return dx > 0 ? .voice : nil
        }
    }
}

enum LanguagePickerHitTest {
    static func hoveredLanguage(
        at point: CGPoint,
        in frames: [TranslationLanguage: CGRect],
        order: [TranslationLanguage],
        origin: CGPoint?,
        hasMovedUp: Bool
    ) -> TranslationLanguage? {
        let candidates = order.compactMap { language -> (TranslationLanguage, CGRect)? in
            guard let rect = frames[language], !rect.isNull, !rect.isEmpty else { return nil }
            return (language, rect)
        }
        guard !candidates.isEmpty else { return nil }

        let cardsMaxY = candidates.map(\.1.maxY).max() ?? 0
        let selectionBoundaryY = cardsMaxY + 8
        guard point.y <= selectionBoundaryY else { return nil }

        // Avoid accidental immediate selection if the user pressed near the top of the mic
        // and hasn't intentionally moved upward toward the language cards yet.
        if !hasMovedUp, let origin, origin.y <= selectionBoundaryY, origin.y - point.y < 10 {
            return nil
        }

        return candidates.min { abs($0.1.midX - point.x) < abs($1.1.midX - point.x) }?.0
    }
}

struct KeyboardRootView: View {
    enum EnglishInputMode { case letters, numbers, symbols }
    private enum VoiceMode { case dictate, translate }

    @ObservedObject var model: KeyboardViewModel
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State private var voiceMode: VoiceMode = .dictate
    @State var isShifted = false
    @State var isCapsLocked = false
    @State var englishInputMode: EnglishInputMode = .letters
    @State var lastShiftTap: Date = .distantPast
    @State private var isPressingMic = false
    @State private var micMoved = false
    @State var isLanguagePickerVisible: Bool
    @State var hoveredLanguage: TranslationLanguage?
    @State private var pressOrigin: CGPoint?
    @State private var dragLocation: CGPoint?
    @State private var hasMovedUpInPicker = false
    @State private var pillFrames: [TranslationLanguage: CGRect] = [:]
    @State private var longPressTask: Task<Void, Never>?

    let onDictate: () async -> URL?
    let onTranslate: () async -> URL?
    let onShutdownKeepAlive: () -> Void
    let onLaunchFailed: (UUID) -> Void
    let onInsertPending: () -> Void
    let onUndoLast: () -> Void
    let onBackspace: () -> Void
    let onSpace: () -> Void
    let onReturn: () -> Void
    let onInsertText: (String) -> Void
    let onNextKeyboard: () -> Void
    let onOpenApp: () -> Bool

    init(
        model: KeyboardViewModel,
        onDictate: @escaping () async -> URL?,
        onTranslate: @escaping () async -> URL?,
        onShutdownKeepAlive: @escaping () -> Void,
        onLaunchFailed: @escaping (UUID) -> Void,
        onInsertPending: @escaping () -> Void,
        onUndoLast: @escaping () -> Void,
        onBackspace: @escaping () -> Void,
        onSpace: @escaping () -> Void,
        onReturn: @escaping () -> Void,
        onInsertText: @escaping (String) -> Void,
        onNextKeyboard: @escaping () -> Void,
        onOpenApp: @escaping () -> Bool,
        initialLanguagePickerVisible: Bool = false,
        initialHoveredLanguage: TranslationLanguage? = nil
    ) {
        self.model = model
        self.onDictate = onDictate
        self.onTranslate = onTranslate
        self.onShutdownKeepAlive = onShutdownKeepAlive
        self.onLaunchFailed = onLaunchFailed
        self.onInsertPending = onInsertPending
        self.onUndoLast = onUndoLast
        self.onBackspace = onBackspace
        self.onSpace = onSpace
        self.onReturn = onReturn
        self.onInsertText = onInsertText
        self.onNextKeyboard = onNextKeyboard
        self.onOpenApp = onOpenApp
        _isLanguagePickerVisible = State(initialValue: initialLanguagePickerVisible)
        _hoveredLanguage = State(initialValue: initialHoveredLanguage)
    }

    var keyboardPage: KeyboardPage { model.keyboardPage }

    var isDark: Bool { colorScheme == .dark }
    var primarySurface: Color {
        isDark ? Color(red: 0.16, green: 0.22, blue: 0.23) : .white.opacity(0.85)
    }
    var secondarySurface: Color { accentSurface }
    var activeSegmentSurface: Color { accent.opacity(isDark ? 0.24 : 0.14) }
    var micFill: Color { Color(red: 0.07, green: 0.33, blue: 0.30) }
    var micForeground: Color { .white }
    var accent: Color {
        isDark ? Color(red: 0.60, green: 0.88, blue: 0.81) : Color(red: 0.06, green: 0.35, blue: 0.32)
    }
    var accentSurface: Color { accent.opacity(isDark ? 0.13 : 0.09) }
    var hairline: Color { accent.opacity(isDark ? 0.18 : 0.12) }
    var pickerLanguages: [TranslationLanguage] { Array(model.targetLanguages.prefix(4)) }
    private var contentHeight: CGFloat { model.needsInputModeSwitchKey ? 200 : 162 }

    var body: some View {
        ZStack {
            VStack(spacing: 8) {
                header
                    .opacity(isLanguagePickerVisible ? 0 : 1)

                Group {
                    if keyboardPage == .voice {
                        VStack(spacing: 8) {
                            if !model.hasFullAccess {
                                fullAccessNotice
                                    .opacity(isLanguagePickerVisible ? 0 : 1)
                            } else if let pending = model.pendingFill {
                                pendingButton(pending)
                                    .opacity(isLanguagePickerVisible ? 0 : 1)
                            }

                            centerHero
                            bottomControls
                                .opacity(isLanguagePickerVisible ? 0 : 1)
                        }
                    } else {
                        englishKeyboard
                    }
                }
                .frame(maxWidth: .infinity, minHeight: contentHeight)

                pageIndicator
                    .opacity(isLanguagePickerVisible ? 0 : 1)
            }
            .frame(maxWidth: 560)
            .padding(.horizontal, keyboardPage == .english ? 6 : 14)
            .padding(.top, 8)
            .padding(.bottom, 6)
            .overlay {
                if isLanguagePickerVisible {
                    languagePickerOverlay
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .scale(scale: 0.94, anchor: .center))
                        )
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .coordinateSpace(name: "keyboardSurface")
        .onPreferenceChange(LanguagePillFrameKey.self) { frames in
            pillFrames = frames
            if isLanguagePickerVisible, let location = dragLocation {
                updateHoveredLanguage(at: location)
            }
        }
        .onPreferenceChange(MicFrameKey.self) { model.micFrame = $0 }
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.18), value: keyboardPage)
        .animation(
            reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.24, dampingFraction: 0.82),
            value: isLanguagePickerVisible
        )
        .animation(
            reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.20, dampingFraction: 0.74),
            value: hoveredLanguage
        )
    }

    private var pageIndicator: some View {
        HStack(spacing: 6) {
            Capsule()
                .fill(keyboardPage == .voice ? accent : accent.opacity(0.25))
                .frame(width: keyboardPage == .voice ? 14 : 5, height: 4)
            Capsule()
                .fill(keyboardPage == .english ? accent : accent.opacity(0.25))
                .frame(width: keyboardPage == .english ? 14 : 5, height: 4)
        }
        .padding(.top, 1)
        .accessibilityHidden(true)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button(action: openContainingApp) {
                HStack(spacing: 6) {
                    Image(systemName: "waveform")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(accent)
                        .accessibilityHidden(true)

                    Text("声落")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.primary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开声落")

            Spacer(minLength: 4)

            if keyboardPage == .voice && model.hasFullAccess {
                languageMenu
            }

            modeSegmentedPill
        }
        .padding(.horizontal, keyboardPage == .english ? 8 : 0)
        .frame(minHeight: 38)
    }

    private var modeSegmentedPill: some View {
        HStack(spacing: 2) {
            Button {
                model.keyboardPage = .voice
                voiceMode = .dictate
            } label: {
                Text("转文字")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(keyboardPage == .voice && voiceMode == .dictate ? accent : .secondary)
                    .frame(width: 52, height: 30)
                    .background(keyboardPage == .voice && voiceMode == .dictate ? activeSegmentSurface : .clear, in: Capsule())
            }
            .buttonStyle(KeyboardPressStyle())
            .accessibilityLabel("语音转文字")
            .accessibilityAddTraits(keyboardPage == .voice && voiceMode == .dictate ? .isSelected : [])

            Button {
                model.keyboardPage = .english
            } label: {
                Text("EN")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(keyboardPage == .english ? accent : .secondary)
                    .frame(width: 38, height: 30)
                    .background(keyboardPage == .english ? activeSegmentSurface : .clear, in: Capsule())
            }
            .buttonStyle(KeyboardPressStyle())
            .accessibilityLabel("英文键盘")
            .accessibilityAddTraits(keyboardPage == .english ? .isSelected : [])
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
            Text("译 \(shortLanguageCode)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(voiceMode == .translate ? accent : .secondary)
                .padding(.horizontal, 10)
                .frame(minHeight: 34)
                .background(voiceMode == .translate ? activeSegmentSurface : primarySurface, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(hairline)
                }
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
            if model.isKeepAliveActive {
                return voiceMode == .translate ? "已保活 · 点击直接译为\(model.selectedLanguage.title)" : "语音已保活 · 点击直接说话"
            }
            return voiceMode == .translate ? "点击说话 · 译为\(model.selectedLanguage.title)" : "点击转文字 · 长按选翻译语言"
        case .starting:
            return "正在准备"
        case .recording:
            return "请说话 · 再点停止"
        case .processing:
            return "正在转写"
        }
    }

    private var centerHero: some View {
        VStack(spacing: 12) {
            if model.hasFullAccess {
                HStack(spacing: 8) {
                    if model.voiceState == .idle && model.isKeepAliveActive && model.voiceNotice == nil {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                    }
                    Text(statusText)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.voiceState == .idle && model.isKeepAliveActive {
                        Button("断开") { onShutdownKeepAlive() }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(primarySurface, in: Capsule())
                            .overlay { Capsule().strokeBorder(hairline) }
                            .buttonStyle(.plain)
                            .fixedSize()
                            .accessibilityLabel("关闭后台语音保活")
                    }
                }
                .font(.caption.weight(.medium))
                .frame(minHeight: 24)
                .opacity(isLanguagePickerVisible ? 0 : 1)
                .allowsHitTesting(!isLanguagePickerVisible)
            }

            ZStack {
                HStack {
                    Spacer()
                    circularKey("删除", symbol: "delete.left", background: secondarySurface, foreground: accent, bordered: true, action: onBackspace)
                        .offset(y: 12)
                }
                .opacity(isLanguagePickerVisible ? 0 : 1)

                micFace
                    .opacity(isLanguagePickerVisible ? 0 : 1)
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(
                                key: MicFrameKey.self,
                                value: geometry.frame(in: .named("keyboardSurface"))
                            )
                        }
                    }
                    .scaleEffect(isPressingMic && !isLanguagePickerVisible ? 0.94 : 1)
                    .opacity(model.hasFullAccess ? (isPressingMic && !isLanguagePickerVisible ? 0.88 : 1) : 0.45)
                    .contentShape(Capsule())
                    .gesture(micGesture)
                    .allowsHitTesting(model.acceptsMicDrag)
                    .onDisappear { resetMicGesture() }
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(voiceButtonAccessibilityLabel)
                    .accessibilityHint(model.voiceState == .idle ? "轻点开始说话，长按并上滑到目标语言进行翻译" : "")
                    .accessibilityAction { handlePrimaryVoiceTap() }
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 6)
    }

    private var micFace: some View {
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
        .contentShape(Capsule())
    }

    private var voiceButtonAccessibilityLabel: String {
        switch model.voiceState {
        case .idle: voiceMode == .translate ? "语音翻译" : "语音转文字"
        case .starting: "正在准备"
        case .recording: "停止录音"
        case .processing: "正在转写"
        }
    }

    private func handlePrimaryVoiceTap() {
        guard model.hasFullAccess, model.voiceState != .starting, model.voiceState != .processing else { return }
        if model.voiceState == .recording || voiceMode == .dictate {
            openVoiceRequest(onDictate)
        } else {
            openVoiceRequest(onTranslate)
        }
    }

    private func openVoiceRequest(_ makeURL: @escaping () async -> URL?) {
        Task { @MainActor in
            guard let url = await makeURL(), let id = KeyboardHandoff.keyboardRecordingID(from: url) else { return }
            openURL(url) { accepted in
                if !accepted { onLaunchFailed(id) }
            }
        }
    }

    private func openContainingApp() {
        if onOpenApp() { return }
        openURL(KeyboardHandoff.openAppURL) { accepted in
            if !accepted {
                model.voiceNotice = "未能打开声落，请重试。"
            }
        }
    }

    private var canShowLanguagePicker: Bool {
        model.hasFullAccess && model.voiceState == .idle && !pickerLanguages.isEmpty
    }

    private var micGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("keyboardSurface"))
            .onChanged { value in
                guard model.hasFullAccess, model.voiceState != .starting, model.voiceState != .processing else { return }
                dragLocation = value.location
                if !isPressingMic {
                    isPressingMic = true
                    pressOrigin = value.startLocation
                    hasMovedUpInPicker = false
                    if canShowLanguagePicker {
                        longPressTask?.cancel()
                        longPressTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(220))
                            guard !Task.isCancelled, isPressingMic, !isLanguagePickerVisible else { return }
                            openLanguagePicker(at: dragLocation ?? value.location)
                        }
                    }
                }

                let distance = hypot(value.translation.width, value.translation.height)
                if distance > 18 && !micMoved {
                    micMoved = true
                    longPressTask?.cancel()
                    if canShowLanguagePicker && !isLanguagePickerVisible,
                       value.translation.height < -10,
                       abs(value.translation.width) <= abs(value.translation.height) * 1.4 {
                        openLanguagePicker(at: value.location)
                    }
                }

                if isLanguagePickerVisible {
                    if let origin = pressOrigin, origin.y - value.location.y >= 10 {
                        hasMovedUpInPicker = true
                    }
                    updateHoveredLanguage(at: value.location)
                }
            }
            .onEnded { value in
                let wasPickerVisible = isLanguagePickerVisible
                let chosenLanguage = hoveredLanguage
                let wasTap = !micMoved && hypot(value.translation.width, value.translation.height) <= 18

                resetMicGesture()

                guard model.hasFullAccess, model.voiceState != .starting, model.voiceState != .processing else { return }

                if wasPickerVisible {
                    if let chosenLanguage {
                        model.selectLanguage(chosenLanguage)
                        voiceMode = .translate
                        triggerImpactHaptic()
                        openVoiceRequest(onTranslate)
                    }
                } else if let nextPage = keyboardPage.pageAfterSwipe(value.translation) {
                    model.keyboardPage = nextPage
                    triggerSelectionHaptic()
                } else if wasTap {
                    handlePrimaryVoiceTap()
                }
            }
    }

    private func resetMicGesture() {
        longPressTask?.cancel()
        longPressTask = nil
        isPressingMic = false
        micMoved = false
        isLanguagePickerVisible = false
        hoveredLanguage = nil
        pressOrigin = nil
        dragLocation = nil
        hasMovedUpInPicker = false
    }

    private func openLanguagePicker(at location: CGPoint) {
        isLanguagePickerVisible = true
        if let origin = pressOrigin, origin.y - location.y >= 10 {
            hasMovedUpInPicker = true
        }
        triggerImpactHaptic()
        updateHoveredLanguage(at: location)
    }

    private func updateHoveredLanguage(at point: CGPoint) {
        let hit = LanguagePickerHitTest.hoveredLanguage(
            at: point,
            in: pillFrames,
            order: pickerLanguages,
            origin: pressOrigin,
            hasMovedUp: hasMovedUpInPicker
        )
        if hit != hoveredLanguage {
            hoveredLanguage = hit
            if hit != nil {
                triggerSelectionHaptic()
            }
        }
    }

    private func triggerSelectionHaptic() {
        #if canImport(UIKit)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }

    private func triggerImpactHaptic() {
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        #endif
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

struct KeyboardPressStyle: ButtonStyle {
    var highlight: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        if let highlight {
            configuration.label
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(highlight.opacity(configuration.isPressed ? 0.30 : 0))
                        .allowsHitTesting(false)
                }
                .scaleEffect(configuration.isPressed ? 0.88 : 1)
                .animation(configuration.isPressed ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
        } else {
            configuration.label.opacity(configuration.isPressed ? 0.72 : 1)
        }
    }
}
