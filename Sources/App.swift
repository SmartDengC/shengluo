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
final class ShengluoApp: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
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
        let appMenu = NSMenu(title: "声落")
        addItem("设置…", action: #selector(openSettings), key: ",", to: appMenu)
        appMenu.addItem(.separator())
        addItem("退出声落", action: #selector(NSApplication.terminate(_:)), key: "q", target: NSApp, to: appMenu)
        mainMenu.addItem(withTitle: "声落", action: nil, keyEquivalent: "").submenu = appMenu

        let editMenu = NSMenu(title: "编辑")
        // Nil targets route editing commands to the focused responder.
        editMenu.addItem(withTitle: "撤销", action: NSSelectorFromString("undo:"), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "重做", action: NSSelectorFromString("redo:"), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")
        mainMenu.addItem(withTitle: "编辑", action: nil, keyEquivalent: "").submenu = editMenu

        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        mainMenu.addItem(withTitle: "窗口", action: nil, keyEquivalent: "").submenu = windowMenu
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
            end.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: nil)
            if case .busy(_, _, .some) = controller.presentation {
                menu.addItem(end)
            }
            let cancel = addItem("取消", action: #selector(cancelVoice), to: menu)
            cancel.image = NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: nil)
        } else {
            for action in VoiceAction.allCases {
                let shortcut = controller.settings.shortcuts[action]?.label ?? ""
                let title = shortcut.isEmpty ? action.title : "\(action.title)  (\(shortcut))"
                let item = addItem(title, action: #selector(activateVoice(_:)), to: menu)
                item.representedObject = action.rawValue
                item.image = NSImage(systemSymbolName: action.symbolName, accessibilityDescription: nil)
            }
            if case .result = controller.presentation {
                let viewResult = addItem("查看当前结果", action: #selector(showResult), to: menu)
                viewResult.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil)
            }
        }
        menu.addItem(.separator())
        // Keep exact title "设置…" for SettingsWindowTests.
        let settingsItem = addItem("设置…", action: #selector(openSettings), key: ",", to: menu)
        settingsItem.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        let quitItem = addItem("退出声落", action: #selector(NSApplication.terminate(_:)), key: "q", target: NSApp, to: menu)
        quitItem.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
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
            window.hidesOnDeactivate = false
            window.collectionBehavior = [.moveToActiveSpace]
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        if settingsWindow?.isMiniaturized == true { settingsWindow?.deminiaturize(nil) }
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        NSApp.setActivationPolicy(.accessory)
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
    @State private var pulse = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch state {
            case .idle:
                EmptyView()
            case .busy(let title, let detail, let started):
                heading(title, icon: started == nil ? "waveform" : "mic.fill", active: started != nil)
                HStack(spacing: 8) {
                    if started != nil {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 8, height: 8)
                            .opacity(pulse ? 0.35 : 1.0)
                            .animation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true), value: pulse)
                            .onAppear { pulse = true }
                            .onDisappear { pulse = false }
                    }
                    Text(detail)
                    Spacer()
                    if let started {
                        Text(started, style: .timer)
                            .font(.callout.monospacedDigit().weight(.medium))
                            .foregroundStyle(.primary)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                if let language {
                    Menu("翻译为 \(language.title)") {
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
                if started != nil {
                    Text("再按一次快捷键结束 · Esc 取消")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            case .result(let result):
                heading(result.title, icon: "waveform")
                Text(result.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let text = result.text {
                    ViewThatFits(in: .vertical) {
                        Text(text)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        ScrollView {
                            Text(text)
                                .lineSpacing(3)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(maxHeight: 220, alignment: .topLeading)
                    .padding(11)
                    .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                if result.text != nil || result.retryTitle != nil || result.needsSetup {
                    HStack(spacing: 8) {
                        if let text = result.text {
                            Button {
                                if copyText(text) {
                                    copied = true
                                    Task {
                                        try? await Task.sleep(for: .seconds(1.8))
                                        copied = false
                                    }
                                }
                            } label: {
                                Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                            }
                            .buttonStyle(.bordered)
                        }
                        Spacer()
                        if let url = result.searchURL {
                            Button("在浏览器中搜索") { NSWorkspace.shared.open(url) }
                                .buttonStyle(.borderedProminent)
                        }
                        if let title = result.retryTitle {
                            Button(title, action: retry)
                                .buttonStyle(.bordered)
                        }
                        if result.canReplace {
                            Button("替换选区", action: replace)
                                .buttonStyle(.borderedProminent)
                        }
                        if result.needsSetup {
                            Button("打开设置", action: settings)
                                .buttonStyle(.borderedProminent)
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 400)
        .fixedSize(horizontal: true, vertical: true)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.primary.opacity(0.1), lineWidth: 0.75)
        }
    }

    private func heading(_ title: String, icon: String, active: Bool = false) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(active ? Color.red : Color.accentColor)
                .accessibilityHidden(true)
            Text(title).font(.headline)
            Spacer()
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(.quaternary.opacity(0.5), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")
        }
    }
}
