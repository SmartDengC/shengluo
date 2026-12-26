import SwiftUI
import UIKit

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
    @Published var sessionAvailable = false
    @Published var voiceNotice: String?
    @Published var keyboardPage: KeyboardPage = .voice
    var micFrame = CGRect.null
    var acceptsMicDrag: Bool {
        hasFullAccess && (voiceState == .recording || (sessionAvailable && voiceState == .idle))
    }

    func refresh(hasFullAccess: Bool, needsSwitchKey: Bool) {
        self.hasFullAccess = hasFullAccess
        self.needsInputModeSwitchKey = needsSwitchKey
        guard hasFullAccess else {
            pendingFill = nil
            return
        }
        let store = AppGroupStore.shared
        if let data = store.defaults.data(forKey: "targetLanguages"),
           let langs = try? JSONDecoder().decode([TranslationLanguage].self, from: data),
           !langs.isEmpty {
            targetLanguages = langs
        }
        if let raw = store.defaults.string(forKey: "language"),
           let lang = TranslationLanguage(rawValue: raw),
           targetLanguages.contains(lang) {
            selectedLanguage = lang
        } else if let first = targetLanguages.first, !targetLanguages.contains(selectedLanguage) {
            selectedLanguage = first
        }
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

    private let viewModel = KeyboardViewModel()
    private let keyHaptic = UIImpactFeedbackGenerator(style: .light)
    private var hostingController: UIHostingController<KeyboardRootView>?
    private var voiceMonitor: Task<Void, Never>?
    private var request: InPlaceVoice.Command?
    private var originalLocation: InputLocation?
    private var stateChangedAt = Date.distantPast
    private var deferredFill: KeyboardPendingFill?
    private var isVisible = false

    override func viewDidLoad() {
        super.viewDidLoad()
        let rootView = KeyboardRootView(
            model: viewModel,
            onDictate: { [weak self] in self?.toggleVoice(action: .dictate) },
            onTranslate: { [weak self] in self?.toggleVoice(action: .translate) },
            onEndSession: { [weak self] in self?.endVoiceSession() },
            onInsertPending: { [weak self] in self?.insertPendingText() },
            onUndoLast: { [weak self] in self?.undoLastInsertion() },
            onBackspace: { [weak self] in self?.handleBackspace() },
            onSpace: { [weak self] in self?.textDocumentProxy.insertText(" ") },
            onReturn: { [weak self] in self?.textDocumentProxy.insertText("\n") },
            onInsertText: { [weak self] text in self?.insertKey(text) },
            onNextKeyboard: { [weak self] in self?.advanceToNextInputMode() }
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

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isVisible = true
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
                try? await Task.sleep(for: .milliseconds(180))
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isVisible = false
        voiceMonitor?.cancel()
        voiceMonitor = nil
        if let request, viewModel.voiceState == .recording || viewModel.voiceState == .starting {
            try? send(.cancel, for: request)
            resetVoice()
        }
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

    private func toggleVoice(action: VoiceAction) {
        guard hasFullAccess else { return }
        if let request {
            guard viewModel.voiceState == .recording else { return }
            do {
                try send(.stop, for: request)
                changeVoiceState(.processing)
            } catch {
                viewModel.voiceNotice = "无法结束录音，请重试。"
            }
            return
        }
        guard let session = AppGroupStore.shared.inPlaceSession() else {
            viewModel.sessionAvailable = false
            viewModel.voiceNotice = nil
            return
        }

        let command = InPlaceVoice.Command(id: UUID(), sessionID: session.id, requestID: UUID(), kind: .start,
                                          action: action, language: viewModel.selectedLanguage, createdAt: .now,
                                          hostTime: mach_absolute_time())
        do {
            try AppGroupStore.shared.sendInPlaceCommand(command)
            request = command
            originalLocation = inputLocation()
            viewModel.voiceNotice = nil
            changeVoiceState(.starting)
        } catch {
            viewModel.voiceNotice = "无法联系声落，请重新开启键盘听写。"
        }
    }

    private func endVoiceSession() {
        guard hasFullAccess, let session = AppGroupStore.shared.inPlaceSession() else { return }
        let command = InPlaceVoice.Command(id: UUID(), sessionID: session.id, requestID: UUID(), kind: .endSession,
                                          action: .dictate, language: viewModel.selectedLanguage, createdAt: .now,
                                          hostTime: mach_absolute_time())
        do {
            try AppGroupStore.shared.sendInPlaceCommand(command)
        } catch {
            viewModel.voiceNotice = "无法关闭会话，请在声落首页关闭。"
        }
    }

    private func send(_ kind: InPlaceVoice.Command.Kind, for request: InPlaceVoice.Command) throws {
        try AppGroupStore.shared.sendInPlaceCommand(
            InPlaceVoice.Command(id: UUID(), sessionID: request.sessionID, requestID: request.requestID,
                                 kind: kind, action: request.action, language: request.language, createdAt: .now,
                                 hostTime: mach_absolute_time())
        )
    }

    private func updateVoice() {
        if viewModel.hasFullAccess != hasFullAccess { viewModel.hasFullAccess = hasFullAccess }
        let store = AppGroupStore.shared
        let session = hasFullAccess ? store.inPlaceSession() : nil
        if viewModel.sessionAvailable != (session != nil) { viewModel.sessionAvailable = session != nil }
        guard let request else { return }
        if hasFullAccess, let response = store.inPlaceResponse(), response.sessionID == request.sessionID,
           response.requestID == request.requestID,
           Date.now.timeIntervalSince(response.updatedAt) <= InPlaceVoice.responseLifetime {
            switch response.state {
            case .recording:
                if viewModel.voiceState == .starting { changeVoiceState(.recording) }
            case .processing:
                if viewModel.voiceState != .processing { changeVoiceState(.processing) }
            case .completed:
                let location = originalLocation
                resetVoice()
                guard let text = response.message, !text.isEmpty else { return }
                let autoInsert = store.defaults.object(forKey: "autoInsertFromKeyboard") as? Bool ?? true
                let reason: String
                if !autoInsert {
                    reason = "自动回填已关闭。"
                } else if !isVisible {
                    reason = "转写完成时，声落键盘未显示。"
                } else if let location {
                    if location == inputLocation() {
                        deferredFill = nil
                        insert(text)
                        return
                    }
                    reason = "输入位置已变化，请确认后填入。"
                } else {
                    reason = "无法确认录音时的输入位置，请手动填入。"
                }
                let pending = KeyboardPendingFill(text: text, reason: reason)
                deferredFill = pending
                viewModel.pendingFill = pending
                return
            case .failed:
                resetVoice()
                viewModel.voiceNotice = response.message
                return
            }
        }

        if session?.id != request.sessionID {
            resetVoice()
            viewModel.voiceNotice = "键盘听写会话已结束，请在声落重新开启。"
        } else if viewModel.voiceState == .starting,
                  Date.now.timeIntervalSince(stateChangedAt) > InPlaceVoice.commandLifetime {
            try? send(.cancel, for: request)
            resetVoice()
            viewModel.voiceNotice = "声落未响应，请重新开启键盘听写。"
        }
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
        originalLocation = nil
        changeVoiceState(.idle)
    }
}
