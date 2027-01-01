import Foundation

enum HistoryRetention: String, Codable, CaseIterable, Identifiable {
    case hours24, week1, month1, year1, forever

    var id: Self { self }

    var title: String {
        switch self {
        case .hours24: "24 小时"
        case .week1: "7 天"
        case .month1: "1 个月"
        case .year1: "1 年"
        case .forever: "永久"
        }
    }

    func cutoff(at now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .hours24: now.addingTimeInterval(-86_400)
        case .week1: calendar.date(byAdding: .day, value: -7, to: now)
        case .month1: calendar.date(byAdding: .month, value: -1, to: now)
        case .year1: calendar.date(byAdding: .year, value: -1, to: now)
        case .forever: nil
        }
    }
}

struct HistoryEntry: Codable, Identifiable {
    enum RecordingState: String, Codable {
        case pending, original, completed
    }

    let id: UUID
    let date: Date
    let action: VoiceAction
    var text: String
    var audioFile: String? = nil
    var rating: Int? = nil
    var request: VoiceRequest? = nil
    var translationSpeechLanguage: String? = nil
    var originalTranscript: String? = nil
    var recordingState: RecordingState? = nil

    var needsRecovery: Bool { recordingState == .pending || recordingState == .original }

    var displayText: String {
        recordingState == .pending ? "录音待识别" : text
    }
}

enum HistoryOptimizeTarget: String, CaseIterable, Identifiable, Sendable {
    case original, chinese, english

    var id: Self { self }

    var title: String {
        switch self {
        case .original: "保持原文"
        case .chinese: "中文"
        case .english: "英文"
        }
    }

    func goal(style: TextStyle) -> String {
        switch self {
        case .original:
            "与原文相同的语言（中文保持中文，英文保持英文）。在同一语言内纠正语法、搭配和用词，不要翻译成其他语言"
        case .chinese: style.chinese
        case .english: style.english
        }
    }

    func speechLanguage(style: TextStyle, original: String) -> String {
        switch self {
        case .chinese: style.chinese == "繁體中文" ? "zh-TW" : "zh-CN"
        case .english: style.english == "英式英语" ? "en-GB" : "en-US"
        case .original: original
        }
    }
}

@MainActor
protocol HistoryTextUpdating: AnyObject {
    @discardableResult
    func updateHistoryText(id: UUID, text: String, speechLanguage: String?) -> Bool
}

struct HistoryOptimization: Equatable, Sendable {
    struct Note: Equatable, Sendable {
        var from: String
        var to: String
        var reason: String
    }

    var text: String
    var notes: [Note]

    static func parse(_ raw: String) throws -> HistoryOptimization {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw VoiceError.emptyResponse }
        let json = JSONExtraction.object(from: trimmed)
        guard let data = json.data(using: .utf8),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else {
            throw VoiceError.invalidResponse
        }
        let text = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw VoiceError.emptyResponse }
        return HistoryOptimization(text: text, notes: JSONExtraction.notes(from: payload.notes))
    }

    private struct Payload: Decodable {
        let text: String
        let notes: [JSONExtraction.NotePayload]?
    }
}

enum JSONExtraction {
    struct NotePayload: Decodable {
        let from: String?
        let to: String?
        let reason: String?
    }

    static func object(from text: String) -> String {
        var body = text
        if body.hasPrefix("```") {
            body = String(body.drop(while: { $0 != "\n" }).dropFirst())
            if let end = body.range(of: "```") { body = String(body[..<end.lowerBound]) }
            body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let start = body.firstIndex(of: "{"), let end = body.lastIndex(of: "}") {
            return String(body[start...end])
        }
        return body
    }

    static func notes(from payloads: [NotePayload]?) -> [HistoryOptimization.Note] {
        (payloads ?? []).compactMap { note in
            let from = note.from?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let to = note.to?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let reason = note.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !from.isEmpty || !to.isEmpty else { return nil }
            return HistoryOptimization.Note(from: from, to: to, reason: reason)
        }
    }
}

struct HistoryAudio {
    #if os(macOS)
    var directory: URL = URL.applicationSupportDirectory
        .appendingPathComponent("com.shengluo.mac/audio", isDirectory: true)
    #else
    var directory: URL = URL.applicationSupportDirectory
        .appendingPathComponent("com.shengluo.ios/audio", isDirectory: true)
    #endif

    func save(_ audio: Data, id: UUID) throws -> String {
        let name = id.uuidString + ".wav"
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent(name)
        try audio.write(to: file, options: .atomic)
        do {
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            try? manager.removeItem(at: file)
            throw error
        }
        return name
    }

    func location(for entry: HistoryEntry) -> URL? {
        guard entry.audioFile == entry.id.uuidString + ".wav" else { return nil }
        let folder = entry.recordingState == nil ? directory : RecordedVoice(audio: self).directory(for: entry.id)
        let file = folder.appendingPathComponent(entry.id.uuidString + ".wav")
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map({
            $0.isRegularFile == true && $0.isSymbolicLink != true
        }) == true else { return nil }
        return file
    }

    func prune(keeping names: Set<String>) {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for file in files where file.pathExtension == "wav"
            && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil
            && !names.contains(file.lastPathComponent) {
            do {
                try manager.removeItem(at: file)
            } catch {
                Diagnostics.record("history audio_cleanup_failure")
            }
        }
    }
}


@MainActor
protocol LocalHistoryPreferences: HistoryTextUpdating {
    var localHistory: LocalHistory { get set }
    var historyEnabled: Bool { get }
    var historyRetention: HistoryRetention { get }
    var keepAudio: Bool { get }
}

extension LocalHistoryPreferences {
    var audio: HistoryAudio { localHistory.audio }
    var recordings: RecordedVoice { RecordedVoice(audio: audio) }
    var history: [HistoryEntry] { localHistory.entries }

    func reloadRecordings() { localHistory.reload() }

    func pruneHistory(at now: Date = .now) {
        localHistory.prune(enabled: historyEnabled, cutoff: historyRetention.cutoff(at: now), keepAudio: keepAudio)
    }

    @discardableResult
    func record(_ text: String, request: VoiceRequest, audio data: Data?, updating id: UUID? = nil) -> Bool {
        guard historyEnabled else { return false }
        pruneHistory()
        return localHistory.record(text, request: request, audio: data, updating: id, keepAudio: keepAudio)
    }

    @discardableResult
    func updateHistoryText(id: UUID, text: String, speechLanguage: String?) -> Bool {
        localHistory.update(id) {
            $0.text = text
            $0.translationSpeechLanguage = speechLanguage
        }
    }

    func rateHistory(_ id: UUID, rating: Int?) {
        guard rating.map({ (1...5).contains($0) }) ?? true else { return }
        _ = localHistory.update(id) { $0.rating = rating }
    }

    func deleteHistory(_ id: UUID) {
        localHistory.delete(id)
        pruneHistory()
    }

    func clearHistory() {
        localHistory.clear()
        pruneHistory()
    }
}

struct LocalHistory {
    let audio: HistoryAudio
    private let defaults: UserDefaults
    private var legacy: [HistoryEntry] {
        didSet {
            if let data = try? JSONEncoder().encode(legacy) { defaults.set(data, forKey: "history") }
        }
    }
    private var recorded: [HistoryEntry] = []
    private var recordings: RecordedVoice { RecordedVoice(audio: audio) }

    var entries: [HistoryEntry] { (legacy + recorded).sorted { $0.date > $1.date } }

    init(defaults: UserDefaults, audio: HistoryAudio) {
        self.defaults = defaults
        self.audio = audio
        legacy = defaults.data(forKey: "history").flatMap { try? JSONDecoder().decode([HistoryEntry].self, from: $0) } ?? []
    }

    mutating func reload() {
        recorded = recordings.entries()
    }

    mutating func record(_ text: String, request: VoiceRequest, audio data: Data?, updating id: UUID?,
                         keepAudio: Bool) -> Bool {
        if let id {
            guard let index = legacy.firstIndex(where: { $0.id == id }), audio.location(for: legacy[index]) != nil else {
                return false
            }
            legacy[index].text = text
            legacy[index].translationSpeechLanguage = request.translationSpeechLanguage
            return true
        }
        var entry = HistoryEntry(id: UUID(), date: .now, action: request.action, text: text,
                                 translationSpeechLanguage: request.translationSpeechLanguage)
        var retained = true
        if keepAudio, let data {
            do {
                entry.audioFile = try audio.save(data, id: entry.id)
                entry.request = request
            } catch {
                retained = false
                Diagnostics.record("history audio_save_failure")
            }
        }
        legacy.insert(entry, at: 0)
        return retained
    }

    mutating func update(_ id: UUID, change: (inout HistoryEntry) -> Void) -> Bool {
        if recordings.update(id, change: change) {
            recorded = recordings.entries()
            return true
        }
        guard let index = legacy.firstIndex(where: { $0.id == id }) else { return false }
        change(&legacy[index])
        return true
    }

    mutating func delete(_ id: UUID) {
        recordings.delete(id)
        legacy.removeAll { $0.id == id }
    }

    mutating func clear() {
        for entry in recordings.entries() { recordings.delete(entry.id) }
        legacy = []
    }

    mutating func prune(enabled: Bool, cutoff: Date?, keepAudio: Bool) {
        var retained = enabled ? legacy.filter { entry in cutoff.map { entry.date > $0 } ?? true } : []
        for index in retained.indices where retained[index].audioFile != nil {
            if !keepAudio || audio.location(for: retained[index]) == nil {
                retained[index].audioFile = nil
                retained[index].request = nil
            }
        }
        if retained.count != legacy.count || zip(retained, legacy).contains(where: { $0.audioFile != $1.audioFile }) {
            legacy = retained
        }
        audio.prune(keeping: Set(retained.compactMap(\.audioFile)))
        recordings.prune(enabled: enabled, cutoff: cutoff, keepAudio: keepAudio)
        recorded = recordings.entries()
    }
}
