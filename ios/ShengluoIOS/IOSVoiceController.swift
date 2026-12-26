import Foundation
import UIKit

@MainActor
final class IOSVoiceController: ObservableObject {
    enum Phase: Equatable {
        case idle
        case recording(action: VoiceAction, started: Date)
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
    }

    struct ErrorItem: Equatable {
        let message: String
        let rawTranscript: String?
        let canRetry: Bool
    }

    @Published var selectedAction: VoiceAction = .dictate
    @Published var rewriteInput: String = ""
    @Published var rewriteReadOnly: Bool = false
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var audioLevel: Double = 0
    @Published private(set) var launchedFromKeyboard = false
    @Published private(set) var connectionStatus: String?
    @Published private(set) var isCheckingConnection = false
    @Published private(set) var keyboardSessionExpiresAt: Date?
    @Published private(set) var isStartingKeyboardSession = false
    @Published private(set) var keyboardSessionError: String?

    let settings: IOSPreferences
    private let recording = IOSRecording()
    private let backgroundRecording = IOSBackgroundRecording()
    private var keyboardSession: InPlaceVoice.Session?
    private var keyboardSessionTask: Task<Void, Never>?
    private var keyboardRequest: InPlaceVoice.Command?
    private var keyboardRecordingStarted: Date?
    private var lastKeyboardCommandID: UUID?
    private var lastKeyboardEngineRecovery = Date.distantPast
    private var meterTask: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var lastRequest: VoiceRequest?
    private var lastAudio: Data?
    private var lastTranscript: String?

    init(settings: IOSPreferences = IOSPreferences()) {
        self.settings = settings
        Diagnostics.setLogDirectory(settings.store.sharedLogDirectory)
        IOSRecording.removeAbandonedAudio()
        settings.store.clearInPlaceSession()
        backgroundRecording.onInterruption = { [weak self] in
            self?.endKeyboardSession(message: "麦克风已被系统中断，请重新开启键盘听写。")
        }
        recording.onEnd = { [weak self] finished in
            guard let self else { return }
            if finished {
                self.stopAndProcess()
            } else {
                self.cancelRecording(message: VoiceError.recording.localizedDescription)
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

    func handleLaunchURL(_ url: URL) {
        guard let launch = KeyboardHandoff.parseLaunchURL(url) else { return }
        selectedAction = launch.action
        if let lang = launch.language {
            if !settings.targetLanguages.contains(lang) {
                settings.setTargets(settings.targetLanguages + [lang])
            }
            settings.selectTarget(lang)
        }
        launchedFromKeyboard = launch.fromKeyboard
        if !isRecording && !isBusy {
            Task { await toggleRecording() }
        }
    }

    func toggleRecording() async {
        if isRecording {
            stopAndProcess()
            return
        }
        guard !isBusy, !isStartingKeyboardSession else { return }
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

        if selectedAction == .rewrite && rewriteInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            phase = .error(ErrorItem(
                message: "请先输入或粘贴需要改写的文本。",
                rawTranscript: nil,
                canRetry: false
            ))
            return
        }

        let granted = await IOSRecording.requestPermission()
        guard granted else {
            phase = .error(ErrorItem(
                message: VoiceError.microphone.localizedDescription,
                rawTranscript: nil,
                canRetry: false
            ))
            return
        }

        if keyboardSession != nil { endKeyboardSession() }
        do {
            try recording.start()
            haptic(.medium)
            lastTranscript = nil
            lastAudio = nil
            phase = .recording(action: selectedAction, started: .now)
            startMetering()
        } catch {
            phase = .error(ErrorItem(
                message: error.localizedDescription,
                rawTranscript: nil,
                canRetry: false
            ))
        }
    }

    func startKeyboardSession() async {
        guard keyboardSession == nil, !isStartingKeyboardSession, !isRecording, !isBusy else { return }
        isStartingKeyboardSession = true
        keyboardSessionError = nil
        defer { isStartingKeyboardSession = false }
        do {
            _ = try makeClient()
            guard await IOSRecording.requestPermission() else { throw VoiceError.microphone }
            guard UIApplication.shared.applicationState == .active else {
                keyboardSessionError = "请在声落处于前台时开启键盘听写。"
                return
            }
            try backgroundRecording.arm()
            let session = InPlaceVoice.Session(id: UUID(), expiresAt: Date.now.addingTimeInterval(InPlaceVoice.sessionDuration))
            try settings.store.setInPlaceSession(session)
            keyboardSession = session
            keyboardSessionExpiresAt = session.expiresAt
            lastKeyboardCommandID = nil
            lastKeyboardEngineRecovery = .distantPast
            keyboardSessionTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    if !self.updateKeyboardSession(session) { return }
                    try? await Task.sleep(for: .milliseconds(180))
                }
            }
        } catch {
            backgroundRecording.stop()
            keyboardSessionError = error.localizedDescription
        }
    }

    func endKeyboardSession(message: String? = nil) {
        guard keyboardSession != nil else { return }
        keyboardSessionTask?.cancel()
        keyboardSessionTask = nil
        if let request = keyboardRequest {
            if keyboardRecordingStarted == nil {
                operation?.cancel()
                operation = nil
                phase = .idle
            }
            publishKeyboardResponse(.failed, for: request, message: message ?? "键盘听写会话已结束。")
        }
        keyboardRequest = nil
        keyboardRecordingStarted = nil
        keyboardSession = nil
        keyboardSessionExpiresAt = nil
        keyboardSessionError = message
        settings.store.clearInPlaceSession()
        backgroundRecording.stop()
    }

    private func updateKeyboardSession(_ session: InPlaceVoice.Session) -> Bool {
        guard keyboardSession?.id == session.id else { return false }
        let now = Date.now
        guard session.expiresAt > now else {
            endKeyboardSession(message: "5 分钟会话已结束。")
            return false
        }
        guard IOSRecording.permissionGranted else {
            endKeyboardSession(message: "麦克风权限已关闭，请重新授权。")
            return false
        }
        if !backgroundRecording.isRunning {
            guard restoreKeyboardEngine(at: now) else { return false }
        }
        if let command = settings.store.inPlaceCommand(), command.sessionID == session.id,
           command.id != lastKeyboardCommandID, command.createdAt <= now,
           now.timeIntervalSince(command.createdAt) <= InPlaceVoice.commandLifetime {
            lastKeyboardCommandID = command.id
            handleKeyboardCommand(command)
        }
        if let started = keyboardRecordingStarted, now.timeIntervalSince(started) >= IOSRecording.maxDuration {
            finishKeyboardRecording()
        }
        return keyboardSession != nil
    }

    private func restoreKeyboardEngine(at now: Date) -> Bool {
        guard now.timeIntervalSince(lastKeyboardEngineRecovery) > 2 else {
            endKeyboardSession(message: "后台录音反复中断，请重新开启键盘听写。")
            return false
        }
        lastKeyboardEngineRecovery = now
        if let request = keyboardRequest, keyboardRecordingStarted != nil {
            keyboardRequest = nil
            keyboardRecordingStarted = nil
            publishKeyboardResponse(.failed, for: request, message: "麦克风线路发生变化，请重新录音。")
        }
        do {
            try backgroundRecording.rebuildEngine()
            Diagnostics.record("in_place_voice_engine_rebuilt")
            return true
        } catch {
            let failure = error as NSError
            Diagnostics.record("in_place_voice_engine_rebuild_failed domain=\(failure.domain) code=\(failure.code)")
            endKeyboardSession(message: "后台录音已停止，请重新开启键盘听写。")
            return false
        }
    }

    private func handleKeyboardCommand(_ command: InPlaceVoice.Command) {
        switch command.kind {
        case .start:
            guard keyboardRequest == nil, !isBusy, command.action == .dictate || command.action == .translate else {
                publishKeyboardResponse(.failed, for: command, message: "声落正在处理，请稍后再试。")
                return
            }
            do {
                try backgroundRecording.begin()
                lastTranscript = nil
                keyboardRequest = command
                keyboardRecordingStarted = .now
                publishKeyboardResponse(.recording, for: command)
            } catch {
                publishKeyboardResponse(.failed, for: command, message: error.localizedDescription)
            }
        case .stop:
            if keyboardRequest?.requestID == command.requestID { finishKeyboardRecording(at: command.hostTime) }
        case .cancel:
            guard let request = keyboardRequest, request.requestID == command.requestID,
                  keyboardRecordingStarted != nil else { return }
            backgroundRecording.discard()
            keyboardRequest = nil
            keyboardRecordingStarted = nil
            publishKeyboardResponse(.failed, for: request, message: "录音已取消。")
        case .endSession:
            endKeyboardSession()
        }
    }

    private func finishKeyboardRecording(at hostTime: UInt64 = mach_absolute_time()) {
        guard let command = keyboardRequest, keyboardRecordingStarted != nil else { return }
        keyboardRecordingStarted = nil
        do {
            let audio = try backgroundRecording.finish(at: hostTime)
            let request = VoiceRequest(
                action: command.action, smart: settings.smartDictation, language: command.language,
                languageHint: settings.sourceLanguage, style: settings.textStyle(), selection: nil, readOnly: false
            )
            lastRequest = request
            lastAudio = audio
            phase = .transcribing(action: request.action)
            publishKeyboardResponse(.processing, for: command)
            runPipeline(audio: audio, request: request, existingTranscript: nil, keyboardCommand: command)
        } catch {
            keyboardRequest = nil
            publishKeyboardResponse(.failed, for: command, message: error.localizedDescription)
        }
    }

    private func publishKeyboardResponse(_ state: InPlaceVoice.Response.State, for command: InPlaceVoice.Command,
                                         message: String? = nil) {
        let response = InPlaceVoice.Response(sessionID: command.sessionID, requestID: command.requestID,
                                             state: state, message: message, updatedAt: .now)
        do {
            try settings.store.setInPlaceResponse(response)
        } catch {
            Diagnostics.record("in_place_voice_response_failed state=\(state.rawValue)")
        }
    }

    func cancelRecording(message: String? = nil) {
        stopMetering()
        operation?.cancel()
        operation = nil
        recording.discard()
        audioLevel = 0
        if let message {
            phase = .error(ErrorItem(message: message, rawTranscript: nil, canRetry: false))
        } else {
            phase = .idle
        }
        launchedFromKeyboard = false
    }

    func stopAndProcess() {
        guard case .recording(let action, _) = phase else { return }
        stopMetering()
        audioLevel = 0
        do {
            let audio = try recording.finish()
            haptic(.light)
            let request = VoiceRequest(
                action: action,
                smart: settings.smartDictation,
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
        if let transcript = lastTranscript {
            runPipeline(audio: lastAudio, request: request, existingTranscript: transcript)
        } else if let audio = lastAudio {
            runPipeline(audio: audio, request: request, existingTranscript: nil)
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

    private func runPipeline(audio: Data?, request: VoiceRequest, existingTranscript: String?,
                             keyboardCommand: InPlaceVoice.Command? = nil) {
        operation?.cancel()
        operation = Task { [weak self] in
            guard let self else { return }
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
                    if request.smart {
                        phase = .processing(action: .dictate)
                        output = try await client.polish(transcript, style: request.style)
                        detail = "智能听写"
                    } else {
                        output = transcript
                        detail = "原始转写"
                    }
                case .translate:
                    phase = .processing(action: .translate)
                    output = try await client.translate(transcript, to: request.language, style: request.style)
                    detail = "翻译至\(request.style.target(request.language))"
                case .rewrite:
                    phase = .processing(action: .rewrite)
                    output = try await client.rewrite(
                        request.selection ?? "",
                        instruction: transcript,
                        style: request.style,
                        readOnly: request.readOnly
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
                let savedForKeyboard = keyboardCommand != nil || launchedFromKeyboard || settings.autoInsertFromKeyboard
                if let keyboardCommand {
                    guard keyboardRequest?.requestID == keyboardCommand.requestID else { return }
                    publishKeyboardResponse(.completed, for: keyboardCommand, message: output)
                    keyboardRequest = nil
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
                    savedForKeyboard: savedForKeyboard
                ))
            } catch is CancellationError {
                if keyboardCommand == nil { phase = .idle }
            } catch {
                if let keyboardCommand {
                    guard keyboardRequest?.requestID == keyboardCommand.requestID else { return }
                    publishKeyboardResponse(.failed, for: keyboardCommand, message: error.localizedDescription)
                    keyboardRequest = nil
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

    private func makeClient() throws -> Bailian {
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
