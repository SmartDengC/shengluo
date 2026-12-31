import AVFoundation
import Combine
import NaturalLanguage

@MainActor
final class HistoryTranslationPlayback: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var entryID: UUID?
    @Published private(set) var error: String?
    @Published private(set) var isPreparing = false

    private var player: AVAudioPlayer?
    private var task: Task<Void, Never>?

    enum Source: Equatable {
        case recording(URL)
        case text(String, language: String)
    }

    static func source(for entry: HistoryEntry, audioURL: URL?, fallback: TranslationLanguage) -> Source? {
        if let audioURL { return .recording(audioURL) }
        let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return .text(text, language: language(for: entry, fallback: fallback))
    }

    func toggle(_ entry: HistoryEntry, fallback: TranslationLanguage, audioURL: URL?,
                client: @escaping @MainActor () throws -> Bailian) {
        let wasPlaying = entryID == entry.id
        stop()
        guard !wasPlaying else { return }
        switch Self.source(for: entry, audioURL: audioURL, fallback: fallback) {
        case .recording(let url):
            playRecording(url, entry: entry, fallback: fallback, client: client)
        case .text(let text, let language):
            synthesize(text, language: language, id: entry.id, client: client)
        case nil:
            return
        }
    }

    func toggleText(_ text: String, language: String, id: UUID, client: () throws -> Bailian) {
        let wasPlaying = entryID == id
        stop()
        guard !wasPlaying else { return }
        synthesize(text, language: language, id: id, client: client)
    }

    func stop() {
        error = nil
        isPreparing = false
        task?.cancel()
        task = nil
        player?.delegate = nil
        player?.stop()
        player = nil
        entryID = nil
    }

    private func synthesize(_ text: String, language: String, id: UUID, client: () throws -> Bailian) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let synthesizer: Bailian
        do {
            synthesizer = try client()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? VoiceError.setup.errorDescription
            return
        }
        preparePlayback(id: id) {
            let data = try await synthesizer.synthesize(text, language: language)
            return try await Self.makePlayer(from: .data(data))
        }
    }

    private func preparePlayback(id: UUID, prepare: @escaping @MainActor () async throws -> AVAudioPlayer) {
        entryID = id
        isPreparing = true
        task = Task { [weak self] in
            do {
                let player = try await prepare()
                try Task.checkCancellation()
                guard let self else { return }
                self.task = nil
                self.isPreparing = false
                self.start(player)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.task = nil
                self.fail(error)
            }
        }
    }

    static func language(for entry: HistoryEntry, fallback: TranslationLanguage) -> String {
        if let language = entry.translationSpeechLanguage ?? entry.request?.translationSpeechLanguage {
            return language
        }
        switch NLLanguageRecognizer.dominantLanguage(for: entry.text) {
        case .simplifiedChinese: return "zh-CN"
        case .traditionalChinese: return "zh-TW"
        case .undetermined, nil: return fallback.asrCode
        case let language?: return language.rawValue
        }
    }

    enum RecordingPreparation: Equatable, Sendable {
        case ready(Data, gain: Double)
        case silent
        case unparsed
    }

    /// Inspects a PCM16 WAV in memory without modifying the file on disk.
    /// Quiet recordings (e.g. Bluetooth headset mics around -40 dBFS) are boosted toward -18 dBFS
    /// with soft limiting; completely silent recordings trigger a TTS fallback when text exists.
    nonisolated static func prepareRecordingData(_ wav: Data) throws -> RecordingPreparation {
        guard wav.count >= 44,
              wav.subdata(in: 0..<4) == Data("RIFF".utf8),
              wav.subdata(in: 8..<12) == Data("WAVE".utf8) else {
            return .unparsed
        }
        var offset = 12
        var isPCM16 = false
        var dataRange: Range<Int>?

        while offset + 8 <= wav.count {
            try Task.checkCancellation()
            let chunkID = String(decoding: wav[offset..<(offset + 4)], as: UTF8.self)
            let chunkSize = Int(readUInt32LE(wav, at: offset + 4))
            let bodyStart = offset + 8
            guard chunkSize >= 0, bodyStart <= wav.count else { return .unparsed }
            let bodyEnd = min(bodyStart + chunkSize, wav.count)
            if chunkID == "fmt ", bodyEnd - bodyStart >= 16 {
                let format = readUInt16LE(wav, at: bodyStart)
                let bits = readUInt16LE(wav, at: bodyStart + 14)
                isPCM16 = (format == 1 && bits == 16)
            } else if chunkID == "data" {
                dataRange = bodyStart..<bodyEnd
            }
            offset = bodyStart + chunkSize + (chunkSize & 1)
        }

        guard isPCM16, let range = dataRange, range.count >= 2 else {
            return .unparsed
        }

        let sampleCount = range.count / 2
        var sumSquares = 0.0
        var peak = 0
        for index in 0..<sampleCount {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            let byteOffset = range.lowerBound + index * 2
            let sample = Int(readInt16LE(wav, at: byteOffset))
            let magnitude = abs(sample)
            if magnitude > peak { peak = magnitude }
            let d = Double(sample)
            sumSquares += d * d
        }

        let rms = (sumSquares / Double(sampleCount)).squareRoot()
        if peak <= 12 || rms < 1.0 {
            return .silent
        }

        let fullScale = 32768.0
        let targetRMS = 0.125 * fullScale // ~ -18 dBFS
        let maxGain = 16.0                // cap at +24 dB to avoid harsh noise amplification
        let desiredGain = targetRMS / rms
        let gain = min(max(desiredGain, 1.0), maxGain)
        guard gain > 1.05 else {
            return .ready(wav, gain: 1.0)
        }

        var normalized = wav
        let knee = 0.85
        let headroom = 1.0 - knee
        try normalized.withUnsafeMutableBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            for index in 0..<sampleCount {
                if index.isMultiple(of: 4096) { try Task.checkCancellation() }
                let byteOffset = range.lowerBound + index * 2
                let raw = Int16(bitPattern: UInt16(bytes[byteOffset]) | (UInt16(bytes[byteOffset + 1]) << 8))
                var sample = (Double(raw) / fullScale) * gain
                let sign: Double = sample < 0 ? -1.0 : 1.0
                let magnitude = abs(sample)
                if magnitude > knee {
                    sample = sign * (knee + headroom * tanh((magnitude - knee) / headroom))
                }
                let clamped = max(-32767.0, min(32767.0, (sample * 32767.0).rounded()))
                let bits = UInt16(bitPattern: Int16(clamped))
                bytes[byteOffset] = UInt8(truncatingIfNeeded: bits)
                bytes[byteOffset + 1] = UInt8(truncatingIfNeeded: bits >> 8)
            }
        }
        return .ready(normalized, gain: gain)
    }

    private nonisolated static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private nonisolated static func readInt16LE(_ data: Data, at offset: Int) -> Int16 {
        Int16(bitPattern: readUInt16LE(data, at: offset))
    }

    private nonisolated static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private func playRecording(_ url: URL, entry: HistoryEntry, fallback: TranslationLanguage,
                               client: @escaping @MainActor () throws -> Bailian) {
        preparePlayback(id: entry.id) {
            let recording = try await Self.readRecording(at: url)
            try Task.checkCancellation()
            switch recording {
            case .ready(let playable, let gain):
                Diagnostics.record(String(format: "history_playback source=recording gain=%.2f", gain))
                return try await Self.makePlayer(from: .data(playable))
            case .silent:
                let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw PlaybackError.silentRecording }
                Diagnostics.record("history_playback source=recording_silent_fallback_tts")
                let language = Self.language(for: entry, fallback: fallback)
                let data = try await client().synthesize(text, language: language)
                return try await Self.makePlayer(from: .data(data))
            case .unparsed:
                Diagnostics.record("history_playback source=recording_raw")
                return try await Self.makePlayer(from: .file(url))
            }
        }
    }

    private enum PlaybackError: LocalizedError {
        case silentRecording

        var errorDescription: String? { "原始录音没有声音，也没有可朗读的文本。" }
    }

    private enum PlayerInput: Sendable {
        case data(Data)
        case file(URL)
    }

    private nonisolated static func readRecording(at url: URL) async throws -> RecordingPreparation {
        try Task.checkCancellation()
        let data = try Data(contentsOf: url)
        try Task.checkCancellation()
        return try prepareRecordingData(data)
    }

    private nonisolated static func makePlayer(from input: PlayerInput) async throws -> sending AVAudioPlayer {
        try Task.checkCancellation()
        // Transfer the new player to the main actor for audio-session activation and playback.
        switch input {
        case .data(let data): return try AVAudioPlayer(data: data)
        case .file(let url): return try AVAudioPlayer(contentsOf: url)
        }
    }

    private func start(_ player: AVAudioPlayer) {
        #if os(iOS)
        activatePlaybackSession()
        #endif
        player.delegate = self
        guard player.prepareToPlay(), player.play() else {
            self.error = "无法播放这条内容。"
            entryID = nil
            isPreparing = false
            return
        }
        self.player = player
    }

    #if os(iOS)
    private func activatePlaybackSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true)
        } catch {
            Diagnostics.record("history_playback_session_failure")
        }
    }
    #endif

    private func fail(_ error: Error) {
        isPreparing = false
        player?.delegate = nil
        player?.stop()
        player = nil
        entryID = nil
        if let description = (error as? VoiceError)?.errorDescription
            ?? (error as? PlaybackError)?.errorDescription {
            self.error = description
        } else {
            let ns = error as NSError
            Diagnostics.record("history_playback_failed domain=\(ns.domain) code=\(ns.code)")
            self.error = "无法播放这条内容。"
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        finish(ObjectIdentifier(player))
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        finish(ObjectIdentifier(player))
    }

    private nonisolated func finish(_ id: ObjectIdentifier) {
        Task { @MainActor [weak self] in
            guard let self, let player, ObjectIdentifier(player) == id else { return }
            self.player = nil
            entryID = nil
            isPreparing = false
        }
    }
}
