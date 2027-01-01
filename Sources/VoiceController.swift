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
    @Published private(set) var shortcutError: String?
    @Published private(set) var activeAction: VoiceAction? {
        didSet { if activeAction != nil { historyPlayback.stop() } }
    }
    @Published private(set) var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published private(set) var accessibility = AXIsProcessTrusted()

    let settings = Preferences()
    let historyPlayback = HistoryTranslationPlayback()
    private let hotKeys = HotKeys()
    private let recording = Recording()
    private let corrections = CorrectionMonitor()
    private var registered: [VoiceAction: Shortcut] = [:]
    private var target: InputTarget?
    private var observer: InputObserver?
    private var activationObserver: NSObjectProtocol?
    private var focusMonitor: Task<Void, Never>?
    private var meterTask: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var generation = UUID()
    private var request: VoiceRequest?
    private var sessionAudio: Data?
    private var historyID: UUID?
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

    private enum Work {
        case recognize(Data)
        case translate(String)
        case rewrite(instruction: String)
        case ask(String)
    }

    private struct Retry {
        let request: VoiceRequest
        let work: Work
        let audio: Data?
        let historyID: UUID?
    }

    func boot() {
        Recording.removeAbandonedAudio()
        recording.onEnd = { [weak self] success in
            guard let self, self.recordingStarted != nil else { return }
            if success {
                self.finishRecording(trigger: "recorder_completed")
            } else {
                self.report(VoiceError.recording)
            }
        }
        hotKeys.onCommand = { [weak self] command in
            switch command {
            case .voice(let action): self?.toggle(action)
            case .cancel: self?.dismiss()
            }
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
        finishRecording(trigger: "panel_button")
    }

    func toggle(_ action: VoiceAction) {
        if let activeAction {
            if action == activeAction, recordingStarted != nil {
                target?.noteRecordingStoppedByShortcut()
                finishRecording(trigger: "shortcut")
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
            guard let self else { return }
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
                try self.recording.start()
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
        startInputTrace(retry.request.action, app: NSWorkspace.shared.frontmostApplication)
        clearRetry()
        request = retry.request
        sessionAudio = retry.audio
        historyID = retry.historyID
        activeAction = retry.request.action
        monitorFocus()
        process(retry.work, request: retry.request, manualRetry: true)
    }

    func retryHistory(_ entry: HistoryEntry) {
        guard activeAction == nil else { return }
        guard let request = entry.request, let file = settings.audio.location(for: entry) else {
            report(VoiceError.emptyAudio)
            return
        }
        do {
            let audio = try Data(contentsOf: file)
            dismiss()
            corrections.stop()
            startInputTrace(request.action, app: NSWorkspace.shared.frontmostApplication)
            try hotKeys.register(.cancel, shortcut: .escape)
            historyID = entry.id
            sessionAudio = audio
            activeAction = request.action
            process(.recognize(audio), request: request, manualRetry: true)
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
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.recordingStarted != nil else { return }
                self.audioLevel = self.recording.normalizedPower()
                try? await Task.sleep(for: .milliseconds(45))
            }
        }
    }

    private func stopMetering() {
        meterTask?.cancel()
        meterTask = nil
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

    private func finishRecording(trigger: String) {
        guard let request else { return }
        Diagnostics.record("input_recording_finished trigger=\(trigger)", trace: inputTrace)
        if case .protected = InputTarget.capture() {
            showProtectedInput()
            return
        }
        recordingStarted = nil
        stopMetering()
        do {
            let audio = try recording.finish()
            sessionAudio = audio
            process(.recognize(audio), request: request)
        } catch {
            report(error)
        }
    }

    private func process(_ work: Work, request: VoiceRequest, manualRetry: Bool = false) {
        let token = generation
        let started = ContinuousClock.now
        let title: String
        switch work {
        case .recognize: title = "正在识别"
        case .translate: title = "正在翻译"
        case .rewrite: title = "正在处理选区"
        case .ask: title = "正在生成回答"
        }
        presentation = .busy(title, "按 Esc 取消")
        operation = Task { [weak self] in
            guard let self else { return }
            var next = work
            var transcript: String?
            do {
                let client = try self.client()
                if case .recognize(let audio) = next {
                    let text = try await client.transcribe(audio, terms: self.settings.dictionary.all,
                                                           languageHint: request.languageHint)
                    guard self.generation == token else { return }
                    transcript = text
                    switch request.action {
                    case .dictate:
                        if Bailian.shouldPolish(text, smart: request.smart, manualRetry: manualRetry) {
                            self.presentation = .busy("正在整理", "按 Esc 取消")
                            let polished = try await client.dictationText(text, style: request.style, smart: true, terms: self.settings.dictionary.all, manualRetry: manualRetry)
                            guard self.generation == token else { return }
                            await self.deliver(polished, request: request, started: started)
                        } else {
                            await self.deliver(text, request: request, started: started)
                        }
                        return
                    case .translate:
                        next = .translate(text)
                    case .rewrite:
                        next = .rewrite(instruction: text)
                    case .ask:
                        if let url = VoiceSearch.url(for: text) {
                            await self.deliver(text, request: request, started: started, searchURL: url)
                            return
                        }
                        next = .ask(text)
                    }
                }

                let text: String
                switch next {
                case .translate(let source):
                    self.presentation = .busy("正在翻译", "按 Esc 取消")
                    text = try await client.translate(source, to: request.language, style: request.style, terms: self.settings.dictionary.all)
                case .rewrite(let instruction):
                    guard let selection = request.selection else { return }
                    self.presentation = .busy("正在处理选区", "按 Esc 取消")
                    text = try await client.rewrite(selection, instruction: instruction,
                                                    style: request.style, readOnly: request.readOnly,
                                                    terms: self.settings.dictionary.all)
                case .ask(let question):
                    self.presentation = .busy("正在生成回答", "按 Esc 取消")
                    text = try await client.ask(question, style: request.style)
                case .recognize:
                    return
                }
                guard self.generation == token else { return }
                await self.deliver(text, request: request, started: started)
            } catch {
                guard self.generation == token else { return }
                if request.action == .dictate, let transcript {
                    await self.deliver(transcript, request: request, started: started, note: "智能整理失败，已保留原始转写。")
                    return
                }
                let pending = Retry(request: request, work: next, audio: self.sessionAudio, historyID: self.historyID)
                self.resetSession()
                self.sound("Basso")
                var result = Result(title: "处理失败", detail: error.localizedDescription)
                switch next {
                case .recognize:
                    if let failure = error as? VoiceError {
                        switch failure {
                        case .emptyResponse, .oversizedAudio:
                            self.presentResult(result, reason: "speech_recognition_failed")
                            return
                        default: break
                        }
                    }
                    result.retryTitle = "重试识别"
                case .translate(let source):
                    result.title = "翻译失败 · 原始转写"
                    result.text = source
                    result.retryTitle = "重试翻译"
                case .rewrite(let instruction):
                    result.title = "改写失败 · 口述指令"
                    result.text = instruction
                    result.retryTitle = "重试选区处理"
                case .ask(let question):
                    result.title = "回答失败 · 原始问题"
                    result.text = question
                    result.retryTitle = "重试回答"
                }
                self.retry = pending
                self.retryExpiry = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(600))
                    guard !Task.isCancelled, let self, case .result(var current) = self.presentation else { return }
                    self.clearRetry()
                    current.retryTitle = nil
                    current.detail = "重试已过期，可重新录音。"
                    current.diagnosticReason = "retry_expired"
                    self.presentation = .result(current)
                }
                self.presentResult(result, reason: "processing_failed")
            }
        }
    }

    private func deliver(_ text: String, request: VoiceRequest, started: ContinuousClock.Instant,
                         note: String? = nil, searchURL: URL? = nil) async {
        let duration = started.duration(to: .now).components
        let seconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        let elapsed = String(format: "用时 %.1f 秒", seconds)
        let update = historyID
        let retained = settings.record(text, request: request, audio: sessionAudio, updating: update)
        let audioWarning = settings.historyEnabled && settings.keepAudio && update == nil &&
            sessionAudio != nil && !retained ? "音频未能保存。" : nil
        let detail = [note, audioWarning, elapsed].compactMap { $0 }.joined(separator: " · ")
        sound("Pop")

        if request.action == .rewrite, target?.isEditable == true {
            generation = UUID()
            operation = nil
            self.request = nil
            sessionAudio = nil
            activeAction = nil
            presentResult(Result(title: "改写预览", detail: detail, text: text, canReplace: true), reason: "rewrite_preview")
            return
        }

        let canInsert = update == nil && (request.action == .dictate || request.action == .translate)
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
        else if update != nil, retained { (status, reason) = ("已更新历史结果", "history_updated") }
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
        dismiss()
        Diagnostics.record("protected_input_blocked", trace: trace)
        sound("Basso")
        presentResult(Result(title: "当前输入受保护", detail: "请在普通输入框使用语音输入。"),
                      reason: "protected_input", trace: trace)
    }

    private func resetSession() {
        generation = UUID()
        operation?.cancel()
        operation = nil
        recordingStarted = nil
        stopMetering()
        recording.discard()
        invalidateTarget()
        focusMonitor?.cancel()
        focusMonitor = nil
        request = nil
        sessionAudio = nil
        historyID = nil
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
