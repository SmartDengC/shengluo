import Combine
import Foundation

@MainActor
final class HistoryOptimizeSession: ObservableObject, Identifiable {
    let id = UUID()
    let entryID: UUID
    let original: String
    let originalLanguage: String
    let style: TextStyle
    private let terms: [String]
    private let client: () throws -> Bailian

    @Published private(set) var target: HistoryOptimizeTarget = .original
    @Published private(set) var result: HistoryOptimization?
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    @Published var notice: String?

    private var task: Task<Void, Never>?
    private var generation = 0

    var speechLanguage: String {
        target.speechLanguage(style: style, original: originalLanguage)
    }

    var canApply: Bool {
        guard let text = result?.text.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !text.isEmpty && !isLoading
    }

    init(entry: HistoryEntry, originalLanguage: String, style: TextStyle, terms: [String],
         client: @escaping () throws -> Bailian) {
        self.entryID = entry.id
        self.original = entry.text
        self.originalLanguage = originalLanguage
        self.style = style
        self.terms = terms
        self.client = client
    }

    func start() {
        guard !isLoading, result == nil, error == nil else { return }
        run()
    }

    func select(_ target: HistoryOptimizeTarget) {
        guard self.target != target else { return }
        self.target = target
        run()
    }

    func retry() {
        run()
    }

    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        isLoading = false
    }

    @discardableResult
    func writeBack(to store: HistoryTextUpdating) -> Bool {
        guard let result else { return false }
        let applied = store.updateHistoryText(id: entryID, text: result.text, speechLanguage: speechLanguage)
        if applied { notice = "已写回历史。" }
        return applied
    }

    private func run() {
        generation += 1
        let token = generation
        task?.cancel()
        result = nil
        error = nil
        notice = nil
        isLoading = true
        let target = self.target
        let original = self.original
        let style = self.style
        let terms = self.terms
        let sourceLanguage = originalLanguage
        task = Task { @MainActor [weak self] in
            do {
                guard let self else { return }
                let client = try self.client()
                let optimization = try await client.optimize(
                    original, target: target, style: style, terms: terms, sourceLanguage: sourceLanguage
                )
                try Task.checkCancellation()
                guard self.generation == token else { return }
                self.result = optimization
                self.isLoading = false
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.generation == token else { return }
                self.isLoading = false
                self.error = (error as? LocalizedError)?.errorDescription
                    ?? VoiceError.invalidResponse.errorDescription
            }
        }
    }
}
