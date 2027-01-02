import Foundation
import XCTest
@testable import Shengluo

final class RecordingSilenceTimerTests: XCTestCase {
    private let started = ContinuousClock.now
    private let quiet = RecordingSilenceTimer.speechThreshold - 0.1
    private let speech = RecordingSilenceTimer.speechThreshold

    func testCountdownRoundsUpAndSpeechRestartsTheFullTimeout() {
        var timer = RecordingSilenceTimer(seconds: 60, started: started, hardLimit: .seconds(180))
        XCTAssertEqual(timer.sample(decibels: quiet, at: started + .milliseconds(49_999)),
                       .recording(countdown: nil))
        XCTAssertEqual(timer.sample(decibels: quiet, at: started + .seconds(50)), .recording(countdown: 10))
        XCTAssertEqual(timer.sample(decibels: quiet, at: started + .milliseconds(59_999)), .recording(countdown: 1))
        XCTAssertEqual(timer.sample(decibels: speech, at: started + .seconds(60)), .recording(countdown: nil))
        XCTAssertEqual(timer.sample(decibels: quiet, at: started + .seconds(110)), .recording(countdown: 10))
        XCTAssertEqual(timer.sample(decibels: quiet, at: started + .seconds(120)), .finished(.silence))
    }

    func testDisabledTimeoutNeverShowsCountdownAndRetainsHardCap() {
        var timer = RecordingSilenceTimer(seconds: 0, started: started, hardLimit: .seconds(180))
        XCTAssertEqual(timer.sample(decibels: quiet, at: started + .milliseconds(179_999)), .recording(countdown: nil))
        XCTAssertEqual(timer.sample(decibels: quiet, at: started + .seconds(180)), .finished(.durationLimit))
    }

    func testShortTimeoutClearsCountdownWhileSpeechIsDetected() {
        var timer = RecordingSilenceTimer(seconds: 5, started: started, hardLimit: .seconds(180))
        XCTAssertEqual(timer.sample(decibels: quiet, at: started + .seconds(2)), .recording(countdown: 3))
        XCTAssertEqual(timer.sample(decibels: speech, at: started + .seconds(3)), .recording(countdown: nil))
        XCTAssertEqual(timer.sample(decibels: quiet, at: started + .seconds(4)), .recording(countdown: 4))
        XCTAssertEqual(timer.sample(decibels: quiet, at: started + .seconds(8)), .finished(.silence))
    }

    func testHardCapWinsOnATieAndResumingSpeechCannotExtendIt() {
        var timer = RecordingSilenceTimer(seconds: 60, started: started, hardLimit: .seconds(180))
        for seconds in [45, 90, 120] {
            XCTAssertEqual(timer.sample(decibels: speech, at: started + .seconds(seconds)), .recording(countdown: nil))
        }
        XCTAssertEqual(timer.sample(decibels: quiet, at: started + .seconds(175)), .recording(countdown: nil))
        XCTAssertEqual(timer.sample(decibels: speech, at: started + .seconds(180)), .finished(.durationLimit))
        XCTAssertTrue(RecordingStopReason.durationLimit.permitsInputChanges)
        XCTAssertTrue(RecordingStopReason.shortcut.permitsInputChanges)
        XCTAssertTrue(RecordingStopReason.panelButton.permitsInputChanges)
    }
}
