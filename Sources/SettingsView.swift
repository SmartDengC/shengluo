import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var controller: VoiceController
    @ObservedObject var settings: Preferences

    var body: some View {
        TabView {
            setup.tabItem { Label("通用", systemImage: "gearshape") }
            LanguageSettings(settings: settings)
                .tabItem { Label("语言", systemImage: "globe") }
            ToneSettings(settings: settings)
                .tabItem { Label("应用语气", systemImage: "text.bubble") }
            ShortcutSettings(controller: controller, settings: settings)
                .tabItem { Label("快捷键", systemImage: "keyboard") }
            DictionarySettings(settings: settings)
                .tabItem { Label("词典", systemImage: "book.closed") }
            HistorySettings(controller: controller, settings: settings)
                .tabItem { Label("历史", systemImage: "clock") }
        }
        .padding(12)
        .frame(width: 630, height: 495)
    }

    private var setup: some View {
        Form {
            Section("系统权限") {
                HStack {
                    Label("麦克风", systemImage: "mic")
                    Spacer()
                    Text(controller.microphone == .authorized ? "已授权" : "待授权").foregroundStyle(.secondary)
                    if controller.microphone != .authorized {
                        Button("授权…") {
                            if controller.microphone == .notDetermined {
                                Task { await controller.askForMicrophone() }
                            } else {
                                openPrivacy("Privacy_Microphone")
                            }
                        }
                    }
                }
                HStack {
                    Label("辅助功能", systemImage: "person.crop.circle")
                    Spacer()
                    Text(controller.accessibility ? "已授权" : "待授权").foregroundStyle(.secondary)
                    if !controller.accessibility {
                        Button("授权…") {
                            controller.askForAccessibility()
                            if !controller.accessibility { openPrivacy("Privacy_Accessibility") }
                        }
                    }
                }
            }
            BailianSettings(controller: controller, settings: settings)
            Section("语音输入") {
                Toggle("智能听写", isOn: $settings.smartDictation)
                Toggle("提示音", isOn: $settings.soundEnabled)
                TextField("个人风格", text: $settings.styleDescription, prompt: Text("例如保留口语语气，少用感叹号"))
            }
        }
        .formStyle(.grouped)
        .task {
            while !Task.isCancelled {
                controller.refreshPermissions()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct BailianSettings: View {
    @ObservedObject var controller: VoiceController
    @ObservedObject var settings: Preferences
    @State private var workspace = ""
    @State private var key = ""
    @State private var message = ""
    @State private var checking = false

    var body: some View {
        Section("百炼 · 华北 2（北京）") {
            TextField("业务空间 ID（或输入 dashscope.aliyuncs.com）", text: $workspace)
            SecureField("API Key", text: $key, prompt: Text("留空以保留已保存的密钥"))
            HStack {
                Button("保存") { save() }
                Button("测试文本服务") { Task { await check() } }
                    .disabled(checking || workspace != settings.workspace || !key.isEmpty)
                Spacer()
                Button("移除密钥", role: .destructive) {
                    do {
                        try Credential.delete()
                        key = ""
                        message = "已移除密钥。"
                    } catch {
                        message = error.localizedDescription
                    }
                }
                .disabled(checking)
            }
            .disabled(checking)
            .buttonStyle(.bordered)
            if !message.isEmpty {
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
            Text("音频和待处理文本按功能需要发送到百炼。API Key 保存在系统钥匙串。")
                .font(.callout).foregroundStyle(.secondary)
        }
        .onAppear { workspace = settings.workspace }
    }

    private func save() {
        let workspace = workspace.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Bailian.endpoint(for: workspace) != nil else {
            message = "请输入有效的业务空间 ID。"
            return
        }
        guard key.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              key.rangeOfCharacter(from: .controlCharacters) == nil else {
            message = "API Key 含有无效字符。"
            return
        }
        do {
            if !key.isEmpty { try Credential.save(key) }
            settings.workspace = workspace
            self.workspace = workspace
            self.key = ""
            message = try Credential.read() == nil ? "已保存业务空间，请填写 API Key。" : "已保存配置。"
        } catch {
            message = error.localizedDescription
        }
    }

    private func check() async {
        checking = true
        message = "正在测试…"
        defer { checking = false }
        do {
            try await controller.client().checkConnection()
            message = "qwen-flash 连接正常。"
        } catch {
            message = error.localizedDescription
        }
    }
}

private struct ShortcutSettings: View {
    @ObservedObject var controller: VoiceController
    @ObservedObject var settings: Preferences
    @State private var editing: VoiceAction?
    @State private var modifiers: UInt32 = 0
    @State private var code: UInt32 = 0
    @State private var message = ""

    var body: some View {
        Form {
            Section("全局快捷键") {
                ForEach(VoiceAction.allCases) { action in
                    LabeledContent(action.title) {
                        Text(settings.shortcuts[action]?.label ?? "未配置")
                            .monospaced()
                        Button("修改…") {
                            guard let shortcut = settings.shortcuts[action] else { return }
                            modifiers = shortcut.modifiers
                            code = shortcut.keyCode
                            message = ""
                            editing = action
                        }
                    }
                }
                if let error = controller.shortcutError {
                    Text(error).foregroundStyle(.orange)
                }
                Text("同一快捷键再按一次结束录音。录音或处理时按 Esc 取消。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { action in
            VStack(alignment: .leading, spacing: 16) {
                Text(action.title + "快捷键").font(.headline)
                HStack {
                    Picker("组合键", selection: $modifiers) {
                        ForEach(Shortcut.modifierChoices, id: \.self) { mask in
                            Text(Shortcut(keyCode: 0, modifiers: mask, keyLabel: "").label).tag(mask)
                        }
                    }
                    Picker("按键", selection: $code) {
                        ForEach(Shortcut.keys, id: \.0) { key in Text(key.1).tag(key.0) }
                    }
                }
                if !message.isEmpty { Text(message).foregroundStyle(.red) }
                HStack {
                    Spacer()
                    Button("取消") { editing = nil }.keyboardShortcut(.cancelAction)
                    Button("保存") {
                        guard let key = Shortcut.keys.first(where: { $0.0 == code }) else { return }
                        do {
                            try controller.setShortcut(Shortcut(keyCode: code, modifiers: modifiers, keyLabel: key.1), for: action)
                            editing = nil
                        } catch {
                            message = error.localizedDescription
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(22)
            .frame(width: 390)
        }
    }
}

private struct DictionarySettings: View {
    @ObservedObject var settings: Preferences
    @State private var selected: String?
    @State private var draft = ""
    @State private var query = ""
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("搜索词典", text: $query)
                Button("导入 CSV…", action: importCSV)
            }
            Toggle("从回填后的听写纠正中学习术语", isOn: $settings.learnTerms)
                .help("仅观察刚写入原输入框的文字，手动及自动词条均作为识别上下文。")
            List {
                Section("手动添加") {
                    ForEach(filtered(settings.dictionary.manual), id: \.self) { word in
                        HStack {
                            Text(word)
                            Spacer()
                            Button("编辑") { selected = word; draft = word }
                            Button("删除", role: .destructive) {
                                settings.deleteTerm(word, automatic: false)
                                if selected == word { clearEdit() }
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                }
                Section("自动添加") {
                    ForEach(filtered(settings.dictionary.automatic), id: \.self) { word in
                        HStack {
                            Text(word)
                            Spacer()
                            Button("转为手动") { _ = settings.updateTerm(word) }
                            Button("删除", role: .destructive) { settings.deleteTerm(word, automatic: true) }
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            .border(.quaternary)
            HStack {
                TextField("输入词条", text: $draft).onSubmit(save)
                Button(selected == nil ? "添加" : "更新", action: save)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if selected != nil { Button("取消编辑", action: clearEdit) }
            }
            if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
        }
        .padding(16)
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
        }
    }

    private func importCSV() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            message = "已导入 \(try settings.importTerms(text)) 个词条。"
        } catch {
            message = "无法导入 CSV。\(error.localizedDescription)"
        }
    }
}

private struct HistorySettings: View {
    @ObservedObject var controller: VoiceController
    @ObservedObject var settings: Preferences
    @State private var copied: UUID?
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Toggle("保留本机历史", isOn: $settings.historyEnabled)
                    .help("关闭时清空本机文本和音频历史。")
                Spacer()
                Picker("保留时长", selection: $settings.historyRetention) {
                    ForEach(HistoryRetention.allCases) { Text($0.title).tag($0) }
                }
                .frame(width: 215)
                .disabled(!settings.historyEnabled)
            }
            Toggle("保留原始音频以便重试和导出", isOn: $settings.keepAudio)
                .disabled(!settings.historyEnabled)
                .help("选区改写和解释的重试还会暂存原选区。关闭可删除这些资料。")
            if settings.history.isEmpty {
                ContentUnavailableView("暂无历史", systemImage: "clock")
                    .frame(maxHeight: .infinity)
            } else {
                List(settings.history) { entry in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(entry.action.title).fontWeight(.semibold)
                            Text(entry.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                            Spacer()
                            if let url = settings.audio.location(for: entry) {
                                Button("重试") { controller.retryHistory(entry) }.disabled(controller.activeAction != nil)
                                Button("导出音频…") { export(url, entry: entry) }
                            }
                            Button(copied == entry.id ? "已复制" : "复制") {
                                if copyText(entry.text) { copied = entry.id }
                            }
                            Button(role: .destructive) { settings.deleteHistory(entry.id) } label: {
                                Image(systemName: "trash")
                            }
                            .help("删除")
                            .accessibilityLabel("删除")
                        }
                        .buttonStyle(.borderless)
                        Text(entry.text).textSelection(.enabled).lineLimit(4)
                        Picker("评分", selection: Binding(get: { entry.rating }, set: {
                            settings.rateHistory(entry.id, rating: $0)
                        })) {
                            Text("未评分").tag(Int?.none)
                            ForEach(1...5, id: \.self) { Text("\($0) 分").tag(Optional($0)) }
                        }
                        .fixedSize()
                    }
                    .padding(.vertical, 4)
                }
                .border(.quaternary)
            }
            if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
        }
        .padding(16)
        .onAppear { settings.pruneHistory() }
    }

    private func export(_ audio: URL, entry: HistoryEntry) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        panel.nameFieldStringValue = "声落-\(entry.id.uuidString.prefix(8)).wav"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            try Data(contentsOf: audio).write(to: destination, options: .atomic)
            message = "已导出音频。"
        } catch {
            message = "导出失败。\(error.localizedDescription)"
        }
    }
}

@MainActor
@discardableResult
func copyText(_ text: String) -> Bool {
    let clipboard = NSPasteboard.general
    clipboard.clearContents()
    return clipboard.setString(text, forType: .string)
}
