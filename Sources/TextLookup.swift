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
        let json = extractJSON(from: trimmed)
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
            let notes = (payload.notes ?? []).compactMap { note -> HistoryOptimization.Note? in
                let from = note.from?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let to = note.to?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let reason = note.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !from.isEmpty || !to.isEmpty else { return nil }
                return HistoryOptimization.Note(from: from, to: to, reason: reason)
            }
            return .translation(HistoryOptimization(text: text, notes: notes))
        default:
            throw VoiceError.invalidResponse
        }
    }

    private static func extractJSON(from text: String) -> String {
        var body = text
        if body.hasPrefix("```") {
            body = String(body.drop(while: { $0 != "\n" }).dropFirst())
            if let end = body.range(of: "```") { body = String(body[..<end.lowerBound]) }
            body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let start = body.firstIndex(of: "{"), let end = body.lastIndex(of: "}") {
            return String(body[start...end])
        }
        return body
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
        var notes: [NotePayload]?

        struct SensePayload: Decodable {
            var pos: String?
            var gloss: String?
            var examples: [String]?
        }

        struct NotePayload: Decodable {
            var from: String?
            var to: String?
            var reason: String?
        }
    }
}
