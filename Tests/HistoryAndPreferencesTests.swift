import Foundation
import XCTest
@testable import Shengluo

@MainActor
final class HistoryAndPreferencesTests: XCTestCase {
    func testLegacyPreferencesAndHistoryMigrate() async throws {
        try withPreferences { defaults, audio in
            defaults.set("chinese", forKey: "language")
            defaults.set(["声落"], forKey: "terms")
            let legacy = LegacyEntry(id: UUID(), date: .now, action: .dictate, text: "旧历史")
            defaults.set(try JSONEncoder().encode([legacy]), forKey: "history")

            let settings = Preferences(defaults: defaults, audio: audio)
            XCTAssertEqual(settings.targetLanguages, [.chinese, .english])
            XCTAssertEqual(settings.language, .chinese)
            XCTAssertEqual(settings.dictionary.manual, ["声落"])
            XCTAssertEqual(settings.history.first?.id, legacy.id)
            XCTAssertNil(settings.history.first?.audioFile)
            XCTAssertNil(settings.history.first?.rating)
            settings.setTargets([.english, .japanese])
            settings.selectTarget(.japanese)
            XCTAssertEqual(settings.targetLanguages, [.english, .japanese])
            XCTAssertEqual(Preferences(defaults: defaults, audio: audio).language, .japanese)
        }
    }

    func testHistoryRetryPreservesRatingDateAndAudioAndNeverRecreatesDeletedEntry() async throws {
        try withPreferences { defaults, audio in
            let settings = Preferences(defaults: defaults, audio: audio)
            settings.keepAudio = true
            let data = Data([0, 1, 2, 3])
            XCTAssertTrue(settings.record("first", request: request, audio: data, updating: nil))
            let entry = try XCTUnwrap(settings.history.first)
            let file = try XCTUnwrap(audio.location(for: entry))
            settings.rateHistory(entry.id, rating: 4)
            XCTAssertTrue(settings.record("updated", request: request, audio: data, updating: entry.id))
            XCTAssertEqual(settings.history.count, 1)
            XCTAssertEqual(settings.history.first?.text, "updated")
            XCTAssertEqual(settings.history.first?.rating, 4)
            XCTAssertEqual(settings.history.first?.date, entry.date)
            XCTAssertEqual(try Data(contentsOf: file), data)
            settings.deleteHistory(entry.id)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            XCTAssertFalse(settings.record("too late", request: request, audio: data, updating: entry.id))
            XCTAssertTrue(settings.history.isEmpty)
        }
    }

    func testHistoryRetentionPrunesExpiredAudioAndTurningItOffKeepsText() async throws {
        try withPreferences { defaults, audio in
            let settings = Preferences(defaults: defaults, audio: audio)
            settings.historyRetention = .month1
            settings.keepAudio = true
            XCTAssertTrue(settings.record("expires", request: request, audio: Data([1]), updating: nil))
            let entry = try XCTUnwrap(settings.history.first)
            let file = try XCTUnwrap(audio.location(for: entry))
            let future = try XCTUnwrap(Calendar.current.date(byAdding: .month, value: 2, to: entry.date))
            settings.pruneHistory(at: future)
            XCTAssertTrue(settings.history.isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))

            XCTAssertTrue(settings.record("keep text", request: request, audio: Data([2]), updating: nil))
            let second = try XCTUnwrap(settings.history.first)
            let secondFile = try XCTUnwrap(audio.location(for: second))
            settings.keepAudio = false
            XCTAssertEqual(settings.history.first?.text, "keep text")
            XCTAssertNil(settings.history.first?.request)
            XCTAssertFalse(FileManager.default.fileExists(atPath: secondFile.path))
        }
    }

    private var request: VoiceRequest {
        VoiceRequest(action: .dictate, smart: true, language: .english, languageHint: nil,
                     style: TextStyle(), selection: nil, readOnly: false)
    }

    private struct LegacyEntry: Codable {
        let id: UUID
        let date: Date
        let action: VoiceAction
        let text: String
    }

    private func withPreferences(_ test: (UserDefaults, HistoryAudio) throws -> Void) throws {
        let id = "com.shengluo.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: id)
            if FileManager.default.fileExists(atPath: path.path) { try? FileManager.default.removeItem(at: path) }
        }
        try test(defaults, HistoryAudio(directory: path))
    }
}
