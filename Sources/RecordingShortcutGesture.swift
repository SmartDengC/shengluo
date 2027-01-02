import Foundation

struct RecordingShortcutGesture {
    enum Release: Equatable {
        case continueRecording, stopRecording, cancelStartup
    }

    private(set) var action: VoiceAction?
    private var deadline: TimeInterval?

    static func supportsHold(_ action: VoiceAction) -> Bool {
        action == .dictate || action == .translate
    }

    mutating func startedBy(_ action: VoiceAction, at timestamp: TimeInterval, enabled: Bool) {
        guard enabled, Self.supportsHold(action) else { return }
        self.action = action
        deadline = timestamp + 0.4
    }

    mutating func release(_ action: VoiceAction, at timestamp: TimeInterval,
                          enabled: Bool, isRecording: Bool) -> Release? {
        guard self.action == action, let deadline else { return nil }
        self.deadline = nil
        guard enabled else { return nil }
        guard timestamp >= deadline else { return .continueRecording }
        reset()
        return isRecording ? .stopRecording : .cancelStartup
    }

    mutating func reset(for action: VoiceAction? = nil) {
        guard action == nil || action == self.action else { return }
        self.action = nil
        deadline = nil
    }
}
