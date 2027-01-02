import Foundation

enum LongDictation {
    static let threshold = 1_800
    private static let target = 850
    private static let maximum = 1_100
    private static let contextLength = 160
    private static let concurrency = 3

    struct Segment: Sendable {
        let original: String
        let previousTail: String
        let leadingBreak: Break
    }

    enum Break: Equatable, Sendable {
        case none, space, lines(Int)

        init(_ whitespace: ArraySlice<Character>) {
            let lineCount = whitespace.count(where: \.isNewline)
            if lineCount > 0 {
                self = .lines(lineCount)
            } else {
                self = whitespace.isEmpty ? .none : .space
            }
        }
    }

    private enum Boundary: Int {
        case paragraph, line, sentence, space
    }

    static func segments(_ trimmed: String) throws -> [Segment] {
        let characters = Array(trimmed)
        var segments: [Segment] = []
        var start = 0
        var previousTail = ""
        var leadingBreak = Break.none
        while start < characters.count {
            let end = try splitPoint(in: characters, from: start)
            let original = String(characters[start..<end])
            guard !original.isEmpty, original.utf8.count <= 8_192 else { throw VoiceError.segmentLimit }
            segments.append(Segment(original: original, previousTail: previousTail, leadingBreak: leadingBreak))
            previousTail = String(original.suffix(contextLength))
            var next = end
            while next < characters.count, characters[next].isWhitespace { next += 1 }
            leadingBreak = Break(characters[end..<next])
            start = next
        }
        return segments
    }

    private static func splitPoint(in text: [Character], from start: Int) throws -> Int {
        guard text.count - start > maximum else { return text.count }
        let lower = start + target / 2
        let ideal = start + target
        let upper = start + maximum
        var candidates: [Boundary: Int] = [:]
        var end = lower
        while end <= upper {
            if text[end - 1].isWhitespace {
                end += 1
                continue
            }
            var next = end
            while next < text.count, text[next].isWhitespace { next += 1 }
            let separator = Break(text[end..<next])
            if let kind = boundary(after: end, in: text, separator: separator),
               abs(ideal - end) < (candidates[kind].map { abs(ideal - $0) } ?? Int.max) {
                candidates[kind] = end
            }
            end = max(end + 1, next)
        }
        if let best = candidates.min(by: { $0.key.rawValue < $1.key.rawValue }) { return best.value }
        for end in stride(from: ideal, through: lower, by: -1) where !splitsLatinWord(at: end, in: text) {
            return end
        }
        throw VoiceError.segmentLimit
    }

    private static func boundary(after end: Int, in text: [Character], separator: Break) -> Boundary? {
        if case .lines(let count) = separator { return count > 1 ? .paragraph : .line }
        let before = text[end - 1]
        if "。！？；!?".contains(before) || (before == "." && separator == .space) { return .sentence }
        return separator == .space ? .space : nil
    }

    private static func splitsLatinWord(at index: Int, in text: [Character]) -> Bool {
        isLatinWordCharacter(text[index - 1]) && isLatinWordCharacter(text[index])
    }

    private static func isLatinWordCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || "'_-".contains(character))
    }

    static func polish(_ transcript: String, using transform: @escaping @Sendable (Segment) async throws -> String)
        async throws -> String {
        let pieces = try segments(transcript)
        return try await withThrowingTaskGroup(of: (Int, String).self) { group in
            func submit(_ index: Int) {
                let segment = pieces[index]
                group.addTask {
                    let result = try await transform(segment).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !result.isEmpty else { throw VoiceError.emptyResponse }
                    guard result.utf8.count <= 32_768 else { throw VoiceError.segmentLimit }
                    return (index, result)
                }
            }
            var next = min(concurrency, pieces.count)
            for index in 0..<next { submit(index) }
            var results = Array(repeating: "", count: pieces.count)
            for try await (index, result) in group {
                results[index] = result
                if next < pieces.count {
                    submit(next)
                    next += 1
                }
            }
            try Task.checkCancellation()
            return join(results, breaks: pieces.map(\.leadingBreak))
        }
    }

    static func join(_ results: [String], breaks: [Break]) -> String {
        var combined = ""
        for (text, separator) in zip(results, breaks) {
            if let last = combined.last, let first = text.first {
                switch separator {
                case .lines(let count):
                    combined += String(repeating: "\n", count: count)
                case .none, .space:
                    if text.range(of: #"^(?:[-+*•] |[0-9]+[.)] |[0-9一二三四五六七八九十]+、)"#, options: .regularExpression) != nil {
                        combined += "\n"
                    } else if isLatinWordCharacter(first),
                              isLatinWordCharacter(last) || ".,;:!?)]".contains(last) {
                        combined += " "
                    } else if separator == .space, !",.!?;:)]}，。！？；：、）】".contains(first) {
                        combined += " "
                    }
                }
            }
            combined += text
        }
        return combined
    }
}
