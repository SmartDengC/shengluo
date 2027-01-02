import Foundation

/// Each stopped recording has its own WAV and atomic metadata file. The app and
/// keyboard extension can save independent sessions without rewriting a shared list.
struct RecordedVoice {
    let audio: HistoryAudio

    private var root: URL { audio.directory.appendingPathComponent("sessions", isDirectory: true) }

    func begin(_ data: Data, request: VoiceRequest) throws -> HistoryEntry {
        let id = UUID()
        let folder = directory(for: id)
        let file = try HistoryAudio(directory: folder).save(data, id: id)
        let entry = HistoryEntry(id: id, date: .now, action: request.action, text: "", audioFile: file,
                                 request: request, recordingState: .pending)
        do {
            try write(entry)
        } catch {
            delete(id)
            throw error
        }
        return entry
    }

    @discardableResult
    func saveOriginal(_ transcript: String, for id: UUID) throws -> String {
        guard var entry = read(id), audio.location(for: entry) != nil else { throw VoiceError.emptyAudio }
        if let original = entry.originalTranscript { return original }
        entry.text = transcript
        entry.originalTranscript = transcript
        entry.recordingState = .original
        try write(entry)
        return transcript
    }

    func complete(_ id: UUID, text: String, retainHistory: Bool, keepAudio: Bool) throws {
        guard var entry = read(id), entry.originalTranscript != nil else { throw VoiceError.emptyResponse }
        if !retainHistory {
            try FileManager.default.removeItem(at: directory(for: id))
            return
        }
        entry.text = text
        entry.translationSpeechLanguage = entry.request?.translationSpeechLanguage
        entry.recordingState = .completed
        if !keepAudio {
            entry.audioFile = nil
            entry.request = nil
        }
        try write(entry)
        if !keepAudio {
            do { try removeAudio(for: id) }
            catch { Diagnostics.record("history audio_cleanup_failure") }
        }
    }

    func update(_ id: UUID, change: (inout HistoryEntry) -> Void) -> Bool {
        guard var entry = read(id) else { return false }
        change(&entry)
        do {
            try write(entry)
            return true
        } catch {
            Diagnostics.record("history recording_update_failure")
            return false
        }
    }

    func read(_ id: UUID) -> HistoryEntry? {
        let file = directory(for: id).appendingPathComponent("entry.json")
        guard let data = try? Data(contentsOf: file),
              let entry = try? JSONDecoder().decode(HistoryEntry.self, from: data),
              entry.id == id, entry.recordingState != nil else { return nil }
        return entry
    }

    func entries() -> [HistoryEntry] {
        let folders = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        return (folders ?? []).compactMap { folder in
            UUID(uuidString: folder.lastPathComponent).flatMap(read)
        }
    }

    func prune(enabled: Bool, cutoff: Date?, keepAudio: Bool) {
        for entry in entries() where entry.recordingState == .completed {
            if !enabled || cutoff.map({ entry.date <= $0 }) == true {
                delete(entry.id)
            } else if !keepAudio {
                if entry.audioFile != nil {
                    _ = update(entry.id) {
                        $0.audioFile = nil
                        $0.request = nil
                    }
                }
                do { try removeAudio(for: entry.id) }
                catch { Diagnostics.record("history audio_cleanup_failure") }
            }
        }
    }

    func delete(_ id: UUID) {
        let folder = directory(for: id)
        if FileManager.default.fileExists(atPath: folder.path) {
            do { try FileManager.default.removeItem(at: folder) }
            catch { Diagnostics.record("history recording_delete_failure") }
        }
    }

    func directory(for id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    private func removeAudio(for id: UUID) throws {
        let file = directory(for: id).appendingPathComponent(id.uuidString + ".wav")
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }

    private func write(_ entry: HistoryEntry) throws {
        let data = try JSONEncoder().encode(entry)
        try data.write(to: directory(for: entry.id).appendingPathComponent("entry.json"), options: .atomic)
    }
}

@MainActor
final class VoiceTiming {
    private let started = ContinuousClock.now
    private let session: String
    private let action: VoiceAction
    private var recognition: Duration?
    private var processing: Duration = .zero
    private var logged = false

    init(action: VoiceAction, session: String = String(UUID().uuidString.prefix(8)).lowercased()) {
        self.action = action
        self.session = session
    }

    func recognized(since start: ContinuousClock.Instant) { recognition = start.duration(to: .now) }
    func processed(since start: ContinuousClock.Instant) { processing = start.duration(to: .now) }

    func log(textAt: ContinuousClock.Instant?) {
        guard !logged else { return }
        logged = true
        Diagnostics.record(
            "voice_session_timing session=\(session) action=\(action.rawValue) "
            + "stop_to_text_ms=\(milliseconds(textAt.map { started.duration(to: $0) })) "
            + "recognition_ms=\(milliseconds(recognition)) post_processing_ms=\(milliseconds(processing))"
        )
    }

    private func milliseconds(_ duration: Duration?) -> String {
        guard let components = duration?.components else { return "na" }
        return String(components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000)
    }
}

enum VoiceProcessing {
    struct Output {
        let text: String
        var searchURL: URL? = nil
        var polishFailed = false

        func canInsert(action: VoiceAction, fromHistory: Bool) -> Bool {
            !fromHistory && action != .ask
        }
    }

    @MainActor
    static func recognize(_ audio: Data, client: Bailian, request: VoiceRequest, terms: [String],
                          timing: VoiceTiming?, persist: (String) throws -> String,
                          checkActive: (() throws -> Void)? = nil) async throws -> String {
        try await recognize(client: client, request: request, terms: terms, timing: timing,
                            loadAudio: { audio }, requireFinal: false, persist: persist, checkActive: checkActive)
    }

    @MainActor
    static func recognize(client: Bailian, request: VoiceRequest, terms: [String], timing: VoiceTiming?,
                          finalized: (() async throws -> String)? = nil, loadAudio: () throws -> Data,
                          requireFinal: Bool = true, persist: (String) throws -> String,
                          checkActive: (() throws -> Void)? = nil) async throws -> String {
        let transcript: String
        do {
            let start = ContinuousClock.now
            defer { timing?.recognized(since: start) }
            var streamed: String?
            if let finalized {
                do {
                    streamed = try await finalized()
                } catch {
                    try Task.checkCancellation()
                    try checkActive?()
                    Diagnostics.record("voice_realtime_fallback")
                }
            }
            if let streamed {
                transcript = streamed
            } else {
                transcript = try await client.transcribe(loadAudio(), terms: terms, languageHint: request.languageHint,
                                                          requireFinal: requireFinal)
            }
        }
        try Task.checkCancellation()
        try checkActive?()
        return try persist(transcript)
    }

    @MainActor
    static func process(_ transcript: String, request: VoiceRequest, client: Bailian, terms: [String],
                        manualRetry: Bool, timing: VoiceTiming?, willProcess: (() -> Void)? = nil) async throws -> Output {
        if request.action == .dictate,
           !Bailian.shouldPolish(transcript, smart: request.smart, manualRetry: manualRetry) {
            return Output(text: transcript)
        }
        if request.action == .ask, let url = VoiceSearch.url(for: transcript) {
            return Output(text: transcript, searchURL: url)
        }
        willProcess?()
        let start = ContinuousClock.now
        defer { timing?.processed(since: start) }
        switch request.action {
        case .dictate:
            #if os(macOS)
            let input = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if input.count >= LongDictation.threshold {
                return Output(text: try await client.polishLongDictation(input, style: request.style, terms: terms))
            }
            #else
            let input = transcript
            #endif
            do {
                return Output(text: try await client.dictationText(input, style: request.style, smart: true,
                                                                  terms: terms, manualRetry: manualRetry))
            } catch {
                try Task.checkCancellation()
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
                return Output(text: transcript, polishFailed: true)
            }
        case .translate:
            return Output(text: try await client.translate(transcript, to: request.language, style: request.style,
                                                           terms: terms))
        case .rewrite:
            return Output(text: try await client.rewrite(request.selection ?? "", instruction: transcript,
                                                         style: request.style, readOnly: request.readOnly, terms: terms))
        case .ask:
            return Output(text: try await client.ask(transcript, style: request.style))
        }
    }
}
