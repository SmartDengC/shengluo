import Foundation
import Synchronization

protocol RecognitionSocket: Sendable {
    func send(_ message: URLSessionWebSocketTask.Message) async throws
    func receive() async throws -> URLSessionWebSocketTask.Message
    func close()
}

extension URLSessionWebSocketTask: RecognitionSocket {
    func close() { cancel(with: .goingAway, reason: nil) }
}

final class RealtimeRecognition: Sendable {
    static let model = "fun-asr-realtime"
    static let sampleRate = 16_000
    // Leave time for finalization before the workspace endpoint's 3600-second timeout.
    static let captureLimit = 3_570

    enum Failure: Error {
        case discontinuity, protocolError, unfinished
    }

    struct Packet: Sendable {
        let offset: Int
        let pcm: Data
    }

    private let input: AsyncThrowingStream<Packet, Error>.Continuation
    private let socket: any RecognitionSocket
    private let task: Task<String, Error>
    private let finalizationTimeout: Duration

    init(socket: any RecognitionSocket, terms: [String], languageHint: TranslationLanguage?,
         id: String = UUID().uuidString.lowercased(), startupTimeout: Duration = .seconds(10),
         finalizationTimeout: Duration = .seconds(15)) {
        self.socket = socket
        self.finalizationTimeout = finalizationTimeout
        // Approximately 10 seconds of 100 ms capture packets while the handshake completes.
        let (packets, input) = AsyncThrowingStream<Packet, Error>.makeStream(bufferingPolicy: .bufferingOldest(100))
        self.input = input
        task = Task {
            defer {
                socket.close()
                input.finish()
            }
            return try await withTaskCancellationHandler {
                try await Self.start(socket, id: id, terms: terms, languageHint: languageHint, timeout: startupTimeout)
                return try await Self.transcribe(socket, id: id, packets: packets)
            } onCancel: {
                socket.close()
            }
        }
    }

    func append(_ packet: Packet) {
        if case .dropped = input.yield(packet) { invalidate() }
    }

    func invalidate() {
        input.finish(throwing: Failure.discontinuity)
        socket.close()
    }

    func cancel() {
        input.finish(throwing: CancellationError())
        task.cancel()
    }

    func finish() async throws -> String {
        input.finish()
        let timeout = Self.closeAfter(finalizationTimeout, socket: socket)
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            cancel()
        }
    }

    private static func closeAfter(_ timeout: Duration, socket: any RecognitionSocket) -> Task<Void, Never> {
        Task {
            do { try await Task.sleep(for: timeout) }
            catch { return }
            socket.close()
        }
    }

    private static func start(_ socket: any RecognitionSocket, id: String, terms: [String],
                              languageHint: TranslationLanguage?, timeout: Duration) async throws {
        let deadline = closeAfter(timeout, socket: socket)
        defer { deadline.cancel() }
        try await socket.send(startMessage(id: id, terms: terms, languageHint: languageHint))
        guard try await event(from: socket, id: id).header.event == "task-started" else {
            throw Failure.protocolError
        }
    }

    private enum Exchange: Sendable {
        case sent, recognized(String)
    }

    private final class FinishSignal: Sendable {
        let requested = Mutex(false)
    }

    private static func transcribe(_ socket: any RecognitionSocket, id: String,
                                   packets: AsyncThrowingStream<Packet, Error>) async throws -> String {
        let finish = FinishSignal()
        return try await withThrowingTaskGroup(of: Exchange.self) { group in
            group.addTask {
                try await sendAudio(packets, to: socket)
                let command = try message("finish-task", id: id, payload: ["input": [:]])
                finish.requested.withLock { $0 = true }
                try await socket.send(command)
                return .sent
            }
            group.addTask {
                let text = try await collect(from: socket, id: id, finish: finish)
                return .recognized(text)
            }
            do {
                var transcript: String?
                for try await result in group {
                    if case .recognized(let text) = result { transcript = text }
                }
                guard let transcript else { throw Failure.unfinished }
                return transcript
            } catch {
                socket.close()
                group.cancelAll()
                throw error
            }
        }
    }

    private static func sendAudio(_ packets: AsyncThrowingStream<Packet, Error>,
                                  to socket: any RecognitionSocket) async throws {
        var offset = 0
        for try await packet in packets {
            guard packet.offset == offset, !packet.pcm.isEmpty, packet.pcm.count.isMultiple(of: 2) else {
                throw Failure.discontinuity
            }
            try await socket.send(.data(packet.pcm))
            offset += packet.pcm.count
        }
        try Task.checkCancellation()
        guard offset > 0 else { throw VoiceError.emptyAudio }
    }

    private static func collect(from socket: any RecognitionSocket, id: String,
                                finish: FinishSignal) async throws -> String {
        var transcript = ""
        var nextSentence = 1
        var hasPartial = false
        while true {
            let message = try await event(from: socket, id: id)
            switch message.header.event {
            case "result-generated":
                guard let sentence = message.payload?.output?.sentence else { throw Failure.protocolError }
                if sentence.heartbeat == true { continue }
                guard sentence.sentenceID == nextSentence, let ended = sentence.sentenceEnd else {
                    throw Failure.discontinuity
                }
                hasPartial = !ended
                if ended {
                    guard let text = sentence.text else { throw Failure.protocolError }
                    appendSentence(text, to: &transcript)
                    nextSentence += 1
                }
            case "task-finished":
                guard finish.requested.withLock({ $0 }), !hasPartial else { throw Failure.unfinished }
                guard !transcript.isEmpty else { throw VoiceError.emptyResponse }
                return transcript
            default:
                throw Failure.protocolError
            }
        }
    }

    private static func appendSentence(_ sentence: String, to transcript: inout String) {
        let text = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = text.first else { return }
        if let last = transcript.last, last.isASCII, first.isASCII,
           !first.isPunctuation, !last.isWhitespace {
            transcript += " "
        }
        transcript += text
    }

    private static func event(from socket: any RecognitionSocket, id: String) async throws -> Event {
        guard case .string(let json) = try await socket.receive() else { throw Failure.protocolError }
        let event = try JSONDecoder().decode(Event.self, from: Data(json.utf8))
        guard event.header.taskID == id else { throw Failure.protocolError }
        return event
    }

    static func startMessage(id: String, terms: [String],
                             languageHint: TranslationLanguage?) throws -> URLSessionWebSocketTask.Message {
        var vocabulary = ""
        for word in DictionaryTerms.recognitionTerms(terms) {
            let separator = vocabulary.isEmpty ? "" : "、"
            guard (vocabulary + separator + word).unicodeScalars.count <= 400 else { break }
            vocabulary += separator + word
        }
        var input: [String: Any] = [:]
        if !vocabulary.isEmpty {
            input["context"] = [["role": "user", "content": [["type": "input_text", "text": vocabulary]]]]
        }
        var parameters: [String: Any] = ["format": "pcm", "sample_rate": sampleRate, "heartbeat": true]
        if let languageHint { parameters["language_hints"] = [languageHint.asrCode] }
        return try message("run-task", id: id, payload: [
            "task_group": "audio", "task": "asr", "function": "recognition", "model": model,
            "parameters": parameters, "input": input
        ])
    }

    private static func message(_ action: String, id: String,
                                payload: [String: Any]) throws -> URLSessionWebSocketTask.Message {
        let bytes = try JSONSerialization.data(withJSONObject: [
            "header": ["action": action, "task_id": id, "streaming": "duplex"],
            "payload": payload
        ])
        return .string(String(decoding: bytes, as: UTF8.self))
    }

    private struct Event: Decodable {
        struct Header: Decodable {
            let taskID: String
            let event: String

            enum CodingKeys: String, CodingKey {
                case taskID = "task_id"
                case event
            }
        }

        struct Payload: Decodable {
            struct Output: Decodable {
                struct Sentence: Decodable {
                    let sentenceID: Int?
                    let sentenceEnd: Bool?
                    let heartbeat: Bool?
                    let text: String?

                    enum CodingKeys: String, CodingKey {
                        case sentenceID = "sentence_id"
                        case sentenceEnd = "sentence_end"
                        case heartbeat, text
                    }
                }
                let sentence: Sentence?
            }
            let output: Output?
        }
        let header: Header
        let payload: Payload?
    }
}
