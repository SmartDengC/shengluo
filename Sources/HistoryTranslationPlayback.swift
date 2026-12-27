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
                client: () throws -> Bailian) {
        let wasPlaying = entryID == entry.id
        stop()
        guard !wasPlaying else { return }
        switch Self.source(for: entry, audioURL: audioURL, fallback: fallback) {
        case .recording(let url):
            entryID = entry.id
            play(url: url)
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
        entryID = id
        isPreparing = true
        task = Task { [weak self] in
            do {
                let data = try await synthesizer.synthesize(text, language: language)
                try Task.checkCancellation()
                guard let self, self.entryID == id else { return }
                self.isPreparing = false
                self.play(data: data)
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.entryID == id else { return }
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

    private func play(url: URL) {
        do {
            start(try AVAudioPlayer(contentsOf: url))
        } catch {
            fail(error)
        }
    }

    private func play(data: Data) {
        do {
            start(try AVAudioPlayer(data: data))
        } catch {
            fail(error)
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
        if let error = error as? VoiceError, let description = error.errorDescription {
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
