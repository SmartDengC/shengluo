@preconcurrency import AVFoundation
import Foundation
import UIKit

@MainActor
final class IOSVoiceController: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    enum Phase: Equatable {
        case idle
        case recording(action: VoiceAction, smart: Bool)
        case transcribing(action: VoiceAction)
        case processing(action: VoiceAction)
        case result(ResultItem)
        case error(ErrorItem)
    }

    struct ResultItem: Equatable {
        let action: VoiceAction
        let text: String
        let rawTranscript: String?
        let detail: String
        let searchURL: URL?
        let savedForKeyboard: Bool
        let speechLanguage: String?
        var lookup: TextLookup? = nil
    }

    struct ErrorItem: Equatable {
        let message: String
        let rawTranscript: String?
        let canRetry: Bool
    }

    @Published var selectedAction: VoiceAction = .dictate
    @Published var rewriteInput: String = ""
    @Published var rewriteReadOnly: Bool = false
    @Published var translateInput: String = ""
    @Published private(set) var phase: Phase = .idle {
        didSet {
            stopTranslationPlayback()
            translationPlaybackError = nil
        }
    }
    @Published private(set) var audioLevel: Double = 0
    @Published var launchedFromKeyboard = false
    @Published private(set) var connectionStatus: String?
    @Published private(set) var isCheckingConnection = false
    @Published var keyboardSessionExpiresAt: Date?
    @Published var keepAliveExpiresAt: Date?
    @Published var isKeepAliveArmed = false
    @Published var isStartingKeyboardSession = false
    @Published var keyboardSessionError: String?
    @Published var isPresentingKeyboardBounce = false
    @Published var isReadingTranslation = false
    @Published var translationPlaybackError: String?
    @Published var isPreparingRecording = false

    let settings: IOSPreferences
    let recording = IOSRecording()
    let backgroundRecording = IOSBackgroundRecording()
    lazy var translationSynthesizer: AVSpeechSynthesizer = {
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.usesApplicationAudioSession = false
        synthesizer.delegate = self
        return synthesizer
    }()
    var translationUtterance: AVSpeechUtterance?
    var keyboardCapture: InPlaceVoice.Launch?
    var keyboardSessionID: UUID?
    var keyboardSessionArmedAt = Date.distantPast
    var keyboardSessionTask: Task<Void, Never>?
    var keyboardProcessing: (request: InPlaceVoice.Launch, task: UIBackgroundTaskIdentifier)?
    var keyboardRecordingStarted: Date?
    var keyboardReadyPublished = false
    var lastKeyboardCommandID: UUID?
    var lastSessionHeartbeat = Date.distantPast
    private var commandNotifyToken: InPlaceNotify.Token?
    private var meterTask: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var lastEntry: HistoryEntry?
    private var lastFromHistory = false
    private var lastLookupText: String?

    init(settings: IOSPreferences = IOSPreferences()) {
        self.settings = settings
        super.init()
        Diagnostics.setLogDirectory(settings.store.sharedLogDirectory)
        IOSRecording.removeAbandonedAudio()
        backgroundRecording.onInterruption = { [weak self] in
            self?.shutdownKeyboardSession(message: "麦克风已被系统中断，请重新开始听写。")
        }
        backgroundRecording.onConfigurationChange = { [weak self] in
            self?.pollKeyboardSessionNow()
        }
        recording.onEnd = { [weak self] finished in
            guard let self else { return }
            if finished {
                self.stopAndProcess()
            } else {
                self.cancelRecording(message: VoiceError.recording.localizedDescription)
            }
        }
        commandNotifyToken = InPlaceNotify.Token(name: InPlaceNotify.command) { [weak self] in
            Task { @MainActor [weak self] in
                self?.pollKeyboardSessionNow()
            }
        }
    }

    var isRecording: Bool {
        if case .recording = phase { return true }
        return false
    }

    var isBusy: Bool {
        switch phase {
        case .transcribing, .processing: true
        default: false
        }
    }

    var canToggleRecording: Bool {
        !isBusy && !isStartingKeyboardSession && !isPreparingRecording
    }

    func toggleRecording(smartDictation: Bool = false) async {
        guard canToggleRecording else { return }
        if isRecording {
            stopAndProcess()
            return
        }
        lastLookupText = nil
        let action = selectedAction
        let smart = action == .dictate && smartDictation
        let apiKey = (try? IOSCredential.read()) ?? ""
        guard !settings.workspace.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !apiKey.isEmpty else {
            phase = .error(ErrorItem(
                message: VoiceError.setup.localizedDescription,
                rawTranscript: nil,
                canRetry: false
            ))
            return
        }

        if action == .rewrite && rewriteInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            phase = .error(ErrorItem(
                message: "请先输入或粘贴需要改写的文本。",
                rawTranscript: nil,
                canRetry: false
            ))
            return
        }

        isPreparingRecording = true
        defer { isPreparingRecording = false }
        stopTranslationPlayback()
        let granted = await IOSRecording.requestPermission()
        guard granted else {
            phase = .error(ErrorItem(
                message: VoiceError.microphone.localizedDescription,
                rawTranscript: nil,
                canRetry: false
            ))
            return
        }

        if keyboardCapture != nil || isKeepAliveArmed { shutdownKeyboardSession() }
        do {
            try recording.start()
            haptic(.medium)
            lastEntry = nil
            phase = .recording(action: action, smart: smart)
            startMetering()
        } catch {
            phase = .error(ErrorItem(
                message: error.localizedDescription,
                rawTranscript: nil,
                canRetry: false
            ))
        }
    }

    func cancelRecording(message: String? = nil) {
        stopMetering()
        operation?.cancel()
        operation = nil
        if case .recording(let action, let smart) = phase {
            let timing = VoiceTiming(action: action)
            defer { timing.log(textAt: nil) }
            do {
                let request = foregroundRequest(action: action, smart: smart)
                _ = try recording.finish { try settings.recordings.begin($0, request: request) }
                settings.reloadRecordings()
            } catch {
                Diagnostics.record("ios_history pending_recording_unavailable")
            }
        }
        recording.discard()
        if let processing = keyboardProcessing {
            publishKeyboardResponse(.failed, for: processing.request, message: message ?? "听写已取消。")
            endKeyboardProcessing(id: processing.request.id)
        }
        audioLevel = 0
        if let message {
            phase = .error(ErrorItem(message: message, rawTranscript: nil, canRetry: false))
        } else {
            phase = .idle
        }
        launchedFromKeyboard = false
    }

    func stopAndProcess() {
        guard case .recording(let action, let smart) = phase else { return }
        stopMetering()
        audioLevel = 0
        let request = foregroundRequest(action: action, smart: smart)
        let timing = VoiceTiming(action: action)
        do {
            let entry = try recording.finish { try settings.recordings.begin($0, request: request) }
            settings.reloadRecordings()
            haptic(.light)
            runPipeline(entry, timing: timing)
        } catch {
            timing.log(textAt: nil)
            phase = .error(ErrorItem(message: error.localizedDescription, rawTranscript: nil, canRetry: false))
        }
    }

    private func foregroundRequest(action: VoiceAction, smart: Bool) -> VoiceRequest {
        VoiceRequest(action: action, smart: smart, language: settings.language, languageHint: settings.sourceLanguage,
                     style: settings.textStyle(), selection: action == .rewrite ? rewriteInput : nil,
                     readOnly: rewriteReadOnly)
    }

    func retryLast() {
        if let text = lastLookupText {
            translateTypedText(text)
        } else if let entry = lastEntry {
            runPipeline(settings.recordings.read(entry.id) ?? entry, fromHistory: lastFromHistory, manualRetry: true)
        }
    }

    func retryHistory(_ entry: HistoryEntry) {
        guard canToggleRecording, !isRecording, entry.request != nil else { return }
        launchedFromKeyboard = false
        runPipeline(entry, fromHistory: true, manualRetry: true)
    }

    func translateTypedText(_ raw: String? = nil) {
        let text = (raw ?? translateInput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, canToggleRecording else { return }
        stopTranslationPlayback()
        lastLookupText = text
        let apiKey = (try? IOSCredential.read()) ?? ""
        guard !settings.workspace.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !apiKey.isEmpty else {
            phase = .error(ErrorItem(
                message: VoiceError.setup.localizedDescription, rawTranscript: text, canRetry: true
            ))
            return
        }
        guard text.count <= 4_000 else {
            phase = .error(ErrorItem(message: "文字过长，请缩短后再翻译。", rawTranscript: text, canRetry: false))
            return
        }
        let request = VoiceRequest(
            action: .translate,
            smart: false,
            language: settings.language,
            languageHint: settings.sourceLanguage,
            style: settings.textStyle(),
            selection: text,
            readOnly: false
        )
        lastEntry = nil
        lastLookupText = text
        translateInput = text
        operation?.cancel()
        phase = .processing(action: .translate)
        operation = Task { [weak self] in
            guard let self else { return }
            do {
                let client = try self.client()
                let lookup = try await client.lookup(
                    text, to: request.language, style: request.style, terms: settings.dictionary.all
                )
                try Task.checkCancellation()
                let output = lookup.historyText
                settings.record(output, request: request, audio: nil)
                haptic(.success)
                phase = .result(ResultItem(
                    action: .translate,
                    text: output,
                    rawTranscript: text,
                    detail: "翻译至\(request.style.target(request.language))",
                    searchURL: nil,
                    savedForKeyboard: false,
                    speechLanguage: request.translationSpeechLanguage,
                    lookup: lookup
                ))
            } catch {
                guard !Task.isCancelled else { return }
                haptic(.error)
                phase = .error(ErrorItem(
                    message: error.localizedDescription, rawTranscript: text, canRetry: true
                ))
            }
        }
    }

    func copyToClipboard(_ text: String) {
        UIPasteboard.general.string = text
        haptic(.light)
    }

    func stageForKeyboard(_ text: String, action: VoiceAction) {
        let insertion = KeyboardHandoff.PendingInsertion(text: text, action: action)
        settings.store.savePendingInsertion(insertion)
        haptic(.light)
    }

    func dismissResult() {
        phase = .idle
        launchedFromKeyboard = false
    }

    func checkConnection() async {
        isCheckingConnection = true
        connectionStatus = nil
        defer { isCheckingConnection = false }
        do {
            let client = try makeClient()
            try await client.checkConnection()
            connectionStatus = "连接正常，百炼服务可用。"
        } catch {
            connectionStatus = error.localizedDescription
        }
    }

    func runPipeline(_ entry: HistoryEntry, fromHistory: Bool = false, manualRetry: Bool = false,
                     timing: VoiceTiming? = nil, keyboardLaunch: InPlaceVoice.Launch? = nil) {
        guard let request = entry.request else { return }
        lastEntry = entry
        lastFromHistory = fromHistory
        lastLookupText = nil
        operation?.cancel()
        phase = entry.originalTranscript == nil ? .transcribing(action: request.action) : .processing(action: request.action)
        operation = Task { [weak self] in
            var textAt: ContinuousClock.Instant?
            defer { timing?.log(textAt: textAt) }
            guard let self else { return }
            defer {
                if let keyboardLaunch { endKeyboardProcessing(id: keyboardLaunch.id) }
            }
            var transcript = entry.originalTranscript
            do {
                try Task.checkCancellation()
                let client = try makeClient()
                let terms = settings.dictionary.all
                if transcript == nil {
                    guard let file = settings.audio.location(for: entry) else { throw VoiceError.emptyAudio }
                    transcript = try await VoiceProcessing.recognize(
                        Data(contentsOf: file), client: client, request: request, terms: terms, timing: timing,
                        persist: { original in
                            guard entry.recordingState != nil else { return original }
                            let saved = try self.settings.recordings.saveOriginal(original, for: entry.id)
                            self.settings.reloadRecordings()
                            return saved
                        }, checkActive: {}
                    )
                }
                guard let transcript else { throw VoiceError.emptyResponse }
                let output = try await VoiceProcessing.process(
                    transcript, request: request, client: client, terms: terms, manualRetry: manualRetry, timing: timing
                ) {
                    self.phase = .processing(action: request.action)
                }
                try Task.checkCancellation()
                if let keyboardLaunch, keyboardProcessing?.request.id != keyboardLaunch.id { return }
                if !output.polishFailed {
                    if entry.recordingState != nil {
                        try settings.recordings.complete(entry.id, text: output.text, retainHistory: settings.historyEnabled,
                                                         keepAudio: settings.keepAudio)
                        settings.pruneHistory()
                    } else {
                        settings.record(output.text, request: request, audio: nil, updating: entry.id)
                    }
                }
                textAt = .now
                var detail = resultDetail(for: request, output: output)
                let savedForKeyboard = output.canInsert(action: request.action, fromHistory: fromHistory) &&
                    (keyboardLaunch != nil || launchedFromKeyboard || settings.autoInsertFromKeyboard)
                if let keyboardLaunch {
                    publishKeyboardResponse(.completed, for: keyboardLaunch, message: output.text)
                    detail += " · 已发到键盘"
                } else if savedForKeyboard {
                    stageForKeyboard(output.text, action: request.action)
                    detail += " · 已就绪，返回原应用自动填入"
                }
                haptic(.success)
                phase = .result(ResultItem(
                    action: request.action,
                    text: output.text,
                    rawTranscript: transcript,
                    detail: detail,
                    searchURL: output.searchURL,
                    savedForKeyboard: savedForKeyboard,
                    speechLanguage: request.translationSpeechLanguage
                ))
            } catch {
                guard !Task.isCancelled else { return }
                if let keyboardLaunch {
                    guard keyboardProcessing?.request.id == keyboardLaunch.id else { return }
                    let notice = request.action == .translate && transcript != nil
                        ? "翻译失败。可在声落历史中查看原始转写并重试。"
                        : error.localizedDescription
                    publishKeyboardResponse(.failed, for: keyboardLaunch, message: notice)
                }
                haptic(.error)
                phase = .error(ErrorItem(
                    message: error.localizedDescription, rawTranscript: transcript, canRetry: true
                ))
            }
        }
    }

    private func resultDetail(for request: VoiceRequest, output: VoiceProcessing.Output) -> String {
        switch request.action {
        case .dictate:
            if output.polishFailed { return "智能整理失败，已保留原始转写。" }
            return request.smart ? "智能听写" : "语音转文字"
        case .translate: return "翻译至\(request.style.target(request.language))"
        case .rewrite: return request.readOnly ? "选区总结与解释" : "选区改写"
        case .ask: return output.searchURL == nil ? "语音问答" : "语音搜索"
        }
    }

    func client() throws -> Bailian {
        try makeClient()
    }

    func makeClient() throws -> Bailian {
        let workspace = settings.workspace.trimmingCharacters(in: .whitespacesAndNewlines)
        let apiKey = (try? IOSCredential.read()) ?? ""
        return try Bailian(workspace: workspace, apiKey: apiKey)
    }

    private func startMetering() {
        meterTask?.cancel()
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                self.audioLevel = self.recording.normalizedPower()
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func stopMetering() {
        meterTask?.cancel()
        meterTask = nil
    }

    private enum HapticStyle {
        case light, medium, success, error
    }

    private func haptic(_ style: HapticStyle) {
        guard settings.hapticsEnabled else { return }
        switch style {
        case .light:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .medium:
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .success:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .error:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }
}
