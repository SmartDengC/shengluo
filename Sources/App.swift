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
    private var panelShowsCapsule = false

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

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        openSettings()
        return true
    }

    @objc private func openSettings() {
        controller.refreshPermissions()
        controller.settings.pruneHistory()
        let activeScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        if settingsWindow == nil {
            let view = SettingsView(controller: controller, settings: controller.settings)
            let hosting = NSHostingController(rootView: view)
            let window = NSWindow(contentViewController: hosting)
            window.title = "声落设置"
            window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.canHide = false
            window.hidesOnDeactivate = false
            window.collectionBehavior = [.moveToActiveSpace]
            window.delegate = self
            window.setContentSize(NSSize(width: 780, height: 580))
            hosting.view.layoutSubtreeIfNeeded()
            Self.centerWindow(window, on: activeScreen)
            settingsWindow = window
        }
        guard let window = settingsWindow else { return }
        if !window.isVisible {
            window.contentView?.layoutSubtreeIfNeeded()
            Self.centerWindow(window, on: activeScreen)
        }
        NSApp.setActivationPolicy(.regular)
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.unhideWithoutActivation()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        NSApp.activate()
        // When opened from a status-bar NSMenu during the .accessory -> .regular transition,
        // re-assert frontmost ordering after menu tracking completes.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.settingsWindow === window,
                  window.isVisible, !NSApp.isHidden,
                  NSApp.activationPolicy() == .regular else { return }
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        }
    }

    static func centeredOrigin(windowSize: NSSize, in visibleFrame: NSRect) -> NSPoint {
        NSPoint(
            x: (visibleFrame.midX - windowSize.width / 2).rounded(),
            y: (visibleFrame.midY - windowSize.height / 2).rounded()
        )
    }

    private static func centerWindow(_ window: NSWindow, on screen: NSScreen?) {
        guard let area = (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else {
            window.center()
            return
        }
        window.setFrameOrigin(centeredOrigin(windowSize: window.frame.size, in: area))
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
            panelShowsCapsule = false
            removeOutsideClickMonitors()
            let wasVisible = panel?.isVisible == true
            panel?.orderOut(nil)
            panel?.contentView = nil
            if wasVisible {
                Diagnostics.record("voice_panel_hidden trigger=\(trigger)", trace: controller.inputTrace)
            }
            return
        }

        // Preparing and recording share one capsule. Replacing the panel here resizes and flashes it.
        if panelShowsCapsule, case .busy = state, panel?.isVisible == true, panel?.contentView != nil {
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
            window.hasShadow = false
            window.hidesOnDeactivate = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel = window
        }

        let view = ResultView(
            controller: controller,
            state: state,
            selectLanguage: { [weak self] in self?.controller.selectRecordingLanguage($0) },
            finish: { [weak self] in self?.controller.finishActiveRecording() },
            close: { [weak self] in self?.closeVisibleResult(trigger: "close") },
            retry: { [weak self] in self?.controller.retryResult() },
            replace: { [weak self] in self?.controller.confirmReplacement() },
            settings: { [weak self] in
                self?.controller.dismiss()
                self?.openSettings()
            }
        )
        let hosting = PanelHostingView(rootView: view)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        let fitted = hosting.fittingSize
        let size = fitted.width > 2 && fitted.height > 2 ? fitted : window.frame.size
        window.setContentSize(size)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        if let area = screen?.visibleFrame {
            // Offset downward by shadow padding so the visible card rests 40pt above the screen bottom.
            let yOffset = max(0, 40 - FloatingPalette.shadowPadding)
            window.setFrameOrigin(NSPoint(x: area.midX - window.frame.width / 2, y: area.minY + yOffset))
        }
        window.orderFrontRegardless()
        if case .busy = state { panelShowsCapsule = true } else { panelShowsCapsule = false }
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
