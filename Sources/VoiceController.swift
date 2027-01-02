import AppKit
@preconcurrency import ApplicationServices
import AVFoundation

@MainActor
final class VoiceController: ObservableObject {
    struct Result {
        var title: String
        var detail: String
        var text: String? = nil
        var retryTitle: String? = nil
        var canReplace = false
        var needsSetup = false
        var searchURL: URL? = nil
        var diagnosticReason = "unspecified"
        var diagnosticTrace: Diagnostics.InputTrace?
    }

    enum Presentation {
        case idle
        case busy(String, String, started: Date? = nil)
        case result(Result)
        case menuResult(Result)

        var currentResult: Result? {
            switch self {
            case .result(let result), .menuResult(let result): result
            case .idle, .busy: nil
            }
        }

        var automaticPanelState: Presentation {
            if case .menuResult = self { return .idle }
            return self
        }
    }

    @Published private(set) var presentation: Presentation = .idle {
        didSet {
            if case .result = presentation {
                if case .result = oldValue {
                    // Preserve resultAppPID across in-place result updates.
                } else {
                    resultAppPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
                }
            } else {
                resultAppPID = nil
            }
        }
    }
    @Published private(set) var audioLevel: Double = 0
    @Published private(set) var silenceCountdown: Int?
    @Published private(set) var shortcutError: String?
    @Published private(set) var activeAction: VoiceAction? {
        didSet { if activeAction != nil { historyPlayback.stop() } }
    }
    @Published private(set) var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published private(set) var accessibility = AXIsProcessTrusted()

    let settings: Preferences
    let historyPlayback = HistoryTranslationPlayback()
    private let hotKeys = HotKeys()
    private var recordingGesture = RecordingShortcutGesture()
    private let recording = Recording()
    private let corrections = CorrectionMonitor()
    private var registered: [VoiceAction: Shortcut] = [:]
    private var target: InputTarget?
    private var observer: InputObserver?
    private var activationObserver: NSObjectProtocol?
    private var focusMonitor: Task<Void, Never>?
    private var meterTask: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var activeTiming: VoiceTiming?
    private var generation = UUID()
    private var request: VoiceRequest?
    private var resultAppPID: pid_t?
    private(set) var inputTrace: Diagnostics.InputTrace?
    private var targetLossReason: String?

    var recordingLanguage: TranslationLanguage? {
        guard recordingStarted != nil, request?.action == .translate else { return nil }
        return request?.language
    }

    var translateBannerLanguage: TranslationLanguage? {
        guard request?.action == .translate else { return nil }
        return request?.language
    }

    var isActivelyRecording: Bool {
        recordingStarted != nil
    }

    func displayTitle(for language: TranslationLanguage) -> String {
        settings.textStyle(for: nil).target(language)
    }
    private var retry: Retry?
    private var retryExpiry: Task<Void, Never>?
    private var recordingStarted: Date?

    private struct Retry {
        let entry: HistoryEntry
        let fromHistory: Bool
        let stopReason: RecordingStopReason?
    }

    init(settings: Preferences = Preferences()) {
        self.settings = settings
    }

    func boot() {
        Recording.removeAbandonedAudio()
        recording.onEnd = { [weak self] success in
            guard let self, self.recordingStarted != nil else { return }
            if success {
                self.finishRecording(reason: .durationLimit)
            } else {
                self.preservePendingRecording()
                self.report(VoiceError.recording)
            }
        }
        hotKeys.onPress = { [weak self] command, timestamp in
            switch command {
            case .voice(let action): self?.toggle(action, shortcutTimestamp: timestamp)
            case .cancel: self?.dismiss()
            }
        }
        hotKeys.onRelease = { [weak self] command, timestamp in
            guard case .voice(let action) = command else { return }
            self?.releaseShortcut(action, at: timestamp)
        }
        do { try hotKeys.start() } catch { shortcutError = error.localizedDescription }
        for action in VoiceAction.allCases {
            guard let shortcut = settings.shortcuts[action] else { continue }
            do {
                try hotKeys.register(.voice(action), shortcut: shortcut)
                registered[action] = shortcut
            } catch {
                shortcutError = error.localizedDescription
            }
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier
            let identity = app.flatMap { running in
                running.bundleIdentifier.map { Preferences.AppIdentity(id: $0, name: running.localizedName ?? $0) }
            }
            MainActor.assumeIsolated {
                guard let self else { return }
                self.corrections.stop()
                if let identity { self.settings.noteApp(identity) }
                if let target = self.target, target.pid != pid {
                    self.invalidateTarget(reason: "frontmost_application_changed")
                }
                if case .result = self.presentation,
                   let pid,
                   pid != ProcessInfo.processInfo.processIdentifier,
                   let originPID = self.resultAppPID,
                   pid != originPID {
                    self.dismiss()
                }
            }
        }
    }

    func shutdown() {
        activeTiming?.log(textAt: nil)
        dismiss()
        corrections.stop()
        hotKeys.stop()
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
    }

    func setShortcut(_ shortcut: Shortcut, for action: VoiceAction) throws {
        if registered[action]?.matches(shortcut) == true { return }
        guard !settings.shortcuts.contains(where: { $0.key != action && $0.value.matches(shortcut) }) else {
            throw ShortcutConflict()
        }
        try hotKeys.register(.voice(action), shortcut: shortcut)
        recordingGesture.reset(for: action)
        registered[action] = shortcut
        settings.setShortcut(shortcut, for: action)
        if registered.count == VoiceAction.allCases.count { shortcutError = nil }
    }

    func refreshPermissions() {
        microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        accessibility = AXIsProcessTrusted()
    }

    func askForAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        accessibility = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func askForMicrophone() async {
        refreshPermissions()
        if microphone == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        refreshPermissions()
    }

    func client() throws -> Bailian {
        try Bailian(workspace: settings.workspace, apiKey: Credential.read() ?? "")
    }

    func finishActiveRecording() {
        guard activeAction != nil, recordingStarted != nil else { return }
        finishRecording(reason: .panelButton)
    }

    private func releaseShortcut(_ action: VoiceAction, at timestamp: TimeInterval) {
        switch recordingGesture.release(action, at: timestamp, enabled: settings.holdToTalk,
                                        isRecording: recordingStarted != nil) {
        case .stopRecording:
            // Releasing a hold adds no key-down event to the WeChat window guard.
            finishRecording(reason: .shortcut)
        case .cancelStartup:
            dismissSession()
        case .continueRecording, nil:
            break
        }
    }

    func toggle(_ action: VoiceAction, shortcutTimestamp: TimeInterval? = nil) {
        if let activeAction {
            if action == activeAction, recordingStarted != nil {
                target?.noteRecordingStoppedByShortcut()
                finishRecording(reason: .shortcut)
            } else if shortcutTimestamp != nil, settings.holdToTalk, action == recordingGesture.action {
                dismissSession()
            }
            return
        }

        dismiss()
        corrections.stop()
        let frontmost = NSWorkspace.shared.frontmostApplication
        startInputTrace(action, app: frontmost)
        refreshPermissions()
        guard accessibility else {
            let app = InputTarget.diagnosticApplication(frontmost)
            Diagnostics.record("input_capture_failed \(app) check=AXIsProcessTrusted", trace: inputTrace)
            report(VoiceError.setup, needsSetup: true, title: "需要辅助功能权限", detail: "授权后才能检查当前输入位置。")
            return
        }

        do {
            guard Bailian.endpoint(for: settings.workspace) != nil else { throw VoiceError.setup }
            _ = try client()
        } catch {
            report(error, needsSetup: true)
            return
        }

        let initialCapture = InputTarget.capture(includeReadOnly: action == .rewrite, logFailures: action != .ask,
                                                 trace: inputTrace)
        let captured: InputTarget?
        switch initialCapture {
        case .protected:
            showProtectedInput()
            return
        case .unknown:
            captured = (action == .dictate || action == .translate) ? InputTarget.captureWeChatWindow(frontmost) : nil
        case .safe(let input):
            captured = input
        }

        let initialSelection = action == .rewrite ? captured?.selection : nil
        let needsCopyFallback = action == .rewrite &&
            initialSelection?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false

        do {
            try hotKeys.register(.cancel, shortcut: .escape)
        } catch {
            report(error)
            return
        }

        if let appID = frontmost?.bundleIdentifier {
            settings.noteApp(Preferences.AppIdentity(id: appID, name: frontmost?.localizedName ?? appID))
        }

        activeAction = action
        if let shortcutTimestamp {
            recordingGesture.startedBy(action, at: shortcutTimestamp, enabled: settings.holdToTalk)
        }
        let appStyle = settings.textStyle(for: frontmost?.bundleIdentifier)
        if !needsCopyFallback {
            request = VoiceRequest(
                action: action,
                smart: settings.smartDictation,
                language: settings.language,
                languageHint: settings.sourceLanguage,
                style: appStyle,
                selection: initialSelection,
                readOnly: captured?.isEditable == false
            )
        }
        let token = generation
        presentation = .busy("正在准备" + action.title, "按 Esc 取消")
        operation = Task { [weak self] in
            guard let self, self.generation == token else { return }
            var resolvedTarget = captured
            if needsCopyFallback {
                resolvedTarget = await InputTarget.captureSelectionByCopy()
                guard self.generation == token else { return }
            }
            if (action == .dictate || action == .translate), resolvedTarget?.isEditable != true {
                // Apps such as WeChat do not expose their input box; fall back to pasting at the caret.
                resolvedTarget = InputTarget.pasteFallback()
            }
            let selection = action == .rewrite ? resolvedTarget?.selection : nil
            if action == .rewrite, selection?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                self.resetSession()
                self.presentResult(Result(title: "请先选中文字", detail: "在网页、文档或输入框选中文字，再按选区改写快捷键。"),
                                   reason: "rewrite_selection_missing")
                return
            }

            self.request = VoiceRequest(
                action: action,
                smart: self.settings.smartDictation,
                language: self.request?.language ?? self.settings.language,
                languageHint: self.settings.sourceLanguage,
                style: appStyle,
                selection: selection,
                readOnly: resolvedTarget?.isEditable == false
            )
            if let resolvedTarget, resolvedTarget.isEditable, action != .ask {
                self.target = resolvedTarget
                self.observer = resolvedTarget.observeChanges { [weak self] in
                    guard let self, let target = self.target else { return }
                    self.validateTarget(target, against: InputTarget.capture(logFailures: true, trace: self.inputTrace))
                }
            } else if action == .dictate || action == .translate {
                Diagnostics.record("input_target_unavailable", trace: self.inputTrace)
            }
            self.monitorFocus()

            await self.askForMicrophone()
            guard self.generation == token else { return }
            self.operation = nil
            guard self.microphone == .authorized else {
                self.report(VoiceError.microphone, needsSetup: true)
                return
            }
            if case .protected = InputTarget.capture() {
                self.showProtectedInput()
                return
            }
            do {
                self.sound("Tink")
                let recognition = action == .dictate
                    ? try? self.client().startRealtime(terms: self.settings.dictionary.all,
                                                       languageHint: self.request?.languageHint)
                    : nil
                try self.recording.start(recognition: recognition)
                let now = Date.now
                self.recordingStarted = now
                self.startMetering()
                self.updateRecordingPresentation()
            } catch {
                self.report(error)
            }
        }
    }

    func selectRecordingLanguage(_ language: TranslationLanguage) {
        guard recordingLanguage != nil, settings.targetLanguages.contains(language) else { return }
        settings.selectTarget(language)
        request?.language = language
        updateRecordingPresentation()
    }

    private func updateRecordingPresentation() {
        guard let request, let recordingStarted else { return }
        presentation = .busy("正在录音 · " + request.action.title,
                             "再按 \(settings.shortcuts[request.action]?.label ?? "快捷键") 结束 · Esc 取消",
                             started: recordingStarted)
    }

    func dismiss() {
        preservePendingRecording()
        dismissSession()
    }

    private func dismissSession() {
        resetSession()
        clearRetry()
        presentation = .idle
        inputTrace = nil
        targetLossReason = nil
    }

    func retryResult() {
        guard let retry else { return }
        do {
            try hotKeys.register(.cancel, shortcut: .escape)
        } catch {
            if case .result(var result) = presentation {
                result.detail = error.localizedDescription
                result.diagnosticReason = "retry_shortcut_registration_failed"
                presentation = .result(result)
            }
            return
        }
        startInputTrace(retry.entry.action, app: NSWorkspace.shared.frontmostApplication)
        clearRetry()
        request = retry.entry.request
        activeAction = retry.entry.action
        monitorFocus()
        process(retry.entry, fromHistory: retry.fromHistory, manualRetry: true, stopReason: retry.stopReason)
    }

    func retryHistory(_ entry: HistoryEntry) {
        guard activeAction == nil else { return }
        guard entry.request != nil, settings.audio.location(for: entry) != nil else {
            report(VoiceError.emptyAudio)
            return
        }
        do {
            dismiss()
            corrections.stop()
            startInputTrace(entry.action, app: NSWorkspace.shared.frontmostApplication)
            try hotKeys.register(.cancel, shortcut: .escape)
            activeAction = entry.action
            process(entry, fromHistory: true, manualRetry: true)
        } catch {
            report(error)
        }
    }

    func confirmReplacement() {
        guard case .result(var result) = presentation, result.canReplace,
              let text = result.text else { return }
        let pendingTarget = target
        result.canReplace = false
        result.diagnosticReason = "rewrite_replacement_started"
        presentation = .result(result)
        let trace = result.diagnosticTrace
        Task { [weak self] in
            let replaced = await pendingTarget?.insert(text, trace: trace) == .inserted
            guard let self else { return }
            self.resetSession()
            result.title = replaced ? "已替换选区" : "改写结果"
            result.detail = replaced ? "已将改写写入原输入框。" : "原选区已变化或无法写入，可复制结果。"
            result.canReplace = false
            result.diagnosticReason = replaced ? "rewrite_replacement_succeeded" : "rewrite_replacement_failed"
            self.presentation = .result(result)
        }
    }

    private func startMetering() {
        meterTask?.cancel()
        let token = generation
        let seconds = settings.silenceTimeoutSeconds
        let started = ContinuousClock.now
        let durationLimit = recording.durationLimit
        meterTask = Task { [weak self] in
            var timer = RecordingSilenceTimer(seconds: seconds, started: started,
                                              hardLimit: .seconds(durationLimit))
            while !Task.isCancelled {
                guard let self, self.generation == token, self.recordingStarted != nil,
                      let decibels = self.recording.averagePower() else { return }
                let clamped = min(max((decibels + 46.0) / 38.0, 0.0), 1.0)
                self.audioLevel = pow(clamped, 1.15)
                switch timer.sample(decibels: decibels, at: .now) {
                case .recording(let countdown):
                    if self.silenceCountdown != countdown { self.silenceCountdown = countdown }
                case .finished(let reason):
                    self.finishRecording(reason: reason)
                    return
                }
                try? await Task.sleep(for: .milliseconds(45))
            }
        }
    }

    private func stopMetering() {
        meterTask?.cancel()
        meterTask = nil
        silenceCountdown = nil
        audioLevel = 0
    }

    private func monitorFocus() {
        focusMonitor = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self else { return }
                if case .result = self.presentation, self.target == nil { return }
                let focus = InputTarget.capture(logFailures: self.target?.isClipboardFallback == false,
                                                trace: self.inputTrace)
                if case .protected = focus {
                    self.invalidateTarget(reason: "protected_focus")
                    if self.activeAction != nil { self.showProtectedInput() }
                    return
                }
                if !AXIsProcessTrusted(), self.activeAction != nil {
                    self.report(VoiceError.setup, needsSetup: true, title: "辅助功能权限已撤销",
                                detail: "请重新授权后再使用。")
                    return
                }
                if let target = self.target {
                    if target.isClipboardFallback {
                        // Quartz's count may update before Carbon delivers the stop shortcut.
                        // Decide keyboard eligibility after recording, using the confirmed trigger.
                        if let reason = target.frontmostWindowFailure(checkKeyboard: self.recordingStarted == nil) {
                            self.invalidateTarget(reason: reason)
                        }
                    } else {
                        self.validateTarget(target, against: focus)
                    }
                }
            }
        }
    }

    private func validateTarget(_ target: InputTarget, against focus: InputTarget.Focus) {
        if case .safe(let current?) = focus {
            guard let reason = target.mismatch(with: current) else { return }
            invalidateTarget(reason: reason)
        } else {
            invalidateTarget(reason: "focused_editor_unavailable")
        }
    }

    private func invalidateTarget(reason: String? = nil) {
        if let target, let reason {
            targetLossReason = reason
            Diagnostics.record("input_target_changed \(target.diagnosticApplication) reason=\(reason)", trace: inputTrace)
        }
        target = nil
        observer?.stop()
        observer = nil
        if case .result(var result) = presentation, result.canReplace {
            result.canReplace = false
            result.detail = "原选区已变化，可复制结果。"
            result.diagnosticReason = "rewrite_target_changed"
            presentation = .result(result)
            hotKeys.unregister(.cancel)
        }
    }

    private func preservePendingRecording() {
        guard recordingStarted != nil, let request else { return }
        if case .protected = InputTarget.capture() { return }
        let timing = VoiceTiming(action: request.action, session: inputTrace?.id ?? UUID().uuidString)
        defer { timing.log(textAt: nil) }
        do {
            _ = try recording.finish { try settings.recordings.begin($0, request: request) }
            settings.reloadRecordings()
        } catch {
            Diagnostics.record("history pending_recording_unavailable")
        }
    }

    private func finishRecording(reason: RecordingStopReason) {
        guard recordingStarted != nil, let request else { return }
        recordingGesture.reset()
        recordingStarted = nil
        stopMetering()
        Diagnostics.record("input_recording_finished trigger=\(reason.rawValue)", trace: inputTrace)
        if case .protected = InputTarget.capture() {
            showProtectedInput()
            return
        }
        let timing = VoiceTiming(action: request.action, session: inputTrace?.id ?? UUID().uuidString)
        do {
            let entry = try recording.finish { try settings.recordings.begin($0, request: request) }
            settings.reloadRecordings()
            process(entry, timing: timing, stopReason: reason, recognition: recording.takeRecognition())
        } catch {
            timing.log(textAt: nil)
            report(error)
        }
    }

    private func process(_ entry: HistoryEntry, fromHistory: Bool = false, manualRetry: Bool = false,
                         timing: VoiceTiming? = nil, stopReason: RecordingStopReason? = nil,
                         recognition: RealtimeRecognition? = nil) {
        guard let request = entry.request else { return }
        let token = generation
        let started = ContinuousClock.now
        activeTiming = timing
        presentation = .busy(entry.originalTranscript == nil ? "正在识别" : "正在处理原始转写", "按 Esc 取消")
        operation = Task { [weak self] in
            var textAt: ContinuousClock.Instant?
            defer {
                recognition?.cancel()
                timing?.log(textAt: textAt)
            }
            guard let self else { return }
            var transcript = entry.originalTranscript
            do {
                try Task.checkCancellation()
                let client = try self.client()
                let terms = self.settings.dictionary.all
                if transcript == nil {
                    guard let file = self.settings.audio.location(for: entry) else { throw VoiceError.emptyAudio }
                    transcript = try await VoiceProcessing.recognize(
                        client: client, request: request, terms: terms, timing: timing,
                        finalized: recognition.map { session in { try await session.finish() } },
                        loadAudio: { try Data(contentsOf: file, options: .mappedIfSafe) },
                        persist: { original in
                            guard entry.recordingState != nil else { return original }
                            let saved = try self.settings.recordings.saveOriginal(original, for: entry.id)
                            self.settings.reloadRecordings()
                            return saved
                        },
                        checkActive: { guard self.generation == token else { throw CancellationError() } }
                    )
                }
                guard let transcript else { throw VoiceError.emptyResponse }
                let output = try await VoiceProcessing.process(
                    transcript, request: request, client: client, terms: terms, manualRetry: manualRetry, timing: timing
                ) {
                    let titles: [VoiceAction: String] = [
                        .dictate: "正在整理", .translate: "正在翻译", .rewrite: "正在处理选区", .ask: "正在生成回答"
                    ]
                    self.presentation = .busy(titles[request.action] ?? "正在处理", "按 Esc 取消")
                }
                guard self.generation == token, !Task.isCancelled else { return }
                if !output.polishFailed {
                    if entry.recordingState != nil {
                        try self.settings.recordings.complete(entry.id, text: output.text,
                                                              retainHistory: self.settings.historyEnabled,
                                                              keepAudio: self.settings.keepAudio)
                        self.settings.pruneHistory()
                    } else {
                        self.settings.record(output.text, request: request, audio: nil, updating: entry.id)
                    }
                }
                textAt = .now
                timing?.log(textAt: textAt)
                await self.deliver(output, request: request, started: started, fromHistory: fromHistory,
                                   stopReason: stopReason)
            } catch {
                guard self.generation == token, !Task.isCancelled else { return }
                let saved = self.settings.recordings.read(entry.id) ?? entry
                self.resetSession()
                self.sound("Basso")
                self.presentFailure(error, entry: saved, transcript: transcript, fromHistory: fromHistory,
                                    stopReason: stopReason)
            }
        }
    }

    private func presentFailure(_ error: Error, entry: HistoryEntry, transcript: String?, fromHistory: Bool,
                                stopReason: RecordingStopReason?) {
        var result = Result(title: "处理失败", detail: error.localizedDescription)
        if let transcript {
            let titles: [VoiceAction: (String, String)] = [
                .dictate: ("处理失败 · 原始转写", "重试处理"),
                .translate: ("翻译失败 · 原始转写", "重试翻译"),
                .rewrite: ("改写失败 · 口述指令", "重试选区处理"),
                .ask: ("回答失败 · 原始问题", "重试回答")
            ]
            let (title, retryTitle) = titles[entry.action] ?? ("处理失败", "重试")
            result.title = title
            result.retryTitle = retryTitle
            result.text = transcript
        } else {
            switch error as? VoiceError {
            case .emptyResponse, .oversizedAudio:
                if case .oversizedAudio = error as? VoiceError, entry.audioFile != nil {
                    result.detail = "录音超出百炼整段识别大小限制。已保留 WAV，可在历史中查看。"
                }
                presentResult(result, reason: "speech_recognition_failed")
                return
            default:
                result.retryTitle = "重试识别"
            }
        }
        retry = Retry(entry: entry, fromHistory: fromHistory, stopReason: stopReason)
        retryExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(600))
            guard !Task.isCancelled, let self, case .result(var current) = self.presentation else { return }
            self.clearRetry()
            current.retryTitle = nil
            current.detail = "面板重试已过期，可在历史中重试。"
            current.diagnosticReason = "retry_expired"
            self.presentation = .result(current)
        }
        presentResult(result, reason: "processing_failed")
    }

    func deliver(_ output: VoiceProcessing.Output, request: VoiceRequest, started: ContinuousClock.Instant,
                 fromHistory: Bool, stopReason: RecordingStopReason?) async {
        let text = output.text
        let searchURL = output.searchURL
        let note = output.polishFailed ? "智能整理失败，已保留原始转写。" : nil
        let duration = started.duration(to: .now).components
        let seconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        let elapsed = String(format: "用时 %.1f 秒", seconds)
        let detail = [note, elapsed].compactMap { $0 }.joined(separator: " · ")
        sound("Pop")

        if stopReason?.permitsInputChanges == false {
            resetSession()
            presentResult(Result(title: "可复制结果", detail: "静默自动结束 · \(detail)", text: text, searchURL: searchURL),
                          reason: "silence_timeout")
            return
        }

        if request.action == .rewrite, target?.isEditable == true {
            generation = UUID()
            operation = nil
            self.request = nil
            activeAction = nil
            presentResult(Result(title: "改写预览", detail: detail, text: text, canReplace: true), reason: "rewrite_preview")
            return
        }

        let canInsert = output.canInsert(action: request.action, fromHistory: fromHistory) &&
            (request.action == .dictate || request.action == .translate)
        let token = generation
        var insertion = InputTarget.InsertionResult.failed
        var refillReason = targetLossReason ?? "target_unavailable"
        if canInsert, let target {
            insertion = await target.insert(text, trace: inputTrace)
            guard generation == token else { return }
            switch insertion {
            case .inserted: refillReason = "refill_succeeded"
            case .dispatched: refillReason = "paste_dispatched_unverified"
            case .failed:
                refillReason = "refill_failed"
                Diagnostics.record("input_write_failed \(target.diagnosticApplication)", trace: inputTrace)
            }
            if insertion == .inserted, request.action == .dictate, settings.learnTerms {
                corrections.begin(target: target, inserted: text) { [weak self] word in self?.settings.learnTerm(word) }
            }
        }
        resetSession()
        if insertion == .inserted {
            Diagnostics.record("input_refill_outcome panel=hide reason=\(refillReason)", trace: inputTrace)
            presentation = .idle
            return
        }
        if insertion == .dispatched {
            Diagnostics.record("input_refill_outcome panel=hide result=menu reason=\(refillReason)", trace: inputTrace)
            let result = Result(title: "可复制结果", detail: "粘贴已发出，无法读取微信输入框确认。 · \(detail)", text: text)
            presentResult(result, reason: refillReason, menuOnly: true)
            return
        }

        let status: String
        let reason: String
        if searchURL != nil { (status, reason) = ("语音搜索", "voice_search") }
        else if fromHistory, note == nil { (status, reason) = ("已更新历史结果", "history_updated") }
        else if request.readOnly { (status, reason) = ("选区结果", "read_only_selection") }
        else if request.action == .ask { (status, reason) = ("回答", "voice_answer") }
        else { (status, reason) = ("可复制结果", canInsert ? refillReason : "refill_not_requested") }
        if canInsert {
            Diagnostics.record("input_refill_outcome panel=show reason=\(reason)", trace: inputTrace)
        }
        presentResult(Result(title: status, detail: detail, text: text, searchURL: searchURL), reason: reason)
    }

    private func startInputTrace(_ action: VoiceAction, app: NSRunningApplication?) {
        let trace = Diagnostics.InputTrace(action: action.rawValue, application: InputTarget.diagnosticApplication(app, prefix: "origin_"))
        inputTrace = trace
        targetLossReason = nil
        Diagnostics.record("input_session_started", trace: trace)
    }

    private func presentResult(_ result: Result, reason: String, trace: Diagnostics.InputTrace? = nil,
                               menuOnly: Bool = false) {
        var result = result
        result.diagnosticReason = reason
        result.diagnosticTrace = trace ?? inputTrace
        presentation = menuOnly ? .menuResult(result) : .result(result)
    }

    private func sound(_ name: String) {
        if settings.soundEnabled { NSSound(named: NSSound.Name(name))?.play() }
    }

    private func report(_ error: Error, needsSetup: Bool = false, title: String = "声落", detail: String? = nil) {
        resetSession()
        if needsSetup { Diagnostics.record("permission_or_setup_required") }
        sound("Basso")
        presentResult(Result(title: title, detail: detail ?? error.localizedDescription, needsSetup: needsSetup),
                      reason: needsSetup ? "setup_required" : "voice_operation_failed")
    }

    private func showProtectedInput() {
        let trace = inputTrace
        dismissSession()
        Diagnostics.record("protected_input_blocked", trace: trace)
        sound("Basso")
        presentResult(Result(title: "当前输入受保护", detail: "请在普通输入框使用语音输入。"),
                      reason: "protected_input", trace: trace)
    }

    private func resetSession() {
        generation = UUID()
        recordingGesture.reset()
        operation?.cancel()
        operation = nil
        activeTiming = nil
        recordingStarted = nil
        stopMetering()
        recording.discard()
        invalidateTarget()
        focusMonitor?.cancel()
        focusMonitor = nil
        request = nil
        activeAction = nil
        hotKeys.unregister(.cancel)
    }

    private func clearRetry() {
        retry = nil
        retryExpiry?.cancel()
        retryExpiry = nil
    }

    private struct ShortcutConflict: LocalizedError {
        var errorDescription: String? { "这个快捷键已分配给声落的另一项功能。" }
    }
}
