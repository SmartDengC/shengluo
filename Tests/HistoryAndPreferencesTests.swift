import Combine
import Foundation
import XCTest
@testable import Shengluo

@MainActor
final class HistoryAndPreferencesTests: XCTestCase {
    func testHoldToTalkDefaultsOnAndPersistsDisabled() async throws {
        try withPreferences { defaults, audio in
            let settings = Preferences(defaults: defaults, audio: audio)
            XCTAssertTrue(settings.holdToTalk)
            XCTAssertEqual(settings.shortcuts, Shortcut.defaults)
            settings.holdToTalk = false
            XCTAssertFalse(Preferences(defaults: defaults, audio: audio).holdToTalk)
        }
    }

    func testSilenceTimeoutDefaultsToOneMinuteAndPersistsDisabled() async throws {
        try withPreferences { defaults, audio in
            let settings = Preferences(defaults: defaults, audio: audio)
            XCTAssertEqual(settings.silenceTimeoutSeconds, 60)
            settings.silenceTimeoutSeconds = 0
            XCTAssertEqual(Preferences(defaults: defaults, audio: audio).silenceTimeoutSeconds, 0)
        }
    }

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

    func testUpdateHistoryTextReplacesTextAndSpeechLanguageOnly() async throws {
        try withPreferences { defaults, audio in
            let settings = Preferences(defaults: defaults, audio: audio)
            settings.keepAudio = true
            let data = Data([0, 1, 2, 3])
            XCTAssertTrue(settings.record("first", request: request, audio: data, updating: nil))
            let entry = try XCTUnwrap(settings.history.first)
            settings.rateHistory(entry.id, rating: 5)
            XCTAssertTrue(settings.updateHistoryText(id: entry.id, text: "optimized", speechLanguage: "en-GB"))
            let updated = try XCTUnwrap(settings.history.first)
            XCTAssertEqual(updated.id, entry.id)
            XCTAssertEqual(updated.date, entry.date)
            XCTAssertEqual(updated.action, entry.action)
            XCTAssertEqual(updated.text, "optimized")
            XCTAssertEqual(updated.rating, 5)
            XCTAssertEqual(updated.audioFile, entry.audioFile)
            XCTAssertEqual(updated.translationSpeechLanguage, "en-GB")
            XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(audio.location(for: updated))), data)
            XCTAssertFalse(settings.updateHistoryText(id: UUID(), text: "missing", speechLanguage: nil))
        }
    }

    func testOptimizeParsesJSONAndRejectsEmptyText() throws {
        let parsed = try HistoryOptimization.parse("""
        {"text":"I want to sign in to Grok in Orca. How do I do that?",
         "notes":[{"from":"log in to Grok in OCHA","to":"sign in to Grok in Orca",
                   "reason":"OCHA 应为产品名 Orca；sign in to 更自然。"}]}
        """)
        XCTAssertEqual(parsed.text, "I want to sign in to Grok in Orca. How do I do that?")
        XCTAssertEqual(parsed.notes.count, 1)
        XCTAssertEqual(parsed.notes[0].from, "log in to Grok in OCHA")
        XCTAssertEqual(parsed.notes[0].to, "sign in to Grok in Orca")

        let fenced = try HistoryOptimization.parse("""
        ```json
        {"text":"Hello there.","notes":[]}
        ```
        """)
        XCTAssertEqual(fenced.text, "Hello there.")
        XCTAssertTrue(fenced.notes.isEmpty)

        let skipped = try HistoryOptimization.parse(
            #"{"text":"Keep me.","notes":[{"from":"","to":"","reason":"ignore"},{"from":"a","to":"b","reason":""}]}"#
        )
        XCTAssertEqual(skipped.notes.map(\.from), ["a"])

        do {
            _ = try HistoryOptimization.parse("")
            XCTFail("empty payload should fail")
        } catch VoiceError.emptyResponse {}
        do {
            _ = try HistoryOptimization.parse(#"{"text":"   ","notes":[]}"#)
            XCTFail("blank text should fail")
        } catch VoiceError.emptyResponse {}
        do {
            _ = try HistoryOptimization.parse("not json")
            XCTFail("invalid JSON should fail")
        } catch VoiceError.invalidResponse {}
        do {
            _ = try HistoryOptimization.parse(#"{"notes":[]}"#)
            XCTFail("missing text should fail")
        } catch VoiceError.invalidResponse {}
    }

    func testOptimizeDefaultTargetIsOriginalForChineseAndEnglish() {
        let chinese = HistoryEntry(id: UUID(), date: .now, action: .dictate,
                                   text: "请在电脑端页面添加一个播放结果的功能。")
        let english = HistoryEntry(id: UUID(), date: .now, action: .dictate,
                                   text: "I want to log in to Grok in OCHA. How do I operate it?")
        let style = TextStyle(chinese: "繁體中文", english: "英式英语")
        let session = HistoryOptimizeSession(
            entry: english, originalLanguage: "en", style: style, terms: ["Orca"]
        ) { throw VoiceError.setup }
        XCTAssertEqual(session.target, .original)
        XCTAssertEqual(session.speechLanguage, "en")
        XCTAssertFalse(session.canApply)
        XCTAssertEqual(
            HistoryOptimizeTarget.original.speechLanguage(
                style: style, original: HistoryTranslationPlayback.language(for: chinese, fallback: .english)
            ),
            "zh-CN"
        )
        XCTAssertEqual(
            HistoryOptimizeTarget.original.speechLanguage(
                style: style, original: HistoryTranslationPlayback.language(for: english, fallback: .chinese)
            ),
            "en"
        )
        XCTAssertEqual(HistoryOptimizeTarget.chinese.speechLanguage(style: style, original: "en"), "zh-TW")
        XCTAssertEqual(HistoryOptimizeTarget.english.speechLanguage(style: style, original: "zh-CN"), "en-GB")
    }

    func testTranslationPlaybackKeepsDialectWithoutOriginalAudio() async throws {
        try withPreferences { defaults, audio in
            let settings = Preferences(defaults: defaults, audio: audio)
            let translation = VoiceRequest(action: .translate, smart: false, language: .english,
                                           languageHint: nil, style: TextStyle(english: "英式英语"),
                                           selection: nil, readOnly: false)
            XCTAssertTrue(settings.record("I encountered this issue.", request: translation,
                                          audio: nil, updating: nil))
            let saved = try XCTUnwrap(Preferences(defaults: defaults, audio: audio).history.first)
            XCTAssertNil(saved.request)
            XCTAssertNil(saved.audioFile)
            XCTAssertEqual(HistoryTranslationPlayback.language(for: saved, fallback: .chinese), "en-GB")
        }
    }

    func testTranslationPlaybackDetectsLanguageOfLegacyText() async throws {
        let legacy = LegacyEntry(id: UUID(), date: .now, action: .translate,
                                 text: "I encountered this issue while testing the new keyboard.")
        let entry = try JSONDecoder().decode(HistoryEntry.self, from: JSONEncoder().encode(legacy))
        XCTAssertNil(entry.translationSpeechLanguage)
        XCTAssertEqual(HistoryTranslationPlayback.language(for: entry, fallback: .chinese), "en")
    }

    func testPlaybackDetectsLanguageForNonTranslationHistoryEntries() async throws {
        let chinese = HistoryEntry(id: UUID(), date: .now, action: .dictate,
                                   text: "请在电脑端页面添加一个播放结果的功能。")
        let english = HistoryEntry(id: UUID(), date: .now, action: .dictate,
                                   text: "I want to log in to Grok in OCHA. How do I operate it?")
        XCTAssertNil(chinese.translationSpeechLanguage)
        XCTAssertNil(english.translationSpeechLanguage)
        XCTAssertEqual(HistoryTranslationPlayback.language(for: chinese, fallback: .english), "zh-CN")
        XCTAssertEqual(HistoryTranslationPlayback.language(for: english, fallback: .chinese), "en")
    }

    func testPlaybackPrefersOriginalRecordingThenSynthesizesText() async throws {
        let entry = HistoryEntry(id: UUID(), date: .now, action: .dictate,
                                 text: "请在电脑端页面添加一个播放结果的功能。")
        let url = URL(fileURLWithPath: "/tmp/shengluo-history.wav")
        XCTAssertEqual(HistoryTranslationPlayback.source(for: entry, audioURL: url, fallback: .english),
                       .recording(url))
        XCTAssertEqual(HistoryTranslationPlayback.source(for: entry, audioURL: nil, fallback: .english),
                       .text("请在电脑端页面添加一个播放结果的功能。", language: "zh-CN"))
        let empty = HistoryEntry(id: UUID(), date: .now, action: .dictate, text: "   ")
        XCTAssertNil(HistoryTranslationPlayback.source(for: empty, audioURL: nil, fallback: .chinese))
    }

    func testSpeechVoiceMatchesHistoryLanguage() {
        XCTAssertEqual(Bailian.speechVoice(for: "zh-CN"),
                       Bailian.SpeechVoice(id: "longanlingxin_v3.1", languageHint: nil))
        XCTAssertEqual(Bailian.speechVoice(for: "en-GB"),
                       Bailian.SpeechVoice(id: "Emily_v3.1", languageHint: nil))
        XCTAssertEqual(Bailian.speechVoice(for: "en-US"),
                       Bailian.SpeechVoice(id: "Abby_v3.1", languageHint: nil))
        XCTAssertEqual(Bailian.speechVoice(for: "en"),
                       Bailian.SpeechVoice(id: "Abby_v3.1", languageHint: nil))
        XCTAssertEqual(Bailian.speechVoice(for: "ja-JP"),
                       Bailian.SpeechVoice(id: "longanfengyue_v3.1", languageHint: "ja"))
    }

    func testPlaybackCanStopPendingWAVAndReplaceItWithTheSameEntryID() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        let silent = makePCM16WAV(samples: Array(repeating: 0, count: 1600), includeJunk: false)
        try silent.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let playback = HistoryTranslationPlayback()
        let id = UUID()
        let recording = HistoryEntry(id: id, date: .now, action: .dictate, text: "原始文本")
        let noFallback: @MainActor () throws -> Bailian = {
            XCTFail("Cancelled WAV must not start text synthesis")
            throw VoiceError.setup
        }
        playback.toggle(recording, fallback: .chinese, audioURL: url, client: noFallback)
        XCTAssertEqual(playback.entryID, id)
        XCTAssertTrue(playback.isPreparing)
        playback.toggle(recording, fallback: .chinese, audioURL: url, client: noFallback)
        XCTAssertNil(playback.entryID)
        XCTAssertFalse(playback.isPreparing)
        XCTAssertNil(playback.error)

        let failed = expectation(description: "Silent recording without a text fallback")
        let subscription = playback.$error.compactMap { $0 }.sink { _ in failed.fulfill() }
        defer { subscription.cancel() }
        let silentEntry = HistoryEntry(id: id, date: .now, action: .dictate, text: "")
        playback.toggle(silentEntry, fallback: .chinese, audioURL: url, client: noFallback)
        XCTAssertEqual(playback.entryID, id)
        XCTAssertTrue(playback.isPreparing)
        await fulfillment(of: [failed], timeout: 2)
        XCTAssertNil(playback.entryID)
        XCTAssertFalse(playback.isPreparing)
        XCTAssertEqual(playback.error, "原始录音没有声音，也没有可朗读的文本。")
    }

    func testPrepareRecordingDataBoostsQuietWAVAndDetectsSilence() throws {
        let silent = makePCM16WAV(samples: Array(repeating: Int16(0), count: 1600), includeJunk: true)
        XCTAssertEqual(try HistoryTranslationPlayback.prepareRecordingData(silent), .silent)

        // Quiet speech (~ -42 dBFS) with a single spike should be boosted without modifying the original.
        var quietSamples = (0..<1600).map { Int16(sin(Double($0) * 0.12) * 320.0) }
        quietSamples[400] = 3200
        let quiet = makePCM16WAV(samples: quietSamples, includeJunk: true)
        guard case .ready(let boosted, let gain) = try HistoryTranslationPlayback.prepareRecordingData(quiet) else {
            return XCTFail("Expected quiet WAV to be normalized.")
        }
        XCTAssertGreaterThan(gain, 10.0)
        XCTAssertLessThanOrEqual(gain, 16.0)
        XCTAssertEqual(boosted.count, quiet.count)
        XCTAssertNotEqual(boosted, quiet)

        // Already loud recording stays untouched.
        let loudSamples = (0..<1600).map { Int16(sin(Double($0) * 0.12) * 12_000.0) }
        let loud = makePCM16WAV(samples: loudSamples, includeJunk: false)
        guard case .ready(let untouched, let loudGain) = try HistoryTranslationPlayback.prepareRecordingData(loud) else {
            return XCTFail("Expected loud WAV to stay playable.")
        }
        XCTAssertEqual(loudGain, 1.0)
        XCTAssertEqual(untouched, loud)
    }

    private func makePCM16WAV(samples: [Int16], includeJunk: Bool) -> Data {
        func u16(_ v: UInt16) -> Data { Data([UInt8(truncatingIfNeeded: v), UInt8(truncatingIfNeeded: v >> 8)]) }
        func u32(_ v: UInt32) -> Data {
            Data([
                UInt8(truncatingIfNeeded: v),
                UInt8(truncatingIfNeeded: v >> 8),
                UInt8(truncatingIfNeeded: v >> 16),
                UInt8(truncatingIfNeeded: v >> 24)
            ])
        }
        var pcm = Data(capacity: samples.count * 2)
        for sample in samples { pcm.append(u16(UInt16(bitPattern: sample))) }
        var body = Data("WAVE".utf8)
        if includeJunk {
            body.append(Data("JUNK".utf8))
            body.append(u32(4))
            body.append(Data([0, 0, 0, 0]))
        }
        body.append(Data("fmt ".utf8))
        body.append(u32(16))
        body.append(u16(1))       // PCM
        body.append(u16(1))       // mono
        body.append(u32(16_000))  // sample rate
        body.append(u32(32_000))  // byte rate
        body.append(u16(2))       // block align
        body.append(u16(16))      // bits per sample
        body.append(Data("data".utf8))
        body.append(u32(UInt32(pcm.count)))
        body.append(pcm)
        var wav = Data("RIFF".utf8)
        wav.append(u32(UInt32(body.count)))
        wav.append(body)
        return wav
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
