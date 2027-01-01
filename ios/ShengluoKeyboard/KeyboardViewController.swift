import SwiftUI
import UIKit
import KeyboardHostBundleID

struct KeyboardPendingFill {
    let text: String
    let reason: String
}

@MainActor
final class KeyboardViewModel: ObservableObject {
    enum VoiceState { case idle, starting, recording, processing }

    @Published var hasFullAccess = false
    @Published var pendingFill: KeyboardPendingFill?
    @Published var targetLanguages: [TranslationLanguage] = [.english, .chinese]
    @Published var selectedLanguage: TranslationLanguage = .english
    @Published var lastInsertedLength = 0
    @Published var needsInputModeSwitchKey = false
    @Published var voiceState: VoiceState = .idle
    @Published var voiceNotice: String?
    @Published var keyboardPage: KeyboardPage = .voice
    @Published var isKeepAliveActive = false
    var micFrame = CGRect.null
    var acceptsMicDrag: Bool {
        hasFullAccess && (voiceState == .recording || voiceState == .idle)
    }

    func refresh(hasFullAccess: Bool, needsSwitchKey: Bool) {
        if self.hasFullAccess != hasFullAccess { self.hasFullAccess = hasFullAccess }
        if self.needsInputModeSwitchKey != needsSwitchKey { self.needsInputModeSwitchKey = needsSwitchKey }
        guard hasFullAccess else {
            if pendingFill != nil { pendingFill = nil }
            if isKeepAliveActive { isKeepAliveActive = false }
            return
        }
        let store = AppGroupStore.shared
        if let data = store.defaults.data(forKey: "targetLanguages"),
           let langs = try? JSONDecoder().decode([TranslationLanguage].self, from: data),
           !langs.isEmpty, targetLanguages != langs {
            targetLanguages = langs
        }
        if let raw = store.defaults.string(forKey: "language"),
           let lang = TranslationLanguage(rawValue: raw),
           targetLanguages.contains(lang) {
            if selectedLanguage != lang { selectedLanguage = lang }
        } else if let first = targetLanguages.first, !targetLanguages.contains(selectedLanguage) {
            selectedLanguage = first
        }
        let alive = store.inPlaceSession()?.isAlive() == true
        if isKeepAliveActive != alive { isKeepAliveActive = alive }
        pendingFill = store.peekPendingInsertion().map { item in
            let autoInsert = store.defaults.object(forKey: "autoInsertFromKeyboard") as? Bool ?? true
            let reason: String
            if item.action == .ask {
                reason = "问答结果已就绪，可手动填入。"
            } else {
                reason = autoInsert ? "结果已就绪，请确认输入位置后填入。" : "自动回填已关闭。"
            }
            return KeyboardPendingFill(text: item.text, reason: reason)
        }
    }

    func selectLanguage(_ lang: TranslationLanguage) {
        selectedLanguage = lang
        guard hasFullAccess else { return }
        AppGroupStore.shared.defaults.set(lang.rawValue, forKey: "language")
    }
}

final class KeyboardViewController: UIInputViewController, UIGestureRecognizerDelegate {
    private struct InputLocation: Equatable {
        let document: UUID
        let before: String?
        let selected: String?
        let after: String?
    }

    private struct DirectVoiceRequest {
        let id = UUID()
        let action: VoiceAction
        let language: TranslationLanguage
        let location: InputLocation
        let client: Bailian
    }

    private let viewModel = KeyboardViewModel()
    private let microphone = KeyboardMicrophone()
    private let keyHaptic = UIImpactFeedbackGenerator(style: .light)
    private var hostingController: UIHostingController<KeyboardRootView>?
    private var voiceMonitor: Task<Void, Never>?
    private var responseNotifyToken: InPlaceNotify.Token?
    private var directVoice: DirectVoiceRequest?
    private var directRecordingLimit: Task<Void, Never>?
    private var request: InPlaceVoice.Launch?
    private var isResolvingVoiceHost = false
    private var activeDocument: UUID?
    private var sentStart = false
    private var isWarmStart = false
    private var isOpeningContainingApp = false
    private var originalLocation: InputLocation?
    private var stateChangedAt = Date.distantPast
    private var deferredFill: KeyboardPendingFill?
    private var isVisible = false
    private var lastLoggedSkipID: UUID?

    override func viewDidLoad() {
        super.viewDidLoad()
        Diagnostics.setLogDirectory(AppGroupStore.shared.sharedLogDirectory)
        microphone.onInterruption = { [weak self] in
            guard let self, self.directVoice != nil, self.viewModel.voiceState != .processing else { return }
            self.cancelDirectRecording()
            self.viewModel.voiceNotice = "麦克风已断开，请重试。"
        }
        responseNotifyToken = InPlaceNotify.Token(name: InPlaceNotify.response) { [weak self] in
            Task { @MainActor [weak self] in
                self?.updateVoice()
            }
        }
        // Seed full-access, language, and keep-alive state before mounting SwiftUI to prevent
        // a first-frame flash of the locked "no full access" layout.
        viewModel.refresh(hasFullAccess: hasFullAccess, needsSwitchKey: needsInputModeSwitchKey)
        let rootView = KeyboardRootView(
            model: viewModel,
            onDictate: { [weak self] in await self?.toggleVoice(action: .dictate) },
            onTranslate: { [weak self] in await self?.toggleVoice(action: .translate) },
            onShutdownKeepAlive: { [weak self] in self?.shutdownKeepAlive() },
            onLaunchFailed: { [weak self] id in self?.handleLaunchFailure(id: id) },
            onInsertPending: { [weak self] in self?.insertPendingText() },
            onUndoLast: { [weak self] in self?.undoLastInsertion() },
            onBackspace: { [weak self] in self?.handleBackspace() },
            onSpace: { [weak self] in self?.textDocumentProxy.insertText(" ") },
            onReturn: { [weak self] in self?.textDocumentProxy.insertText("\n") },
            onInsertText: { [weak self] text in self?.insertKey(text) },
            onNextKeyboard: { [weak self] in self?.handleSwitchToNextKeyboard() },
            onOpenApp: { [weak self] in self?.openContainingApp() ?? false }
        )
        let hosting = UIHostingController(rootView: rootView)
        hosting.sizingOptions = .intrinsicContentSize
        hosting.view.backgroundColor = .clear
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(hosting)
        view.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            hosting.view.heightAnchor.constraint(greaterThanOrEqualToConstant: 210)
        ])
        hosting.didMove(toParent: self)
        hostingController = hosting

        let pagePan = UIPanGestureRecognizer(target: self, action: #selector(handlePagePan(_:)))
        pagePan.delegate = self
        pagePan.maximumNumberOfTouches = 1
        hosting.view.addGestureRecognizer(pagePan)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard viewModel.keyboardPage == .voice, viewModel.acceptsMicDrag,
              let surface = gestureRecognizer.view else { return true }
        // The microphone uses its own drag to distinguish swipes from a language selection.
        return !viewModel.micFrame.contains(touch.location(in: surface))
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        let velocity = pan.velocity(in: pan.view)
        return viewModel.keyboardPage.pageAfterSwipe(
            CGSize(width: velocity.x, height: velocity.y), minimumDistance: 0
        ) != nil
    }

    @objc private func handlePagePan(_ pan: UIPanGestureRecognizer) {
        guard pan.state == .ended else { return }
        let translation = pan.translation(in: pan.view)
        guard let page = viewModel.keyboardPage.pageAfterSwipe(
            CGSize(width: translation.x, height: translation.y)
        ) else { return }
        viewModel.keyboardPage = page
        UISelectionFeedbackGenerator().selectionChanged()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        viewModel.refresh(hasFullAccess: hasFullAccess, needsSwitchKey: needsInputModeSwitchKey)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isVisible = true
        isOpeningContainingApp = false
        // The host's input-mode state can be unavailable while the keyboard is appearing.
        viewModel.refresh(hasFullAccess: hasFullAccess, needsSwitchKey: needsInputModeSwitchKey)
        updateVoice()
        if let deferredFill, hasFullAccess {
            viewModel.pendingFill = deferredFill
        } else if hasFullAccess,
                  AppGroupStore.shared.defaults.object(forKey: "autoInsertFromKeyboard") as? Bool ?? true,
                  let item = AppGroupStore.shared.consumePendingInsertion(automatically: true) {
            insert(item.text)
        }
        voiceMonitor?.cancel()
        voiceMonitor = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.updateVoice()
                let intervalMs: UInt64 = self.viewModel.voiceState == .idle ? 400 : 60
                try? await Task.sleep(for: .milliseconds(intervalMs))
            }
        }
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        if isVisible {
            updateVoice()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let shouldShutdown = isVisible && !isOpeningContainingApp
        isVisible = false
        isOpeningContainingApp = false
        KeyboardHost.invalidateCache()
        voiceMonitor?.cancel()
        voiceMonitor = nil
        if shouldShutdown {
            shutdownKeepAlive()
        }
    }

    private func handleSwitchToNextKeyboard() {
        shutdownKeepAlive()
        advanceToNextInputMode()
    }

    private func insertPendingText() {
        guard hasFullAccess else { return }
        if let pending = deferredFill {
            deferredFill = nil
            insert(pending.text)
        } else if let item = AppGroupStore.shared.consumePendingInsertion() {
            insert(item.text)
        }
    }

    private func insert(_ text: String) {
        textDocumentProxy.insertText(text)
        viewModel.lastInsertedLength = text.count
        viewModel.pendingFill = nil
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func undoLastInsertion() {
        let count = viewModel.lastInsertedLength
        guard count > 0 else { return }
        for _ in 0..<count {
            textDocumentProxy.deleteBackward()
        }
        viewModel.lastInsertedLength = 0
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func handleBackspace() {
        textDocumentProxy.deleteBackward()
        if viewModel.lastInsertedLength > 0 {
            viewModel.lastInsertedLength -= 1
        }
    }

    private func insertKey(_ text: String) {
        textDocumentProxy.insertText(text)
        keyHaptic.impactOccurred()
        keyHaptic.prepare()
    }

    private func shutdownKeepAlive() {
        if directVoice != nil, viewModel.voiceState != .processing {
            cancelDirectRecording()
        }
        guard hasFullAccess else { return }
        try? AppGroupStore.shared.sendInPlaceCommand(
            InPlaceVoice.Command(id: UUID(), requestID: UUID(), kind: .shutdown,
                                 createdAt: .now, hostTime: mach_absolute_time())
        )
        if viewModel.voiceState != .processing {
            resetVoice()
        }
        viewModel.isKeepAliveActive = false
        viewModel.voiceNotice = nil
        Diagnostics.record("kb_shutdown_keepalive")
    }

    private func toggleVoice(action: VoiceAction) async -> URL? {
        guard isVisible, hasFullAccess, !isResolvingVoiceHost else { return nil }
        if let directVoice {
            if viewModel.voiceState == .recording { await finishDirectRecording(directVoice) }
            return nil
        }
        if let request {
            guard viewModel.voiceState == .recording else { return nil }
            do {
                try send(.stop, for: request)
                changeVoiceState(.processing)
            } catch {
                viewModel.voiceNotice = "无法结束录音，请重试。"
            }
            return nil
        }

        let store = AppGroupStore.shared
        if store.directKeyboardCaptureEnabled {
            await startDirectRecording(action: action, store: store)
            return nil
        }
        if let pending = store.inPlaceLaunch(),
           let response = store.inPlaceResponse(), response.requestID == pending.id,
           response.isCurrent(),
           response.state == .recording || response.state == .processing {
            viewModel.voiceNotice = "声落正在处理另一条听写，请稍后再试。"
            return nil
        }

        let location = inputLocation()
        let warmSessionAlive = store.inPlaceSession()?.isAlive() == true
        let sourceApp = warmSessionAlive ? nil : await resolveVoiceHost(for: location.document)
        if !warmSessionAlive {
            guard isVisible, hasFullAccess, request == nil,
                  textDocumentProxy.documentIdentifier == location.document else { return nil }
        }
        let launch = InPlaceVoice.Launch(id: UUID(), document: location.document, action: action,
                                        language: viewModel.selectedLanguage, createdAt: .now,
                                        sourceBundleID: sourceApp?.rawValue)
        do {
            try store.setInPlaceLaunch(launch)
            request = launch
            activeDocument = location.document
            originalLocation = location
            viewModel.voiceNotice = nil
            if warmSessionAlive {
                try send(.start, for: launch)
                sentStart = true
                isWarmStart = true
                changeVoiceState(.starting)
                Diagnostics.record("kb_warm_start id=\(launch.id.uuidString.prefix(8)) action=\(action.rawValue)")
                return nil
            }
            sentStart = false
            isWarmStart = false
            isOpeningContainingApp = true
            changeVoiceState(.starting)
            Diagnostics.record("kb_launch id=\(launch.id.uuidString.prefix(8)) action=\(action.rawValue) autoReturn=\(sourceApp != nil)")
            return KeyboardHandoff.keyboardRecordingURL(for: launch.id)
        } catch {
            viewModel.voiceNotice = "无法联系声落，请检查键盘的完全访问权限。"
            return nil
        }
    }

    private func startDirectRecording(action: VoiceAction, store: AppGroupStore) async {
        guard viewModel.voiceState == .idle else { return }
        if store.inPlaceSession()?.isAlive() == true { shutdownKeepAlive() }

        let client: Bailian
        do {
            let workspace = store.defaults.string(forKey: "workspace")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            client = try Bailian(workspace: workspace, apiKey: IOSCredential.read() ?? "")
        } catch {
            viewModel.voiceNotice = error.localizedDescription
            return
        }

        let voice = DirectVoiceRequest(action: action, language: viewModel.selectedLanguage,
                                       location: inputLocation(), client: client)
        directVoice = voice
        viewModel.voiceNotice = nil
        changeVoiceState(.starting)
        Diagnostics.record("kb_direct_start id=\(voice.id.uuidString.prefix(8)) action=\(action.rawValue)")
        do {
            try await microphone.start(in: view)
            guard directVoice?.id == voice.id else { return }
            guard isVisible, hasFullAccess, textDocumentProxy.documentIdentifier == voice.location.document else {
                cancelDirectRecording()
                return
            }
            changeVoiceState(.recording)
            Diagnostics.record("kb_direct_recording id=\(voice.id.uuidString.prefix(8))")
            directRecordingLimit = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(KeyboardMicrophone.recordingLimit))
                } catch {
                    return
                }
                guard let self, self.directVoice?.id == voice.id else { return }
                self.directRecordingLimit = nil
                await self.finishDirectRecording(voice)
            }
        } catch {
            guard directVoice?.id == voice.id else { return }
            cancelDirectRecording()
            viewModel.voiceNotice = error.localizedDescription
            Diagnostics.record("kb_direct_start_failed id=\(voice.id.uuidString.prefix(8)) domain=\((error as NSError).domain) code=\((error as NSError).code)")
        }
    }

    private func finishDirectRecording(_ voice: DirectVoiceRequest) async {
        let timing = VoiceTiming(action: voice.action, session: String(voice.id.uuidString.prefix(8)))
        var textAt: ContinuousClock.Instant?
        var original: String?
        var savedRecording = false
        changeVoiceState(.processing)
        directRecordingLimit?.cancel()
        directRecordingLimit = nil
        defer {
            timing.log(textAt: textAt)
            if directVoice?.id == voice.id {
                directVoice = nil
                changeVoiceState(.idle)
            }
        }

        do {
            let audio = try await microphone.finish()
            let store = AppGroupStore.shared
            let defaults = store.defaults
            func read<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
                defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
            }
            let terms = read(DictionaryTerms.self, "dictionary")?.all ?? []
            let variants = read([String: String].self, "languageVariants") ?? [:]
            let style = TextStyle(tone: nil, description: defaults.string(forKey: "styleDescription") ?? "",
                                  chinese: variants["zh"] ?? "简体中文", english: variants["en"] ?? "美式英语")
            let request = VoiceRequest(action: voice.action, smart: false, language: voice.language,
                                       languageHint: read(TranslationLanguage.self, "sourceLanguage"), style: style,
                                       selection: nil, readOnly: false)
            let recordings = RecordedVoice(audio: HistoryAudio(directory: store.sharedAudioDirectory))
            let entry = try recordings.begin(audio, request: request)
            savedRecording = true
            guard directVoice?.id == voice.id else { return }
            let transcript = try await VoiceProcessing.recognize(
                audio, client: voice.client, request: request, terms: terms, timing: timing,
                persist: { try recordings.saveOriginal($0, for: entry.id) },
                checkActive: { guard self.directVoice?.id == voice.id else { throw CancellationError() } }
            )
            original = transcript
            let output = try await VoiceProcessing.process(
                transcript, request: request, client: voice.client, terms: terms, manualRetry: false, timing: timing,
                willProcess: {}
            )
            try Task.checkCancellation()
            guard directVoice?.id == voice.id else { return }
            let text = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw VoiceError.emptyResponse }
            try recordings.complete(entry.id, text: text,
                                    retainHistory: defaults.object(forKey: "historyEnabled") as? Bool ?? true,
                                    keepAudio: defaults.bool(forKey: "keepAudio"))
            textAt = .now

            let autoInsert = defaults.object(forKey: "autoInsertFromKeyboard") as? Bool ?? true
            deferredFill = nil
            if autoInsert, isVisible, hasFullAccess, inputLocation() == voice.location {
                insert(text)
            } else {
                store.savePendingInsertion(.init(text: text, action: voice.action, requiresManualInsertion: true))
                viewModel.pendingFill = KeyboardPendingFill(text: text, reason: "结果已就绪，请确认输入位置后填入。")
            }
            Diagnostics.record("kb_direct_finished id=\(voice.id.uuidString.prefix(8))")
        } catch {
            guard directVoice?.id == voice.id, !Task.isCancelled else { return }
            if voice.action == .translate, let original {
                viewModel.voiceNotice = "翻译失败。原始转写：\(original) · 可在声落历史中重试。"
            } else if savedRecording {
                viewModel.voiceNotice = "\(error.localizedDescription) 可在声落历史中重试。"
            } else {
                viewModel.voiceNotice = error.localizedDescription
            }
            Diagnostics.record("kb_direct_transcription_failed id=\(voice.id.uuidString.prefix(8)) domain=\((error as NSError).domain) code=\((error as NSError).code)")
        }
    }

    private func cancelDirectRecording() {
        directRecordingLimit?.cancel()
        directRecordingLimit = nil
        directVoice = nil
        microphone.discard()
        changeVoiceState(.idle)
    }

    private func resolveVoiceHost(for document: UUID) async -> InPlaceVoice.ReturnApp? {
        isResolvingVoiceHost = true
        defer { isResolvingVoiceHost = false }

        // Let the microphone gesture finish before asking UIKit for the current host.
        do {
            try await Task.sleep(for: .milliseconds(20))
        } catch {
            return nil
        }
        guard isVisible, textDocumentProxy.documentIdentifier == document else { return nil }

        let hasWindow = viewIfLoaded?.window != nil
        let bundleID = KeyboardHost.resolve(from: self, runloopWaitSeconds: 0.18)
        let source = InPlaceVoice.ReturnApp(hostBundleID: bundleID)
        let result = source?.rawValue ?? (bundleID == nil ? "unavailable" : "unmapped")
        Diagnostics.record("kb_return_source result=\(result) window=\(hasWindow)")
        return source
    }

    private func handleLaunchFailure(id: UUID) {
        guard request?.id == id, viewModel.voiceState == .starting, !sentStart else { return }
        finishVoice(id: id)
        viewModel.voiceNotice = "未能打开声落，请重试。"
    }

    @discardableResult
    private func openContainingApp() -> Bool {
        openURLFromResponderChain(KeyboardHandoff.openAppURL)
    }

    @discardableResult
    private func openURLFromResponderChain(_ url: URL) -> Bool {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(url, options: [:], completionHandler: nil)
                return true
            }
            responder = current.next
        }
        return false
    }

    private func send(_ kind: InPlaceVoice.Command.Kind, for launch: InPlaceVoice.Launch) throws {
        try AppGroupStore.shared.sendInPlaceCommand(
            InPlaceVoice.Command(id: UUID(), requestID: launch.id, kind: kind, createdAt: .now,
                                 hostTime: mach_absolute_time())
        )
    }

    private func updateVoice() {
        if viewModel.hasFullAccess != hasFullAccess { viewModel.hasFullAccess = hasFullAccess }
        guard isVisible, hasFullAccess else { return }
        let store = AppGroupStore.shared
        let alive = store.inPlaceSession()?.isAlive() == true
        if viewModel.isKeepAliveActive != alive {
            viewModel.isKeepAliveActive = alive
        }
        if let directVoice {
            if viewModel.voiceState != .processing,
               textDocumentProxy.documentIdentifier != directVoice.location.document {
                cancelDirectRecording()
                viewModel.voiceNotice = "输入框已变化，请重新开始听写。"
            }
            return
        }
        let response = store.inPlaceResponse()
        let currentDocument = textDocumentProxy.documentIdentifier
        if request == nil, let pending = store.inPlaceLaunch(), let response,
           pending.id == response.requestID, response.isCurrent() {
            if (response.state == .ready || response.state == .recording),
               store.inPlaceShutdownRequested(since: pending.createdAt) { return }
            if pending.document == currentDocument {
                // iOS can recreate the keyboard while the containing app is open.
                request = pending
                activeDocument = currentDocument
                originalLocation = inputLocation()
                isWarmStart = false
                changeVoiceState(.starting)
                Diagnostics.record("kb_recover id=\(pending.id.uuidString.prefix(8)) docMatch=\(pending.document == currentDocument) state=\(response.state.rawValue)")
            } else if lastLoggedSkipID != pending.id {
                lastLoggedSkipID = pending.id
                Diagnostics.record("kb_skip_recover id=\(pending.id.uuidString.prefix(8)) docMatch=false state=\(response.state.rawValue)")
            }
        }
        guard let request else { return }
        guard activeDocument == currentDocument else {
            Diagnostics.record("kb_doc_changed id=\(request.id.uuidString.prefix(8)) state=\(viewModel.voiceState)")
            if viewModel.voiceState != .processing { try? send(.cancel, for: request) }
            resetVoice()
            viewModel.voiceNotice = "输入框已变化，请在当前输入框重新开始听写。"
            return
        }

        if let response, response.requestID == request.id, response.isCurrent() {
            switch response.state {
            case .ready:
                if viewModel.voiceState == .starting, !sentStart {
                    do {
                        activeDocument = currentDocument
                        originalLocation = inputLocation()
                        try send(.start, for: request)
                        sentStart = true
                        stateChangedAt = .now
                        Diagnostics.record("kb_send_start id=\(request.id.uuidString.prefix(8))")
                    } catch {
                        finishVoice(id: request.id)
                        viewModel.voiceNotice = "无法开始听写，请重试。"
                    }
                }
            case .recording:
                if viewModel.voiceState == .starting {
                    changeVoiceState(.recording)
                    Diagnostics.record("kb_recording id=\(request.id.uuidString.prefix(8))")
                }
            case .processing:
                if viewModel.voiceState != .processing { changeVoiceState(.processing) }
            case .completed:
                let location = originalLocation
                finishVoice(id: request.id)
                guard let text = response.message, !text.isEmpty else { return }
                let autoInsert = store.defaults.object(forKey: "autoInsertFromKeyboard") as? Bool ?? true
                if autoInsert, let location, location == inputLocation() {
                    deferredFill = nil
                    insert(text)
                    return
                }
                let reason = autoInsert ? "请确认输入位置后填入。" : "自动回填已关闭。"
                let pending = KeyboardPendingFill(text: text, reason: reason)
                deferredFill = pending
                viewModel.pendingFill = pending
                return
            case .failed:
                Diagnostics.record("kb_failed id=\(request.id.uuidString.prefix(8))")
                finishVoice(id: request.id)
                viewModel.voiceNotice = response.message
                return
            }
        }

        let elapsed = Date.now.timeIntervalSince(stateChangedAt)
        switch viewModel.voiceState {
        case .starting where isWarmStart && elapsed >= InPlaceVoice.warmStartTimeout:
            viewModel.isKeepAliveActive = false
            finishVoice(id: request.id)
            viewModel.voiceNotice = "后台语音已断开，请再点一次重新连接。"
            Diagnostics.record("kb_warm_start_timeout id=\(request.id.uuidString.prefix(8))")
        case .starting where !isWarmStart && elapsed >= (sentStart ? InPlaceVoice.commandLifetime : InPlaceVoice.launchLifetime):
            try? send(.cancel, for: request)
            finishVoice(id: request.id)
            viewModel.voiceNotice = "未能开始听写，请重试。"
        case .recording where elapsed >= InPlaceVoice.recordingLimit + InPlaceVoice.commandLifetime:
            try? send(.cancel, for: request)
            finishVoice(id: request.id)
            viewModel.voiceNotice = "听写已结束，请重试。"
        case .processing where elapsed >= InPlaceVoice.responseLifetime:
            finishVoice(id: request.id)
            viewModel.voiceNotice = "未收到转写结果，请在声落中查看或重试。"
        default:
            break
        }
    }

    private func finishVoice(id: UUID) {
        AppGroupStore.shared.clearInPlaceLaunch(id: id)
        resetVoice()
    }

    private func inputLocation() -> InputLocation {
        let proxy = textDocumentProxy
        return InputLocation(document: proxy.documentIdentifier, before: proxy.documentContextBeforeInput,
                             selected: proxy.selectedText, after: proxy.documentContextAfterInput)
    }

    private func changeVoiceState(_ state: KeyboardViewModel.VoiceState) {
        viewModel.voiceState = state
        stateChangedAt = .now
    }

    private func resetVoice() {
        request = nil
        activeDocument = nil
        sentStart = false
        isWarmStart = false
        isOpeningContainingApp = false
        originalLocation = nil
        changeVoiceState(.idle)
    }
}
