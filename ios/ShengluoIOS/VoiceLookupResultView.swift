import SwiftUI

struct VoiceLookupResultView: View {
    private enum LookupPlay {
        static let uk = UUID()
        static let us = UUID()
        static let zh = UUID()
        static let translation = UUID()
    }

    let lookup: TextLookup
    let item: IOSVoiceController.ResultItem
    @ObservedObject var playback: HistoryTranslationPlayback
    let client: () throws -> Bailian

    var body: some View {
        switch lookup {
        case .dictionary(let entry):
            dictionaryBody(entry)
        case .translation(let result):
            translationBody(result)
        }
    }

    private func dictionaryBody(_ entry: TextLookup.DictionaryEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let original = item.rawTranscript, !original.isEmpty {
                Text(original)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.query)
                    .font(.title2.weight(.semibold))
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                if !entry.phoneticUK.isEmpty {
                    phoneticButton("UK", phonetic: entry.phoneticUK, language: "en-GB", id: LookupPlay.uk,
                                   word: entry.query)
                }
                if !entry.phoneticUS.isEmpty {
                    phoneticButton("US", phonetic: entry.phoneticUS, language: "en-US", id: LookupPlay.us,
                                   word: entry.query)
                }
                if !entry.pinyin.isEmpty {
                    phoneticButton("拼音", phonetic: entry.pinyin, language: "zh-CN", id: LookupPlay.zh,
                                   word: entry.query)
                }
            }
            ForEach(Array(entry.senses.enumerated()), id: \.offset) { _, sense in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if !sense.pos.isEmpty {
                            Text(sense.pos)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        Text(sense.gloss)
                            .font(.body)
                            .textSelection(.enabled)
                    }
                    ForEach(sense.examples, id: \.self) { example in
                        Text(example)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
            if !entry.collocations.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("常见搭配")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(entry.collocations.joined(separator: "；"))
                        .font(.subheadline)
                        .textSelection(.enabled)
                }
            }
            if let error = playback.error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }

    private func translationBody(_ result: HistoryOptimization) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let original = item.rawTranscript, !original.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("原文")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(original)
                        .font(.body)
                        .textSelection(.enabled)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("译文")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(result.text)
                    .font(.body)
                    .textSelection(.enabled)
            }
            if result.notes.isEmpty {
                Text("表达已经通顺，没有需要额外说明的用词。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("用词说明")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(Array(result.notes.enumerated()), id: \.offset) { _, note in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(note.from).strikethrough()
                                Image(systemName: "arrow.right")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(note.to).fontWeight(.medium)
                            }
                            .font(.subheadline)
                            .textSelection(.enabled)
                            if !note.reason.isEmpty {
                                Text(note.reason)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
            }
            Button {
                playback.toggleText(
                    result.text, language: item.speechLanguage ?? "zh-CN",
                    id: LookupPlay.translation,
                    client: client
                )
            } label: {
                let playing = playback.entryID == LookupPlay.translation
                let activeTitle = playback.isPreparing ? "生成中" : "停止"
                Label(playing ? activeTitle : "朗读译文", systemImage: playbackIcon(isPlaying: playing))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            if let error = playback.error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }

    private func playbackIcon(isPlaying: Bool) -> String {
        guard isPlaying else { return "speaker.wave.2" }
        return playback.isPreparing ? "ellipsis" : "stop.fill"
    }

    private func phoneticButton(_ title: String, phonetic: String, language: String, id: UUID, word: String) -> some View {
        let playing = playback.entryID == id
        return Button {
            playback.toggleText(word, language: language, id: id, client: client)
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.caption.weight(.semibold))
                Text(phonetic)
                    .font(.caption)
                Image(systemName: playbackIcon(isPlaying: playing))
                    .font(.caption2)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("朗读\(title)")
    }
}
