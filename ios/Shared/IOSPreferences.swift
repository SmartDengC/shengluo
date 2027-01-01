import Foundation

@MainActor
final class IOSPreferences: ObservableObject {
    @Published var workspace: String { didSet { defaults.set(workspace, forKey: "workspace") } }
    @Published var smartDictation: Bool { didSet { defaults.set(smartDictation, forKey: "smartDictation") } }
    @Published var hapticsEnabled: Bool { didSet { defaults.set(hapticsEnabled, forKey: "hapticsEnabled") } }
    @Published var autoInsertFromKeyboard: Bool { didSet { defaults.set(autoInsertFromKeyboard, forKey: "autoInsertFromKeyboard") } }
    @Published var voiceKeepAliveDuration: VoiceKeepAliveDuration {
        didSet { store.setVoiceKeepAliveDuration(voiceKeepAliveDuration) }
    }
    @Published var directKeyboardCaptureEnabled: Bool {
        didSet { store.directKeyboardCaptureEnabled = directKeyboardCaptureEnabled }
    }
    @Published var sourceLanguage: TranslationLanguage? { didSet { persist(sourceLanguage, as: "sourceLanguage") } }
    @Published var styleDescription: String { didSet { defaults.set(styleDescription, forKey: "styleDescription") } }
    @Published var languageVariants: [String: String] { didSet { persist(languageVariants, as: "languageVariants") } }
    @Published private(set) var targetLanguages: [TranslationLanguage] { didSet { persist(targetLanguages, as: "targetLanguages") } }
    @Published private(set) var language: TranslationLanguage { didSet { defaults.set(language.rawValue, forKey: "language") } }
    @Published private(set) var dictionary: DictionaryTerms { didSet { persist(dictionary, as: "dictionary") } }
    @Published var localHistory: LocalHistory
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

    let store: AppGroupStore
    private var defaults: UserDefaults { store.defaults }

    init(store: AppGroupStore = .shared) {
        self.store = store
        let storage = store.defaults
        self.localHistory = LocalHistory(defaults: storage, audio: HistoryAudio(directory: store.sharedAudioDirectory))
        func read<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
            storage.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
        workspace = storage.string(forKey: "workspace") ?? ""
        smartDictation = storage.object(forKey: "smartDictation") as? Bool ?? true
        hapticsEnabled = storage.object(forKey: "hapticsEnabled") as? Bool ?? true
        autoInsertFromKeyboard = storage.object(forKey: "autoInsertFromKeyboard") as? Bool ?? true
        voiceKeepAliveDuration = store.voiceKeepAliveDuration()
        directKeyboardCaptureEnabled = store.directKeyboardCaptureEnabled
        sourceLanguage = read(TranslationLanguage.self, "sourceLanguage")
        styleDescription = storage.string(forKey: "styleDescription") ?? ""
        languageVariants = read([String: String].self, "languageVariants") ?? [:]
        let legacy = TranslationLanguage(rawValue: storage.string(forKey: "language") ?? "") ?? .english
        let targets = read([TranslationLanguage].self, "targetLanguages") ?? []
        targetLanguages = targets.isEmpty ? [.english, .chinese] : targets
        language = targets.isEmpty || targets.contains(legacy) ? legacy : targets[0]
        dictionary = read(DictionaryTerms.self, "dictionary") ?? DictionaryTerms()
        historyEnabled = storage.object(forKey: "historyEnabled") as? Bool ?? true
        historyRetention = HistoryRetention(rawValue: storage.string(forKey: "historyRetention") ?? "") ?? .week1
        keepAudio = storage.bool(forKey: "keepAudio")
        pruneHistory()
    }

    func textStyle() -> TextStyle {
        TextStyle(
            tone: nil,
            description: styleDescription,
            chinese: languageVariants["zh"] ?? "简体中文",
            english: languageVariants["en"] ?? "美式英语"
        )
    }

    func setTargets(_ targets: [TranslationLanguage]) {
        guard let first = targets.first else { return }
        targetLanguages = targets
        if !targets.contains(language) {
            language = first
        }
    }

    func selectTarget(_ language: TranslationLanguage) {
        guard targetLanguages.contains(language) else { return }
        self.language = language
    }

    func updateTerm(_ word: String, replacing old: String? = nil) -> Bool {
        var updated = dictionary
        guard updated.upsertManual(word, replacing: old) else { return false }
        dictionary = updated
        return true
    }

    func deleteTerm(_ word: String, automatic: Bool) {
        if automatic {
            dictionary.automatic.removeAll { $0 == word }
        } else {
            dictionary.manual.removeAll { $0 == word }
        }
    }

    func importTerms(_ text: String) throws -> Int {
        let words = try DictionaryCSV.firstColumn(text)
        return dictionary.importManual(words)
    }

    func reloadFromStore() {
        let storage = store.defaults
        func read<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
            storage.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
        if let targets = read([TranslationLanguage].self, "targetLanguages"), !targets.isEmpty {
            targetLanguages = targets
        }
        if let raw = storage.string(forKey: "language"),
           let selected = TranslationLanguage(rawValue: raw),
           targetLanguages.contains(selected) {
            language = selected
        }
        if let dict = read(DictionaryTerms.self, "dictionary") {
            dictionary = dict
        }
        let storedDuration = store.voiceKeepAliveDuration()
        if voiceKeepAliveDuration != storedDuration {
            voiceKeepAliveDuration = storedDuration
        }
    }

    private func persist(_ value: some Encodable, as key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }
}

extension IOSPreferences: LocalHistoryPreferences {}
