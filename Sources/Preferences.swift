import AppKit
import Security

@MainActor
final class Preferences: ObservableObject {
    @Published var workspace: String { didSet { defaults.set(workspace, forKey: "workspace") } }
    @Published var smartDictation: Bool { didSet { defaults.set(smartDictation, forKey: "smartDictation") } }
    @Published var soundEnabled: Bool { didSet { defaults.set(soundEnabled, forKey: "soundEnabled") } }
    @Published var silenceTimeoutSeconds: Int {
        didSet { defaults.set(silenceTimeoutSeconds, forKey: "silenceTimeoutSeconds") }
    }
    @Published var holdToTalk: Bool { didSet { defaults.set(holdToTalk, forKey: "holdToTalk") } }
    @Published var learnTerms: Bool { didSet { defaults.set(learnTerms, forKey: "learnTerms") } }
    @Published var sourceLanguage: TranslationLanguage? { didSet { persist(sourceLanguage, as: "sourceLanguage") } }
    @Published var styleDescription: String { didSet { defaults.set(styleDescription, forKey: "styleDescription") } }
    @Published var languageVariants: [String: String] { didSet { persist(languageVariants, as: "languageVariants") } }
    @Published private(set) var appTones: [String: AppTone] { didSet { persist(appTones, as: "appTones") } }
    @Published private(set) var recentApps: [AppIdentity] { didSet { persist(recentApps, as: "recentApps") } }
    @Published private(set) var targetLanguages: [TranslationLanguage] { didSet { persist(targetLanguages, as: "targetLanguages") } }
    @Published private(set) var language: TranslationLanguage { didSet { defaults.set(language.rawValue, forKey: "language") } }
    @Published private(set) var dictionary: DictionaryTerms { didSet { persist(dictionary, as: "dictionary") } }
    @Published var localHistory: LocalHistory
    @Published private(set) var shortcuts: [VoiceAction: Shortcut] { didSet { persist(shortcuts, as: "shortcuts") } }
    @Published var historyEnabled: Bool {
        didSet {
            defaults.set(historyEnabled, forKey: "historyEnabled")
            pruneHistory()
        }
    }
    @Published var historyRetention: HistoryRetention {
        didSet {
            defaults.set(historyRetention.rawValue, forKey: "historyRetention")
            pruneHistory()
        }
    }
    @Published var keepAudio: Bool {
        didSet {
            defaults.set(keepAudio, forKey: "keepAudio")
            pruneHistory()
        }
    }

    private let defaults: UserDefaults

    struct AppIdentity: Codable, Identifiable, Equatable {
        let id: String
        let name: String
    }

    init(defaults: UserDefaults = .standard, audio: HistoryAudio = HistoryAudio()) {
        self.defaults = defaults
        self.localHistory = LocalHistory(defaults: defaults, audio: audio)
        func read<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
        workspace = defaults.string(forKey: "workspace") ?? ""
        smartDictation = defaults.object(forKey: "smartDictation") as? Bool ?? true
        soundEnabled = defaults.object(forKey: "soundEnabled") as? Bool ?? true
        silenceTimeoutSeconds = defaults.object(forKey: "silenceTimeoutSeconds") as? Int
            ?? RecordingSilenceTimer.defaultSeconds
        holdToTalk = defaults.object(forKey: "holdToTalk") as? Bool ?? true
        learnTerms = defaults.object(forKey: "learnTerms") as? Bool ?? true
        sourceLanguage = read(TranslationLanguage.self, "sourceLanguage")
        styleDescription = defaults.string(forKey: "styleDescription") ?? ""
        languageVariants = read([String: String].self, "languageVariants") ?? [:]
        appTones = read([String: AppTone].self, "appTones") ?? AppTone.defaults
        recentApps = read([AppIdentity].self, "recentApps") ?? []
        let legacy = TranslationLanguage(rawValue: defaults.string(forKey: "language") ?? "") ?? .english
        let targets = read([TranslationLanguage].self, "targetLanguages") ?? []
        targetLanguages = targets.isEmpty ? [legacy, legacy == .chinese ? .english : .chinese] : targets
        language = targets.isEmpty || targets.contains(legacy) ? legacy : targets[0]
        dictionary = read(DictionaryTerms.self, "dictionary")
            ?? DictionaryTerms(manual: defaults.stringArray(forKey: "terms") ?? [])
        historyEnabled = defaults.object(forKey: "historyEnabled") as? Bool ?? true
        historyRetention = HistoryRetention(rawValue: defaults.string(forKey: "historyRetention") ?? "") ?? .week1
        keepAudio = defaults.bool(forKey: "keepAudio")
        shortcuts = Shortcut.defaults.merging(read([VoiceAction: Shortcut].self, "shortcuts") ?? [:]) { _, custom in custom }
        pruneHistory()
    }

    func noteApp(_ identity: AppIdentity) {
        guard identity.id != Bundle.main.bundleIdentifier, recentApps.first != identity else { return }
        recentApps = Array(([identity] + recentApps.filter { $0.id != identity.id }).prefix(20))
    }

    func setTone(_ tone: AppTone?, for appID: String) {
        appTones[appID] = tone
    }

    func textStyle(for appID: String?) -> TextStyle {
        TextStyle(tone: appID.flatMap { appTones[$0] }, description: styleDescription,
                  chinese: languageVariants["zh"] ?? "简体中文", english: languageVariants["en"] ?? "美式英语")
    }

    func setTargets(_ targets: [TranslationLanguage]) {
        guard let first = targets.first else { return }
        targetLanguages = targets
        language = first
    }

    func selectTarget(_ language: TranslationLanguage) {
        if targetLanguages.contains(language) { self.language = language }
    }

    func updateTerm(_ word: String, replacing old: String? = nil) -> Bool {
        var updated = dictionary
        guard updated.upsertManual(word, replacing: old) else { return false }
        dictionary = updated
        return true
    }

    func learnTerm(_ word: String) {
        guard learnTerms else { return }
        var updated = dictionary
        if updated.addAutomatic(word) { dictionary = updated }
    }

    func deleteTerm(_ word: String, automatic: Bool) {
        if automatic { dictionary.automatic.removeAll { $0 == word } }
        else { dictionary.manual.removeAll { $0 == word } }
    }

    func importTerms(_ text: String) throws -> Int {
        let words = try DictionaryCSV.firstColumn(text)
        return dictionary.importManual(words)
    }

    func setShortcut(_ shortcut: Shortcut, for action: VoiceAction) { shortcuts[action] = shortcut }

    private func persist(_ value: some Encodable, as key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }
}

extension Preferences: LocalHistoryPreferences {}

@MainActor
enum Credential {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.shengluo.mac.bailian",
        kSecAttrAccount as String: "beijing-api-key"
    ]

    static func read() throws -> String? {
        var query = query
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess,
              let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
            throw Failure(status: status)
        }
        return key
    }

    static func save(_ key: String) throws {
        let attributes = [kSecValueData as String: Data(key.utf8)]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let addStatus = SecItemAdd(query.merging(attributes) { _, value in value } as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw Failure(status: addStatus) }
        } else if status != errSecSuccess {
            throw Failure(status: status)
        }
    }

    static func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }

    private struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "无法访问系统钥匙串（\(status)）。" }
    }
}
