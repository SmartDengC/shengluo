import SwiftUI

struct VoiceAnswerView: View {
    private struct Paragraph {
        let text: AttributedString
        let components: [PresentationIntent.IntentType]
        let listMarker: String?

        var isQuote: Bool { components.contains { $0.kind == .blockQuote } }
        var listDepth: Int {
            components.filter {
                if case .listItem = $0.kind { return true }
                return false
            }.count
        }
    }

    private struct Section: Identifiable {
        let id: Int
        let tableID: Int?
        var paragraphs: [Paragraph]
    }

    @ScaledMetric(relativeTo: .body) private var listInset = 16.0
    private let sections: [Section]

    init(_ markdown: String) {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible
        )
        let parsed = (try? AttributedString(markdown: markdown, options: options))
            .flatMap { $0.characters.isEmpty ? nil : $0 } ?? AttributedString(markdown)
        var sections: [Section] = []
        var seenListItems: Set<Int> = []
        for (intent, range) in parsed.runs[\.presentationIntent] {
            let components = intent?.components ?? []
            var marker: String?
            for (item, list) in zip(components, components.dropFirst()) {
                if case .listItem(let ordinal) = item.kind {
                    if seenListItems.insert(item.identity).inserted {
                        marker = list.kind == .orderedList ? "\(ordinal)." : "•"
                    }
                    break
                }
            }
            var text = AttributedString(parsed[range])
            text.presentationIntent = nil
            let paragraph = Paragraph(text: text, components: components, listMarker: marker)
            let tableID = components.first {
                if case .table = $0.kind { return true }
                return false
            }?.identity
            if let tableID, sections.last?.tableID == tableID {
                sections[sections.count - 1].paragraphs.append(paragraph)
            } else {
                sections.append(Section(id: sections.count, tableID: tableID, paragraphs: [paragraph]))
            }
        }
        self.sections = sections
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(sections) { section in
                if section.tableID != nil {
                    table(section.paragraphs)
                } else if let paragraph = section.paragraphs.first {
                    paragraphView(paragraph)
                }
            }
        }
        .font(.body)
        .lineSpacing(4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            switch url.scheme?.lowercased() {
            case "http", "https": .systemAction
            default: .discarded
            }
        })
    }

    @ViewBuilder
    private func paragraphView(_ paragraph: Paragraph) -> some View {
        let content = paragraphContent(paragraph)
        if paragraph.isQuote {
            content
                .foregroundStyle(.secondary)
                .padding(.vertical, 9)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .leading) {
                    Capsule().fill(Color.accentColor.opacity(0.55)).frame(width: 3)
                }
        } else {
            content
        }
    }

    @ViewBuilder
    private func paragraphContent(_ paragraph: Paragraph) -> some View {
        switch paragraph.components.first?.kind {
        case .header(let level):
            Text(paragraph.text)
                .font(level <= 2 ? .title3.weight(.semibold) : .headline)
                .accessibilityAddTraits(.isHeader)
        case .codeBlock:
            ScrollView(.horizontal) {
                Text(paragraph.text)
                    .font(.system(.footnote, design: .monospaced))
                    .padding(10)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        case .thematicBreak:
            Divider()
        default:
            if paragraph.listDepth > 0 {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(paragraph.listMarker ?? "")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: listInset, alignment: .trailing)
                    Text(paragraph.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, listInset * CGFloat(min(paragraph.listDepth - 1, 3)))
            } else {
                Text(paragraph.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func table(_ paragraphs: [Paragraph]) -> some View {
        let rows = Dictionary(grouping: paragraphs) { $0.components.dropFirst().first?.identity ?? 0 }
        return ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 1, verticalSpacing: 1) {
                ForEach(rows.keys.sorted(), id: \.self) { key in
                    if let cells = rows[key] {
                        let header = cells.first?.components.dropFirst().first?.kind == .tableHeaderRow
                        GridRow {
                            ForEach(cells.indices, id: \.self) { index in
                                Text(cells[index].text)
                                    .fontWeight(header ? .semibold : .regular)
                                    .padding(8)
                                    .frame(maxWidth: 220, alignment: .leading)
                                    .background(.primary.opacity(header ? 0.08 : 0.04))
                                    .gridColumnAlignment(.leading)
                            }
                        }
                    }
                }
            }
            .font(.subheadline)
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}
