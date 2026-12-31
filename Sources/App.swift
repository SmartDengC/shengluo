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
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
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
        removeOutsideClickMonitors()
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
            if controller.presentation.currentResult != nil {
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

    @objc private func showResult() {
        guard let result = controller.presentation.currentResult else { return }
        display(.result(result), trigger: "menu")
    }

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
        controller.historyPlayback.stop()
        NSApp.setActivationPolicy(.accessory)
    }

    private func display(_ presentation: VoiceController.Presentation, trigger: String = "state_change") {
        let state = presentation.automaticPanelState
        hideTask?.cancel()
        var recording = false
        if case .busy(_, _, .some) = state { recording = true }
        updateIcon(recording: recording)
        if case .idle = state {
            removeOutsideClickMonitors()
            let wasVisible = panel?.isVisible == true
            panel?.orderOut(nil)
            panel?.contentView = nil
            if wasVisible {
                Diagnostics.record("voice_panel_hidden trigger=\(trigger)", trace: controller.inputTrace)
            }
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
            controller: controller,
            state: state,
            selectLanguage: { [weak self] in self?.controller.selectRecordingLanguage($0) },
            finish: { [weak self] in self?.controller.finishActiveRecording() },
            close: { [weak self] in
                self?.closeVisibleResult(trigger: "close")
            },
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
            window.setFrameOrigin(NSPoint(x: area.midX - window.frame.width / 2, y: area.minY + 40))
        }
        window.orderFrontRegardless()
        switch state {
        case .result(let result):
            installOutsideClickMonitors()
            Diagnostics.record("result_panel_shown trigger=\(trigger) reason=\(result.diagnosticReason)",
                               trace: result.diagnosticTrace)
        case .busy(_, _, let started):
            removeOutsideClickMonitors()
            let kind = started == nil ? "processing" : "recording"
            Diagnostics.record("voice_panel_shown trigger=\(trigger) kind=\(kind)", trace: controller.inputTrace)
        case .idle, .menuResult:
            removeOutsideClickMonitors()
        }

        if case .result(let result) = state, result.text == nil, result.retryTitle == nil, !result.needsSetup {
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                self?.controller.dismiss()
            }
        }
    }

    private func closeVisibleResult(trigger: String) {
        removeOutsideClickMonitors()
        if case .menuResult = controller.presentation {
            display(.idle, trigger: trigger)
        } else {
            controller.dismiss()
        }
    }

    private func installOutsideClickMonitors() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if globalClickMonitor == nil {
            globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
                let point = event.locationInWindow
                MainActor.assumeIsolated {
                    self?.handleOutsideClick(screenPoint: point, eventWindow: nil)
                }
            }
        }
        if localClickMonitor == nil {
            localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
                let window = event.window
                let point = window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? event.locationInWindow
                self?.handleOutsideClick(screenPoint: point, eventWindow: window)
                return event
            }
        }
    }

    private func removeOutsideClickMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
    }

    private func handleOutsideClick(screenPoint: NSPoint, eventWindow: NSWindow?) {
        guard let panel, panel.isVisible else { return }
        if !Self.shouldDismissPanel(
            at: screenPoint,
            panelFrame: panel.frame,
            panel: panel,
            eventWindow: eventWindow,
            ignoredWindow: statusItem?.button?.window
        ) {
            return
        }
        Diagnostics.record("result_panel_outside_click", trace: controller.inputTrace)
        closeVisibleResult(trigger: "outside_click")
    }

    static func shouldDismissPanel(
        at screenPoint: NSPoint,
        panelFrame: NSRect,
        panel: NSWindow?,
        eventWindow: NSWindow?,
        ignoredWindow: NSWindow? = nil
    ) -> Bool {
        if let eventWindow {
            if eventWindow === panel || eventWindow === ignoredWindow { return false }
            if eventWindow.level == .popUpMenu { return false }
        }
        return !panelFrame.contains(screenPoint)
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
    @ObservedObject var controller: VoiceController
    let state: VoiceController.Presentation
    let selectLanguage: (TranslationLanguage) -> Void
    let finish: () -> Void
    let close: () -> Void
    let retry: () -> Void
    let replace: () -> Void
    let settings: () -> Void
    @State private var copied = false

    var body: some View {
        switch state {
        case .idle, .menuResult:
            EmptyView()
        case .busy(_, _, let started):
            OperatingCapsuleStack(
                action: controller.activeAction,
                level: controller.audioLevel,
                isRecording: started != nil,
                language: controller.translateBannerLanguage,
                languages: controller.settings.targetLanguages,
                languageTitle: { controller.displayTitle(for: $0) },
                selectLanguage: selectLanguage,
                finish: finish,
                cancel: close
            )
            .padding(6)
        case .result(let result):
            if let text = result.text {
                richResultCard(result, text: text)
            } else {
                compactToastCard(result)
            }
        }
    }

    private func richResultCard(_ result: VoiceController.Result, text: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(red: 0.22, green: 0.82, blue: 0.68).opacity(0.16))
                        .frame(width: 28, height: 28)
                    Image(systemName: resultIcon(for: result))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(red: 0.36, green: 0.90, blue: 0.76))
                }
                .accessibilityHidden(true)

                Text(result.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.96))

                Spacer()

                if !result.detail.isEmpty {
                    Text(result.detail)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.50))
                        .lineLimit(1)
                }

                closeButton
            }

            ViewThatFits(in: .vertical) {
                Text(text)
                    .font(.system(size: 14.5))
                    .lineSpacing(5.5)
                    .foregroundStyle(Color.white.opacity(0.93))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, minHeight: 72, alignment: .topLeading)
                ScrollView {
                    Text(text)
                        .font(.system(size: 14.5))
                        .lineSpacing(5.5)
                        .foregroundStyle(Color.white.opacity(0.93))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            .frame(maxHeight: 380, alignment: .topLeading)
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.055))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.8)
            }

            HStack(spacing: 10) {
                Button {
                    if copyText(text) {
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.8))
                            copied = false
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 12, weight: .semibold))
                        Text(copied ? "已复制" : "复制")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(copied ? Color(red: 0.38, green: 0.92, blue: 0.72) : Color.white.opacity(0.90))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(
                        Capsule()
                            .fill(copied ? Color(red: 0.20, green: 0.72, blue: 0.54).opacity(0.20) : Color.white.opacity(0.10))
                    )
                    .overlay {
                        Capsule()
                            .strokeBorder(copied ? Color(red: 0.38, green: 0.92, blue: 0.72).opacity(0.45) : Color.white.opacity(0.12), lineWidth: 0.8)
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                if let title = result.retryTitle {
                    pillActionButton(title, prominent: false, action: retry)
                }
                if let url = result.searchURL {
                    pillActionButton("在浏览器中搜索", icon: "safari", prominent: true) {
                        NSWorkspace.shared.open(url)
                    }
                }
                if result.canReplace {
                    pillActionButton("替换选区", icon: "arrow.triangle.2.circlepath", prominent: true, action: replace)
                }
                if result.needsSetup {
                    pillActionButton("打开设置", icon: "gearshape", prominent: true, action: settings)
                }
            }
        }
        .padding(18)
        .frame(width: 520)
        .fixedSize(horizontal: true, vertical: true)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(red: 0.08, green: 0.09, blue: 0.115).opacity(0.96))
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.05), Color.clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        }
    }

    private func compactToastCard(_ result: VoiceController.Result) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: result.needsSetup ? "exclamationmark.circle.fill" : "waveform")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(result.needsSetup ? Color.orange : Color(red: 0.36, green: 0.90, blue: 0.76))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(result.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.95))
                    if !result.detail.isEmpty {
                        Text(result.detail)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.white.opacity(0.58))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                closeButton
            }
            if result.retryTitle != nil || result.needsSetup {
                HStack(spacing: 8) {
                    Spacer()
                    if let title = result.retryTitle {
                        pillActionButton(title, prominent: false, action: retry)
                    }
                    if result.needsSetup {
                        pillActionButton("打开设置", icon: "gearshape", prominent: true, action: settings)
                    }
                }
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
        .frame(width: 348)
        .fixedSize(horizontal: true, vertical: true)
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(Color(red: 0.075, green: 0.085, blue: 0.11).opacity(0.96))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.white.opacity(0.15), lineWidth: 1)
        }
    }

    private var closeButton: some View {
        Button(action: close) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.68))
                .frame(width: 24, height: 24)
                .background(Color.white.opacity(0.10), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("关闭")
    }

    private func pillActionButton(
        _ title: String,
        icon: String? = nil,
        prominent: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(prominent ? Color.black.opacity(0.9) : Color.white.opacity(0.9))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                Capsule()
                    .fill(prominent ? Color.white : Color.white.opacity(0.11))
            )
            .overlay {
                if !prominent {
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func resultIcon(for result: VoiceController.Result) -> String {
        if result.searchURL != nil { return "magnifyingglass" }
        if result.canReplace { return "wand.and.stars" }
        if result.title.contains("回答") { return "sparkles" }
        return "waveform"
    }
}

/// Sculpted obsidian-glass floating capsule inspired by Typeless and macOS Dynamic Island.
private struct OperatingCapsuleStack: View {
    let action: VoiceAction?
    let level: Double
    let isRecording: Bool
    let language: TranslationLanguage?
    let languages: [TranslationLanguage]
    let languageTitle: (TranslationLanguage) -> String
    let selectLanguage: (TranslationLanguage) -> Void
    let finish: () -> Void
    let cancel: () -> Void

    private var accentGlow: Color {
        switch action {
        case .translate: Color(red: 0.24, green: 0.50, blue: 1.0)    // Typeless sapphire blue
        case .rewrite: Color(red: 0.96, green: 0.62, blue: 0.22)     // Warm amber
        case .ask: Color(red: 0.52, green: 0.46, blue: 1.0)          // Soft indigo
        case .dictate, .none: Color(red: 0.30, green: 0.84, blue: 0.74) // Shengluo jade-mint signature
        }
    }

    private var isTranslatingMode: Bool { language != nil }

    var body: some View {
        VStack(spacing: 6) {
            if let language {
                translationBanner(selected: language)
            }
            operatingPill
        }
    }

    private func translationBanner(selected: TranslationLanguage) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Circle()
                    .fill(accentGlow)
                    .frame(width: 5, height: 5)
                    .shadow(color: accentGlow.opacity(0.75), radius: 3)
                Text("翻译为")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.88))
            }

            if isRecording {
                Menu {
                    ForEach(languages) { item in
                        Button {
                            selectLanguage(item)
                        } label: {
                            if item == selected {
                                Label(languageTitle(item), systemImage: "checkmark")
                            } else {
                                Text(languageTitle(item))
                            }
                        }
                    }
                } label: {
                    languageSelectorLabel(languageTitle(selected))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            } else {
                languageSelectorLabel(languageTitle(selected))
            }
        }
        .padding(.leading, 11)
        .padding(.trailing, 5)
        .padding(.vertical, 4.5)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.11, green: 0.125, blue: 0.165).opacity(0.96),
                                Color(red: 0.055, green: 0.062, blue: 0.09).opacity(0.98)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        RadialGradient(
                            colors: [
                                accentGlow.opacity(0.32),
                                Color.clear
                            ],
                            center: .bottomLeading,
                            startRadius: 2,
                            endRadius: 96
                        )
                    )
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.26),
                            Color.white.opacity(0.08)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.85
                )
        }
    }

    private func languageSelectorLabel(_ title: String) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.95))
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.58))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 3.5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.white.opacity(0.11))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.7)
        }
    }

    private var operatingPill: some View {
        HStack(spacing: 9) {
            CapsuleCircleButton(
                systemImage: "xmark",
                iconSize: 9.0,
                isPrimary: false,
                helpText: "取消 (Esc)",
                accessibilityText: "取消",
                action: cancel
            )

            CapsuleWaveformView(
                level: level,
                isRecording: isRecording,
                tint: accentGlow
            )
            .frame(width: 54, height: 18)

            if isRecording {
                CapsuleCircleButton(
                    systemImage: "checkmark",
                    iconSize: 9.5,
                    isPrimary: true,
                    helpText: "完成录音",
                    accessibilityText: "完成录音",
                    action: finish
                )
            } else {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.white, Color(white: 0.88)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 23, height: 23)
                        .shadow(color: accentGlow.opacity(0.28), radius: 4, y: 1)
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.58)
                        .colorScheme(.light)
                }
                .accessibilityLabel("正在处理")
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 35)
        .background {
            ZStack {
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.11, green: 0.12, blue: 0.15).opacity(0.97),
                                Color(red: 0.035, green: 0.04, blue: 0.055).opacity(0.99)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                // Mode-aware ambient inner glow (stronger in translation mode, subtle jade-mint in dictation).
                Capsule()
                    .fill(
                        RadialGradient(
                            colors: [
                                accentGlow.opacity(isTranslatingMode ? 0.44 : (isRecording ? 0.18 + level * 0.20 : 0.16)),
                                Color.clear
                            ],
                            center: .center,
                            startRadius: 2,
                            endRadius: isTranslatingMode ? 56 : 44
                        )
                    )
                // Crisp subtle specular top sheen inside the glass rim.
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.11), Color.clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
                    .padding(1)
            }
        }
        .overlay {
            Capsule()
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.30),
                            Color.white.opacity(0.10),
                            accentGlow.opacity(isTranslatingMode ? 0.28 : 0.12)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.9
                )
        }
    }
}

/// Tactile circular button inside the operating capsule with hover and press feedback.
private struct CapsuleCircleButton: View {
    let systemImage: String
    let iconSize: CGFloat
    let isPrimary: Bool
    let helpText: String
    let accessibilityText: String
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                if isPrimary {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.white, Color(white: isHovering ? 0.96 : 0.88)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .shadow(color: Color.white.opacity(isHovering ? 0.35 : 0.16), radius: isHovering ? 5 : 2)
                } else {
                    Circle()
                        .fill(Color.white.opacity(isHovering ? 0.28 : 0.16))
                        .overlay {
                            Circle()
                                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6)
                        }
                }
                Image(systemName: systemImage)
                    .font(.system(size: iconSize, weight: .bold))
                    .foregroundStyle(isPrimary ? Color.black.opacity(0.88) : Color.white.opacity(0.92))
            }
            .frame(width: 23, height: 23)
            .scaleEffect(isHovering ? 1.05 : 1.0)
            .animation(.easeOut(duration: 0.14), value: isHovering)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(helpText)
        .accessibilityLabel(accessibilityText)
    }
}

/// Renders 9 crisp luminous soundwave bars when speaking, settling smoothly into calm dots when quiet,
/// and animating a gentle traveling pulse when transcribing/processing.
private struct CapsuleWaveformView: View {
    let level: Double
    let isRecording: Bool
    let tint: Color

    private let profile: [Double] = [0.30, 0.48, 0.68, 0.86, 1.0, 0.86, 0.68, 0.48, 0.30]

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.045)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3.6) {
                ForEach(0..<9, id: \.self) { index in
                    let height = barHeight(index: index, time: t)
                    let activeGlow = isRecording && level > 0.12
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(barOpacity(index: index, time: t)),
                                    (activeGlow ? tint : Color.white).opacity(barOpacity(index: index, time: t) * (activeGlow ? 0.92 : 0.88))
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 2.4, height: height)
                        .shadow(
                            color: activeGlow ? tint.opacity(0.45) : Color.clear,
                            radius: activeGlow ? 2.5 : 0
                        )
                }
            }
            .animation(.easeOut(duration: 0.09), value: level)
        }
        .accessibilityHidden(true)
    }

    private func barHeight(index: Int, time: Double) -> CGFloat {
        if isRecording {
            guard level > 0.045 else { return 2.4 }
            let wave = 0.78 + 0.22 * sin(time * 11.0 + Double(index) * 0.85)
            let scaled = min(max(level * 1.25, 0.12), 1.0) * profile[index] * wave
            return CGFloat(2.4 + scaled * 13.5)
        } else {
            let phase = sin(time * 5.2 - Double(index) * 0.55)
            let lift = max(0, phase)
            return CGFloat(2.4 + lift * 7.2 * profile[index])
        }
    }

    private func barOpacity(index: Int, time: Double) -> Double {
        if isRecording {
            return level > 0.045 ? 0.98 : 0.76
        } else {
            let phase = 0.5 + 0.5 * sin(time * 5.2 - Double(index) * 0.55)
            return 0.42 + 0.56 * phase
        }
    }
}
