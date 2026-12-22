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
    private var registered: [VoiceAction: Shortcut] = [:]
    private var target: InputTarget?
    private var observer: InputObserver?
    private var activationObserver: NSObjectProtocol?
    private var focusMonitor: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var generation = UUID()
    private var request: Request?
    private var retry: Retry?
    private var retryExpiry: Task<Void, Never>?
    private var recordingStarted: Date?

    private struct Request {
        let action: VoiceAction
        let smart: Bool
        let language: TranslationLanguage
        let terms: [String]
        let selection: String?
    }

    private enum Work {
        case recognize(Data)
        case translate(String)
        case rewrite(instruction: String)
    }

    private struct Retry {
        let request: Request
        let work: Work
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
            MainActor.assumeIsolated {
                guard let self, let target = self.target, target.pid != pid else { return }
                self.invalidateTarget()
            }
        }
    }

    func shutdown() {
        dismiss()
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
        refreshPermissions()
        guard accessibility else {
            presentation = .result(Result(title: "需要辅助功能权限", detail: "授权后才能检查当前输入位置。", needsSetup: true))
            return
        }

        let captured: InputTarget?
        switch InputTarget.capture() {
        case .protected:
            showProtectedInput()
            return
        case .unknown:
            presentation = .result(Result(title: "无法确认当前输入位置", detail: "请点击输入框后再试。"))
            return
        case .safe(let input):
            captured = input
        }
        let selection = action == .rewrite ? captured?.selection : nil
        if action == .rewrite, selection?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            presentation = .result(Result(title: "请先选中文字", detail: "在要改写的输入框选中文字，再按选区改写快捷键。"))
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

        request = Request(action: action, smart: settings.smartDictation, language: settings.language,
                          terms: settings.terms, selection: selection)
        activeAction = action
        target = captured
        observer = captured?.observeChanges { [weak self] in self?.invalidateTarget() }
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
                try self.recording.start()
                let now = Date.now
                self.recordingStarted = now
                self.presentation = .busy(
                    "正在录音 · " + action.title,
                    "再按 \(self.settings.shortcuts[action]?.label ?? "快捷键") 结束 · Esc 取消",
                    started: now
                )
            } catch {
                self.report(error)
            }
        }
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
        activeAction = retry.request.action
        monitorFocus()
        process(retry.work, request: retry.request)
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
            process(.recognize(try recording.finish()), request: request)
        } catch {
            report(error)
        }
    }

    private func process(_ work: Work, request: Request) {
        let token = generation
        let started = ContinuousClock.now
        let title: String
        switch work {
        case .recognize: title = "正在识别"
        case .translate: title = "正在翻译"
        case .rewrite: title = "正在改写"
        }
        presentation = .busy(title, "按 Esc 取消")
        operation = Task { [weak self] in
            guard let self else { return }
            var next = work
            var transcript: String?
            do {
                let client = try self.client()
                if case .recognize(let audio) = next {
                    let text = try await client.transcribe(audio, terms: request.terms)
                    guard self.generation == token else { return }
                    transcript = text
                    switch request.action {
                    case .dictate:
                        if request.smart {
                            self.presentation = .busy("正在整理", "按 Esc 取消")
                            let polished = try await client.polish(text)
                            guard self.generation == token else { return }
                            self.deliver(polished, for: request.action, started: started)
                        } else {
                            self.deliver(text, for: request.action, started: started)
                        }
                        return
                    case .translate:
                        next = .translate(text)
                    case .rewrite:
                        next = .rewrite(instruction: text)
                    }
                }

                let text: String
                switch next {
                case .translate(let source):
                    self.presentation = .busy("正在翻译", "按 Esc 取消")
                    text = try await client.translate(source, to: request.language)
                case .rewrite(let instruction):
                    guard let selection = request.selection else { return }
                    self.presentation = .busy("正在改写", "按 Esc 取消")
                    text = try await client.rewrite(selection, instruction: instruction)
                case .recognize:
                    return
                }
                guard self.generation == token else { return }
                self.deliver(text, for: request.action, started: started)
            } catch {
                guard self.generation == token else { return }
                if request.action == .dictate, let transcript {
                    self.deliver(transcript, for: .dictate, started: started, note: "智能整理失败，已保留原始转写。")
                    return
                }
                self.resetSession()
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
                    result.retryTitle = "重试改写"
                }
                self.retry = Retry(request: request, work: next)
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

    private func deliver(_ text: String, for action: VoiceAction, started: ContinuousClock.Instant, note: String? = nil) {
        let duration = started.duration(to: .now).components
        let seconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        let elapsed = String(format: "用时 %.1f 秒", seconds)
        settings.record(text, as: action)

        if action == .rewrite, target != nil {
            generation = UUID()
            operation = nil
            request = nil
            activeAction = nil
            presentation = .result(Result(title: "改写预览", detail: elapsed, text: text, canReplace: true))
            return
        }

        let inserted = action != .rewrite && target?.replace(with: text) == true
        resetSession()
        let status = inserted ? "已填入原输入框" : "可复制结果"
        let detail = [note, elapsed].compactMap { $0 }.joined(separator: " · ")
        presentation = .result(Result(title: status, detail: detail, text: inserted && note == nil ? nil : text))
    }

    private func report(_ error: Error, needsSetup: Bool = false, title: String = "声落", detail: String? = nil) {
        resetSession()
        presentation = .result(Result(title: title, detail: detail ?? error.localizedDescription, needsSetup: needsSetup))
    }

    private func showProtectedInput() {
        dismiss()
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
