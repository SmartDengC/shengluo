import Foundation

extension VoiceAction {
    var allowsAutomaticKeyboardInsertion: Bool { self != .ask }
}

enum KeyboardHandoff {
    static let appGroupID = "group.com.shengluo.ios"
    static let keychainService = "com.shengluo.ios.bailian"
    static let keychainAccount = "beijing-api-key"
    static let urlScheme = "shengluo"
    static let startKeyboardSessionURL = URL(string: "\(urlScheme)://keyboard-session")!
    static let defaultPendingLifetime: TimeInterval = 300

    struct PendingInsertion: Codable, Equatable, Sendable {
        let id: UUID
        let text: String
        let action: VoiceAction
        let createdAt: Date
        let expiresAt: Date

        init(
            id: UUID = UUID(),
            text: String,
            action: VoiceAction,
            createdAt: Date = .now,
            lifetime: TimeInterval = KeyboardHandoff.defaultPendingLifetime
        ) {
            self.id = id
            self.text = text
            self.action = action
            self.createdAt = createdAt
            self.expiresAt = createdAt.addingTimeInterval(lifetime)
        }

        func isValid(at now: Date = .now) -> Bool {
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && now <= expiresAt
        }
    }

    struct LaunchRequest: Equatable, Sendable {
        let action: VoiceAction
        let language: TranslationLanguage?
        let fromKeyboard: Bool
    }

    static func makeRecordURL(
        action: VoiceAction,
        language: TranslationLanguage? = nil,
        fromKeyboard: Bool = true
    ) -> URL? {
        var components = URLComponents()
        components.scheme = urlScheme
        components.host = "record"
        var items = [URLQueryItem(name: "action", value: action.rawValue)]
        if let language {
            items.append(URLQueryItem(name: "lang", value: language.rawValue))
        }
        if fromKeyboard {
            items.append(URLQueryItem(name: "source", value: "keyboard"))
        }
        components.queryItems = items
        return components.url
    }

    static func parseLaunchURL(_ url: URL) -> LaunchRequest? {
        guard url.scheme?.lowercased() == urlScheme,
              url.host?.lowercased() == "record",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let items = components.queryItems ?? []
        let actionRaw = items.first(where: { $0.name == "action" })?.value ?? VoiceAction.dictate.rawValue
        guard let action = VoiceAction(rawValue: actionRaw) else { return nil }
        let langRaw = items.first(where: { $0.name == "lang" })?.value
        let language = langRaw.flatMap(TranslationLanguage.init(rawValue:))
        let fromKeyboard = items.first(where: { $0.name == "source" })?.value == "keyboard"
        return LaunchRequest(action: action, language: language, fromKeyboard: fromKeyboard)
    }
}

enum InPlaceVoice {
    static let sessionDuration: TimeInterval = 5 * 60
    static let commandLifetime: TimeInterval = 8
    static let responseLifetime: TimeInterval = 60

    struct Session: Codable, Equatable {
        let id: UUID
        let expiresAt: Date
    }

    struct Command: Codable {
        enum Kind: String, Codable { case start, stop, cancel, endSession }
        let id: UUID
        let sessionID: UUID
        let requestID: UUID
        let kind: Kind
        let action: VoiceAction
        let language: TranslationLanguage
        let createdAt: Date
        let hostTime: UInt64
    }

    struct Response: Codable {
        enum State: String, Codable { case recording, processing, completed, failed }
        let sessionID: UUID
        let requestID: UUID
        let state: State
        let message: String?
        let updatedAt: Date
    }
}

final class AppGroupStore: @unchecked Sendable {
    static let shared = AppGroupStore()

    private enum Keys {
        static let pendingInsertion = "pendingInsertion"
    }

    let defaults: UserDefaults
    let containerURL: URL?

    init(suiteName: String = KeyboardHandoff.appGroupID, fileManager: FileManager = .default) {
        self.defaults = UserDefaults(suiteName: suiteName) ?? .standard
        self.containerURL = fileManager.containerURL(forSecurityApplicationGroupIdentifier: suiteName)
    }

    var sharedAudioDirectory: URL {
        let base = containerURL
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Shengluo/audio", isDirectory: true)
    }

    var sharedLogDirectory: URL {
        let base = containerURL
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Shengluo/logs", isDirectory: true)
    }

    func savePendingInsertion(_ insertion: KeyboardHandoff.PendingInsertion) {
        guard let data = try? JSONEncoder().encode(insertion) else { return }
        defaults.set(data, forKey: Keys.pendingInsertion)
    }

    func peekPendingInsertion(at now: Date = .now) -> KeyboardHandoff.PendingInsertion? {
        guard let data = defaults.data(forKey: Keys.pendingInsertion),
              let item = try? JSONDecoder().decode(KeyboardHandoff.PendingInsertion.self, from: data) else {
            return nil
        }
        guard item.isValid(at: now) else {
            clearPendingInsertion()
            return nil
        }
        return item
    }

    func consumePendingInsertion(at now: Date = .now, automatically: Bool = false) -> KeyboardHandoff.PendingInsertion? {
        guard let item = peekPendingInsertion(at: now),
              !automatically || item.action.allowsAutomaticKeyboardInsertion else { return nil }
        clearPendingInsertion()
        return item
    }

    func clearPendingInsertion() {
        defaults.removeObject(forKey: Keys.pendingInsertion)
    }

    func inPlaceSession(at now: Date = .now) -> InPlaceVoice.Session? {
        guard let session = readInPlace(InPlaceVoice.Session.self, file: "session"),
              session.expiresAt > now else { return nil }
        return session
    }

    func setInPlaceSession(_ session: InPlaceVoice.Session) throws {
        try writeInPlace(session, file: "session")
    }

    func clearInPlaceSession() {
        guard let url = inPlaceDirectory?.appendingPathComponent("session") else { return }
        try? FileManager.default.removeItem(at: url)
    }

    func inPlaceCommand() -> InPlaceVoice.Command? {
        readInPlace(InPlaceVoice.Command.self, file: "command")
    }

    func sendInPlaceCommand(_ command: InPlaceVoice.Command) throws {
        try writeInPlace(command, file: "command")
    }

    func inPlaceResponse() -> InPlaceVoice.Response? {
        readInPlace(InPlaceVoice.Response.self, file: "response")
    }

    func setInPlaceResponse(_ response: InPlaceVoice.Response) throws {
        try writeInPlace(response, file: "response")
    }

    private var inPlaceDirectory: URL? {
        containerURL?.appendingPathComponent("Shengluo/in-place-voice", isDirectory: true)
    }

    private func readInPlace<T: Decodable>(_ type: T.Type, file: String) -> T? {
        guard let url = inPlaceDirectory?.appendingPathComponent(file),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func writeInPlace<T: Encodable>(_ value: T, file: String) throws {
        guard let directory = inPlaceDirectory else { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: directory.appendingPathComponent(file), options: .atomic)
    }
}
