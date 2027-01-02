import Foundation
import XCTest
@testable import Shengluo

@MainActor
final class RecordedVoiceTests: XCTestCase {
    private let wav = Data(repeating: 0x41, count: 48)
    private let original = "声落的零零七号项目"
    private let polished = "声落的 007 号项目"

    func testSilenceExpiryKeepsRecognizedTextCopyableWithoutRequestingInsertion() async throws {
        try await withRecordings { store, defaults in
            let started = ContinuousClock.now
            var timer = RecordingSilenceTimer(seconds: 60, started: started, hardLimit: .seconds(180))
            guard case .finished(let reason) = timer.sample(decibels: -80, at: started + .seconds(60)) else {
                return XCTFail("Expected the silence deadline to stop the recording")
            }
            XCTAssertFalse(reason.permitsInputChanges)

            let request = self.request(.dictate)
            let entry = try store.begin(self.wav, request: request)
            let recognized = self.original
            let client = try Bailian(workspace: "workspace", apiKey: "test", log: { _ in }) { url in
                try Self.response(url, text: recognized)
            }
            let transcript = try await self.recognize(entry, store: store, client: client)
            let output = try await self.process(transcript, request: request, client: client)
            try store.complete(entry.id, text: output.text, retainHistory: true, keepAudio: false)

            let settings = Preferences(defaults: defaults, audio: store.audio)
            settings.soundEnabled = false
            let controller = VoiceController(settings: settings)
            await controller.deliver(output, request: request, started: started, fromHistory: false, stopReason: reason)
            XCTAssertEqual(settings.history.first?.text, recognized)
            guard case .result(let result) = controller.presentation else {
                return XCTFail("Expected a visible and copyable result")
            }
            XCTAssertEqual(result.text, recognized)
            XCTAssertEqual(result.diagnosticReason, "silence_timeout")
            XCTAssertFalse(result.canReplace)
        }
    }

    func testTranscriptAndWAVAreOnDiskBeforePolishAndOriginalSurvivesSuccess() async throws {
        try await withRecordings { store, _ in
            let request = self.request(.dictate)
            let entry = try store.begin(self.wav, request: request)
            let wav = self.wav
            let original = self.original
            let polished = self.polished
            let client = try Bailian(workspace: "workspace", apiKey: "test", log: { _ in }) { url in
                let system = try Self.systemPrompt(url)
                if system.contains("整理口述稿") {
                    let saved = try XCTUnwrap(store.read(entry.id))
                    XCTAssertEqual(saved.recordingState, .original)
                    XCTAssertEqual(saved.originalTranscript, original)
                    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.audio.location(for: saved))), wav)
                    return try Self.response(url, text: polished)
                }
                return try Self.response(url, text: original)
            }
            let transcript = try await self.recognize(entry, store: store, client: client)
            let result = try await self.process(transcript, request: request, client: client)
            try store.complete(entry.id, text: result.text, retainHistory: true, keepAudio: false)
            let completed = try XCTUnwrap(store.read(entry.id))
            XCTAssertEqual(completed.text, polished)
            XCTAssertEqual(completed.originalTranscript, original)
            XCTAssertEqual(completed.recordingState, .completed)
            XCTAssertNil(completed.request)
            XCTAssertNil(store.audio.location(for: completed))
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory(for: entry.id)
                .appendingPathComponent(entry.id.uuidString + ".wav").path))
        }
    }

    func testOnlyPolishFailureReturnsOriginalForInsertion() async throws {
        try await withRecordings { store, _ in
            let failure = try Bailian(workspace: "workspace", apiKey: "test", log: { _ in }) { url in
                try Self.response(url, text: "", status: 503)
            }
            for action in [VoiceAction.dictate, .translate, .rewrite, .ask] {
                let request = self.request(action)
                let entry = try store.begin(self.wav, request: request)
                try store.saveOriginal(self.original, for: entry.id)
                do {
                    let output = try await self.process(self.original, request: request, client: failure)
                    XCTAssertEqual(action, .dictate)
                    XCTAssertTrue(output.polishFailed)
                    XCTAssertEqual(output.text, self.original)
                    XCTAssertTrue(output.canInsert(action: action, fromHistory: false))
                    XCTAssertFalse(output.canInsert(action: action, fromHistory: true))
                } catch VoiceError.service(503) {
                    XCTAssertNotEqual(action, .dictate)
                }
                let saved = try XCTUnwrap(store.read(entry.id))
                XCTAssertEqual(saved.originalTranscript, self.original)
                XCTAssertNotNil(store.audio.location(for: saved))
            }
        }
    }

    func testRecognitionFailureAndCancellationBeforeAndAfterPersistenceSurviveReopenAndQuota() async throws {
        try await withRecordings { store, defaults in
            let request = self.request(.dictate)
            let failure = try Bailian(workspace: "workspace", apiKey: "test", log: { _ in }) { url in
                try Self.response(url, text: "", status: 503)
            }
            let pending = try store.begin(self.wav, request: request)
            do {
                _ = try await self.recognize(pending, store: store, client: failure)
                XCTFail("Recognition failure should stop the pipeline")
            } catch VoiceError.service(503) {}

            let transcript = self.original
            let success = try Bailian(workspace: "workspace", apiKey: "test", log: { _ in }) { url in
                try Self.response(url, text: transcript)
            }
            let stopped = try store.begin(self.wav, request: request)
            do {
                _ = try await self.recognize(stopped, store: store, client: success) { throw CancellationError() }
                XCTFail("Cancelled recognition should leave pending audio")
            } catch is CancellationError {}
            XCTAssertNil(store.read(stopped.id)?.originalTranscript)

            let interrupted = try store.begin(self.wav, request: request)
            let saved = try await self.recognize(interrupted, store: store, client: success)
            let cancelled = try Bailian(workspace: "workspace", apiKey: "test", log: { _ in }) { _ in
                throw CancellationError()
            }
            do {
                _ = try await self.process(saved, request: request, client: cancelled)
                XCTFail("Cancelled polish should never fall back to insertion")
            } catch is CancellationError {}

            let completed = try store.begin(self.wav, request: request)
            try store.saveOriginal(self.original, for: completed.id)
            try store.complete(completed.id, text: self.polished, retainHistory: true, keepAudio: true)
            XCTAssertNotNil(store.audio.location(for: try XCTUnwrap(store.read(completed.id))))
            defaults.set(false, forKey: "historyEnabled")
            let reopened = Preferences(defaults: defaults, audio: store.audio)
            reopened.pruneHistory(at: .now.addingTimeInterval(365 * 86_400))
            XCTAssertEqual(Set(reopened.history.map(\.id)), [pending.id, stopped.id, interrupted.id])
            XCTAssertTrue(reopened.history.allSatisfy { store.audio.location(for: $0) != nil })
            XCTAssertEqual(reopened.history.first { $0.id == interrupted.id }?.text, saved)
            XCTAssertNil(store.read(completed.id))

            let retry = try await self.process(saved, request: request, client: success)
            try store.complete(interrupted.id, text: retry.text, retainHistory: false, keepAudio: false)
            XCTAssertNil(store.read(interrupted.id))
            reopened.deleteHistory(stopped.id)
            XCTAssertNil(store.read(stopped.id))
        }
    }

    func testRealtimeFailureFallsBackAfterWAVSaveAndPersistsOnlyFinalOriginal() async throws {
        try await withRecordings { store, _ in
            let request = self.request(.dictate)
            let wav = self.wav
            let original = self.original
            for mode in [ScriptedRecognitionSocket.Mode.startupFailure, .disconnect, .unfinished, .normal] {
                let audio = mode == .normal
                    ? Data(repeating: 0x41, count: Bailian.maxAudioBase64Bytes / 4 * 3 + 1) : wav
                let pending = try store.begin(audio, request: request)
                let file = try XCTUnwrap(store.audio.location(for: pending))
                let socket = ScriptedRecognitionSocket(mode)
                let stream = RealtimeRecognition(socket: socket, terms: [], languageHint: nil, id: "test")
                stream.append(.init(offset: 0, pcm: Data([0, 0])))
                let client = try Bailian(workspace: "workspace", apiKey: "test", log: { _ in }) { request in
                    XCTAssertNotEqual(mode, .normal)
                    XCTAssertEqual(try Data(contentsOf: file), wav)
                    XCTAssertEqual(store.read(pending.id)?.recordingState, .pending)
                    let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
                    XCTAssertEqual(payload["model"] as? String, "qwen3-asr-flash")
                    return try Self.response(request, text: original)
                }
                let text = try await VoiceProcessing.recognize(client: client, request: request, terms: [], timing: nil,
                    finalized: { try await stream.finish() }, loadAudio: {
                        XCTAssertNotEqual(mode, .normal)
                        return try Data(contentsOf: file)
                    }, persist: { try store.saveOriginal($0, for: pending.id) })
                let expected = mode == .normal ? "Hello world." : original
                XCTAssertEqual(text, expected)
                XCTAssertEqual(store.read(pending.id)?.originalTranscript, expected)
                XCTAssertEqual(store.read(pending.id)?.recordingState, .original)
            }
        }
    }

    func testUnsupportedFallbackLeavesWAVAndSkipsUpload() async throws {
        try await withRecordings { store, _ in
            let request = self.request(.dictate)
            let wav = Data(repeating: 0x41, count: Bailian.maxAudioBase64Bytes / 4 * 3 + 1)
            let pending = try store.begin(wav, request: request)
            let file = try XCTUnwrap(store.audio.location(for: pending))
            let client = try Bailian(workspace: "workspace", apiKey: "test", log: { _ in }) { _ in
                XCTFail("Oversized fallback must not leave the device")
                throw VoiceError.invalidResponse
            }
            do {
                _ = try await VoiceProcessing.recognize(client: client, request: request, terms: [], timing: nil,
                    finalized: { throw RealtimeRecognition.Failure.unfinished }, loadAudio: { try Data(contentsOf: file) },
                    persist: { try store.saveOriginal($0, for: pending.id) })
                XCTFail("Expected unsupported fallback")
            } catch VoiceError.oversizedAudio {}
            XCTAssertEqual(store.read(pending.id)?.recordingState, .pending)
            XCTAssertEqual(try Data(contentsOf: file), wav)
        }
    }

    func testTimingLogsOnceAndContainsOnlyTimingMetadata() async throws {
        try await withRecordings { store, _ in
            Diagnostics.setLogDirectory(store.audio.directory)
            defer { Diagnostics.setLogDirectory(nil) }
            let timing = VoiceTiming(action: .translate, session: "test-session")
            timing.recognized(since: .now)
            timing.processed(since: .now)
            timing.log(textAt: .now)
            timing.log(textAt: nil)
            let log = try String(contentsOf: store.audio.directory.appendingPathComponent("runtime.log"), encoding: .utf8)
            XCTAssertEqual(log.split(separator: "\n").count, 1)
            XCTAssertTrue(log.contains("voice_session_timing session=test-session action=translate"))
            XCTAssertNotNil(log.range(of: #"stop_to_text_ms=\d+ recognition_ms=\d+ post_processing_ms=\d+"#,
                                      options: .regularExpression))
        }
    }

    private func recognize(_ entry: HistoryEntry, store: RecordedVoice, client: Bailian,
                           checkActive: (() throws -> Void)? = nil) async throws -> String {
        try await VoiceProcessing.recognize(
            wav, client: client, request: XCTUnwrap(entry.request), terms: [], timing: nil,
            persist: { try store.saveOriginal($0, for: entry.id) }, checkActive: checkActive
        )
    }

    private func process(_ transcript: String, request: VoiceRequest, client: Bailian) async throws -> VoiceProcessing.Output {
        try await VoiceProcessing.process(transcript, request: request, client: client, terms: [],
                                          manualRetry: false, timing: nil)
    }

    private func request(_ action: VoiceAction) -> VoiceRequest {
        VoiceRequest(action: action, smart: true, language: .english, languageHint: nil, style: TextStyle(),
                     selection: action == .rewrite ? "测试" : nil, readOnly: false)
    }

    private func withRecordings(_ run: @MainActor (RecordedVoice, UserDefaults) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "RecordedVoiceTests." + directory.lastPathComponent
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        try await run(RecordedVoice(audio: HistoryAudio(directory: directory)), defaults)
    }

    nonisolated private static func response(_ request: URLRequest, text: String, status: Int = 200) throws
    -> (Data, URLResponse) {
        let body = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": text], "finish_reason": "stop"]]])
        let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: status,
                                                     httpVersion: nil, headerFields: nil))
        return (body, response)
    }

    nonisolated private static func systemPrompt(_ request: URLRequest) throws -> String {
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        return messages.first { $0["role"] as? String == "system" }?["content"] as? String ?? ""
    }
}
