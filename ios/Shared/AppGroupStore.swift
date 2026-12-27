import Foundation

extension VoiceAction {
    var allowsAutomaticKeyboardInsertion: Bool { self != .ask }
}

enum KeyboardHandoff {
    static let appGroupID = "group.com.shengluo.ios"
    static let keychainService = "com.shengluo.ios.bailian"
    static let keychainAccount = "beijing-api-key"
    static let urlScheme = "shengluo"
    static let defaultPendingLifetime: TimeInterval = 300

    static let openAppURL = URL(string: "\(urlScheme)://open")!

    static func keyboardRecordingURL(for id: UUID) -> URL {
        URL(string: "\(urlScheme)://keyboard-session/\(id.uuidString)")!
    }

    static func keyboardRecordingID(from url: URL) -> UUID? {
        guard url.scheme == urlScheme, url.host == "keyboard-session", url.pathComponents.count == 2 else { return nil }
        return UUID(uuidString: url.lastPathComponent)
    }

    static func isOpenAppURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == urlScheme && url.host?.lowercased() == "open"
    }

    struct PendingInsertion: Codable, Equatable, Sendable {
        let id: UUID
        let text: String
        let action: VoiceAction
        let createdAt: Date
        let expiresAt: Date
        // Older results omit this field and follow the action's normal insertion rules.
        let requiresManualInsertion: Bool?

        init(
            id: UUID = UUID(),
            text: String,
            action: VoiceAction,
            createdAt: Date = .now,
            lifetime: TimeInterval = KeyboardHandoff.defaultPendingLifetime,
            requiresManualInsertion: Bool? = nil
        ) {
            self.id = id
            self.text = text
            self.action = action
            self.createdAt = createdAt
            self.expiresAt = createdAt.addingTimeInterval(lifetime)
            self.requiresManualInsertion = requiresManualInsertion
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

enum VoiceKeepAliveDuration: Int, Codable, CaseIterable, Identifiable, Sendable {
    case off = 0
    case oneMinute = 60
    case threeMinutes = 180
    case fiveMinutes = 300
    case tenMinutes = 600

    var id: Int { rawValue }
    var interval: TimeInterval { TimeInterval(rawValue) }

    var title: String {
        switch self {
        case .off: "不保活（每次单次听写）"
        case .oneMinute: "1 分钟"
        case .threeMinutes: "3 分钟（推荐）"
        case .fiveMinutes: "5 分钟"
        case .tenMinutes: "10 分钟"
        }
    }

    var shortTitle: String {
        switch self {
        case .off: "关闭"
        case .oneMinute: "1 分钟"
        case .threeMinutes: "3 分钟"
        case .fiveMinutes: "5 分钟"
        case .tenMinutes: "10 分钟"
        }
    }
}

enum InPlaceNotify {
    static let command = "com.shengluo.ios.inPlace.command"
    static let response = "com.shengluo.ios.inPlace.response"

    static func post(_ name: String) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(center, CFNotificationName(name as CFString), nil, nil, true)
    }

    final class Token {
        private let name: String
        private let onReceive: @Sendable () -> Void

        init(name: String, onReceive: @escaping @Sendable () -> Void) {
            self.name = name
            self.onReceive = onReceive
            let center = CFNotificationCenterGetDarwinNotifyCenter()
            let observer = Unmanaged.passUnretained(self).toOpaque()
            CFNotificationCenterAddObserver(
                center,
                observer,
                { _, observer, _, _, _ in
                    guard let observer else { return }
                    let token = Unmanaged<Token>.fromOpaque(observer).takeUnretainedValue()
                    token.onReceive()
                },
                name as CFString,
                nil,
                .deliverImmediately
            )
        }

        deinit {
            let center = CFNotificationCenterGetDarwinNotifyCenter()
            let observer = Unmanaged.passUnretained(self).toOpaque()
            CFNotificationCenterRemoveObserver(center, observer, CFNotificationName(name as CFString), nil)
        }
    }
}

enum InPlaceVoice {
    static let launchLifetime: TimeInterval = 60
    static let returnTimeout: TimeInterval = 25
    static let recordingLimit: TimeInterval = 180
    static let commandLifetime: TimeInterval = 8
    static let responseLifetime: TimeInterval = 60
    static let warmStartTimeout: TimeInterval = 1.6
    static let sessionHeartbeatLifetime: TimeInterval = 8

    enum ReturnApp: String {
        case orca = "com.stably.orca.mobile"
        case weChat = "com.tencent.xin"
        case weCom = "com.tencent.ww"
        case dingTalk = "com.laiwang.dingtalk"
        case feishu = "com.bytedance.ee.lark"

        init?(hostBundleID: String?) {
            guard let hostBundleID else { return nil }
            self.init(rawValue: hostBundleID.lowercased())
        }

        var url: URL? {
            let scheme = switch self {
            case .orca: "orca"
            case .weChat: "weixin"
            case .weCom: "wxwork"
            case .dingTalk: "dingtalk"
            case .feishu: "feishu"
            }
            return URL(string: "\(scheme)://")
        }
    }

    struct Launch: Codable {
        let id: UUID
        let document: UUID
        let action: VoiceAction
        let language: TranslationLanguage
        let createdAt: Date
        var sourceBundleID: String? = nil

        var returnApp: ReturnApp? { ReturnApp(hostBundleID: sourceBundleID) }

        func isFresh(at now: Date = .now) -> Bool {
            let age = now.timeIntervalSince(createdAt)
            return age >= -2 && age < InPlaceVoice.launchLifetime
        }
    }

    struct Command: Codable {
        enum Kind: String, Codable { case start, stop, cancel, shutdown }
        let id: UUID
        let requestID: UUID
        let kind: Kind
        let createdAt: Date
        let hostTime: UInt64

        func isFresh(at now: Date) -> Bool {
            let age = now.timeIntervalSince(createdAt)
            return age >= -2 && age <= InPlaceVoice.commandLifetime
        }
    }

    struct SessionStatus: Codable, Equatable, Sendable {
        let sessionID: UUID
        let armed: Bool
        let expiresAt: Date
        let updatedAt: Date
        var armedAt: Date? = nil

        func isAlive(at now: Date = .now) -> Bool {
            guard armed, now < expiresAt else { return false }
            let age = now.timeIntervalSince(updatedAt)
            return age >= -2 && age < InPlaceVoice.sessionHeartbeatLifetime
        }
    }

    struct Response: Codable {
        enum State: String, Codable { case ready, recording, processing, completed, failed }
        let requestID: UUID
        let state: State
        let message: String?
        let updatedAt: Date

        var isTerminal: Bool { state == .completed || state == .failed }

        func isCurrent(at now: Date = .now) -> Bool {
            let lifetime: TimeInterval
            switch state {
            case .ready: lifetime = InPlaceVoice.returnTimeout
            case .recording: lifetime = InPlaceVoice.recordingLimit + InPlaceVoice.commandLifetime
            case .processing, .completed, .failed: lifetime = InPlaceVoice.responseLifetime
            }
            let age = now.timeIntervalSince(updatedAt)
            return age >= 0 && age < lifetime
        }
    }
}

final class AppGroupStore: @unchecked Sendable {
    static let shared = AppGroupStore()

    private enum Keys {
        static let pendingInsertion = "pendingInsertion"
        static let voiceKeepAliveSeconds = "voiceKeepAliveSeconds"
        static let directKeyboardCaptureEnabled = "directKeyboardCaptureEnabled"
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
        if let containerURL {
            return containerURL.appendingPathComponent("Library/Caches/Shengluo/logs", isDirectory: true)
        }
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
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
              !automatically || (item.action.allowsAutomaticKeyboardInsertion && item.requiresManualInsertion != true) else {
            return nil
        }
        clearPendingInsertion()
        return item
    }

    func clearPendingInsertion() {
        defaults.removeObject(forKey: Keys.pendingInsertion)
    }

    func inPlaceLaunch() -> InPlaceVoice.Launch? {
        readInPlace(InPlaceVoice.Launch.self, file: "launch")
    }

    func setInPlaceLaunch(_ launch: InPlaceVoice.Launch) throws {
        try writeInPlace(launch, file: "launch")
        InPlaceNotify.post(InPlaceNotify.command)
    }

    func clearInPlaceLaunch(id: UUID) {
        guard inPlaceLaunch()?.id == id, let url = inPlaceDirectory?.appendingPathComponent("launch") else { return }
        try? FileManager.default.removeItem(at: url)
    }

    func inPlaceCommand() -> InPlaceVoice.Command? {
        readInPlace(InPlaceVoice.Command.self, file: "command")
    }

    func sendInPlaceCommand(_ command: InPlaceVoice.Command) throws {
        try writeInPlace(command, file: command.kind == .shutdown ? "shutdown" : "command")
        InPlaceNotify.post(InPlaceNotify.command)
    }

    func inPlaceShutdownRequested(since startedAt: Date) -> Bool {
        guard let command = readInPlace(InPlaceVoice.Command.self, file: "shutdown") else { return false }
        return command.kind == .shutdown && command.createdAt >= startedAt
    }

    func inPlaceResponse() -> InPlaceVoice.Response? {
        readInPlace(InPlaceVoice.Response.self, file: "response")
    }

    func setInPlaceResponse(_ response: InPlaceVoice.Response) throws {
        try writeInPlace(response, file: "response")
        InPlaceNotify.post(InPlaceNotify.response)
    }

    func inPlaceSession() -> InPlaceVoice.SessionStatus? {
        guard let session = readInPlace(InPlaceVoice.SessionStatus.self, file: "session"),
              !inPlaceShutdownRequested(since: session.armedAt ?? session.updatedAt) else { return nil }
        return session
    }

    func setInPlaceSession(_ status: InPlaceVoice.SessionStatus) throws {
        try writeInPlace(status, file: "session")
        InPlaceNotify.post(InPlaceNotify.response)
    }

    func clearInPlaceSession() {
        guard let url = inPlaceDirectory?.appendingPathComponent("session") else { return }
        try? FileManager.default.removeItem(at: url)
        InPlaceNotify.post(InPlaceNotify.response)
    }

    func voiceKeepAliveDuration() -> VoiceKeepAliveDuration {
        if defaults.object(forKey: Keys.voiceKeepAliveSeconds) == nil {
            return .threeMinutes
        }
        let raw = defaults.integer(forKey: Keys.voiceKeepAliveSeconds)
        return VoiceKeepAliveDuration(rawValue: raw) ?? .threeMinutes
    }

    var directKeyboardCaptureEnabled: Bool {
        get { defaults.object(forKey: Keys.directKeyboardCaptureEnabled) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Keys.directKeyboardCaptureEnabled) }
    }

    func setVoiceKeepAliveDuration(_ duration: VoiceKeepAliveDuration) {
        defaults.set(duration.rawValue, forKey: Keys.voiceKeepAliveSeconds)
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
