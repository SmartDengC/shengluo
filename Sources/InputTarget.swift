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
    private let range: NSRange

    var selection: String { (value as NSString).substring(with: range) }

    static func capture() -> Focus {
        if IsSecureEventInputEnabled() { return .protected }
        guard AXIsProcessTrusted(),
              let runningApp = NSWorkspace.shared.frontmostApplication else { return .unknown }
        let pid = runningApp.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let element = axElement(app, kAXFocusedUIElementAttribute) else { return .unknown }
        var elementPID: pid_t = 0
        guard AXUIElementGetPid(element, &elementPID) == .success, elementPID == pid,
              let role = read(element, kAXRoleAttribute) as? String else { return .unknown }

        if isProtected(element) { return .protected }
        guard [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) else { return .safe(nil) }
        guard let window = axElement(app, kAXFocusedWindowAttribute),
              let value = read(element, kAXValueAttribute) as? String,
              let range = selectedRange(element),
              range.location >= 0, range.length >= 0,
              range.location <= value.utf16.count, range.length <= value.utf16.count - range.location,
              Range(range, in: value) != nil else { return .safe(nil) }
        return .safe(InputTarget(pid: pid, element: element, window: window, role: role, value: value, range: range))
    }

    func matches(_ current: InputTarget) -> Bool {
        pid == current.pid && CFEqual(window, current.window) && CFEqual(element, current.element)
            && range == current.range && value.utf16.elementsEqual(current.value.utf16)
    }

    func replace(with text: String) -> Bool {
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
        let replacement = (value as NSString).replacingCharacters(in: range, with: text)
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
