import SwiftUI
import UIKit

struct VoiceHomeView: View {
    @ObservedObject var controller: IOSVoiceController
    @ObservedObject private var settings: IOSPreferences
    @StateObject private var lookupPlayback = HistoryTranslationPlayback()
    @FocusState private var translateFieldFocused: Bool
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    init(controller: IOSVoiceController) {
        self.controller = controller
        self.settings = controller.settings
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 16) {
                        recordingControls
                        statusContent
                        if controller.selectedAction != .translate {
                            recordingStage
                        }
                    }
                    .padding()
                }
                .scrollDismissesKeyboard(.immediately)
                .safeAreaInset(edge: .bottom) {
                    if controller.selectedAction == .translate, !translateFieldFocused {
                        translateMicBar
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: translateFieldFocused)
                .task(id: controller.phase) {
                    switch controller.phase {
                    case .result, .error:
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                            proxy.scrollTo("voiceAnswer", anchor: .top)
                        }
                    default:
                        break
                    }
                }
            }
            .navigationTitle("声落")
            .background(Color(.systemGroupedBackground))
            .onDisappear {
                controller.stopTranslationPlayback()
                lookupPlayback.stop()
            }
            .onChange(of: controller.phase) { _, newPhase in
                lookupPlayback.stop()
                switch newPhase {
                case .processing, .result, .error, .recording, .transcribing:
                    dismissKeyboard()
                case .idle:
                    break
                }
            }
            .onChange(of: controller.selectedAction) { _, _ in
                dismissKeyboard()
            }
        }
    }

    @ViewBuilder
    private var recordingControls: some View {
        keyboardSessionCard

        if controller.launchedFromKeyboard, controller.selectedAction.allowsAutomaticKeyboardInsertion {
            keyboardBanner
        }

        Picker("模式", selection: $controller.selectedAction) {
            ForEach(VoiceAction.allCases) { action in
                Text(action == .dictate ? "转文字" : action.title).tag(action)
            }
        }
        .pickerStyle(.segmented)
        .disabled(controller.isRecording || !controller.canToggleRecording)

        if controller.selectedAction == .translate {
            languageBar
            translateInputCard
        }

        if controller.selectedAction == .rewrite {
            rewriteCard
        }
    }

    private func dismissKeyboard() {
        translateFieldFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private var keyboardSessionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("键盘听写", systemImage: "keyboard")
                    .font(.headline)
                Spacer()
                if let expires = controller.keyboardSessionExpiresAt ?? controller.keepAliveExpiresAt {
                    Text(expires, style: .timer)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(controller.isKeepAliveArmed ? .green : .secondary)
                }
            }

            if controller.keyboardSessionExpiresAt != nil {
                Text(controller.keyboardSessionError ?? "麦克风已就绪。用左上角的系统返回入口或 App 切换器回到原输入框。看到「请说话」后开口。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("取消听写", role: .cancel) { controller.shutdownKeyboardSession() }
                    .buttonStyle(.bordered)
            } else if controller.isKeepAliveArmed {
                Text("后台语音保活中：在任意 App 的声落键盘点麦克风可直接说话，无需切回声落。闲置不录音频，到期自动关闭。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("立即关闭保活", role: .cancel) { controller.shutdownKeyboardSession() }
                    .buttonStyle(.bordered)
            } else {
                Text(controller.isStartingKeyboardSession
                     ? "正在准备麦克风…"
                     : "在声落键盘点麦克风开始听写。当前保活策略：\(settings.voiceKeepAliveDuration.shortTitle)。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if controller.keyboardSessionExpiresAt == nil, !controller.isKeepAliveArmed, let message = controller.keyboardSessionError {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .simultaneousGesture(TapGesture().onEnded { dismissKeyboard() })
    }

    private var keyboardBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "keyboard.badge.ellipsis")
                .foregroundStyle(.blue)
            Text("来自语音键盘：完成后返回原应用即可自动填入。")
                .font(.footnote)
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(12)
        .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }

    private var languageBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(settings.targetLanguages) { lang in
                    Button {
                        dismissKeyboard()
                        settings.selectTarget(lang)
                    } label: {
                        Text(settings.textStyle().target(lang))
                            .font(.subheadline.weight(lang == settings.language ? .semibold : .regular))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(
                                lang == settings.language ? Color.accentColor : Color(.secondarySystemGroupedBackground),
                                in: Capsule()
                            )
                            .foregroundStyle(lang == settings.language ? .white : .primary)
                    }
                }
            }
        }
    }

    private var canSubmitTranslate: Bool {
        !controller.translateInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && controller.canToggleRecording
    }

    private var translateInputCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("原文")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button("粘贴") {
                    if let clip = UIPasteboard.general.string {
                        controller.translateInput = clip
                    }
                }
                .font(.footnote)
                Button("清空") {
                    controller.translateInput = ""
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            TextField("输入单词或句子", text: $controller.translateInput, axis: .vertical)
                .lineLimit(1...6)
                .focused($translateFieldFocused)
                .padding(10)
                .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 10))
                .onSubmit {
                    guard canSubmitTranslate else { return }
                    dismissKeyboard()
                    controller.translateTypedText()
                }
            Button {
                dismissKeyboard()
                controller.translateTypedText()
            } label: {
                Label("翻译", systemImage: "character.book.closed")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canSubmitTranslate)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var rewriteCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("待改写原文")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button("粘贴") {
                    if let clip = UIPasteboard.general.string {
                        controller.rewriteInput = clip
                    }
                }
                .font(.footnote)
                Button("清空") {
                    controller.rewriteInput = ""
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            TextEditor(text: $controller.rewriteInput)
                .frame(minHeight: 100)
                .padding(6)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
            Toggle("只读模式（总结/解释，不改写）", isOn: $controller.rewriteReadOnly)
                .font(.footnote)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var recordingStage: some View {
        VStack(spacing: 16) {
            Button {
                dismissKeyboard()
                Task { await controller.toggleRecording() }
            } label: {
                micButton(compact: false)
            }
            .disabled(!controller.canToggleRecording)
            .accessibilityLabel(controller.isRecording ? "结束录音" : "开始\(modeTitle(controller.selectedAction))")

            Text(stageCaption)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            recordingStageNotes
        }
        .padding(.vertical, 12)
    }

    private var translateMicBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                Button {
                    dismissKeyboard()
                    Task { await controller.toggleRecording() }
                } label: {
                    micButton(compact: true)
                }
                .disabled(!controller.canToggleRecording)
                .accessibilityLabel(controller.isRecording ? "结束录音" : "开始翻译")

                VStack(alignment: .leading, spacing: 4) {
                    Text(stageCaption)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    recordingStageNotes
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    @ViewBuilder
    private var recordingStageNotes: some View {
        if (controller.keyboardSessionExpiresAt != nil || controller.isKeepAliveArmed), controller.canToggleRecording {
            Text("在声落内开始录音会结束后台键盘语音。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        if controller.selectedAction == .dictate, settings.smartDictation,
           !controller.isRecording, controller.canToggleRecording {
            Button("录音并智能整理") {
                dismissKeyboard()
                Task { await controller.toggleRecording(smartDictation: true) }
            }
            .font(.footnote)
        }

        if controller.isRecording || controller.isBusy {
            Button("取消", role: .cancel) {
                controller.cancelRecording()
            }
            .font(.footnote)
        }
    }

    private func micButton(compact: Bool) -> some View {
        let inner: CGFloat = compact ? 44 : 88
        let halo: CGFloat = (compact ? 56 : 120) + CGFloat(controller.audioLevel) * (compact ? 12 : 44)
        let frame: CGFloat = compact ? 56 : 170
        let icon: CGFloat = compact ? 18 : 32
        return ZStack {
            Circle()
                .fill(controller.isRecording ? Color.red.opacity(0.16) : Color.accentColor.opacity(0.12))
                .frame(width: halo, height: halo)
                .animation(.easeOut(duration: 0.08), value: controller.audioLevel)

            Circle()
                .fill(controller.isRecording ? Color.red : Color.accentColor)
                .frame(width: inner, height: inner)
                .shadow(color: .black.opacity(0.15), radius: compact ? 4 : 8, y: compact ? 2 : 4)

            if controller.isBusy {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(compact ? 0.9 : 1.3)
            } else {
                Image(systemName: controller.isRecording ? "stop.fill" : "mic.fill")
                    .font(.system(size: icon, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: frame, height: frame)
    }

    private var stageCaption: String {
        switch controller.phase {
        case .idle, .result, .error:
            "点击开始\(modeTitle(controller.selectedAction))"
        case .recording(let action, let smart):
            "正在录音（\(smart ? "智能听写" : modeTitle(action))），再次点击完成"
        case .transcribing:
            "正在转写语音…"
        case .processing(let action):
            action == .ask ? "正在生成回答…" : "正在处理文本…"
        }
    }

    private func modeTitle(_ action: VoiceAction) -> String {
        action == .dictate ? "语音转文字" : action.title
    }

    private func resultActions(_ item: IOSVoiceController.ResultItem) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            Button {
                controller.copyToClipboard(item.text)
            } label: {
                Label("复制", systemImage: "doc.on.doc")
                    .frame(maxWidth: .infinity)
            }
            Button {
                controller.stageForKeyboard(item.text, action: item.action)
            } label: {
                Label(item.savedForKeyboard ? "已存至键盘" : "发到键盘", systemImage: "keyboard")
                    .frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.bordered)
    }

    @ViewBuilder
    private var statusContent: some View {
        switch controller.phase {
        case .result(let item):
            let isAnswer = item.action == .ask && item.searchURL == nil
            VStack(alignment: .leading, spacing: isAnswer ? 16 : 12) {
                HStack {
                    Text(item.detail)
                        .font(isAnswer ? .subheadline.weight(.semibold) : .caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button {
                        controller.dismissResult()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(isAnswer ? .title3 : .body)
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭结果")
                }

                if isAnswer {
                    if let question = item.rawTranscript?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !question.isEmpty {
                        Text(question)
                            .font(.title3.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                            .textSelection(.enabled)
                    }
                    resultActions(item)
                    Divider()
                    VoiceAnswerView(item.text)
                } else if let lookup = item.lookup {
                    lookupResult(lookup, item: item)
                } else {
                    Text(item.text)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if let url = item.searchURL {
                    Button {
                        openURL(url)
                    } label: {
                        Label("在浏览器中搜索", systemImage: "safari")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }

                if !isAnswer {
                    if item.lookup == nil, item.speechLanguage != nil {
                        Button {
                            controller.toggleTranslationPlayback()
                        } label: {
                            Label(controller.isReadingTranslation ? "停止朗读" : "朗读译文",
                                  systemImage: controller.isReadingTranslation ? "stop.fill" : "speaker.wave.2")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        if let error = controller.translationPlaybackError {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    resultActions(item)
                }
            }
            .padding(isAnswer ? 18 : 14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            .id("voiceAnswer")
            .simultaneousGesture(TapGesture().onEnded { dismissKeyboard() })

        case .error(let err):
            VStack(alignment: .leading, spacing: 10) {
                Label(err.message, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.red)
                if let raw = err.rawTranscript {
                    Text("原始转写：\(raw)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                HStack {
                    if let raw = err.rawTranscript {
                        Button("复制原文") {
                            controller.copyToClipboard(raw)
                        }
                        .buttonStyle(.bordered)
                    }
                    if err.canRetry {
                        Button("重试") {
                            controller.retryLast()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            .id("voiceAnswer")
            .simultaneousGesture(TapGesture().onEnded { dismissKeyboard() })

        default:
            EmptyView()
        }
    }

    private enum LookupPlay {
        static let uk = UUID()
        static let us = UUID()
        static let zh = UUID()
        static let translation = UUID()
    }

    @ViewBuilder
    private func lookupResult(_ lookup: TextLookup, item: IOSVoiceController.ResultItem) -> some View {
        switch lookup {
        case .dictionary(let entry):
            VStack(alignment: .leading, spacing: 12) {
                if let original = item.rawTranscript, !original.isEmpty {
                    Text(original)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.query)
                        .font(.title2.weight(.semibold))
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                    if !entry.phoneticUK.isEmpty {
                        phoneticButton("UK", phonetic: entry.phoneticUK, language: "en-GB", id: LookupPlay.uk,
                                       word: entry.query)
                    }
                    if !entry.phoneticUS.isEmpty {
                        phoneticButton("US", phonetic: entry.phoneticUS, language: "en-US", id: LookupPlay.us,
                                       word: entry.query)
                    }
                    if !entry.pinyin.isEmpty {
                        phoneticButton("拼音", phonetic: entry.pinyin, language: "zh-CN", id: LookupPlay.zh,
                                       word: entry.query)
                    }
                }
                ForEach(Array(entry.senses.enumerated()), id: \.offset) { _, sense in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if !sense.pos.isEmpty {
                                Text(sense.pos)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            Text(sense.gloss)
                                .font(.body)
                                .textSelection(.enabled)
                        }
                        ForEach(sense.examples, id: \.self) { example in
                            Text(example)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
                if !entry.collocations.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("常见搭配")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(entry.collocations.joined(separator: "；"))
                            .font(.subheadline)
                            .textSelection(.enabled)
                    }
                }
                if let error = lookupPlayback.error {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        case .translation(let result):
            VStack(alignment: .leading, spacing: 12) {
                if let original = item.rawTranscript, !original.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("原文")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(original)
                            .font(.body)
                            .textSelection(.enabled)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("译文")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(result.text)
                        .font(.body)
                        .textSelection(.enabled)
                }
                if result.notes.isEmpty {
                    Text("表达已经通顺，没有需要额外说明的用词。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("用词说明")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(Array(result.notes.enumerated()), id: \.offset) { _, note in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(note.from).strikethrough()
                                    Image(systemName: "arrow.right")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text(note.to).fontWeight(.medium)
                                }
                                .font(.subheadline)
                                .textSelection(.enabled)
                                if !note.reason.isEmpty {
                                    Text(note.reason)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
                Button {
                    lookupPlayback.toggleText(
                        result.text, language: item.speechLanguage ?? "zh-CN",
                        id: LookupPlay.translation
                    ) {
                        try controller.client()
                    }
                } label: {
                    let playing = lookupPlayback.entryID == LookupPlay.translation
                    Label(playing ? (lookupPlayback.isPreparing ? "生成中" : "停止") : "朗读译文",
                          systemImage: playing
                            ? (lookupPlayback.isPreparing ? "ellipsis" : "stop.fill")
                            : "speaker.wave.2")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                if let error = lookupPlayback.error {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private func phoneticButton(_ title: String, phonetic: String, language: String, id: UUID, word: String) -> some View {
        let playing = lookupPlayback.entryID == id
        return Button {
            lookupPlayback.toggleText(word, language: language, id: id) {
                try controller.client()
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.caption.weight(.semibold))
                Text(phonetic)
                    .font(.caption)
                Image(systemName: playing
                      ? (lookupPlayback.isPreparing ? "ellipsis" : "stop.fill")
                      : "speaker.wave.2")
                    .font(.caption2)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("朗读\(title)")
    }
}
