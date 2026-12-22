import AppKit
import Security

struct HistoryEntry: Codable, Identifiable {
    let id: UUID
    let date: Date
    let action: VoiceAction
    let text: String
}

@MainActor
final class Preferences: ObservableObject {
    @Published var workspace: String { didSet { defaults.set(workspace, forKey: "workspace") } }
    @Published var smartDictation: Bool { didSet { defaults.set(smartDictation, forKey: "smartDictation") } }
    @Published var language: TranslationLanguage { didSet { defaults.set(language.rawValue, forKey: "language") } }
    @Published private(set) var terms: [String] { didSet { defaults.set(terms, forKey: "terms") } }
    @Published private(set) var history: [HistoryEntry] { didSet { persist(history, as: "history") } }
    @Published private(set) var shortcuts: [VoiceAction: Shortcut] { didSet { persist(shortcuts, as: "shortcuts") } }
    @Published var historyEnabled: Bool {
        didSet {
            defaults.set(historyEnabled, forKey: "historyEnabled")
            if !historyEnabled { history = [] }
        }
    }

    private let defaults = UserDefaults.standard

    init() {
        workspace = defaults.string(forKey: "workspace") ?? ""
        smartDictation = defaults.object(forKey: "smartDictation") as? Bool ?? true
        language = TranslationLanguage(rawValue: defaults.string(forKey: "language") ?? "") ?? .english
        terms = defaults.stringArray(forKey: "terms") ?? []
        historyEnabled = defaults.object(forKey: "historyEnabled") as? Bool ?? true
        history = defaults.data(forKey: "history").flatMap { try? JSONDecoder().decode([HistoryEntry].self, from: $0) } ?? []
        let stored = defaults.data(forKey: "shortcuts").flatMap {
            try? JSONDecoder().decode([VoiceAction: Shortcut].self, from: $0)
        } ?? [:]
        shortcuts = Shortcut.defaults.merging(stored) { _, custom in custom }
        pruneHistory()
    }

    func updateTerm(at index: Int?, with value: String) -> Bool {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 120, value.rangeOfCharacter(from: .newlines) == nil,
              !terms.enumerated().contains(where: { $0.offset != index && $0.element == value }) else { return false }
        if let index, terms.indices.contains(index) {
            terms[index] = value
        } else {
            terms.append(value)
        }
        return true
    }

    func deleteTerms(_ offsets: IndexSet) { terms.remove(atOffsets: offsets) }

    func setShortcut(_ shortcut: Shortcut, for action: VoiceAction) { shortcuts[action] = shortcut }

    func record(_ text: String, as action: VoiceAction) {
        guard historyEnabled else { return }
        pruneHistory()
        history.insert(HistoryEntry(id: UUID(), date: .now, action: action, text: text), at: 0)
    }

    func deleteHistory(_ id: UUID) { history.removeAll { $0.id == id } }

    func pruneHistory() {
        let cutoff = Date.now.addingTimeInterval(-7 * 86_400)
        if !historyEnabled {
            if !history.isEmpty { history = [] }
        } else if history.contains(where: { $0.date <= cutoff }) {
            history.removeAll { $0.date <= cutoff }
        }
    }

    private func persist(_ value: some Encodable, as key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }
}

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
