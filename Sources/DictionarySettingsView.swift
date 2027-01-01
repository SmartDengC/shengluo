import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct DictionarySettings: View {
    private nonisolated static let maxCSVBytes = 2 * 1024 * 1024

    @ObservedObject var settings: Preferences
    @State private var selected: String?
    @State private var draft = ""
    @State private var query = ""
    @State private var message = ""
    @State private var messageTone: StatusBadge.Tone = .neutral
    @State private var importing = false

    private var manualItems: [String] { filtered(settings.dictionary.manual) }
    private var automaticItems: [String] { filtered(settings.dictionary.automatic) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                TabHeader(
                    title: "个人词典",
                    subtitle: "添加人名、产品名或专业术语，提高语音识别准确率。"
                )
                StatusBadge(text: "共 \(settings.dictionary.all.count) 条", tone: .neutral)
            }

            HStack(spacing: 10) {
                SearchFieldBar(prompt: "搜索词条…", text: $query)
                Button {
                    importCSV()
                } label: {
                    Label(importing ? "导入中…" : "导入 CSV…", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
                .disabled(importing)
            }

            SettingsCard(padding: 12) {
                Toggle("从回填后的听写纠正中自动学习术语", isOn: $settings.learnTerms)
                    .font(.callout)
                    .toggleStyle(.switch)
                    .help("仅观察刚写入原输入框的文字，手动及自动词条均作为识别上下文。")
            }

            if manualItems.isEmpty && automaticItems.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? "还没有词条" : "未找到匹配词条",
                    systemImage: query.isEmpty ? "book.closed" : "magnifyingglass",
                    description: Text(query.isEmpty ? "在下方输入常用术语或导入 CSV 文件。" : "试试换一个关键词搜索。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AdaptivePalette.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(AdaptivePalette.cardBorder.opacity(0.075), lineWidth: 0.75)
                }
            } else {
                List {
                    if !manualItems.isEmpty {
                        Section("手动添加 · \(manualItems.count)") {
                            ForEach(manualItems, id: \.self) { word in
                                HStack {
                                    Text(word)
                                    Spacer()
                                    Button {
                                        selected = word
                                        draft = word
                                    } label: {
                                        Image(systemName: "pencil")
                                    }
                                    .help("编辑")
                                    .accessibilityLabel("编辑")
                                    Button(role: .destructive) {
                                        settings.deleteTerm(word, automatic: false)
                                        if selected == word { clearEdit() }
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .help("删除")
                                    .accessibilityLabel("删除")
                                }
                                .buttonStyle(.borderless)
                                .padding(.vertical, 2)
                            }
                        }
                    }
                    if !automaticItems.isEmpty {
                        Section("自动学习 · \(automaticItems.count)") {
                            ForEach(automaticItems, id: \.self) { word in
                                HStack {
                                    Text(word)
                                    Spacer()
                                    Button("转为手动") { _ = settings.updateTerm(word) }
                                        .font(.caption)
                                    Button(role: .destructive) {
                                        settings.deleteTerm(word, automatic: true)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .help("删除")
                                    .accessibilityLabel("删除")
                                }
                                .buttonStyle(.borderless)
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(AdaptivePalette.cardBorder.opacity(0.08), lineWidth: 0.75)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    TextField(selected == nil ? "输入词条或「错词 → 正词」…" : "修改词条内容…", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(save)
                    Button(selected == nil ? "添加" : "更新", action: save)
                        .buttonStyle(.borderedProminent)
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if selected != nil {
                        Button("取消", action: clearEdit)
                            .buttonStyle(.bordered)
                    }
                }
                if !message.isEmpty {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(messageTone == .neutral ? Color.secondary : messageTone.color)
                }
            }
        }
        .padding(.horizontal, 26)
        .padding(.top, 26)
        .padding(.bottom, 22)
    }

    private func filtered(_ words: [String]) -> [String] {
        query.isEmpty ? words : words.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    private func clearEdit() {
        selected = nil
        draft = ""
    }

    private func save() {
        if settings.updateTerm(draft, replacing: selected) {
            clearEdit()
            message = ""
        } else {
            message = "请输入一条未重复的词条，最多 120 个字符。"
            messageTone = .error
        }
    }

    private func importCSV() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importing = true
        Task {
            defer { importing = false }
            do {
                let text = try await Task.detached(priority: .userInitiated) {
                    let values = try url.resourceValues(forKeys: [.fileSizeKey])
                    if let size = values.fileSize, size > Self.maxCSVBytes {
                        throw CSVImportError.tooLarge
                    }
                    let data = try Data(contentsOf: url)
                    guard data.count <= Self.maxCSVBytes else { throw CSVImportError.tooLarge }
                    guard let string = String(data: data, encoding: .utf8) else {
                        throw CSVImportError.invalidEncoding
                    }
                    return string
                }.value
                message = "已导入 \(try settings.importTerms(text)) 个词条。"
                messageTone = .ready
            } catch {
                message = "无法导入 CSV。\(error.localizedDescription)"
                messageTone = .error
            }
        }
    }

    private enum CSVImportError: LocalizedError {
        case tooLarge, invalidEncoding

        var errorDescription: String? {
            switch self {
            case .tooLarge: "文件超过 2 MB 上限。"
            case .invalidEncoding: "请使用 UTF-8 编码的 CSV 文件。"
            }
        }
    }
}
