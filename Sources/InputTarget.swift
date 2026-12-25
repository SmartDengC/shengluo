import AppKit
import ApplicationServices
import Carbon

@MainActor
struct InputTarget {
    enum Focus {
        case protected, unknown, safe(InputTarget?)
    }

    enum InsertionResult: Equatable {
        case inserted, dispatched, failed
    }

    private struct WindowPaste {
        let windowID: CGWindowID?
        let keyDownCount: UInt32
        let mouseDownCount: UInt32
        var stoppedByShortcut = false
    }

    let pid: pid_t
    private let element: AXUIElement?
    private let window: AXUIElement?
    private let role: String
    private let value: String
    private let range: NSRange?
    private let selectedText: String
    private let allowsPaste: Bool
    let isClipboardFallback: Bool
    private var windowPaste: WindowPaste? = nil
    private static var pasteInProgress = false

    var selection: String { selectedText }
    var isEditable: Bool { range != nil || isClipboardFallback }

    static func capture(includeReadOnly: Bool = false, logFailures: Bool = false,
                        trace: Diagnostics.InputTrace? = nil) -> Focus {
        let runningApp = NSWorkspace.shared.frontmostApplication
        func logFailure(_ check: String, _ detail: String = "") {
            guard logFailures else { return }
            Diagnostics.record("input_capture_failed \(diagnosticApplication(runningApp)) check=\(check)\(detail)",
                               trace: trace)
        }

        if IsSecureEventInputEnabled() {
            logFailure("secure_event_input_enabled")
            return .protected
        }
        guard AXIsProcessTrusted() else {
            logFailure("AXIsProcessTrusted")
            return .unknown
        }
        guard let runningApp else {
            logFailure("frontmost_application_unavailable")
            return .unknown
        }
        let pid = runningApp.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var appFocusError = "none"
        var focusedElement = axElement(app, kAXFocusedUIElementAttribute) { appFocusError = $0 }
        if focusedElement == nil {
            // Wake up lazy accessibility trees in Electron, Chromium, and cross-platform apps.
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            focusedElement = axElement(app, kAXFocusedUIElementAttribute) { appFocusError = $0 }
        }
        var systemFocusError = "none"
        if focusedElement == nil {
            let systemWide = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(systemWide, 0.35)
            if let candidate = axElement(systemWide, kAXFocusedUIElementAttribute, onFailure: { systemFocusError = $0 }) {
                var candidatePID: pid_t = 0
                let status = AXUIElementGetPid(candidate, &candidatePID)
                if status == .success, candidatePID == pid {
                    focusedElement = candidate
                } else {
                    systemFocusError = status == .success ? "pid_mismatch" : String(status.rawValue)
                }
            }
        }
        guard let element = focusedElement else {
            logFailure("AXFocusedUIElement", " app_ax=\(appFocusError) system_ax=\(systemFocusError)")
            return .unknown
        }
        var elementPID: pid_t = 0
        let pidStatus = AXUIElementGetPid(element, &elementPID)
        guard pidStatus == .success, elementPID == pid else {
            logFailure("AXUIElementGetPid", pidStatus == .success ? " reason=pid_mismatch" : " ax=\(pidStatus.rawValue)")
            return .unknown
        }
        var roleError = "unexpected_type"
        guard let role = read(element, kAXRoleAttribute, onFailure: { roleError = $0 }) as? String else {
            logFailure("AXRole", " ax=\(roleError)")
            return .unknown
        }

        if isProtected(element) {
            logFailure("protected_focus")
            return .protected
        }
        var windowError = "none"
        let window = axElement(app, kAXFocusedWindowAttribute) { windowError = $0 }
        let editor = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role)
        var valueError = "unexpected_type"
        if let window, editor, let value = editorValue(element, onFailure: { valueError = $0 }) {
            let valueSettable = settable(element, kAXValueAttribute)
            let allowsPaste = canPaste(element, within: window, valueSettable: valueSettable)
            let canFillEmpty = !includeReadOnly && valueSettable && role == kAXTextAreaRole && value.isEmpty
            var rangeError = "unexpected_type"
            let range = selectedRange(element, onFailure: { rangeError = $0 }) ??
                (canFillEmpty ? NSRange(location: 0, length: 0) : nil)
            if let range {
                if let text = selectedText(in: value, range: range) {
                    if canSetText(element, role: role) || canFillEmpty || allowsPaste {
                        return .safe(InputTarget(pid: pid, element: element, window: window, role: role,
                                                 value: value, range: range, selectedText: text,
                                                 allowsPaste: allowsPaste, isClipboardFallback: false))
                    }
                    if logFailures {
                        let attributes = [kAXSelectedTextAttribute, kAXValueAttribute, kAXSelectedTextRangeAttribute]
                        let statuses = attributes.map { attribute in
                            var writable = DarwinBoolean(false)
                            let status = AXUIElementIsAttributeSettable(element, attribute as CFString, &writable)
                            return "\(attribute)=\(status == .success ? String(writable.boolValue) : String(status.rawValue))"
                        }.joined(separator: " ")
                        logFailure("editor_write_capability", " role=\(role) \(statuses) paste_eligible=\(allowsPaste)")
                    }
                } else {
                    logFailure("AXSelectedTextRange", " reason=outside_text_boundaries role=\(role)")
                }
            } else {
                logFailure("AXSelectedTextRange", " ax=\(rangeError) role=\(role)")
            }
        } else if window == nil {
            logFailure("AXFocusedWindow", " ax=\(windowError) role=\(role)")
        } else if !editor {
            logFailure("AXRole", " reason=unsupported_editor_role role=\(role)")
        } else {
            logFailure("AXValue", " ax=\(valueError) role=\(role)")
        }
        guard includeReadOnly else { return .safe(nil) }

        AXUIElementSetMessagingTimeout(app, 0.5)
        var provider: AXUIElement? = element
        for _ in 0..<10 {
            guard let current = provider else { break }
            if let text = read(current, kAXSelectedTextAttribute) as? String, !text.isEmpty, !isProtected(current) {
                return .safe(InputTarget(pid: pid, element: current, window: window, role: role,
                                         value: "", range: nil, selectedText: text,
                                         allowsPaste: false, isClipboardFallback: false))
            }
            if let window, CFEqual(current, window) { break }
            provider = axElement(current, kAXParentAttribute)
        }
        return .safe(nil)
    }

    /// Fallback selection capture via simulated Cmd+C (restoring clipboard immediately)
    /// for apps like WeChat 4.x / Qt / custom editors that do not expose AX selection attributes.
    static func captureSelectionByCopy() async -> InputTarget? {
        guard !IsSecureEventInputEnabled(), AXIsProcessTrusted(), !pasteInProgress,
              let runningApp = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = runningApp.processIdentifier
        guard pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        if let focused = axElement(app, kAXFocusedUIElementAttribute), isProtected(focused) {
            return nil
        }
        let window = axElement(app, kAXFocusedWindowAttribute)

        let pasteboard = NSPasteboard.general
        guard let snapshot = ClipboardSnapshot(pasteboard) else { return nil }
        let source = CGEventSource(stateID: .privateState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false) else {
            return nil
        }

        pasteInProgress = true
        defer { pasteInProgress = false }

        pasteboard.clearContents()
        let baseline = pasteboard.changeCount
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)

        var copied: String?
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(15))
            if pasteboard.changeCount != baseline {
                copied = pasteboard.string(forType: .string)
                break
            }
        }
        snapshot.restore(to: pasteboard, ifUnchangedSince: pasteboard.changeCount)

        guard let text = copied, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return InputTarget(
            pid: pid, element: nil, window: window, role: "",
            value: "", range: nil, selectedText: text,
            allowsPaste: true, isClipboardFallback: true
        )
    }

    static func captureWeChatWindow(_ runningApp: NSRunningApplication?) -> InputTarget? {
        guard let runningApp, runningApp.bundleIdentifier == "com.tencent.xinWeChat", AXIsProcessTrusted(),
              isFrontmost(runningApp.processIdentifier) else { return nil }
        let pid = runningApp.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        // Only use this fallback when WeChat exposes no focused AX element.
        guard axElement(app, kAXFocusedUIElementAttribute) == nil else { return nil }
        let window = axElement(app, kAXFocusedWindowAttribute)
        let windowID = frontWindowID(pid: pid)
        guard window != nil || windowID != nil else { return nil }
        return InputTarget(pid: pid, element: nil, window: window, role: "",
                           value: "", range: nil, selectedText: "", allowsPaste: true, isClipboardFallback: true,
                           windowPaste: WindowPaste(windowID: windowID, keyDownCount: eventCount(.keyDown),
                                                    mouseDownCount: mouseDownCount()))
    }

    private static func frontWindowID(pid: pid_t) -> CGWindowID? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        return windows.first {
            ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
        }?[kCGWindowNumber as String] as? CGWindowID
    }

    private static func eventCount(_ type: CGEventType) -> UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: type)
    }

    private static func mouseDownCount() -> UInt32 {
        eventCount(.leftMouseDown) &+ eventCount(.rightMouseDown) &+ eventCount(.otherMouseDown)
    }

    /// Paste-based target for apps (WeChat, QQ, other Qt/custom-drawn editors) whose input box
    /// does not expose accessibility text attributes. The text is inserted with Cmd+V into
    /// whatever input currently has keyboard focus in the frontmost app.
    static func pasteFallback() -> InputTarget? {
        guard !IsSecureEventInputEnabled(), AXIsProcessTrusted(),
              let runningApp = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = runningApp.processIdentifier
        guard pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        if let focused = axElement(app, kAXFocusedUIElementAttribute), isProtected(focused) { return nil }
        let window = axElement(app, kAXFocusedWindowAttribute)
        return InputTarget(pid: pid, element: nil, window: window, role: "",
                           value: "", range: nil, selectedText: "",
                           allowsPaste: true, isClipboardFallback: true)
    }

    func isStillFrontmostWindow() -> Bool {
        frontmostWindowFailure() == nil
    }

    mutating func noteRecordingStoppedByShortcut() {
        windowPaste?.stoppedByShortcut = true
    }

    static func windowPasteKeyboardFailure(keyDowns: UInt32, stoppedByShortcut: Bool) -> String? {
        // Window Server can account for the start shortcut after target capture.
        // The stop shortcut gets its own allowance only after its callback runs.
        let allowed: UInt32 = stoppedByShortcut ? 2 : 1
        return keyDowns <= allowed ? nil : "keyboard_activity key_downs=\(keyDowns) allowed=\(allowed)"
    }

    func frontmostWindowFailure(checkKeyboard: Bool = true) -> String? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            return "frontmost_application_changed"
        }
        guard !IsSecureEventInputEnabled() else { return "secure_event_input_enabled" }
        if let windowPaste {
            if let windowID = windowPaste.windowID {
                guard let currentWindowID = Self.frontWindowID(pid: pid) else { return "onscreen_window_unavailable" }
                guard currentWindowID == windowID else { return "onscreen_window_changed" }
            }
            let clicks = Self.mouseDownCount() &- windowPaste.mouseDownCount
            guard clicks == 0 else { return "mouse_activity clicks=\(clicks)" }
            if checkKeyboard {
                let keyDowns = Self.eventCount(.keyDown) &- windowPaste.keyDownCount
                if let failure = Self.windowPasteKeyboardFailure(keyDowns: keyDowns,
                                                                stoppedByShortcut: windowPaste.stoppedByShortcut) {
                    return failure
                }
            }
        }
        guard let window else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let focusedWindow = Self.axElement(app, kAXFocusedWindowAttribute) else {
            return windowPaste == nil || windowPaste?.windowID != nil ? nil : "AXFocusedWindow_unavailable"
        }
        return CFEqual(window, focusedWindow) ? nil : "AXFocusedWindow_changed"
    }

    static func selectedText(in value: String, range: NSRange) -> String? {
        guard let valid = validatedRange(range, in: value) else { return nil }
        return String(value[valid])
    }

    private static func validatedRange(_ range: NSRange, in value: String) -> Range<String.Index>? {
        let utf16 = value.utf16
        let length = utf16.count
        guard range.location >= 0, range.length >= 0, range.location <= length,
              range.length <= length - range.location else { return nil }
        let start = utf16.index(utf16.startIndex, offsetBy: range.location)
        let end = utf16.index(start, offsetBy: range.length)
        // Foundation may round a UTF-16 offset inside a surrogate pair to a whole character.
        func boundary(_ index: String.UTF16View.Index) -> String.Index? {
            if index != utf16.endIndex, (0xDC00...0xDFFF).contains(utf16[index]) { return nil }
            return index.samePosition(in: value)
        }
        guard let lower = boundary(start), let upper = boundary(end) else { return nil }
        return lower..<upper
    }

    func matches(_ current: InputTarget) -> Bool {
        mismatch(with: current) == nil
    }

    func mismatch(with current: InputTarget) -> String? {
        guard pid == current.pid else { return "application_changed" }
        if isClipboardFallback || current.isClipboardFallback {
            if let window, let currentWindow = current.window, !CFEqual(window, currentWindow) {
                return "focused_window_changed"
            }
            return nil
        }
        guard isEditable, current.isEditable else { return "editor_unavailable" }
        guard let window, let currentWindow = current.window, CFEqual(window, currentWindow) else {
            return "focused_window_changed"
        }
        guard let element, let currentElement = current.element, CFEqual(element, currentElement) else {
            return "focused_element_changed"
        }
        guard range == current.range else { return "selected_range_changed" }
        return value.utf16.elementsEqual(current.value.utf16) ? nil : "editor_value_changed"
    }

    var diagnosticApplication: String {
        Self.diagnosticApplication(NSRunningApplication(processIdentifier: pid), fallbackPID: pid)
    }

    static func diagnosticApplication(_ app: NSRunningApplication?, fallbackPID: pid_t = 0, prefix: String = "") -> String {
        "\(prefix)app=\(app?.bundleIdentifier ?? "unknown") \(prefix)pid=\(app?.processIdentifier ?? fallbackPID)"
    }

    func insertedText(_ text: String) -> InsertedText? {
        Self.edit(value, range: range, with: text)
    }

    static func edit(_ value: String, range: NSRange?, with text: String) -> InsertedText? {
        guard let range, let indices = validatedRange(range, in: value) else { return nil }
        return InsertedText(prefix: String(value[..<indices.lowerBound]), inserted: text,
                            suffix: String(value[indices.upperBound...]))
    }

    func currentValue() -> String? {
        guard isEditable, !isClipboardFallback, let window, let element,
              Self.isFrontmost(pid), AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let focusedWindow = Self.axElement(app, kAXFocusedWindowAttribute), CFEqual(window, focusedWindow),
              let focused = Self.axElement(app, kAXFocusedUIElementAttribute), CFEqual(element, focused),
              !Self.isProtected(focused) else { return nil }
        return Self.editorValue(focused)
    }

    func replace(with text: String) -> Bool {
        guard let range, let element, let window else { return false }
        if Self.settable(element, kAXSelectedTextAttribute) {
            guard case .safe(let current?) = Self.capture(), matches(current),
                  Self.isFrontmost(pid) else { return false }
            return AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
        }
        // Setting a complete value is limited to single-line fields to preserve rich-text editors.
        guard role == kAXTextFieldRole, !text.contains(where: \.isNewline),
              Self.settable(element, kAXValueAttribute),
              Self.settable(element, kAXSelectedTextRangeAttribute),
              case .safe(let confirmed?) = Self.capture(), matches(confirmed), Self.isFrontmost(pid) else { return false }
        guard let replacement = insertedText(text)?.value else { return false }
        guard AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, replacement as CFString) == .success else {
            return false
        }
        if case .safe(let updated?) = Self.capture(), pid == updated.pid,
           let updatedWindow = updated.window, let updatedElement = updated.element,
           CFEqual(window, updatedWindow), CFEqual(element, updatedElement),
           updated.value.utf16.elementsEqual(replacement.utf16) {
            var caret = CFRange(location: range.location + text.utf16.count, length: 0)
            if let position = AXValueCreate(.cfRange, &caret) {
                AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, position)
            }
        }
        return true
    }

    func insert(_ text: String, trace: Diagnostics.InputTrace? = nil) async -> InsertionResult {
        if isClipboardFallback {
            guard await pasteDirect(text, trace: trace) else { return .failed }
            return windowPaste == nil ? .inserted : .dispatched
        }
        // Rich web editors may accept AXValue without committing the edit to
        // their document model. Pasting goes through their normal input events.
        if allowsPaste, let inserted = await pasteIntoEditor(text, trace: trace) { return inserted ? .inserted : .failed }
        if let element, role == kAXTextAreaRole, value.isEmpty, Self.settable(element, kAXValueAttribute),
           case .safe(let current?) = Self.capture(), matches(current), Self.isFrontmost(pid),
           AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, text as CFString) == .success {
            // Web editors can apply AXValue asynchronously. Avoid issuing a second write.
            let verified = await verifyInsertion(InsertedText(prefix: "", inserted: text, suffix: ""), trace: trace)
            Diagnostics.record(verified ? "input_ax_value_verified" : "input_ax_value_unverified", trace: trace)
            return verified ? .inserted : .failed
        }
        return replace(with: text) ? .inserted : .failed
    }

    // Nil means no event was sent, so a direct accessibility write is still safe.
    private func pasteIntoEditor(_ text: String, trace: Diagnostics.InputTrace?) async -> Bool? {
        let source = CGEventSource(stateID: .privateState)
        guard !Self.pasteInProgress, let expected = insertedText(text),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else { return nil }
        let pasteboard = NSPasteboard.general
        guard let clipboard = ClipboardSnapshot(pasteboard), !Task.isCancelled,
              case .safe(let current?) = Self.capture(), current.allowsPaste, matches(current), Self.isFrontmost(pid),
              pasteboard.changeCount == clipboard.changeCount else { return nil }

        Self.pasteInProgress = true
        defer { Self.pasteInProgress = false }
        pasteboard.clearContents()
        let written = pasteboard.setString(text, forType: .string)
        let changeCount = pasteboard.changeCount
        defer { clipboard.restore(to: pasteboard, ifUnchangedSince: changeCount) }
        guard written, !Task.isCancelled,
              case .safe(let confirmed?) = Self.capture(), matches(confirmed),
              Self.isFrontmost(pid), pasteboard.changeCount == changeCount else { return nil }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)

        // Keep the text available until the target consumes the paste event.
        let verified = await verifyInsertion(expected, trace: trace)
        Diagnostics.record(verified ? "input_paste_verified" : "input_paste_unverified", trace: trace)
        return verified
    }

    private func pasteDirect(_ text: String, trace: Diagnostics.InputTrace?) async -> Bool {
        func blocked(_ reason: String, phase: String = "prepare") -> Bool {
            Diagnostics.record("input_paste_blocked phase=\(phase) reason=\(reason)", trace: trace)
            return false
        }
        guard !Self.pasteInProgress else { return blocked("another_paste_in_progress") }
        if let reason = frontmostWindowFailure() { return blocked(reason) }
        guard AXIsProcessTrusted() else { return blocked("accessibility_permission_missing") }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        if let focused = Self.axElement(app, kAXFocusedUIElementAttribute), Self.isProtected(focused) {
            return blocked("protected_focus")
        }
        let source = CGEventSource(stateID: .privateState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else {
            return blocked("keyboard_event_unavailable")
        }
        let pasteboard = NSPasteboard.general
        guard let clipboard = ClipboardSnapshot(pasteboard) else { return blocked("clipboard_snapshot_unavailable") }
        guard !Task.isCancelled else { return blocked("cancelled") }

        Self.pasteInProgress = true
        defer { Self.pasteInProgress = false }
        pasteboard.clearContents()
        let written = pasteboard.setString(text, forType: .string)
        let changeCount = pasteboard.changeCount
        defer { clipboard.restore(to: pasteboard, ifUnchangedSince: changeCount) }
        guard written else { return blocked("clipboard_write_failed", phase: "dispatch") }
        guard !Task.isCancelled else { return blocked("cancelled", phase: "dispatch") }
        if let reason = frontmostWindowFailure() { return blocked(reason, phase: "dispatch") }
        guard pasteboard.changeCount == changeCount else { return blocked("clipboard_changed", phase: "dispatch") }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        try? await Task.sleep(for: windowPaste == nil ? .milliseconds(160) : .milliseconds(350))
        if windowPaste != nil { Diagnostics.record("input_paste_dispatched", trace: trace) }
        return true
    }

    private func verifyInsertion(_ expected: InsertedText, trace: Diagnostics.InputTrace?) async -> Bool {
        let webTextArea = allowsPaste && role == kAXTextAreaRole
        var readValue = false
        for _ in 0..<15 {
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled, Self.isFrontmost(pid) else { return false }
            // Pasting can move the focused accessibility node within a rich editor.
            // Verify the captured element itself in the original frontmost window.
            guard let element, window != nil, isStillFrontmostWindow(), !Self.isProtected(element) else { continue }
            let updated = Self.editorValue(element)
            if let updated {
                readValue = true
                if Self.insertionMatches(updated, expected: expected.value, webTextArea: webTextArea) { return true }
            }
            if webTextArea, let range, let caret = Self.selectedRange(element),
               let insertedRange = Self.insertionReadbackRange(start: range.location,
                                                              caret: caret, text: expected.inserted),
               Self.selectedText(in: value, range: insertedRange) != expected.inserted {
                if let updated, let segment = Self.selectedText(in: updated, range: insertedRange),
                   Self.insertionMatches(segment, expected: expected.inserted, webTextArea: true) { return true }
                if let segment = Self.stringForRange(insertedRange, on: element),
                   Self.insertionMatches(segment, expected: expected.inserted, webTextArea: true) { return true }
            }
        }
        let reason = readValue ? "editor_value_mismatch" : "editor_value_unavailable"
        Diagnostics.record("input_verification_failed reason=\(reason)", trace: trace)
        return false
    }

    static func insertionReadbackRange(start: Int, caret: NSRange, text: String) -> NSRange? {
        guard !text.isEmpty, start >= 0, caret.length == 0, caret.location > start,
              caret.location != NSNotFound, caret.location - start == text.utf16.count else { return nil }
        return NSRange(location: start, length: caret.location - start)
    }

    private static func stringForRange(_ range: NSRange, on element: AXUIElement) -> String? {
        var bounds = CFRange(location: range.location, length: range.length)
        guard let argument = AXValueCreate(.cfRange, &bounds) else { return nil }
        var value: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(
            element, kAXStringForRangeParameterizedAttribute as CFString, argument, &value
        )
        guard status == .success else { return nil }
        return value as? String
    }

    static func insertionMatches(_ value: String, expected: String, webTextArea: Bool) -> Bool {
        if value.utf16.elementsEqual(expected.utf16) { return true }
        guard webTextArea else { return false }

        func normalized(_ text: String) -> String {
            text.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\u{00A0}", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{200B}\u{FEFF}")))
        }

        let expected = normalized(expected)
        return !expected.isEmpty && normalized(value).utf16.elementsEqual(expected.utf16)
    }

    func observeChanges(_ invalidate: @escaping () -> Void) -> InputObserver? {
        guard let element else { return nil }
        return InputObserver(pid: pid, element: element, invalidate: invalidate)
    }

    private static func isFrontmost(_ pid: pid_t) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && !IsSecureEventInputEnabled()
    }

    private static func isProtected(_ element: AXUIElement) -> Bool {
        var candidate: AXUIElement? = element
        for _ in 0..<10 {
            guard let current = candidate else { break }
            if read(current, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole
                || read(current, "AXProtectedContent") as? Bool == true { return true }
            let role = read(current, kAXRoleAttribute) as? String
            if role == kAXWindowRole || role == kAXApplicationRole { break }
            candidate = axElement(current, kAXParentAttribute)
        }
        return IsSecureEventInputEnabled()
    }

    private static func read(_ element: AXUIElement, _ attribute: String,
                             onFailure: ((String) -> Void)? = nil) -> CFTypeRef? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success, let value else {
            onFailure?(status == .success ? "no_value" : String(status.rawValue))
            return nil
        }
        return value
    }

    private static func axElement(_ element: AXUIElement, _ attribute: String,
                                  onFailure: ((String) -> Void)? = nil) -> AXUIElement? {
        guard let value = read(element, attribute, onFailure: onFailure) else { return nil }
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else {
            onFailure?("unexpected_type")
            return nil
        }
        return (value as! AXUIElement)
    }

    private static func selectedRange(_ element: AXUIElement, onFailure: ((String) -> Void)? = nil) -> NSRange? {
        guard let value = read(element, kAXSelectedTextRangeAttribute, onFailure: onFailure),
              CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    private static func editorValue(_ element: AXUIElement, onFailure: ((String) -> Void)? = nil) -> String? {
        let value = read(element, kAXValueAttribute, onFailure: onFailure) as? String
        if (value == nil || value == read(element, kAXPlaceholderValueAttribute) as? String),
           read(element, kAXNumberOfCharactersAttribute) as? Int == 0 {
            return ""
        }
        return value
    }

    private static func canSetText(_ element: AXUIElement, role: String) -> Bool {
        settable(element, kAXSelectedTextAttribute) ||
            (role == kAXTextFieldRole && settable(element, kAXValueAttribute) &&
             settable(element, kAXSelectedTextRangeAttribute))
    }

    private static func canPaste(_ element: AXUIElement, within window: AXUIElement, valueSettable: Bool) -> Bool {
        guard read(element, kAXEnabledAttribute) as? Bool != false else { return false }
        if axElement(element, "AXEditableAncestor") != nil { return true }
        // Chromium also exposes a writable selection range on editable web controls.
        guard valueSettable || settable(element, kAXSelectedTextRangeAttribute) else { return false }
        var ancestor = axElement(element, kAXParentAttribute)
        for _ in 0..<20 {
            guard let current = ancestor, !CFEqual(current, window) else { break }
            if read(current, kAXRoleAttribute) as? String == "AXWebArea" { return true }
            ancestor = axElement(current, kAXParentAttribute)
        }
        return false
    }

    private static func settable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
    }
}

@MainActor
struct ClipboardSnapshot {
    let changeCount: Int
    private let items: [NSPasteboardItem]

    init?(_ pasteboard: NSPasteboard) {
        changeCount = pasteboard.changeCount
        var copies: [NSPasteboardItem] = []
        for item in pasteboard.pasteboardItems ?? [] {
            let copy = NSPasteboardItem()
            var copiedAny = false
            for type in item.types where Self.isValidUTI(type.rawValue) {
                if let data = item.data(forType: type), copy.setData(data, forType: type) {
                    copiedAny = true
                }
            }
            if copiedAny {
                copies.append(copy)
            } else if !item.types.isEmpty {
                return nil
            }
        }
        guard pasteboard.changeCount == changeCount else { return nil }
        items = copies
    }

    private static func isValidUTI(_ raw: String) -> Bool {
        !raw.isEmpty && raw.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }
    }

    func restore(to pasteboard: NSPasteboard, ifUnchangedSince changeCount: Int) {
        guard pasteboard.changeCount == changeCount else { return }
        pasteboard.clearContents()
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }
}

@MainActor
final class InputObserver {
    private let source: CFRunLoopSource
    private let observer: AXObserver
    private let invalidate: () -> Void

    init?(pid: pid_t, element: AXUIElement, invalidate: @escaping () -> Void) {
        var observer: AXObserver?
        let status = AXObserverCreate(pid, { _, _, _, context in
            guard let context else { return }
            MainActor.assumeIsolated {
                Unmanaged<InputObserver>.fromOpaque(context).takeUnretainedValue().invalidate()
            }
        }, &observer)
        guard status == .success, let observer else { return nil }
        self.observer = observer
        self.invalidate = invalidate
        source = AXObserverGetRunLoopSource(observer)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        let context = Unmanaged.passUnretained(self).toOpaque()
        AXObserverAddNotification(observer, app, kAXFocusedUIElementChangedNotification as CFString, context)
        AXObserverAddNotification(observer, app, kAXFocusedWindowChangedNotification as CFString, context)
        AXObserverAddNotification(observer, element, kAXSelectedTextChangedNotification as CFString, context)
        AXObserverAddNotification(observer, element, kAXValueChangedNotification as CFString, context)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    func stop() { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
}
