import SwiftUI

struct LanguageSettings: View {
    @ObservedObject var settings: Preferences

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("录音识别语种", selection: $settings.sourceLanguage) {
                Text("自动检测").tag(TranslationLanguage?.none)
                ForEach(TranslationLanguage.allCases) { Text($0.title).tag(Optional($0)) }
            }
            .help("多语混说时使用自动检测。")
            HStack {
                variant("中文", key: "zh", choices: ["简体中文", "繁體中文"])
                variant("英文", key: "en", choices: ["美式英语", "英式英语"])
            }
            HStack {
                Text("翻译目标").font(.headline)
                Spacer()
                Menu("添加…") {
                    ForEach(TranslationLanguage.allCases.filter { !settings.targetLanguages.contains($0) }) { language in
                        Button(language.title) { settings.setTargets(settings.targetLanguages + [language]) }
                    }
                }
                .fixedSize()
                .disabled(settings.targetLanguages.count == TranslationLanguage.allCases.count)
            }
            List {
                ForEach(settings.targetLanguages) { language in
                    HStack {
                        Image(systemName: "line.3.horizontal")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(language.title)
                        Spacer()
                        if language == settings.language {
                            Text("当前目标").foregroundStyle(.secondary)
                        }
                        Button { move(language, offset: -1) } label: { Image(systemName: "chevron.up") }
                            .accessibilityLabel("向上移动")
                            .disabled(language == settings.targetLanguages.first)
                        Button { move(language, offset: 1) } label: { Image(systemName: "chevron.down") }
                            .accessibilityLabel("向下移动")
                            .disabled(language == settings.targetLanguages.last)
                        Button(role: .destructive) {
                            settings.setTargets(settings.targetLanguages.filter { $0 != language })
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .accessibilityLabel("移除")
                        .disabled(settings.targetLanguages.count == 1)
                    }
                    .buttonStyle(.borderless)
                    .draggable(language.rawValue)
                    .dropDestination(for: String.self) { items, _ in
                        guard let raw = items.first, let source = TranslationLanguage(rawValue: raw),
                              let from = settings.targetLanguages.firstIndex(of: source),
                              let to = settings.targetLanguages.firstIndex(of: language), from != to else { return false }
                        var targets = settings.targetLanguages
                        targets.remove(at: from)
                        targets.insert(source, at: to)
                        settings.setTargets(targets)
                        return true
                    }
                }
            }
            .border(.quaternary)
        }
        .padding(16)
    }

    private func move(_ language: TranslationLanguage, offset: Int) {
        var items = settings.targetLanguages
        guard let index = items.firstIndex(of: language), items.indices.contains(index + offset) else { return }
        items.swapAt(index, index + offset)
        settings.setTargets(items)
    }

    private func variant(_ label: String, key: String, choices: [String]) -> some View {
        Picker(label, selection: Binding(get: { settings.languageVariants[key] ?? choices[0] },
                                         set: { settings.languageVariants[key] = $0 })) {
            ForEach(choices, id: \.self) { Text($0) }
        }
    }
}

struct ToneSettings: View {
    @ObservedObject var settings: Preferences

    private enum ToneChoice: String, CaseIterable {
        case none = "默认"
        case formal = "正式"
        case casual = "随意"
        case concise = "简洁"
        case detailed = "详尽"
        case custom = "自定义"

        init(_ tone: AppTone?) {
            switch tone {
            case .none: self = .none
            case .formal: self = .formal
            case .casual: self = .casual
            case .concise: self = .concise
            case .detailed: self = .detailed
            case .custom: self = .custom
            }
        }

        var value: AppTone? {
            switch self {
            case .none: nil
            case .formal: .formal
            case .casual: .casual
            case .concise: .concise
            case .detailed: .detailed
            case .custom: .custom("")
            }
        }
    }

    var body: some View {
        Form {
            Section("最近使用的应用") {
                ForEach(apps) { app in
                    VStack(alignment: .leading) {
                        Picker(app.name, selection: Binding(
                            get: { ToneChoice(settings.appTones[app.id]) },
                            set: { settings.setTone($0.value, for: app.id) }
                        )) {
                            ForEach(ToneChoice.allCases, id: \.self) { Text($0.rawValue) }
                        }
                        if case .custom = settings.appTones[app.id] {
                            TextField("语气说明", text: Binding(
                                get: {
                                    if case .custom(let value) = settings.appTones[app.id] { return value }
                                    return ""
                                },
                                set: { settings.setTone(.custom($0), for: app.id) }
                            ))
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var apps: [Preferences.AppIdentity] {
        let suggested = ["com.apple.mail": "邮件", "com.tencent.xinWeChat": "微信", "com.apple.Notes": "备忘录"]
        let present = Set(settings.recentApps.map(\.id))
        let defaults = suggested.keys.sorted().filter { !present.contains($0) }
            .map { Preferences.AppIdentity(id: $0, name: suggested[$0] ?? $0) }
        return settings.recentApps + defaults
    }
}
