import AppKit
import Combine
import SwiftUI

@main
struct Shengluo {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = ShengluoApp()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
// Keep internal so tests can call installMenu() through @testable import Shengluo.
final class ShengluoApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let controller = VoiceController()
    private var statusItem: NSStatusItem?
    private var panel: NSPanel?
    private var settingsWindow: NSWindow?
    private var presentationSubscription: AnyCancellable?
    private var hideTask: Task<Void, Never>?
    private var cleanupTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.boot()
        installMenu()
        presentationSubscription = controller.$presentation.sink { [weak self] state in
            self?.display(state)
        }
        cleanupTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self else { return }
                self.controller.settings.pruneHistory()
                Recording.removeAbandonedAudio()
            }
        }
        if !UserDefaults.standard.bool(forKey: "hasShownSetup") {
            UserDefaults.standard.set(true, forKey: "hasShownSetup")
            openSettings()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        hideTask?.cancel()
        cleanupTask?.cancel()
        controller.shutdown()
    }

    func installMenu() {
        let mainMenu = NSMenu()
        let editMenu = NSMenu(title: "编辑")
        // A nil target routes Paste to the key window's focused field editor.
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        mainMenu.addItem(withTitle: "编辑", action: nil, keyEquivalent: "").submenu = editMenu
        NSApp.mainMenu = mainMenu

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        updateIcon(recording: false)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if let active = controller.activeAction {
            let end = NSMenuItem(title: "结束录音", action: #selector(activateVoice(_:)), keyEquivalent: "")
            end.representedObject = active.rawValue
            end.target = self
            if case .busy(_, _, .some) = controller.presentation {
                menu.addItem(end)
            }
            addItem("取消", action: #selector(cancelVoice), to: menu)
        } else {
            for action in VoiceAction.allCases {
                let shortcut = controller.settings.shortcuts[action]?.label ?? ""
                let item = addItem(action.title + "  " + shortcut, action: #selector(activateVoice(_:)), to: menu)
                item.representedObject = action.rawValue
            }
            if case .result = controller.presentation {
                addItem("查看当前结果", action: #selector(showResult), to: menu)
            }
        }
        menu.addItem(.separator())
        addItem("设置…", action: #selector(openSettings), key: ",", to: menu)
        addItem("退出声落", action: #selector(NSApplication.terminate(_:)), key: "q", target: NSApp, to: menu)
    }

    @discardableResult
    private func addItem(_ title: String, action: Selector, key: String = "", target: AnyObject? = nil, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target ?? self
        menu.addItem(item)
        return item
    }

    @objc private func activateVoice(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String, let action = VoiceAction(rawValue: value) else { return }
        controller.toggle(action)
    }

    @objc private func cancelVoice() { controller.dismiss() }

    @objc private func showResult() { display(controller.presentation) }

    @objc private func openSettings() {
        controller.refreshPermissions()
        controller.settings.pruneHistory()
        if settingsWindow == nil {
            let view = SettingsView(controller: controller, settings: controller.settings)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "声落设置"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.canHide = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func display(_ state: VoiceController.Presentation) {
        hideTask?.cancel()
        var recording = false
        if case .busy(_, _, .some) = state { recording = true }
        updateIcon(recording: recording)
        if case .idle = state {
            panel?.orderOut(nil)
            panel?.contentView = nil
            return
        }

        let window: NSPanel
        if let panel {
            window = panel
        } else {
            window = NSPanel(
                contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false
            )
            window.level = .floating
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hasShadow = true
            window.hidesOnDeactivate = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel = window
        }

        let view = ResultView(
            state: state, language: controller.recordingLanguage, languages: controller.settings.targetLanguages,
            selectLanguage: { [weak self] in self?.controller.selectRecordingLanguage($0) }, close: { [weak self] in self?.controller.dismiss() },
            retry: { [weak self] in self?.controller.retryResult() },
            replace: { [weak self] in self?.controller.confirmReplacement() },
            settings: { [weak self] in
                self?.controller.dismiss()
                self?.openSettings()
            }
        )
        let hosting = PanelHostingView(rootView: view)
        window.contentView = hosting
        window.setContentSize(hosting.fittingSize)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        if let area = screen?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: area.midX - window.frame.width / 2, y: area.minY + 36))
        }
        window.orderFrontRegardless()

        if case .result(let result) = state, result.text == nil, result.retryTitle == nil, !result.needsSetup {
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                self?.controller.dismiss()
            }
        }
    }

    private func updateIcon(recording: Bool) {
        let symbol = recording ? "waveform.circle.fill" : "waveform"
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: recording ? "声落正在录音" : "声落")
        icon?.isTemplate = true
        statusItem?.button?.image = icon
    }
}

private final class PanelHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct ResultView: View {
    let state: VoiceController.Presentation
    let language: TranslationLanguage?
    let languages: [TranslationLanguage]
    let selectLanguage: (TranslationLanguage) -> Void
    let close: () -> Void
    let retry: () -> Void
    let replace: () -> Void
    let settings: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch state {
            case .idle:
                EmptyView()
            case .busy(let title, let detail, let started):
                heading(title, icon: started == nil ? "waveform" : "mic.fill", active: started != nil)
                HStack {
                    Text(detail)
                    Spacer()
                    if let started {
                        Text(started, style: .timer).monospacedDigit()
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                if let language {
                    Menu("翻译为 " + language.title) {
                        ForEach(languages) { item in
                            Button {
                                selectLanguage(item)
                            } label: {
                                if item == language { Label(item.title, systemImage: "checkmark") }
                                else { Text(item.title) }
                            }
                        }
                    }
                    .fixedSize()
                }
            case .result(let result):
                heading(result.title, icon: "waveform")
                Text(result.detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let text = result.text {
                    ViewThatFits(in: .vertical) {
                        Text(text).frame(maxWidth: .infinity, alignment: .leading)
                        ScrollView {
                            Text(text).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(maxHeight: 190, alignment: .topLeading)
                    .padding(10)
                    .background(.quaternary, in: .rect(cornerRadius: 8))
                }
                if result.text != nil || result.retryTitle != nil || result.needsSetup {
                    HStack {
                        if let text = result.text {
                            Button(copied ? "已复制" : "复制") { copied = copyText(text) }
                        }
                        Spacer()
                        if let url = result.searchURL {
                            Button("在浏览器中搜索") { NSWorkspace.shared.open(url) }
                                .buttonStyle(.borderedProminent)
                        }
                        if let title = result.retryTitle { Button(title, action: retry) }
                        if result.canReplace { Button("替换选区", action: replace).buttonStyle(.borderedProminent) }
                        if result.needsSetup { Button("打开设置", action: settings).buttonStyle(.borderedProminent) }
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 382)
        .fixedSize(horizontal: true, vertical: true)
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.quaternary) }
    }

    private func heading(_ title: String, icon: String, active: Bool = false) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(active ? Color.red : Color.accentColor)
                .accessibilityHidden(true)
            Text(title).font(.headline)
            Spacer()
            Button(action: close) { Image(systemName: "xmark").font(.caption.weight(.semibold)) }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
        }
    }
}
