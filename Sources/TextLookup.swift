import Foundation

enum TextLookup: Equatable, Sendable {
    struct Sense: Equatable, Sendable {
        var pos: String
        var gloss: String
        var examples: [String]
    }

    struct DictionaryEntry: Equatable, Sendable {
        var query: String
        var phoneticUK: String
        var phoneticUS: String
        var pinyin: String
        var senses: [Sense]
        var collocations: [String]

        var markdown: String {
            var lines: [String] = []
            var head = query
            if !phoneticUK.isEmpty { head += "  \(phoneticUK)" }
            if !phoneticUS.isEmpty { head += "  \(phoneticUS)" }
            if !pinyin.isEmpty { head += "  \(pinyin)" }
            lines.append("**\(head)**")
            for sense in senses {
                let pos = sense.pos.isEmpty ? "" : "*\(sense.pos)* "
                lines.append("- \(pos)\(sense.gloss)")
                for example in sense.examples {
                    lines.append("  - \(example)")
                }
            }
            if !collocations.isEmpty {
                lines.append("搭配：" + collocations.joined(separator: "；"))
            }
            return lines.joined(separator: "\n")
        }
    }

    case dictionary(DictionaryEntry)
    case translation(HistoryOptimization)

    var historyText: String {
        switch self {
        case .dictionary(let entry): entry.markdown
        case .translation(let result): result.text
        }
    }

    static func parse(_ raw: String) throws -> TextLookup {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw VoiceError.emptyResponse }
        let json = JSONExtraction.object(from: trimmed)
        guard let data = json.data(using: .utf8),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else {
            throw VoiceError.invalidResponse
        }
        switch payload.kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "dictionary":
            let query = payload.query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let senses = (payload.senses ?? []).compactMap { sense -> Sense? in
                let gloss = sense.gloss?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !gloss.isEmpty else { return nil }
                return Sense(
                    pos: sense.pos?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                    gloss: gloss,
                    examples: (sense.examples ?? []).map {
                        $0.trimmingCharacters(in: .whitespacesAndNewlines)
                    }.filter { !$0.isEmpty }
                )
            }
            guard !query.isEmpty, !senses.isEmpty else { throw VoiceError.emptyResponse }
            return .dictionary(DictionaryEntry(
                query: query,
                phoneticUK: payload.phoneticUK?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                phoneticUS: payload.phoneticUS?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                pinyin: payload.pinyin?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                senses: senses,
                collocations: (payload.collocations ?? []).map {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines)
                }.filter { !$0.isEmpty }
            ))
        case "translation":
            let text = payload.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { throw VoiceError.emptyResponse }
            return .translation(HistoryOptimization(text: text, notes: JSONExtraction.notes(from: payload.notes)))
        default:
            throw VoiceError.invalidResponse
        }
    }

    private struct Payload: Decodable {
        var kind: String
        var query: String?
        var phoneticUK: String?
        var phoneticUS: String?
        var pinyin: String?
        var senses: [SensePayload]?
        var collocations: [String]?
        var text: String?
        var notes: [JSONExtraction.NotePayload]?

        struct SensePayload: Decodable {
            var pos: String?
            var gloss: String?
            var examples: [String]?
        }
    }
}
