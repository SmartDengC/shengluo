import AVFoundation
import Foundation
import Synchronization
import XCTest
@testable import Shengluo

@MainActor
final class RealtimeRecognitionTests: XCTestCase {
    func testBeijingWorkspaceEndpointAndOnlyCorrectTerms() throws {
        XCTAssertEqual(Bailian.realtimeEndpoint(for: "WS-test")?.absoluteString,
                       "wss://ws-test.cn-beijing.maas.aliyuncs.com/api-ws/v1/inference")
        XCTAssertNil(Bailian.realtimeEndpoint(for: "dashscope.aliyuncs.com"))
        XCTAssertNil(Bailian.realtimeEndpoint(for: "ws.cn-beijing.maas.aliyuncs.com/redirect"))
        let message = try RealtimeRecognition.startMessage(
            id: "test", terms: ["声洛 → 声落", "声落", "Orca", String(repeating: "测", count: 395)], languageHint: .chinese
        )
        guard case .string(let json) = message else { return XCTFail("Expected a JSON command") }
        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let payload = try XCTUnwrap(envelope["payload"] as? [String: Any])
        XCTAssertEqual(payload["model"] as? String, "fun-asr-realtime")
        let params = try XCTUnwrap(payload["parameters"] as? [String: Any])
        XCTAssertEqual(params["sample_rate"] as? Int, 16_000)
        XCTAssertEqual(params["format"] as? String, "pcm")
        XCTAssertEqual(params["language_hints"] as? [String], ["zh"])
        let input = try XCTUnwrap(payload["input"] as? [String: Any])
        let context = try XCTUnwrap(input["context"] as? [[String: Any]])
        let words = try XCTUnwrap(context.first?["content"] as? [[String: String]])
        XCTAssertEqual(words, [["type": "input_text", "text": "声落、Orca"]])
    }

    func testOrderedCaptureAndFinalizeDiscardInterimText() async throws {
        let socket = ScriptedRecognitionSocket(.normal)
        let stream = session(socket)
        stream.append(.init(offset: 0, pcm: Data([1, 2])))
        stream.append(.init(offset: 2, pcm: Data([3, 4])))
        let text = try await stream.finish()
        XCTAssertEqual(text, "Hello world.")
        XCTAssertEqual(socket.sent.withLock { $0 }, [.start, .pcm(Data([1, 2])), .pcm(Data([3, 4])), .finish])
    }

    func testStartupDisconnectGapReorderAndUnfinishedFail() async {
        await assertStreamFails(.startupFailure)
        await assertStreamFails(.startupTimeout)
        await assertStreamFails(.disconnect)
        await assertStreamFails(.unfinished)
        await assertStreamFails(.finalizationTimeout)
        await assertStreamFails(.sentenceGap)
        await assertStreamFails(.normal, offsets: [0, 4])
        await assertStreamFails(.normal, offsets: [0, 2, 0])
    }

    func testMicrophoneWritesAndStreamsSameSixteenKHzPCM() async throws {
        let socket = ScriptedRecognitionSocket(.normal)
        let stream = session(socket)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let microphone = try StreamingMicrophone(url: url, format: format, recognition: stream)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800))
        buffer.frameLength = 4_800
        let samples = try XCTUnwrap(buffer.floatChannelData?.pointee)
        samples.initialize(repeating: 0.25, count: Int(buffer.frameLength))
        XCTAssertTrue(microphone.capture(buffer, at: AVAudioTime(sampleTime: 0, atRate: format.sampleRate)))
        XCTAssertTrue(microphone.capture(buffer, at: AVAudioTime(sampleTime: 4_800, atRate: format.sampleRate)))
        microphone.finish()
        _ = try await stream.finish()

        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
        XCTAssertEqual(file.fileFormat.sampleRate, 16_000)
        XCTAssertEqual(file.fileFormat.channelCount, 1)
        XCTAssertEqual(file.length, 3_200)
        let saved = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 3_200))
        try file.read(into: saved)
        let savedPCM = Data(bytes: try XCTUnwrap(saved.int16ChannelData?.pointee), count: Int(saved.frameLength) * 2)
        let streamedPCM = socket.sent.withLock { events in
            events.reduce(into: Data()) { data, event in
                if case .pcm(let pcm) = event { data.append(pcm) }
            }
        }
        XCTAssertEqual(streamedPCM, savedPCM)
    }

    private func assertStreamFails(_ mode: ScriptedRecognitionSocket.Mode, offsets: [Int] = [0],
                                   file: StaticString = #filePath, line: UInt = #line) async {
        let stream = session(ScriptedRecognitionSocket(mode))
        for offset in offsets { stream.append(.init(offset: offset, pcm: Data([0, 0]))) }
        do {
            _ = try await stream.finish()
            XCTFail("An incomplete or discontinuous stream must fail", file: file, line: line)
        } catch {}
    }

    private func session(_ socket: ScriptedRecognitionSocket) -> RealtimeRecognition {
        RealtimeRecognition(socket: socket, terms: [], languageHint: nil, id: "test",
                            startupTimeout: .milliseconds(100), finalizationTimeout: .seconds(1))
    }
}

final class ScriptedRecognitionSocket: RecognitionSocket {
    enum Mode { case normal, startupFailure, startupTimeout, disconnect, unfinished, finalizationTimeout, sentenceGap }
    enum Sent: Equatable { case start, pcm(Data), finish }

    let sent = Mutex<[Sent]>([])
    private let mode: Mode
    private let events: AsyncThrowingStream<URLSessionWebSocketTask.Message, Error>
    private let incoming: AsyncThrowingStream<URLSessionWebSocketTask.Message, Error>.Continuation

    init(_ mode: Mode) {
        self.mode = mode
        (events, incoming) = AsyncThrowingStream.makeStream()
    }

    func send(_ message: URLSessionWebSocketTask.Message) async throws {
        switch message {
        case .data(let data):
            sent.withLock { $0.append(.pcm(data)) }
            if mode == .disconnect { close() }
        case .string(let json):
            if json.contains("run-task") {
                sent.withLock { $0.append(.start) }
                if mode == .startupFailure { throw URLError(.cannotConnectToHost) }
                if mode != .startupTimeout { emit("task-started") }
                return
            }
            sent.withLock { $0.append(.finish) }
            if mode == .finalizationTimeout { return }
            sentence(id: 1, text: "interim text", final: false)
            if mode != .unfinished {
                sentence(id: 1, text: "Hello", final: true)
                sentence(id: mode == .sentenceGap ? 3 : 2, text: "world.", final: true)
            }
            emit("task-finished")
        @unknown default:
            throw VoiceError.invalidResponse
        }
    }

    func receive() async throws -> URLSessionWebSocketTask.Message {
        var iterator = events.makeAsyncIterator()
        guard let event = try await iterator.next() else { throw URLError(.networkConnectionLost) }
        return event
    }

    func close() { incoming.finish(throwing: URLError(.networkConnectionLost)) }

    private func sentence(id: Int, text: String, final: Bool) {
        emit("result-generated", payload: """
          {"output":{"sentence":{"sentence_id":\(id),"text":"\(text)","sentence_end":\(final)}}}
        """)
    }

    private func emit(_ name: String, payload: String = "{}") {
        incoming.yield(.string("""
        {"header":{"event":"\(name)","task_id":"test"},"payload":\(payload)}
        """))
    }
}
