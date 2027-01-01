import Foundation

enum RecordingStopReason: String {
    case shortcut
    case panelButton = "panel_button"
    case durationLimit = "recorder_completed"
    case silence = "silence_timeout"

    var permitsInputChanges: Bool { self != .silence }
}

struct RecordingSilenceTimer {
    static let defaultSeconds = 60
    static let speechThreshold = -40.0 // dBFS from the microphone's average power
    private static let countdownSeconds = 10

    enum State: Equatable {
        case recording(countdown: Int?)
        case finished(RecordingStopReason)
    }

    private let timeout: Duration
    private let hardDeadline: ContinuousClock.Instant
    private var lastSpeech: ContinuousClock.Instant

    init(seconds: Int, started: ContinuousClock.Instant, hardLimit: Duration) {
        timeout = .seconds(seconds)
        hardDeadline = started.advanced(by: hardLimit)
        lastSpeech = started
    }

    mutating func sample(decibels: Double, at now: ContinuousClock.Instant) -> State {
        guard now < hardDeadline else { return .finished(.durationLimit) }
        guard timeout > .zero else { return .recording(countdown: nil) }
        if decibels >= Self.speechThreshold {
            lastSpeech = now
            return .recording(countdown: nil)
        }

        let deadline = lastSpeech.advanced(by: timeout)
        guard deadline < hardDeadline else { return .recording(countdown: nil) }
        let remaining = now.duration(to: deadline)
        guard remaining > .zero else { return .finished(.silence) }
        guard remaining <= .seconds(Self.countdownSeconds) else { return .recording(countdown: nil) }
        let parts = remaining.components
        return .recording(countdown: Int(parts.seconds) + (parts.attoseconds > 0 ? 1 : 0))
    }
}
