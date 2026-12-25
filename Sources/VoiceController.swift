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
    }

    enum Presentation {
        case idle
        case busy(String, String, started: Date? = nil)
        case result(Result)
    }

    @Published private(set) var presentation: Presentation = .idle
    @Published private(set) var shortcutError: String?
    @Published private(set) var activeAction: VoiceAction?
    @Published private(set) var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published private(set) var accessibility = AXIsProcessTrusted()

    let settings = Preferences()
    private let hotKeys = HotKeys()
    private let recording = Recording()
    private let corrections = CorrectionMonitor()
    private var registered: [VoiceAction: Shortcut] = [:]
    private var target: InputTarget?
    private var observer: InputObserver?
    private var activationObserver: NSObjectProtocol?
    private var focusMonitor: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var generation = UUID()
    private var request: VoiceRequest?
    private var sessionAudio: Data?
    private var historyID: UUID?

    var recordingLanguage: TranslationLanguage? {
        guard recordingStarted != nil, request?.action == .translate else { return nil }
        return request?.language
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
                self.finishRecording()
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
                if let target = self.target, target.pid != pid { self.invalidateTarget() }
            }
        }
    }

    func shutdown() {
        dismiss()
        corrections.stop()
        hotKeys.stop()
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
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

    func toggle(_ action: VoiceAction) {
        if let activeAction {
            if action == activeAction, recordingStarted != nil { finishRecording() }
            return
        }

        dismiss()
        corrections.stop()
        refreshPermissions()
        guard accessibility else {
            report(VoiceError.setup, needsSetup: true, title: "需要辅助功能权限", detail: "授权后才能检查当前输入位置。")
            return
        }

        let frontmost = NSWorkspace.shared.frontmostApplication
        let captured: InputTarget?
        switch InputTarget.capture(includeReadOnly: action == .rewrite) {
        case .protected:
            showProtectedInput()
            return
        case .unknown:
            if action == .rewrite {
                presentation = .result(Result(title: "无法确认当前输入位置", detail: "请点击输入框或选中文字后再试。"))
                return
            }
            captured = nil
        case .safe(let input):
            captured = input
        }
        let selection = action == .rewrite ? captured?.selection : nil
        if action == .rewrite, selection?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            presentation = .result(Result(title: "请先选中文字", detail: "在网页、文档或输入框选中文字，再按选区改写快捷键。"))
            return
        }

        do {
            guard Bailian.endpoint(for: settings.workspace) != nil else { throw VoiceError.setup }
            _ = try client()
        } catch {
            report(error, needsSetup: true)
            return
        }
        do {
            try hotKeys.register(.cancel, shortcut: .escape)
        } catch {
            report(error)
            return
        }

        if let appID = frontmost?.bundleIdentifier {
            settings.noteApp(Preferences.AppIdentity(id: appID, name: frontmost?.localizedName ?? appID))
        }
        request = VoiceRequest(action: action, smart: settings.smartDictation, language: settings.language,
                               languageHint: settings.sourceLanguage,
                               style: settings.textStyle(for: frontmost?.bundleIdentifier), selection: selection,
                               readOnly: captured?.isEditable == false)
        activeAction = action
        if let captured, captured.isEditable, action != .ask {
            target = captured
            observer = captured.observeChanges { [weak self] in
                guard let self, let target = self.target else { return }
                if case .safe(let current?) = InputTarget.capture(), target.matches(current) { return }
                self.invalidateTarget()
            }
        } else if action == .dictate || action == .translate {
            Diagnostics.record("input_target_unavailable")
        }
        monitorFocus()
        let token = generation
        presentation = .busy("正在准备" + action.title, "按 Esc 取消")
        operation = Task { [weak self] in
            guard let self else { return }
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
    }

    func retryResult() {
        guard let retry else { return }
        do {
            try hotKeys.register(.cancel, shortcut: .escape)
        } catch {
            if case .result(var result) = presentation {
                result.detail = error.localizedDescription
                presentation = .result(result)
            }
            return
        }
        clearRetry()
        request = retry.request
        sessionAudio = retry.audio
        historyID = retry.historyID
        activeAction = retry.request.action
        monitorFocus()
        process(retry.work, request: retry.request)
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
            try hotKeys.register(.cancel, shortcut: .escape)
            historyID = entry.id
            sessionAudio = audio
            activeAction = request.action
            process(.recognize(audio), request: request)
        } catch {
            report(error)
        }
    }

    func confirmReplacement() {
        guard case .result(var result) = presentation, result.canReplace,
              let text = result.text else { return }
        let replaced = target?.replace(with: text) == true
        resetSession()
        result.title = replaced ? "已替换选区" : "改写结果"
        result.detail = replaced ? "已将改写写入原输入框。" : "原选区已变化或无法写入，可复制结果。"
        result.canReplace = false
        presentation = .result(result)
    }

    private func monitorFocus() {
        focusMonitor = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self else { return }
                if case .result = self.presentation, self.target == nil { return }
                let focus = InputTarget.capture()
                if case .protected = focus {
                    if self.activeAction != nil { self.showProtectedInput() } else { self.invalidateTarget() }
                    return
                }
                if !AXIsProcessTrusted(), self.activeAction != nil {
                    self.report(VoiceError.setup, needsSetup: true, title: "辅助功能权限已撤销",
                                detail: "请重新授权后再使用。")
                    return
                }
                if let target = self.target {
                    if case .safe(let current?) = focus, target.matches(current) { continue }
                    self.invalidateTarget()
                }
            }
        }
    }

    private func invalidateTarget() {
        if target != nil { Diagnostics.record("input_target_changed") }
        target = nil
        observer?.stop()
        observer = nil
        if case .result(var result) = presentation, result.canReplace {
            result.canReplace = false
            result.detail = "原选区已变化，可复制结果。"
            presentation = .result(result)
            hotKeys.unregister(.cancel)
        }
    }

    private func finishRecording() {
        guard let request else { return }
        if case .protected = InputTarget.capture() {
            showProtectedInput()
            return
        }
        recordingStarted = nil
        do {
            let audio = try recording.finish()
            sessionAudio = audio
            process(.recognize(audio), request: request)
        } catch {
            report(error)
        }
    }

    private func process(_ work: Work, request: VoiceRequest) {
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
                        if request.smart {
                            self.presentation = .busy("正在整理", "按 Esc 取消")
                            let polished = try await client.polish(text, style: request.style)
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
                    text = try await client.translate(source, to: request.language, style: request.style)
                case .rewrite(let instruction):
                    guard let selection = request.selection else { return }
                    self.presentation = .busy("正在处理选区", "按 Esc 取消")
                    text = try await client.rewrite(selection, instruction: instruction,
                                                    style: request.style, readOnly: request.readOnly)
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
                            self.presentation = .result(result)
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
                    self.presentation = .result(current)
                }
                self.presentation = .result(result)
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
            presentation = .result(Result(title: "改写预览", detail: detail, text: text, canReplace: true))
            return
        }

        let canInsert = update == nil && (request.action == .dictate || request.action == .translate)
        let token = generation
        var inserted = false
        if canInsert, let target {
            inserted = await target.insert(text)
            guard generation == token else { return }
            if !inserted { Diagnostics.record("input_write_failed") }
            if inserted, request.action == .dictate, settings.learnTerms {
                corrections.begin(target: target, inserted: text) { [weak self] word in self?.settings.learnTerm(word) }
            }
        }
        resetSession()
        let status: String
        if searchURL != nil { status = "语音搜索" }
        else if update != nil, retained { status = "已更新历史结果" }
        else if inserted { status = "已填入原输入框" }
        else if request.readOnly { status = "选区结果" }
        else if request.action == .ask { status = "回答" }
        else { status = "可复制结果" }
        presentation = .result(Result(title: status, detail: detail,
                                      text: inserted && note == nil && audioWarning == nil ? nil : text,
                                      searchURL: searchURL))
    }

    private func sound(_ name: String) {
        if settings.soundEnabled { NSSound(named: NSSound.Name(name))?.play() }
    }

    private func report(_ error: Error, needsSetup: Bool = false, title: String = "声落", detail: String? = nil) {
        resetSession()
        if needsSetup { Diagnostics.record("permission_or_setup_required") }
        sound("Basso")
        presentation = .result(Result(title: title, detail: detail ?? error.localizedDescription, needsSetup: needsSetup))
    }

    private func showProtectedInput() {
        dismiss()
        Diagnostics.record("protected_input_blocked")
        sound("Basso")
        presentation = .result(Result(title: "当前输入受保护", detail: "请在普通输入框使用语音输入。"))
    }

    private func resetSession() {
        generation = UUID()
        operation?.cancel()
        operation = nil
        recordingStarted = nil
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
