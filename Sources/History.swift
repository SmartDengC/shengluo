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
    let id: UUID
    let date: Date
    let action: VoiceAction
    var text: String
    var audioFile: String? = nil
    var rating: Int? = nil
    var request: VoiceRequest? = nil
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
        let file = directory.appendingPathComponent(entry.id.uuidString + ".wav")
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
