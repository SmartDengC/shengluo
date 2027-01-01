import Foundation

struct DictionaryTerms: Codable {
    var manual: [String] = []
    var automatic: [String] = []

    var all: [String] { manual + automatic }

    static func recognitionTerms(_ terms: [String]) -> [String] {
        var seen = Set<String>()
        return terms.compactMap { raw in
            guard let term = parse(raw), seen.insert(key(term.correct)).inserted else { return nil }
            return term.correct
        }
    }

    static func prompt(_ base: String, terms: [String]) -> String {
        let entries = terms.compactMap(parse)
        guard !entries.isEmpty else { return base }
        let label = entries.contains { $0.incorrect != nil }
            ? "实体词表（人名、项目名和术语。箭头左侧为误听写法，右侧为正词；只在对应语境中纠正）："
            : "实体词表（人名、项目名和术语）："
        return base + "\n" + label + entries.map(\.display).joined(separator: "、")
    }

    private struct Term {
        let correct: String
        var incorrect: String? = nil

        var display: String {
            incorrect.map { "\($0) → \(correct)" } ?? correct
        }
    }

    private static func parse(_ raw: String) -> Term? {
        guard let value = validated(raw) else { return nil }
        let parts = value.replacingOccurrences(of: "->", with: "→")
            .replacingOccurrences(of: "=>", with: "→")
            .components(separatedBy: "→")
        guard parts.count > 1 else { return Term(correct: value) }
        guard parts.count == 2, let incorrect = validated(parts[0]), let correct = validated(parts[1]) else {
            return nil
        }
        return Term(correct: correct, incorrect: incorrect)
    }

    mutating func upsertManual(_ raw: String, replacing old: String? = nil) -> Bool {
        guard let word = Self.parse(raw)?.display,
              !manual.contains(where: { $0 != old && Self.key($0) == Self.key(word) }),
              old == nil || manual.contains(old ?? "") else { return false }
        if let old, let index = manual.firstIndex(of: old) {
            manual[index] = word
        } else {
            manual.append(word)
        }
        automatic.removeAll { Self.key($0) == Self.key(word) }
        return true
    }

    mutating func addAutomatic(_ raw: String) -> Bool {
        guard let term = Self.parse(raw), term.incorrect == nil,
              !Self.recognitionTerms(all).contains(where: { Self.key($0) == Self.key(term.correct) }) else { return false }
        automatic.append(term.correct)
        return true
    }

    mutating func importManual(_ words: [String]) -> Int {
        var seen = Set(manual.map(Self.key))
        let imported = words.compactMap { Self.parse($0)?.display }.filter { seen.insert(Self.key($0)).inserted }
        let importedKeys = Set(imported.map(Self.key))
        manual.append(contentsOf: imported)
        automatic.removeAll { importedKeys.contains(Self.key($0)) }
        return imported.count
    }

    private static func key(_ value: String) -> String { (parse(value)?.display ?? value).lowercased() }

    private static func validated(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 120, value.rangeOfCharacter(from: .newlines) == nil,
              value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return value
    }
}

enum DictionaryCSV {
    struct Invalid: LocalizedError {
        var errorDescription: String? { "CSV 格式无效，请检查引号和分隔符。" }
    }

    static func firstColumn(_ input: String) throws -> [String] {
        let headers = ["term", "word", "词条", "术语"]
        var characters = input.drop(while: { $0 == "\u{feff}" }).makeIterator()
        var current = characters.next()
        var row = [String]()
        var field = ""
        var words = [String]()
        var quoted = false
        var closed = false

        func finishField() {
            row.append(field)
            field = ""
            closed = false
        }

        func finishRow() {
            finishField()
            let first = row[0].trimmingCharacters(in: .whitespacesAndNewlines)
            if !first.isEmpty { words.append(first) }
            row.removeAll(keepingCapacity: true)
        }

        while let character = current {
            current = characters.next()
            if quoted {
                if character == "\"" {
                    if current == "\"" {
                        field.append("\"")
                        current = characters.next()
                    } else {
                        quoted = false
                        closed = true
                    }
                } else {
                    field.append(character)
                }
            } else if character == "," {
                finishField()
            } else if character.isNewline {
                finishRow()
            } else if closed {
                throw Invalid()
            } else if character == "\"" {
                guard field.isEmpty else { throw Invalid() }
                quoted = true
            } else {
                field.append(character)
            }
        }
        guard !quoted else { throw Invalid() }
        finishRow()
        if let first = words.first, headers.contains(first.lowercased()) { words.removeFirst() }
        return words
    }
}

struct InsertedText {
    let prefix: String
    let inserted: String
    let suffix: String

    var value: String { prefix + inserted + suffix }

    func correction(in current: String) -> String? {
        guard current.hasPrefix(prefix), current.hasSuffix(suffix),
              current.count >= prefix.count + suffix.count else { return nil }
        let edited = Array(current.dropFirst(prefix.count).dropLast(suffix.count))
        let original = Array(inserted)
        guard !edited.isEmpty, edited != original else { return nil }

        let start = zip(original, edited).prefix(while: ==).count
        let tail = zip(original.dropFirst(start).reversed(), edited.dropFirst(start).reversed())
            .prefix(while: ==).count
        let oldEnd = original.count - tail
        let end = edited.count - tail
        if end == start {
            guard start > 0, start < edited.count,
                  Self.isLatinWord(edited[start - 1]), Self.isLatinWord(edited[start]),
                  original[start..<oldEnd].allSatisfy(Self.isLatinWord) else { return nil }
        }
        if oldEnd == start {
            guard start > 0, start < original.count,
                  Self.isLatinWord(original[start - 1]), Self.isLatinWord(original[start]) else { return nil }
        }
        guard original[start..<oldEnd].allSatisfy({ $0.isLetter || $0.isNumber }),
              edited[start..<end].allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }

        var lower = start
        var upper = end
        if edited[start..<end].allSatisfy(Self.isLatinWord) {
            while lower > 0, Self.isLatinWord(edited[lower - 1]) { lower -= 1 }
            while upper < edited.count, Self.isLatinWord(edited[upper]) { upper += 1 }
        }
        let candidate = edited[lower..<upper]
        guard candidate.count <= 32, candidate.contains(where: \.isLetter) else { return nil }
        return String(candidate)
    }

    private static func isLatinWord(_ character: Character) -> Bool {
        (character.isASCII && (character.isLetter || character.isNumber)) ||
            (character.isLetter && character.unicodeScalars.allSatisfy { (0x00C0...0x024F).contains($0.value) })
    }
}
