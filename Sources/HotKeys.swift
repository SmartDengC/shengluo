import AppKit
import Carbon

struct Shortcut: Codable, Equatable, Sendable {
    let keyCode: UInt32
    let modifiers: UInt32
    let keyLabel: String

    static let escape = Shortcut(keyCode: UInt32(kVK_Escape), modifiers: 0, keyLabel: "Esc")
    static let defaults: [VoiceAction: Shortcut] = [
        .dictate: Shortcut(keyCode: UInt32(kVK_ANSI_D), modifiers: UInt32(optionKey | shiftKey), keyLabel: "D"),
        .translate: Shortcut(keyCode: UInt32(kVK_ANSI_T), modifiers: UInt32(optionKey | shiftKey), keyLabel: "T"),
        .rewrite: Shortcut(keyCode: UInt32(kVK_ANSI_R), modifiers: UInt32(optionKey | shiftKey), keyLabel: "R"),
        .ask: Shortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(optionKey | shiftKey), keyLabel: "A")
    ]

    var label: String {
        let symbols: [(Int, String)] = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
        return symbols.filter { modifiers & UInt32($0.0) != 0 }.map(\.1).joined() + keyLabel
    }

    func matches(_ other: Shortcut) -> Bool { keyCode == other.keyCode && modifiers == other.modifiers }

    static let keys: [(UInt32, String)] = [
        (0, "A"), (11, "B"), (8, "C"), (2, "D"), (14, "E"), (3, "F"), (5, "G"),
        (4, "H"), (34, "I"), (38, "J"), (40, "K"), (37, "L"), (46, "M"), (45, "N"),
        (31, "O"), (35, "P"), (12, "Q"), (15, "R"), (1, "S"), (17, "T"), (32, "U"),
        (9, "V"), (13, "W"), (7, "X"), (16, "Y"), (6, "Z"), (29, "0"), (18, "1"),
        (19, "2"), (20, "3"), (21, "4"), (23, "5"), (22, "6"), (26, "7"), (28, "8"),
        (25, "9"), (49, "空格")
    ]
    static let modifierChoices: [UInt32] = [
        controlKey, optionKey, cmdKey, controlKey | shiftKey, optionKey | shiftKey,
        cmdKey | shiftKey, controlKey | optionKey, controlKey | cmdKey, optionKey | cmdKey,
        controlKey | optionKey | shiftKey, optionKey | cmdKey | shiftKey,
        controlKey | cmdKey | shiftKey, controlKey | optionKey | cmdKey,
        controlKey | optionKey | cmdKey | shiftKey
    ].map(UInt32.init)

    var reservedAction: String? {
        switch (Int(keyCode), Int(modifiers)) {
        case (kVK_ANSI_Q, cmdKey): "退出声落"
        case (kVK_ANSI_Comma, cmdKey): "打开设置"
        case (kVK_ANSI_W, cmdKey): "关闭窗口"
        case (kVK_ANSI_A, cmdKey): "全选"
        case (kVK_ANSI_X, cmdKey): "剪切"
        case (kVK_ANSI_C, cmdKey): "复制"
        case (kVK_ANSI_V, cmdKey): "粘贴"
        case (kVK_ANSI_Z, cmdKey): "撤销"
        case (kVK_ANSI_Z, cmdKey | shiftKey): "重做"
        default: nil
        }
    }
}

@MainActor
final class HotKeys {
    enum Command: Hashable {
        case voice(VoiceAction), cancel
    }

    private static let signature: OSType = 0x534C554F
    private var registrations: [Command: (id: UInt32, ref: EventHotKeyRef)] = [:]
    private var pressed: Set<UInt32> = []
    private var nextID: UInt32 = 0
    private var handler: EventHandlerRef?
    var onPress: ((Command, TimeInterval) -> Void)?
    var onRelease: ((Command, TimeInterval) -> Void)?

    func start() throws {
        guard handler == nil else { return }
        let types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var hotKey = EventHotKeyID()
            let status = GetEventParameter(
                event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID), nil,
                MemoryLayout<EventHotKeyID>.size, nil, &hotKey
            )
            guard status == noErr else { return status }
            let signature = hotKey.signature
            let id = hotKey.id
            let down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let timestamp = GetEventTime(event)
            return MainActor.assumeIsolated {
                let keys = Unmanaged<HotKeys>.fromOpaque(context).takeUnretainedValue()
                return keys.receive(signature: signature, id: id, down: down, at: timestamp)
            }
        }, types.count, types, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { throw Failure.registration(label: "全局快捷键", status: status) }
    }

    func register(_ command: Command, shortcut: Shortcut) throws {
        if let action = shortcut.reservedAction {
            throw Failure.reservedShortcut(label: shortcut.label, action: action)
        }
        nextID += 1
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.keyCode, shortcut.modifiers, EventHotKeyID(signature: Self.signature, id: nextID),
            GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &reference
        )
        guard status == noErr, let reference else { throw Failure.registration(label: shortcut.label, status: status) }
        unregister(command)
        registrations[command] = (nextID, reference)
    }

    func unregister(_ command: Command) {
        guard let registration = registrations.removeValue(forKey: command) else { return }
        UnregisterEventHotKey(registration.ref)
        pressed.remove(registration.id)
    }

    func stop() {
        for command in Array(registrations.keys) { unregister(command) }
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    private func receive(signature: OSType, id: UInt32, down: Bool, at timestamp: TimeInterval) -> OSStatus {
        guard signature == Self.signature, let command = registrations.first(where: { $0.value.id == id })?.key else {
            return OSStatus(eventNotHandledErr)
        }
        if down {
            if pressed.insert(id).inserted { onPress?(command, timestamp) }
        } else if pressed.remove(id) != nil {
            onRelease?(command, timestamp)
        }
        return noErr
    }

    private enum Failure: LocalizedError {
        case registration(label: String, status: OSStatus)
        case reservedShortcut(label: String, action: String)

        var errorDescription: String? {
            switch self {
            case .registration(let label, let status):
                "无法注册 \(label)（\(status)），请检查系统或其他应用的快捷键。"
            case .reservedShortcut(let label, let action):
                "\(label) 保留给\(action)，请选择其他快捷键。"
            }
        }
    }
}
