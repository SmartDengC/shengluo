import XCTest
@testable import Shengluo

final class RecordingShortcutGestureTests: XCTestCase {
    func testShortTapKeepsDictationOrTranslationActiveForNextPress() {
        for action in [VoiceAction.dictate, .translate] {
            var gesture = RecordingShortcutGesture()
            gesture.startedBy(action, at: 800, enabled: true)
            XCTAssertEqual(gesture.release(action, at: 800.399, enabled: true, isRecording: true),
                           .continueRecording)
            XCTAssertEqual(gesture.action, action)
            XCTAssertNil(gesture.release(action, at: 801, enabled: true, isRecording: true))
        }
    }

    func testExactly400MillisecondsStopsUsingEventTime() {
        var gesture = RecordingShortcutGesture()
        gesture.startedBy(.dictate, at: 800, enabled: true)
        XCTAssertEqual(gesture.release(.dictate, at: 800.4, enabled: true, isRecording: true),
                       .stopRecording)
        XCTAssertNil(gesture.action)
    }

    func testLongReleaseCancelsStartupAndCannotBeReused() {
        var gesture = RecordingShortcutGesture()
        gesture.startedBy(.translate, at: 800, enabled: true)
        XCTAssertEqual(gesture.release(.translate, at: 801, enabled: true, isRecording: false),
                       .cancelStartup)
        XCTAssertNil(gesture.action)
        XCTAssertNil(gesture.release(.translate, at: 801, enabled: true, isRecording: true))
    }

    func testShortReleaseWhileStartingLetsStartupContinue() {
        var gesture = RecordingShortcutGesture()
        gesture.startedBy(.dictate, at: 800, enabled: true)
        XCTAssertEqual(gesture.release(.dictate, at: 800.1, enabled: true, isRecording: false),
                       .continueRecording)
        XCTAssertEqual(gesture.action, .dictate)
    }

    func testDisabledAndOtherActionsKeepPressOnlyToggle() {
        for (action, enabled) in [(VoiceAction.dictate, false), (.translate, false), (.rewrite, true), (.ask, true)] {
            var gesture = RecordingShortcutGesture()
            gesture.startedBy(action, at: 800, enabled: enabled)
            XCTAssertNil(gesture.action)
            XCTAssertNil(gesture.release(action, at: 801, enabled: enabled, isRecording: true))
        }
    }

    func testReleaseAfterDisableDoesNotEndRecording() {
        var gesture = RecordingShortcutGesture()
        gesture.startedBy(.dictate, at: 800, enabled: true)
        XCTAssertNil(gesture.release(.dictate, at: 801, enabled: false, isRecording: true))
        XCTAssertNil(gesture.release(.dictate, at: 802, enabled: true, isRecording: true))
    }

    func testAutoStopAndRebindingDisarmOldRelease() {
        var gesture = RecordingShortcutGesture()
        gesture.startedBy(.dictate, at: 800, enabled: true)
        gesture.reset()
        gesture.startedBy(.translate, at: 981, enabled: true)
        XCTAssertNil(gesture.release(.dictate, at: 982, enabled: true, isRecording: true))
        gesture.reset(for: .translate)
        XCTAssertNil(gesture.release(.translate, at: 983, enabled: true, isRecording: true))
    }
}
