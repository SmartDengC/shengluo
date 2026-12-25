import AppKit
import ApplicationServices
import Carbon

@MainActor
struct InputTarget {
    enum Focus {
        case protected, unknown, safe(InputTarget?)
    }

    let pid: pid_t
    private let element: AXUIElement
    private let window: AXUIElement
    private let role: String
    private let value: String
    private let range: NSRange?
    private let selectedText: String

    var selection: String { selectedText }
    var isEditable: Bool { range != nil }

    static func capture(includeReadOnly: Bool = false) -> Focus {
        if IsSecureEventInputEnabled() { return .protected }
        guard AXIsProcessTrusted(),
              let runningApp = NSWorkspace.shared.frontmostApplication else { return .unknown }
        let pid = runningApp.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var focusedElement = axElement(app, kAXFocusedUIElementAttribute)
        if focusedElement == nil {
            // Wake up lazy accessibility trees in Electron/Chromium apps (e.g. Antigravity, Codex, VS Code).
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            focusedElement = axElement(app, kAXFocusedUIElementAttribute)
        }
        guard let element = focusedElement else { return .unknown }
        var elementPID: pid_t = 0
        guard AXUIElementGetPid(element, &elementPID) == .success, elementPID == pid,
              let role = read(element, kAXRoleAttribute) as? String else { return .unknown }

        if isProtected(element) { return .protected }
        guard let window = axElement(app, kAXFocusedWindowAttribute) else { return .safe(nil) }
        let editor = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role)
        if editor, let value = read(element, kAXValueAttribute) as? String,
           let range = selectedRange(element), let text = selectedText(in: value, range: range),
           canSetText(element, role: role) {
            return .safe(InputTarget(pid: pid, element: element, window: window, role: role,
                                     value: value, range: range, selectedText: text))
        }
        guard includeReadOnly else { return .safe(nil) }

        AXUIElementSetMessagingTimeout(app, 0.5)
        var provider: AXUIElement? = element
        for _ in 0..<10 {
            guard let current = provider else { break }
            if let text = read(current, kAXSelectedTextAttribute) as? String, !text.isEmpty, !isProtected(current) {
                return .safe(InputTarget(pid: pid, element: current, window: window, role: role,
                                         value: "", range: nil, selectedText: text))
            }
            if CFEqual(current, window) { break }
            provider = axElement(current, kAXParentAttribute)
        }
        return .safe(nil)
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
        isEditable && current.isEditable && pid == current.pid &&
            CFEqual(window, current.window) && CFEqual(element, current.element) &&
            range == current.range && value.utf16.elementsEqual(current.value.utf16)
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
        guard isEditable, Self.isFrontmost(pid), AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let focusedWindow = Self.axElement(app, kAXFocusedWindowAttribute), CFEqual(window, focusedWindow),
              let focused = Self.axElement(app, kAXFocusedUIElementAttribute), CFEqual(element, focused),
              !Self.isProtected(focused) else { return nil }
        return Self.read(focused, kAXValueAttribute) as? String
    }

    func replace(with text: String) -> Bool {
        guard let range else { return false }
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
           CFEqual(window, updated.window), CFEqual(element, updated.element),
           updated.value.utf16.elementsEqual(replacement.utf16) {
            var caret = CFRange(location: range.location + text.utf16.count, length: 0)
            if let position = AXValueCreate(.cfRange, &caret) {
                AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, position)
            }
        }
        return true
    }

    func observeChanges(_ invalidate: @escaping () -> Void) -> InputObserver? {
        InputObserver(pid: pid, element: element, invalidate: invalidate)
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

    private static func read(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    private static func axElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = read(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func selectedRange(_ element: AXUIElement) -> NSRange? {
        guard let value = read(element, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    private static func canSetText(_ element: AXUIElement, role: String) -> Bool {
        settable(element, kAXSelectedTextAttribute) ||
            (role == kAXTextFieldRole && settable(element, kAXValueAttribute) &&
             settable(element, kAXSelectedTextRangeAttribute))
    }

    private static func settable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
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
