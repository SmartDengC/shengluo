import SwiftUI

struct HistoryView: View {
    @ObservedObject var controller: IOSVoiceController
    @ObservedObject private var settings: IOSPreferences
    @State private var query = ""

    init(controller: IOSVoiceController) {
        self.controller = controller
        self.settings = controller.settings
    }

    private var filtered: [HistoryEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return settings.history }
        return settings.history.filter { $0.text.localizedCaseInsensitiveContains(trimmed) }
    }

    var body: some View {
        NavigationStack {
            List {
                if filtered.isEmpty {
                    ContentUnavailableView(
                        "暂无历史记录",
                        systemImage: "clock",
                        description: Text("完成听写、翻译或改写后，结果会保存在本机。")
                    )
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(filtered) { entry in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(entry.action.title)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                                    .foregroundStyle(Color.accentColor)
                                Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button {
                                    controller.copyToClipboard(entry.text)
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                        .font(.caption)
                                }
                                .buttonStyle(.borderless)
                            }
                            if entry.action == .ask {
                                VoiceAnswerView(entry.text)
                            } else {
                                Text(entry.text)
                                    .font(.body)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.vertical, 4)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                settings.deleteHistory(entry.id)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .navigationTitle("历史")
            .searchable(text: $query, prompt: "搜索历史内容")
            .toolbar {
                if !settings.history.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("清空", role: .destructive) {
                            settings.clearHistory()
                        }
                    }
                }
            }
        }
    }
}
