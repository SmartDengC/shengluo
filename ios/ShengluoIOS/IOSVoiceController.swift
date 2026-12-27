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
    @Published private(set) var launchedFromKeyboard = false
    @Published private(set) var connectionStatus: String?
    @Published private(set) var isCheckingConnection = false
    @Published private(set) var keyboardSessionExpiresAt: Date?
    @Published private(set) var keepAliveExpiresAt: Date?
    @Published private(set) var isKeepAliveArmed = false
    @Published private(set) var isStartingKeyboardSession = false
    @Published private(set) var keyboardSessionError: String?
    @Published var isPresentingKeyboardBounce = false
    @Published private(set) var isReadingTranslation = false
    @Published private(set) var translationPlaybackError: String?
    @Published private var isPreparingRecording = false

    let settings: IOSPreferences
    private let recording = IOSRecording()
    private let backgroundRecording = IOSBackgroundRecording()
    private lazy var translationSynthesizer: AVSpeechSynthesizer = {
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.usesApplicationAudioSession = false
        synthesizer.delegate = self
        return synthesizer
    }()
    private var translationUtterance: AVSpeechUtterance?
    private var keyboardCapture: InPlaceVoice.Launch?
    private var keyboardSessionID: UUID?
    private var keyboardSessionArmedAt = Date.distantPast
    private var keyboardSessionTask: Task<Void, Never>?
    private var keyboardProcessing: (request: InPlaceVoice.Launch, task: UIBackgroundTaskIdentifier)?
    private var keyboardRecordingStarted: Date?
    private var keyboardReadyPublished = false
    private var lastKeyboardCommandID: UUID?
    private var lastSessionHeartbeat = Date.distantPast
    private var commandNotifyToken: InPlaceNotify.Token?
    private var meterTask: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var lastRequest: VoiceRequest?
    private var lastAudio: Data?
    private var lastTranscript: String?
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

    func prepareKeyboardHandoff() {
        keyboardSessionError = nil
        isPresentingKeyboardBounce = true
    }

    func dismissKeyboardBounce() {
        isPresentingKeyboardBounce = false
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

    func startKeyboardSession(id: UUID) async {
        guard let launch = settings.store.inPlaceLaunch(), launch.id == id, launch.isFresh(),
              launch.action == .dictate || launch.action == .translate,
              !settings.store.inPlaceShutdownRequested(since: launch.createdAt),
              settings.store.inPlaceResponse()?.requestID != id,
              keyboardCapture?.id != id else {
            if keyboardCapture == nil && !isStartingKeyboardSession {
                isPresentingKeyboardBounce = false
            }
            return
        }

        if keyboardCapture != nil, keyboardRecordingStarted == nil {
            clearActiveKeyboardRequest()
        }
        guard keyboardCapture == nil, !isStartingKeyboardSession, !isPreparingRecording, !isRecording, !isBusy else {
            publishKeyboardResponse(.failed, for: launch, message: "声落正在处理，请稍后再试。")
            isPresentingKeyboardBounce = false
            return
        }
        isStartingKeyboardSession = true
        keyboardSessionError = nil
        isPresentingKeyboardBounce = true
        defer { isStartingKeyboardSession = false }
        stopTranslationPlayback()

        do {
            _ = try makeClient()
            if !IOSRecording.permissionGranted {
                guard await IOSRecording.requestPermission() else { throw VoiceError.microphone }
            }
            guard UIApplication.shared.applicationState != .background else {
                failKeyboardLaunch(launch, message: "请让声落打开后再切回输入框。")
                return
            }
            guard settings.store.inPlaceLaunch()?.id == id, launch.isFresh(),
                  !settings.store.inPlaceShutdownRequested(since: launch.createdAt) else {
                failKeyboardLaunch(launch, message: "听写请求已过期，请返回键盘重试。")
                return
            }
            try backgroundRecording.arm()
            let keepAliveDuration = settings.store.voiceKeepAliveDuration()
            let sessionID = keyboardSessionID ?? UUID()
            keyboardSessionID = sessionID
            keyboardSessionArmedAt = launch.createdAt
            isKeepAliveArmed = true
            keyboardCapture = launch
            keyboardReadyPublished = false
            keyboardRecordingStarted = nil
            keyboardSessionExpiresAt = .now.addingTimeInterval(InPlaceVoice.returnTimeout)
            let keepAliveInterval = max(InPlaceVoice.returnTimeout + 5, keepAliveDuration.interval)
            keepAliveExpiresAt = .now.addingTimeInterval(keepAliveInterval)
            publishSessionStatus(armed: true, force: true)
            Diagnostics.record("app_kb_armed id=\(id.uuidString.prefix(8)) keepAlive=\(keepAliveDuration.rawValue) state=\(UIApplication.shared.applicationState.rawValue)")
            ensureKeyboardSessionMonitor()
            await returnToSourceApp(for: launch)
        } catch {
            shutdownKeyboardSession()
            Diagnostics.record("app_kb_arm_failed id=\(id.uuidString.prefix(8))")
            failKeyboardLaunch(launch, message: error.localizedDescription)
        }
    }

    private func returnToSourceApp(for launch: InPlaceVoice.Launch) async {
        guard let url = launch.returnApp?.url else { return }

        // The microphone can start while the app's foreground transition is still underway.
        let clock = ContinuousClock()
        let deadline = clock.now + .milliseconds(600)
        while UIApplication.shared.applicationState == .inactive, clock.now < deadline {
            do {
                try await Task.sleep(for: .milliseconds(20))
            } catch {
                return
            }
        }

        guard !Task.isCancelled, UIApplication.shared.applicationState == .active,
              !keyboardReadyPublished, keyboardCapture?.id == launch.id,
              settings.store.inPlaceLaunch()?.id == launch.id,
              !settings.store.inPlaceShutdownRequested(since: launch.createdAt),
              let expiresAt = keyboardSessionExpiresAt, Date.now < expiresAt,
              backgroundRecording.isRunning else { return }

        let opened = await UIApplication.shared.open(url)
        Diagnostics.record("app_kb_auto_return id=\(launch.id.uuidString.prefix(8)) opened=\(opened)")
    }

    func handleAppDidEnterBackground() {
        guard isKeepAliveArmed else { return }
        let shouldShutdown = settings.store.inPlaceShutdownRequested(since: keyboardSessionArmedAt)
        guard ensureKeyboardEngine(allowRecovery: !shouldShutdown) else { return }
        publishSessionStatus(armed: true, force: true)
        if let launch = keyboardCapture, !keyboardReadyPublished,
           let deadline = keyboardSessionExpiresAt, Date.now < deadline {
            publishKeyboardResponse(.ready, for: launch)
            keyboardReadyPublished = true
            Diagnostics.record("app_kb_ready id=\(launch.id.uuidString.prefix(8)) via=didEnterBackground")
        }
    }

    private func ensureKeyboardSessionMonitor() {
        guard keyboardSessionTask == nil else { return }
        keyboardSessionTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.updateKeyboardSession() else { return }
                let delayMs: UInt64 = self.keyboardCapture != nil ? 60 : 500
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
        }
    }

    private func pollKeyboardSessionNow() {
        guard isKeepAliveArmed || keyboardCapture != nil else { return }
        _ = updateKeyboardSession()
    }

    private func failKeyboardLaunch(_ launch: InPlaceVoice.Launch, message: String) {
        keyboardSessionError = message
        publishKeyboardResponse(.failed, for: launch, message: message)
    }

    func endKeyboardSession(message: String? = nil) {
        shutdownKeyboardSession(message: message)
    }

    func shutdownKeyboardSession(message: String? = nil) {
        let activeLaunch = keyboardCapture
        keyboardSessionTask?.cancel()
        keyboardSessionTask = nil
        keyboardCapture = nil
        keyboardSessionID = nil
        keyboardRecordingStarted = nil
        keyboardReadyPublished = false
        keyboardSessionExpiresAt = nil
        keepAliveExpiresAt = nil
        isKeepAliveArmed = false
        isPresentingKeyboardBounce = false
        backgroundRecording.stop()
        settings.store.clearInPlaceSession()
        if let message {
            keyboardSessionError = message
        }
        if let activeLaunch {
            publishKeyboardResponse(.failed, for: activeLaunch, message: message ?? "听写已取消。")
        }
    }

    private func clearActiveKeyboardRequest() {
        keyboardCapture = nil
        keyboardRecordingStarted = nil
        keyboardReadyPublished = false
        keyboardSessionExpiresAt = nil
    }

    private func extendKeepAlive(duration: VoiceKeepAliveDuration) {
        guard duration != .off, backgroundRecording.isRunning else {
            shutdownKeyboardSession()
            return
        }
        keepAliveExpiresAt = .now.addingTimeInterval(duration.interval)
        isKeepAliveArmed = true
        publishSessionStatus(armed: true, force: true)
        ensureKeyboardSessionMonitor()
    }

    private func publishSessionStatus(armed: Bool, force: Bool = false) {
        guard let sessionID = keyboardSessionID, let expiresAt = keepAliveExpiresAt else { return }
        let now = Date.now
        guard force || now.timeIntervalSince(lastSessionHeartbeat) >= 2.0 else { return }
        lastSessionHeartbeat = now
        let status = InPlaceVoice.SessionStatus(sessionID: sessionID, armed: armed, expiresAt: expiresAt,
                                                updatedAt: now, armedAt: keyboardSessionArmedAt)
        try? settings.store.setInPlaceSession(status)
    }

    private func ensureKeyboardEngine(allowRecovery: Bool) -> Bool {
        guard IOSRecording.permissionGranted else {
            shutdownKeyboardSession(message: "麦克风权限已关闭，请重新授权。")
            return false
        }
        guard backgroundRecording.needsRecovery else { return true }

        let interruptedLaunch = keyboardRecordingStarted == nil ? nil : keyboardCapture
        let message = "麦克风线路已变化，请重新开始听写。"
        guard allowRecovery,
              interruptedLaunch == nil || settings.store.voiceKeepAliveDuration() != .off else {
            shutdownKeyboardSession(message: message)
            return false
        }

        do {
            try backgroundRecording.rebuildEngine()
            Diagnostics.record("app_kb_engine_rebuilt")
            if let interruptedLaunch {
                clearActiveKeyboardRequest()
                publishKeyboardResponse(.failed, for: interruptedLaunch, message: message)
            }
            return true
        } catch {
            Diagnostics.record("app_kb_engine_rebuild_failed code=\((error as NSError).code)")
            shutdownKeyboardSession(message: "麦克风已停止，请重新开始听写。")
            return false
        }
    }

    private func updateKeyboardSession() -> Bool {
        guard isKeepAliveArmed || keyboardCapture != nil else { return false }
        let now = Date.now
        if keyboardCapture == nil, keyboardProcessing == nil,
           let keepAliveExpiresAt, now >= keepAliveExpiresAt {
            Diagnostics.record("app_kb_keepalive_expired")
            shutdownKeyboardSession()
            return false
        }

        let shouldShutdown = settings.store.inPlaceShutdownRequested(since: keyboardSessionArmedAt)
        guard ensureKeyboardEngine(allowRecovery: !shouldShutdown) else { return false }
        // A Stop sent before switching keyboards must still hand off the finished audio.
        if let command = settings.store.inPlaceCommand(),
           command.id != lastKeyboardCommandID,
           command.isFresh(at: now),
           !shouldShutdown || command.kind == .stop {
            if command.kind == .shutdown, command.createdAt >= keyboardSessionArmedAt {
                lastKeyboardCommandID = command.id
                Diagnostics.record("app_kb_shutdown")
                shutdownKeyboardSession()
                return false
            }
            if let launch = keyboardCapture, command.requestID == launch.id {
                lastKeyboardCommandID = command.id
                Diagnostics.record("app_kb_cmd id=\(launch.id.uuidString.prefix(8)) kind=\(command.kind.rawValue)")
                handleKeyboardCommand(command, launch: launch, at: now)
            } else if keyboardCapture == nil, keyboardProcessing == nil, command.kind == .start,
                      let launch = settings.store.inPlaceLaunch(),
                      launch.id == command.requestID, launch.isFresh(at: now),
                      launch.action == .dictate || launch.action == .translate,
                      settings.store.inPlaceResponse()?.requestID != launch.id {
                // Warm-start: zero-switch dictation directly on the already-armed background engine!
                lastKeyboardCommandID = command.id
                Diagnostics.record("app_kb_warm_start id=\(launch.id.uuidString.prefix(8)) action=\(launch.action.rawValue)")
                startWarmKeyboardRecording(launch, at: now)
            }
        }

        if shouldShutdown {
            Diagnostics.record("app_kb_shutdown")
            shutdownKeyboardSession()
            return false
        }

        guard isKeepAliveArmed || keyboardCapture != nil else { return false }

        if let launch = keyboardCapture {
            if !keyboardReadyPublished, UIApplication.shared.applicationState == .background,
               let deadline = keyboardSessionExpiresAt, now < deadline {
                publishKeyboardResponse(.ready, for: launch)
                keyboardReadyPublished = true
                Diagnostics.record("app_kb_ready id=\(launch.id.uuidString.prefix(8)) via=poll")
            }
            if let started = keyboardRecordingStarted {
                if now.timeIntervalSince(started) >= IOSRecording.maxDuration {
                    finishKeyboardRecording(launch)
                }
            } else if let deadline = keyboardSessionExpiresAt, deadline <= now {
                Diagnostics.record("app_kb_timeout id=\(launch.id.uuidString.prefix(8)) ready=\(keyboardReadyPublished)")
                if settings.voiceKeepAliveDuration != .off {
                    publishKeyboardResponse(.failed, for: launch, message: "未及时回到原输入框。")
                    clearActiveKeyboardRequest()
                    extendKeepAlive(duration: settings.voiceKeepAliveDuration)
                } else {
                    shutdownKeyboardSession(message: "未及时回到原输入框，麦克风已关闭。")
                }
            }
        }

        if isKeepAliveArmed {
            publishSessionStatus(armed: true)
        }
        return isKeepAliveArmed || keyboardCapture != nil
    }

    private func startWarmKeyboardRecording(_ launch: InPlaceVoice.Launch, at now: Date) {
        do {
            try backgroundRecording.begin()
            keyboardCapture = launch
            keyboardReadyPublished = true
            keyboardRecordingStarted = now
            lastTranscript = nil
            keyboardSessionExpiresAt = now.addingTimeInterval(IOSRecording.maxDuration)
            if settings.voiceKeepAliveDuration != .off {
                keepAliveExpiresAt = now.addingTimeInterval(max(IOSRecording.maxDuration, settings.voiceKeepAliveDuration.interval))
                publishSessionStatus(armed: true, force: true)
            }
            publishKeyboardResponse(.recording, for: launch)
        } catch {
            Diagnostics.record("app_kb_warm_start_failed id=\(launch.id.uuidString.prefix(8))")
            publishKeyboardResponse(.failed, for: launch, message: error.localizedDescription)
            shutdownKeyboardSession()
        }
    }

    private func handleKeyboardCommand(_ command: InPlaceVoice.Command, launch: InPlaceVoice.Launch, at now: Date) {
        switch command.kind {
        case .start:
            guard keyboardReadyPublished, keyboardRecordingStarted == nil,
                  let deadline = keyboardSessionExpiresAt, now < deadline else { return }
            do {
                try backgroundRecording.begin()
                lastTranscript = nil
                keyboardRecordingStarted = now
                keyboardSessionExpiresAt = now.addingTimeInterval(IOSRecording.maxDuration)
                if settings.voiceKeepAliveDuration != .off {
                    keepAliveExpiresAt = now.addingTimeInterval(max(IOSRecording.maxDuration, settings.voiceKeepAliveDuration.interval))
                    publishSessionStatus(armed: true, force: true)
                }
                publishKeyboardResponse(.recording, for: launch)
            } catch {
                shutdownKeyboardSession(message: error.localizedDescription)
            }
        case .stop:
            guard keyboardRecordingStarted != nil else { return }
            finishKeyboardRecording(launch, at: command.hostTime)
        case .cancel:
            backgroundRecording.discardPending()
            publishKeyboardResponse(.failed, for: launch, message: "听写已取消。")
            clearActiveKeyboardRequest()
            if settings.voiceKeepAliveDuration != .off, backgroundRecording.isRunning {
                extendKeepAlive(duration: settings.voiceKeepAliveDuration)
            } else {
                shutdownKeyboardSession()
            }
        case .shutdown:
            shutdownKeyboardSession()
        }
    }

    private func finishKeyboardRecording(_ launch: InPlaceVoice.Launch, at hostTime: UInt64 = mach_absolute_time()) {
        do {
            let audio = try backgroundRecording.finish(at: hostTime)
            let task = UIApplication.shared.beginBackgroundTask(withName: "Finish keyboard dictation") { [weak self] in
                Task { @MainActor in
                    guard let self, self.keyboardProcessing?.request.id == launch.id else { return }
                    self.cancelRecording(message: "后台转写超时，请在声落中重试。")
                }
            }
            keyboardProcessing = (launch, task)
            settings.reloadFromStore()
            clearActiveKeyboardRequest()
            if settings.voiceKeepAliveDuration != .off, backgroundRecording.isRunning {
                extendKeepAlive(duration: settings.voiceKeepAliveDuration)
            } else {
                shutdownKeyboardSession()
            }
            let request = VoiceRequest(
                action: launch.action, smart: false, language: launch.language,
                languageHint: settings.sourceLanguage, style: settings.textStyle(), selection: nil, readOnly: false
            )
            lastRequest = request
            lastAudio = audio
            phase = .transcribing(action: request.action)
            publishKeyboardResponse(.processing, for: launch)
            runPipeline(audio: audio, request: request, existingTranscript: nil, keyboardLaunch: launch)
        } catch {
            publishKeyboardResponse(.failed, for: launch, message: error.localizedDescription)
            clearActiveKeyboardRequest()
            if settings.voiceKeepAliveDuration != .off, backgroundRecording.isRunning {
                extendKeepAlive(duration: settings.voiceKeepAliveDuration)
            } else {
                shutdownKeyboardSession(message: error.localizedDescription)
            }
        }
    }

    private func endKeyboardProcessing(id: UUID) {
        guard let processing = keyboardProcessing, processing.request.id == id else { return }
        keyboardProcessing = nil
        if processing.task != .invalid {
            UIApplication.shared.endBackgroundTask(processing.task)
        }
    }

    private func publishKeyboardResponse(_ state: InPlaceVoice.Response.State, for launch: InPlaceVoice.Launch,
                                         message: String? = nil) {
        let response = InPlaceVoice.Response(requestID: launch.id, state: state, message: message, updatedAt: .now)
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
            runPipeline(audio: lastAudio, request: request, existingTranscript: transcript)
        } else if let audio = lastAudio {
            runPipeline(audio: audio, request: request, existingTranscript: nil)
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

    func toggleTranslationPlayback() {
        if isReadingTranslation {
            stopTranslationPlayback()
            return
        }
        guard case .result(let result) = phase, let language = result.speechLanguage else { return }
        translationPlaybackError = nil
        guard canToggleRecording, keyboardRecordingStarted == nil else {
            translationPlaybackError = "请先结束录音，再朗读译文。"
            return
        }
        let baseLanguage = language.split(separator: "-").first
        guard let voice = AVSpeechSynthesisVoice(language: language) ?? AVSpeechSynthesisVoice.speechVoices().first(where: {
            $0.language.split(separator: "-").first == baseLanguage
        }) else {
            translationPlaybackError = "系统没有可用的目标语言语音。"
            return
        }

        let utterance = AVSpeechUtterance(string: result.text)
        utterance.voice = voice
        translationUtterance = utterance
        isReadingTranslation = true
        translationSynthesizer.speak(utterance)
    }

    func stopTranslationPlayback() {
        guard translationUtterance != nil else { return }
        translationUtterance = nil
        isReadingTranslation = false
        translationSynthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finishTranslationPlayback(ObjectIdentifier(utterance))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finishTranslationPlayback(ObjectIdentifier(utterance))
    }

    private nonisolated func finishTranslationPlayback(_ id: ObjectIdentifier) {
        Task { @MainActor [weak self] in
            guard let self, let utterance = self.translationUtterance, ObjectIdentifier(utterance) == id else { return }
            self.translationUtterance = nil
            self.isReadingTranslation = false
        }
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
                             keyboardLaunch: InPlaceVoice.Launch? = nil) {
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
                    if request.smart {
                        phase = .processing(action: .dictate)
                    }
                    output = try await client.dictationText(transcript, style: request.style, smart: request.smart)
                    detail = request.smart ? "智能听写" : "语音转文字"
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
