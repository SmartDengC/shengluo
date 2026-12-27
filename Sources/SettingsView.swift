import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var controller: VoiceController
    @ObservedObject var settings: Preferences
    @State private var hasSavedKey = false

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
            HistorySettings(controller: controller, settings: settings, playback: controller.historyPlayback)
                .tabItem { Label("历史", systemImage: "clock") }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(width: 700, height: 560)
        .onAppear { refreshKeyStatus() }
    }

    private func refreshKeyStatus() {
        hasSavedKey = (try? Credential.read()) != nil
    }

    private var setup: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    StatusBadge(
                        text: controller.microphone == .authorized ? "麦克风就绪" : "麦克风待授权",
                        tone: controller.microphone == .authorized ? .ready : .attention
                    )
                    StatusBadge(
                        text: controller.accessibility ? "辅助功能就绪" : "辅助功能待授权",
                        tone: controller.accessibility ? .ready : .attention
                    )
                    StatusBadge(
                        text: !settings.workspace.isEmpty && hasSavedKey ? "百炼已配置" : "百炼待配置",
                        tone: !settings.workspace.isEmpty && hasSavedKey ? .ready : .attention
                    )
                    Spacer()
                }
                .padding(.vertical, 2)
            }

            Section("系统权限") {
                permissionRow(
                    title: "麦克风",
                    description: "用于录制你的语音输入",
                    icon: "mic.fill",
                    granted: controller.microphone == .authorized
                ) {
                    if controller.microphone == .notDetermined {
                        Task { await controller.askForMicrophone() }
                    } else {
                        openPrivacy("Privacy_Microphone")
                    }
                }
                permissionRow(
                    title: "辅助功能",
                    description: "用于将整理好的文字自动填入当前输入框",
                    icon: "accessibility",
                    granted: controller.accessibility
                ) {
                    controller.askForAccessibility()
                    if !controller.accessibility { openPrivacy("Privacy_Accessibility") }
                }
            }

            BailianSettings(controller: controller, settings: settings, onKeyChanged: refreshKeyStatus)

            Section("语音输入") {
                Toggle(isOn: $settings.smartDictation) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("智能听写")
                        Text("自动补标点、去除口头禅并整理口述纠正。")
                            .font(.caption)
                            .foregroundStyle(AdaptivePalette.secondaryText)
                    }
                }
                Toggle(isOn: $settings.soundEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("提示音")
                        Text("开始和结束录音时播放简短提示音。")
                            .font(.caption)
                            .foregroundStyle(AdaptivePalette.secondaryText)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    TextField("个人风格", text: $settings.styleDescription, prompt: Text("例如保留口语语气，少用感叹号"))
                    Text("用于指导润色与改写时的表达偏好，留空则使用默认风格。")
                        .font(.caption)
                        .foregroundStyle(AdaptivePalette.secondaryText)
                }
                .padding(.vertical, 2)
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

    private func permissionRow(
        title: String,
        description: String,
        icon: String,
        granted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            let tint = granted ? AdaptivePalette.ready : AdaptivePalette.attention
            Image(systemName: icon)
                .font(.body)
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)
                .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(description)
                    .font(.caption)
                    .foregroundStyle(AdaptivePalette.secondaryText)
            }
            Spacer()
            StatusBadge(text: granted ? "已授权" : "待授权", tone: granted ? .ready : .attention)
            if !granted {
                Button("授权…", action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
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
    var onKeyChanged: () -> Void = {}
    @State private var workspace = ""
    @State private var key = ""
    @State private var message = ""
    @State private var messageTone: StatusBadge.Tone = .neutral
    @State private var checking = false

    var body: some View {
        Section {
            // Keep workspace ID unprompted so SettingsPasteTests can locate it deterministically.
            TextField("业务空间 ID", text: $workspace)
            Text("填写百炼华北 2（北京）的业务空间 ID，或输入 dashscope.aliyuncs.com。")
                .font(.caption)
                .foregroundStyle(AdaptivePalette.secondaryText)
            SecureField("API Key", text: $key, prompt: Text("留空以保留已保存的密钥"))
            HStack(spacing: 8) {
                Button("保存") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(checking)
                Button {
                    Task { await check() }
                } label: {
                    if checking {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("测试中…")
                        }
                    } else {
                        Text("测试文本服务")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(checking || workspace != settings.workspace || !key.isEmpty)
                Spacer()
                Button("移除密钥", role: .destructive) {
                    do {
                        try Credential.delete()
                        key = ""
                        onKeyChanged()
                        setMessage("已移除密钥。", tone: .neutral)
                    } catch {
                        setMessage(error.localizedDescription, tone: .error)
                    }
                }
                .buttonStyle(.borderless)
                .disabled(checking)
            }
            if !message.isEmpty {
                HStack(spacing: 6) {
                    Circle()
                        .fill(messageTone.color)
                        .frame(width: 6, height: 6)
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(messageTone == .neutral ? Color.secondary : messageTone.color)
                }
            }
        } header: {
            Text("百炼服务 · 华北 2（北京）")
        } footer: {
            Text("音频和待处理文本按功能需要发送到百炼。API Key 安全保存在系统钥匙串中。")
                .font(.caption)
                .foregroundStyle(AdaptivePalette.secondaryText)
        }
        .onAppear { workspace = settings.workspace }
    }

    private func setMessage(_ text: String, tone: StatusBadge.Tone) {
        message = text
        messageTone = tone
    }

    private func save() {
        let workspace = workspace.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Bailian.endpoint(for: workspace) != nil else {
            setMessage("请输入有效的业务空间 ID。", tone: .error)
            return
        }
        guard key.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              key.rangeOfCharacter(from: .controlCharacters) == nil else {
            setMessage("API Key 含有无效字符。", tone: .error)
            return
        }
        do {
            if !key.isEmpty { try Credential.save(key) }
            settings.workspace = workspace
            self.workspace = workspace
            self.key = ""
            onKeyChanged()
            if try Credential.read() == nil {
                setMessage("已保存业务空间，请填写 API Key。", tone: .attention)
            } else {
                setMessage("配置已保存，可点击「测试文本服务」确认连通。", tone: .ready)
            }
        } catch {
            setMessage(error.localizedDescription, tone: .error)
        }
    }

    private func check() async {
        checking = true
        setMessage("正在测试连接…", tone: .neutral)
        defer { checking = false }
        do {
            try await controller.client().checkConnection()
            setMessage("qwen-flash 连接正常。", tone: .ready)
        } catch {
            setMessage(error.localizedDescription, tone: .error)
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

    private var previewLabel: String {
        guard let key = Shortcut.keys.first(where: { $0.0 == code }) else { return "" }
        return Shortcut(keyCode: code, modifiers: modifiers, keyLabel: key.1).label
    }

    var body: some View {
        Form {
            Section {
                ForEach(VoiceAction.allCases) { action in
                    HStack(spacing: 12) {
                        Image(systemName: action.symbolName)
                            .font(.body)
                            .foregroundStyle(action.tintColor)
                            .frame(width: 28, height: 28)
                            .background(action.tintColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(action.title)
                                .fontWeight(.medium)
                            Text(action.summary)
                                .font(.caption)
                                .foregroundStyle(AdaptivePalette.secondaryText)
                        }
                        Spacer()
                        if let label = settings.shortcuts[action]?.label {
                            KeycapRow(label: label)
                        } else {
                            Text("未配置")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Button("修改…") {
                            guard let shortcut = settings.shortcuts[action] else { return }
                            modifiers = shortcut.modifiers
                            code = shortcut.keyCode
                            message = ""
                            editing = action
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                }
                if let error = controller.shortcutError {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(error)
                            .foregroundStyle(.orange)
                            .font(.callout)
                    }
                }
            } header: {
                Text("全局快捷键")
            } footer: {
                Text("在任意应用中按下快捷键开始说话，再按一次结束录音。录音或处理中按 Esc 可随时取消。")
                    .font(.caption)
                    .foregroundStyle(AdaptivePalette.secondaryText)
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { action in
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    Image(systemName: action.symbolName)
                        .foregroundStyle(action.tintColor)
                        .frame(width: 28, height: 28)
                        .background(action.tintColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("修改「\(action.title)」快捷键").font(.headline)
                        Text(action.summary).font(.caption).foregroundStyle(.secondary)
                    }
                }

                HStack {
                    Text("当前预览")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    KeycapRow(label: previewLabel)
                }
                .padding(12)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                HStack(spacing: 12) {
                    Picker("组合键", selection: $modifiers) {
                        ForEach(Shortcut.modifierChoices, id: \.self) { mask in
                            Text(Shortcut(keyCode: 0, modifiers: mask, keyLabel: "").label).tag(mask)
                        }
                    }
                    Picker("按键", selection: $code) {
                        ForEach(Shortcut.keys, id: \.0) { key in Text(key.1).tag(key.0) }
                    }
                }

                if !message.isEmpty {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.red)
                }

                HStack {
                    Spacer()
                    Button("取消") { editing = nil }
                        .keyboardShortcut(.cancelAction)
                    Button("保存") {
                        guard let key = Shortcut.keys.first(where: { $0.0 == code }) else { return }
                        do {
                            try controller.setShortcut(Shortcut(keyCode: code, modifiers: modifiers, keyLabel: key.1), for: action)
                            editing = nil
                        } catch {
                            message = error.localizedDescription
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(22)
            .frame(width: 420)
        }
    }
}

private struct DictionarySettings: View {
    @ObservedObject var settings: Preferences
    @State private var selected: String?
    @State private var draft = ""
    @State private var query = ""
    @State private var message = ""
    @State private var messageTone: StatusBadge.Tone = .neutral

    private var manualItems: [String] { filtered(settings.dictionary.manual) }
    private var automaticItems: [String] { filtered(settings.dictionary.automatic) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TabHeader(
                title: "个人词典",
                subtitle: "添加人名、产品名或专业术语，提高语音识别准确率。"
            )
            .padding(.horizontal, 4)

            HStack(spacing: 10) {
                SearchFieldBar(prompt: "搜索词条…", text: $query)
                Button {
                    importCSV()
                } label: {
                    Label("导入 CSV…", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
            }

            Toggle("从回填后的听写纠正中自动学习术语", isOn: $settings.learnTerms)
                .font(.callout)
                .help("仅观察刚写入原输入框的文字，手动及自动词条均作为识别上下文。")

            if manualItems.isEmpty && automaticItems.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? "还没有词条" : "未找到匹配词条",
                    systemImage: query.isEmpty ? "book.closed" : "magnifyingglass",
                    description: Text(query.isEmpty ? "在下方输入常用术语或导入 CSV 文件。" : "试试换一个关键词搜索。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(.primary.opacity(0.08), lineWidth: 0.75)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    TextField(selected == nil ? "输入新词条后回车添加…" : "修改词条内容…", text: $draft)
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
            messageTone = .error
        }
    }

    private func importCSV() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            message = "已导入 \(try settings.importTerms(text)) 个词条。"
            messageTone = .ready
        } catch {
            message = "无法导入 CSV。\(error.localizedDescription)"
            messageTone = .error
        }
    }
}

private struct HistorySettings: View {
    @ObservedObject var controller: VoiceController
    @ObservedObject var settings: Preferences
    @ObservedObject var playback: HistoryTranslationPlayback
    @State private var copied: UUID?
    @State private var message = ""
    @State private var messageTone: StatusBadge.Tone = .neutral
    @State private var optimizeSession: HistoryOptimizeSession?
    @StateObject private var optimizePlayback = HistoryTranslationPlayback()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Toggle("保留本机历史", isOn: $settings.historyEnabled)
                        .help("关闭时清空本机文本和音频历史。")
                    Spacer()
                    Picker("保留时长", selection: $settings.historyRetention) {
                        ForEach(HistoryRetention.allCases) { Text($0.title).tag($0) }
                    }
                    .frame(width: 210)
                    .disabled(!settings.historyEnabled)
                }
                Toggle("保留原始音频以便重试和导出", isOn: $settings.keepAudio)
                    .font(.callout)
                    .disabled(!settings.historyEnabled)
                    .help("选区改写和解释的重试还会暂存原选区。关闭可删除这些资料。")
            }
            .padding(12)
            .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.primary.opacity(0.06), lineWidth: 0.75)
            }

            if settings.history.isEmpty {
                ContentUnavailableView(
                    "暂无历史记录",
                    systemImage: "clock",
                    description: Text(settings.historyEnabled ? "完成一次语音听写或翻译后会显示在这里。" : "已关闭本机历史记录。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(settings.history) { entry in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    HStack(spacing: 4) {
                                        Image(systemName: entry.action.symbolName)
                                            .font(.caption2)
                                        Text(entry.action.title)
                                            .font(.caption.weight(.medium))
                                    }
                                    .foregroundStyle(entry.action.tintColor)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(entry.action.tintColor.opacity(0.12), in: Capsule())

                                    Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    let isPlaying = playback.entryID == entry.id
                                    let audioURL = settings.audio.location(for: entry)
                                    let hasText = !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    Button {
                                        playback.toggle(entry, fallback: settings.language, audioURL: audioURL) {
                                            try controller.client()
                                        }
                                    } label: {
                                        Label(isPlaying ? (playback.isPreparing ? "生成中" : "停止") : "播放",
                                              systemImage: isPlaying
                                                ? (playback.isPreparing ? "ellipsis" : "stop.fill")
                                                : "speaker.wave.2")
                                    }
                                    .help(isPlaying ? "停止播放" : (audioURL != nil ? "播放原始录音" : "用百炼语音朗读内容"))
                                    .disabled(controller.activeAction != nil || (audioURL == nil && !hasText))
                                    Button {
                                        playback.stop()
                                        optimizePlayback.stop()
                                        optimizeSession?.cancel()
                                        let session = HistoryOptimizeSession(
                                            entry: entry,
                                            originalLanguage: HistoryTranslationPlayback.language(
                                                for: entry, fallback: settings.language
                                            ),
                                            style: settings.textStyle(for: nil),
                                            terms: settings.dictionary.all
                                        ) {
                                            try controller.client()
                                        }
                                        session.start()
                                        optimizeSession = session
                                    } label: {
                                        Label("优化", systemImage: "sparkles")
                                    }
                                    .help("优化口述结果并给出用词说明")
                                    .disabled(controller.activeAction != nil || !hasText)
                                    if let url = audioURL {
                                        Button {
                                            controller.retryHistory(entry)
                                        } label: {
                                            Label("重试", systemImage: "arrow.clockwise")
                                        }
                                        .disabled(controller.activeAction != nil)
                                        Button {
                                            export(url, entry: entry)
                                        } label: {
                                            Label("导出", systemImage: "square.and.arrow.up")
                                        }
                                        .help("导出音频…")
                                    }
                                    Button {
                                        if copyText(entry.text) {
                                            copied = entry.id
                                            Task {
                                                try? await Task.sleep(for: .seconds(1.5))
                                                if copied == entry.id { copied = nil }
                                            }
                                        }
                                    } label: {
                                        Label(
                                            copied == entry.id ? "已复制" : "复制",
                                            systemImage: copied == entry.id ? "checkmark" : "doc.on.doc"
                                        )
                                        .foregroundStyle(copied == entry.id ? AdaptivePalette.ready : Color.primary)
                                    }
                                    Button(role: .destructive) {
                                        settings.deleteHistory(entry.id)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .help("删除")
                                    .accessibilityLabel("删除")
                                }
                                .buttonStyle(.borderless)
                                .controlSize(.small)

                                Text(entry.text)
                                    .font(.callout)
                                    .lineSpacing(3)
                                    .textSelection(.enabled)
                                    .lineLimit(4)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                HStack {
                                    Text("效果评分")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    StarRatingControl(rating: entry.rating) { value in
                                        settings.rateHistory(entry.id, rating: value)
                                    }
                                    Spacer()
                                }
                            }
                            .padding(12)
                            .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(.primary.opacity(0.06), lineWidth: 0.75)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            if let error = playback.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(StatusBadge.Tone.error.color)
            } else if !message.isEmpty {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(messageTone == .neutral ? Color.secondary : messageTone.color)
            }
        }
        .padding(16)
        .onAppear { settings.pruneHistory() }
        .onDisappear {
            playback.stop()
            optimizePlayback.stop()
            optimizeSession?.cancel()
        }
        .onChange(of: settings.history.contains { $0.id == playback.entryID }) { _, exists in
            if !exists, playback.entryID != nil { playback.stop() }
        }
        .sheet(item: $optimizeSession) { session in
            HistoryOptimizeSheet(
                session: session,
                settings: settings,
                playback: optimizePlayback,
                client: { try controller.client() },
                onClose: {
                    optimizePlayback.stop()
                    session.cancel()
                    optimizeSession = nil
                }
            )
        }
    }

    private func export(_ audio: URL, entry: HistoryEntry) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        panel.nameFieldStringValue = "声落-\(entry.id.uuidString.prefix(8)).wav"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            try Data(contentsOf: audio).write(to: destination, options: .atomic)
            message = "已导出音频。"
            messageTone = .ready
        } catch {
            message = "导出失败。\(error.localizedDescription)"
            messageTone = .error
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
