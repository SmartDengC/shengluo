import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

private struct LanguagePillFrameKey: PreferenceKey {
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
    private enum VoiceMode { case dictate, translate }

    @ObservedObject var model: KeyboardViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var voiceMode: VoiceMode = .dictate
    @State private var isShifted = false
    @State private var isCapsLocked = false
    @State private var showNumbers = false
    @State private var lastShiftTap: Date = .distantPast
    @State private var isPressingMic = false
    @State private var micMoved = false
    @State private var isLanguagePickerVisible: Bool
    @State private var hoveredLanguage: TranslationLanguage?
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

    private var keyboardPage: KeyboardPage { model.keyboardPage }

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

    private var pickerLanguages: [TranslationLanguage] {
        Array(model.targetLanguages.prefix(4))
    }

    var body: some View {
        ZStack {
            VStack(spacing: 8) {
                header
                    .opacity(isLanguagePickerVisible ? 0 : 1)

                if keyboardPage == .voice {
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
                } else {
                    englishKeyboard
                }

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

    private func pickerLanguageCode(for language: TranslationLanguage) -> String {
        switch language {
        case .english: "EN"
        case .chinese: "ZH"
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

    private var languagePickerOverlay: some View {
        VStack(spacing: 0) {
            pickerStatusHeader
                .padding(.top, 10)

            HStack(spacing: pickerLanguages.count >= 4 ? 8 : 12) {
                ForEach(pickerLanguages) { language in
                    languageCard(for: language)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)

            Spacer(minLength: 16)

            pickerCancelPill
                .padding(.bottom, 16)
        }
        .frame(maxWidth: 560, maxHeight: .infinity)
        .allowsHitTesting(false)
    }

    private var pickerStatusHeader: some View {
        Group {
            if let language = hoveredLanguage {
                HStack(spacing: 5) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text("松开翻译为 \(language.title)")
                        .font(.footnote.weight(.semibold))
                }
                .foregroundStyle(accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(accentSurface, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(accent.opacity(isDark ? 0.28 : 0.18), lineWidth: 0.75)
                }
            } else {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11, weight: .semibold))
                    Text("上滑选择翻译语言")
                        .font(.footnote.weight(.medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
            }
        }
        .frame(minHeight: 28)
    }

    private func languageCard(for language: TranslationLanguage) -> some View {
        let isSelected = hoveredLanguage == language
        let hasOtherSelection = hoveredLanguage != nil && !isSelected
        let isCurrentDefault = model.selectedLanguage == language
        let cardGradient: LinearGradient = if isSelected {
            LinearGradient(
                colors: isDark
                    ? [Color(red: 0.12, green: 0.46, blue: 0.41), Color(red: 0.07, green: 0.34, blue: 0.31)]
                    : [Color(red: 0.09, green: 0.39, blue: 0.35), Color(red: 0.05, green: 0.29, blue: 0.27)],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            LinearGradient(
                colors: [
                    isDark ? Color(red: 0.18, green: 0.24, blue: 0.25) : Color.white.opacity(0.94),
                    isDark ? Color(red: 0.16, green: 0.22, blue: 0.23) : Color.white.opacity(0.90)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }

        return VStack(spacing: 3) {
            Text(language.title)
                .font(pickerLanguages.count >= 4 ? .subheadline.weight(.semibold) : .body.weight(.semibold))
                .foregroundStyle(isSelected ? .white : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            HStack(spacing: 4) {
                if isCurrentDefault && !isSelected {
                    Circle()
                        .fill(accent)
                        .frame(width: 4.5, height: 4.5)
                }
                Text(pickerLanguageCode(for: language))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .tracking(0.6)
                    .foregroundStyle(
                        isSelected
                            ? Color.white.opacity(0.82)
                            : (isCurrentDefault ? accent : .secondary)
                    )
            }
        }
        .frame(maxWidth: pickerLanguages.count <= 2 ? 156 : .infinity)
        .frame(height: 64)
        .padding(.horizontal, pickerLanguages.count >= 4 ? 6 : 12)
        .background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: LanguagePillFrameKey.self,
                    value: [language: proxy.frame(in: .named("keyboardSurface"))]
                )
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(cardGradient)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    isSelected
                        ? (isDark ? Color.white.opacity(0.20) : Color.black.opacity(0.06))
                        : (isCurrentDefault ? accent.opacity(isDark ? 0.35 : 0.24) : hairline),
                    lineWidth: isSelected ? 0.75 : 0.75
                )
        }
        .shadow(
            color: isSelected
                ? micFill.opacity(isDark ? 0.42 : 0.30)
                : Color.black.opacity(isDark ? 0.20 : 0.06),
            radius: isSelected ? 14 : 6,
            y: isSelected ? 6 : 2
        )
        .scaleEffect(isSelected ? (reduceMotion ? 1.0 : 1.06) : (hasOtherSelection ? 0.96 : 1.0))
        .offset(y: isSelected && !reduceMotion ? -5 : 0)
        .opacity(hasOtherSelection ? 0.72 : 1.0)
    }

    private var pickerCancelPill: some View {
        let isCancelActive = hoveredLanguage == nil
        let labelColor: Color = isCancelActive ? .primary.opacity(0.78) : .secondary.opacity(0.75)
        let fillColor: Color = if isCancelActive {
            isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.06)
        } else {
            isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.03)
        }
        let strokeColor: Color = if isCancelActive {
            isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.07)
        } else {
            .clear
        }

        return HStack(spacing: 6) {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .semibold))
            Text(isCancelActive ? "松开取消" : "滑回此处取消")
                .font(.footnote.weight(.medium))
        }
        .foregroundStyle(labelColor)
        .padding(.horizontal, 18)
        .frame(height: 40)
        .background(fillColor, in: Capsule())
        .overlay {
            Capsule().strokeBorder(strokeColor, lineWidth: 0.75)
        }
        .scaleEffect(isCancelActive ? 1.0 : 0.94)
        .opacity(isCancelActive ? 1.0 : 0.65)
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

    private var englishKeyboard: some View {
        let lettersRow1 = ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"]
        let lettersRow2 = ["a", "s", "d", "f", "g", "h", "j", "k", "l"]
        let lettersRow3 = ["z", "x", "c", "v", "b", "n", "m"]
        let numbersRow1 = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
        let numbersRow2 = ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""]
        let numbersRow3 = [".", ",", "?", "!", "'", "_"]
        let keyHeight: CGFloat = 34

        return VStack(spacing: 6) {
            keyRow(showNumbers ? numbersRow1 : lettersRow1, height: keyHeight)
            keyRow(showNumbers ? numbersRow2 : lettersRow2, height: keyHeight)
                .padding(.horizontal, showNumbers ? 0 : 14)

            HStack(spacing: 5) {
                if !showNumbers {
                    Button(action: handleShiftTap) {
                        Image(systemName: isCapsLocked ? "capslock.fill" : (isShifted ? "shift.fill" : "shift"))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle((isShifted || isCapsLocked) ? accent : .primary)
                            .frame(width: 40, height: keyHeight)
                            .background((isShifted || isCapsLocked) ? activeSegmentSurface : secondarySurface, in: RoundedRectangle(cornerRadius: 7))
                            .overlay {
                                RoundedRectangle(cornerRadius: 7).strokeBorder(hairline)
                            }
                    }
                    .buttonStyle(KeyboardPressStyle())
                    .accessibilityLabel(isCapsLocked ? "大写锁定已开启" : (isShifted ? "大写" : "切换大小写"))
                }

                keyRow(showNumbers ? numbersRow3 : lettersRow3, height: keyHeight)

                Button(action: onBackspace) {
                    Image(systemName: "delete.left")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(accent)
                        .frame(width: 40, height: keyHeight)
                        .background(secondarySurface, in: RoundedRectangle(cornerRadius: 7))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7).strokeBorder(hairline)
                        }
                }
                .buttonStyle(KeyboardPressStyle())
                .accessibilityLabel("删除")
            }

            HStack(spacing: 6) {
                Button {
                    showNumbers.toggle()
                } label: {
                    Text(showNumbers ? "ABC" : "123")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(accent)
                        .frame(width: 48, height: keyHeight)
                        .background(secondarySurface, in: RoundedRectangle(cornerRadius: 7))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7).strokeBorder(hairline)
                        }
                }
                .buttonStyle(KeyboardPressStyle())
                .accessibilityLabel(showNumbers ? "切换字母" : "切换数字与符号")

                if model.needsInputModeSwitchKey {
                    Button(action: onNextKeyboard) {
                        Image(systemName: "globe")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(width: 40, height: keyHeight)
                            .background(secondarySurface, in: RoundedRectangle(cornerRadius: 7))
                            .overlay {
                                RoundedRectangle(cornerRadius: 7).strokeBorder(hairline)
                            }
                    }
                    .buttonStyle(KeyboardPressStyle())
                    .accessibilityLabel("切换键盘")
                }

                Button(action: onSpace) {
                    Text("space")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: keyHeight)
                        .background(primarySurface, in: RoundedRectangle(cornerRadius: 7))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7).strokeBorder(hairline)
                        }
                }
                .buttonStyle(KeyboardPressStyle())
                .accessibilityLabel("空格")

                Button(action: onReturn) {
                    Text("换行")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(micForeground)
                        .frame(width: 66, height: keyHeight)
                        .background(micFill, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(KeyboardPressStyle())
                .accessibilityLabel("换行")
            }
        }
    }

    private func keyRow(_ keys: [String], height: CGFloat) -> some View {
        HStack(spacing: 5) {
            ForEach(keys, id: \.self) { rawKey in
                let label = (!showNumbers && (isShifted || isCapsLocked)) ? rawKey.uppercased() : rawKey
                Button {
                    onInsertText(label)
                    if isShifted && !isCapsLocked {
                        isShifted = false
                    }
                } label: {
                    Text(label)
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: height)
                        .background(primarySurface, in: RoundedRectangle(cornerRadius: 7))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7).strokeBorder(hairline)
                        }
                }
                .buttonStyle(KeyboardPressStyle(highlight: accent))
                .accessibilityLabel(label)
            }
        }
    }

    private func handleShiftTap() {
        let now = Date()
        if now.timeIntervalSince(lastShiftTap) < 0.35 {
            isCapsLocked.toggle()
            isShifted = isCapsLocked
        } else if isCapsLocked {
            isCapsLocked = false
            isShifted = false
        } else {
            isShifted.toggle()
        }
        lastShiftTap = now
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
