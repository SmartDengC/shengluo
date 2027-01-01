import SwiftUI
import UniformTypeIdentifiers

struct DictionaryView: View {
    @ObservedObject var settings: IOSPreferences
    @State private var newTerm = ""
    @State private var query = ""
    @State private var showImporter = false
    @State private var importMessage: String?

    private var filteredManual: [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return settings.dictionary.manual }
        return settings.dictionary.manual.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    private var filteredAuto: [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return settings.dictionary.automatic }
        return settings.dictionary.automatic.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("添加词条") {
                    HStack {
                        TextField("输入词条或「错词 → 正词」", text: $newTerm)
                            .submitLabel(.done)
                            .onSubmit(addTerm)
                        Button("添加", action: addTerm)
                            .disabled(newTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                if let importMessage {
                    Section {
                        Text(importMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("手动词典（\(filteredManual.count)）") {
                    if filteredManual.isEmpty {
                        Text("暂无词条").foregroundStyle(.secondary)
                    } else {
                        ForEach(filteredManual, id: \.self) { term in
                            Text(term)
                                .swipeActions {
                                    Button(role: .destructive) {
                                        settings.deleteTerm(term, automatic: false)
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                        }
                    }
                }

                if !filteredAuto.isEmpty {
                    Section("自动学习（\(filteredAuto.count)）") {
                        ForEach(filteredAuto, id: \.self) { term in
                            Text(term)
                                .swipeActions {
                                    Button(role: .destructive) {
                                        settings.deleteTerm(term, automatic: true)
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                        }
                    }
                }
            }
            .navigationTitle("词典")
            .searchable(text: $query, prompt: "搜索词条")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showImporter = true
                    } label: {
                        Label("导入 CSV", systemImage: "square.and.arrow.down")
                    }
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.commaSeparatedText, .plainText]
            ) { result in
                do {
                    let url = try result.get()
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    let text = try String(contentsOf: url, encoding: .utf8)
                    let count = try settings.importTerms(text)
                    importMessage = "已导入 \(count) 个新词条。"
                } catch {
                    importMessage = "导入失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func addTerm() {
        if settings.updateTerm(newTerm) {
            newTerm = ""
        }
    }
}
