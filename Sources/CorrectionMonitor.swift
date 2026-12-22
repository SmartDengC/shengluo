import Foundation

@MainActor
final class CorrectionMonitor {
    private var task: Task<Void, Never>?

    func stop() {
        task?.cancel()
        task = nil
    }

    func begin(target: InputTarget, inserted: String, learn: @escaping (String) -> Void) {
        stop()
        guard let draft = target.insertedText(inserted) else { return }
        let verified = target.currentValue()?.utf16.elementsEqual(draft.value.utf16) == true
        task = Task {
            var sawInsertedText = verified
            var previous: String?
            var stable = 0
            for _ in 0..<50 {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let current = target.currentValue() else { return }
                if current.utf16.elementsEqual(draft.value.utf16) {
                    sawInsertedText = true
                    previous = nil
                    stable = 0
                } else if sawInsertedText {
                    if current == previous { stable += 1 } else { stable = 0 }
                    previous = current
                    if stable >= 2, let word = draft.correction(in: current) {
                        learn(word)
                        return
                    }
                }
            }
        }
    }
}
