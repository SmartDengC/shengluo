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
    var lastRequest: VoiceRequest?
    var lastAudio: Data?
    var lastTranscript: String?
    private var lastUsedTextLookup = false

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
        lastUsedTextLookup = false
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
            lastTranscript = nil
            lastAudio = nil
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
        do {
            let audio = try recording.finish()
            haptic(.light)
            let request = VoiceRequest(
                action: action,
                smart: smart,
                language: settings.language,
                languageHint: settings.sourceLanguage,
                style: settings.textStyle(),
                selection: action == .rewrite ? rewriteInput : nil,
                readOnly: rewriteReadOnly
            )
            lastRequest = request
            lastAudio = audio
            runPipeline(audio: audio, request: request, existingTranscript: nil)
        } catch {
            phase = .error(ErrorItem(message: error.localizedDescription, rawTranscript: nil, canRetry: false))
        }
    }

    func retryLast() {
        guard let request = lastRequest else { return }
        if lastUsedTextLookup, let text = lastTranscript {
            translateTypedText(text)
            return
        }
        if let transcript = lastTranscript {
            runPipeline(audio: lastAudio, request: request, existingTranscript: transcript, manualRetry: true)
        } else if let audio = lastAudio {
            runPipeline(audio: audio, request: request, existingTranscript: nil, manualRetry: true)
        }
    }

    func translateTypedText(_ raw: String? = nil) {
        let text = (raw ?? translateInput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, canToggleRecording else { return }
        stopTranslationPlayback()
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
        lastRequest = request
        lastAudio = nil
        lastTranscript = text
        lastUsedTextLookup = true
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
            } catch is CancellationError {
                phase = .idle
            } catch {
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

    func runPipeline(audio: Data?, request: VoiceRequest, existingTranscript: String?,
                     keyboardLaunch: InPlaceVoice.Launch? = nil, manualRetry: Bool = false) {
        operation?.cancel()
        operation = Task { [weak self] in
            guard let self else { return }
            defer {
                if let keyboardLaunch { endKeyboardProcessing(id: keyboardLaunch.id) }
            }
            do {
                let client = try makeClient()
                let transcript: String
                if let existingTranscript {
                    transcript = existingTranscript
                } else {
                    guard let audio else { throw VoiceError.emptyAudio }
                    phase = .transcribing(action: request.action)
                    transcript = try await client.transcribe(
                        audio,
                        terms: settings.dictionary.all,
                        languageHint: request.languageHint
                    )
                    lastTranscript = transcript
                }

                try Task.checkCancellation()
                let output: String
                var searchURL: URL? = nil
                var detail = ""

                switch request.action {
                case .dictate:
                    if Bailian.shouldPolish(transcript, smart: request.smart, manualRetry: manualRetry) {
                        phase = .processing(action: .dictate)
                    }
                    output = try await client.dictationText(transcript, style: request.style, smart: request.smart,
                                                            terms: settings.dictionary.all, manualRetry: manualRetry)
                    detail = request.smart ? "智能听写" : "语音转文字"
                case .translate:
                    phase = .processing(action: .translate)
                    output = try await client.translate(transcript, to: request.language, style: request.style,
                                                        terms: settings.dictionary.all)
                    detail = "翻译至\(request.style.target(request.language))"
                case .rewrite:
                    phase = .processing(action: .rewrite)
                    output = try await client.rewrite(
                        request.selection ?? "",
                        instruction: transcript,
                        style: request.style,
                        readOnly: request.readOnly,
                        terms: settings.dictionary.all
                    )
                    detail = request.readOnly ? "选区总结与解释" : "选区改写"
                case .ask:
                    if let url = VoiceSearch.url(for: transcript) {
                        output = transcript
                        searchURL = url
                        detail = "语音搜索"
                    } else {
                        phase = .processing(action: .ask)
                        output = try await client.ask(transcript, style: request.style)
                        detail = "语音问答"
                    }
                }

                try Task.checkCancellation()
                settings.record(output, request: request, audio: audio)
                let savedForKeyboard = request.action.allowsAutomaticKeyboardInsertion &&
                    (keyboardLaunch != nil || launchedFromKeyboard || settings.autoInsertFromKeyboard)
                if let keyboardLaunch {
                    guard keyboardProcessing?.request.id == keyboardLaunch.id else { return }
                    publishKeyboardResponse(.completed, for: keyboardLaunch, message: output)
                    detail += " · 已发到键盘"
                } else if savedForKeyboard {
                    stageForKeyboard(output, action: request.action)
                    detail += " · 已就绪，返回原应用自动填入"
                }
                haptic(.success)
                phase = .result(ResultItem(
                    action: request.action,
                    text: output,
                    rawTranscript: transcript,
                    detail: detail,
                    searchURL: searchURL,
                    savedForKeyboard: savedForKeyboard,
                    speechLanguage: request.translationSpeechLanguage
                ))
            } catch is CancellationError {
                if keyboardLaunch == nil { phase = .idle }
            } catch {
                if let keyboardLaunch {
                    guard keyboardProcessing?.request.id == keyboardLaunch.id else { return }
                    publishKeyboardResponse(.failed, for: keyboardLaunch, message: error.localizedDescription)
                }
                haptic(.error)
                phase = .error(ErrorItem(
                    message: error.localizedDescription,
                    rawTranscript: lastTranscript,
                    canRetry: lastTranscript != nil || lastAudio != nil
                ))
            }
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

    func setTranscribingPhase(for action: VoiceAction) {
        phase = .transcribing(action: action)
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
