import SwiftUI

struct LanguageSettings: View {
    @ObservedObject var settings: Preferences

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                TabHeader(
                    title: "语言",
                    subtitle: "配置录音识别语种、书写偏好和默认翻译目标顺序。"
                )

                VStack(alignment: .leading, spacing: 8) {
                    Text("识别与书写偏好")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AdaptivePalette.secondaryText)
                        .padding(.horizontal, 4)

                    SettingsCard(padding: 14) {
                        Picker("录音识别语种", selection: $settings.sourceLanguage) {
                            Text("自动检测").tag(TranslationLanguage?.none)
                            ForEach(TranslationLanguage.allCases) { Text($0.title).tag(Optional($0)) }
                        }
                        .help("多语混说时建议使用自动检测。")
                        Divider()
                        variant("中文偏好", key: "zh", choices: ["简体中文", "繁體中文"])
                        Divider()
                        variant("英文偏好", key: "en", choices: ["美式英语", "英式英语"])
                    }

                    Text("中英文混说时选择「自动检测」效果更稳定。")
                        .font(.caption)
                        .foregroundStyle(AdaptivePalette.secondaryText)
                        .padding(.horizontal, 4)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("翻译目标（可拖拽排序）")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AdaptivePalette.secondaryText)
                        Spacer()
                        Menu {
                            ForEach(TranslationLanguage.allCases.filter { !settings.targetLanguages.contains($0) }) { language in
                                Button(language.title) { settings.setTargets(settings.targetLanguages + [language]) }
                            }
                        } label: {
                            Label("添加语言", systemImage: "plus")
                                .font(.caption.weight(.medium))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .disabled(settings.targetLanguages.count == TranslationLanguage.allCases.count)
                    }
                    .padding(.horizontal, 4)

                    SettingsCard(padding: 0) {
                        ForEach(Array(settings.targetLanguages.enumerated()), id: \.element.id) { index, language in
                            if index > 0 {
                                Divider().padding(.leading, 40)
                            }
                            HStack(spacing: 10) {
                                Image(systemName: "line.3.horizontal")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 16)
                                    .help("拖拽调整顺序")
                                    .accessibilityHidden(true)
                                Text(language.title)
                                    .font(.system(size: 13, weight: language == settings.language ? .semibold : .regular))
                                if language == settings.language {
                                    StatusBadge(text: "当前默认", tone: .ready)
                                }
                                Spacer()
                                HStack(spacing: 6) {
                                    Button { move(language, offset: -1) } label: {
                                        Image(systemName: "chevron.up")
                                    }
                                    .help("上移")
                                    .accessibilityLabel("向上移动")
                                    .disabled(language == settings.targetLanguages.first)
                                    Button { move(language, offset: 1) } label: {
                                        Image(systemName: "chevron.down")
                                    }
                                    .help("下移")
                                    .accessibilityLabel("向下移动")
                                    .disabled(language == settings.targetLanguages.last)
                                    Button(role: .destructive) {
                                        settings.setTargets(settings.targetLanguages.filter { $0 != language })
                                    } label: {
                                        Image(systemName: "minus.circle")
                                    }
                                    .help("移除")
                                    .accessibilityLabel("移除")
                                    .disabled(settings.targetLanguages.count == 1)
                                }
                                .buttonStyle(.borderless)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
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

                    Text("排在第一位的语言会作为翻译快捷键的默认目标，录音时也可以临时切换。")
                        .font(.caption)
                        .foregroundStyle(AdaptivePalette.secondaryText)
                        .padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, 26)
            .padding(.bottom, 24)
        }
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
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                TabHeader(
                    title: "应用语气",
                    subtitle: "根据当前编辑的应用自动切换输出语气；设为「默认」时遵循通用页的个人风格。"
                )

                SettingsCard(padding: 0) {
                    ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                        if index > 0 {
                            Divider().padding(.leading, 48)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                AppIconView(bundleID: app.id, size: 24)
                                Text(app.name)
                                    .font(.system(size: 13, weight: .medium))
                                Spacer()
                                Picker("", selection: Binding(
                                    get: { ToneChoice(settings.appTones[app.id]) },
                                    set: { settings.setTone($0.value, for: app.id) }
                                )) {
                                    ForEach(ToneChoice.allCases, id: \.self) { Text($0.rawValue) }
                                }
                                .labelsHidden()
                                .frame(width: 112)
                            }
                            if case .custom = settings.appTones[app.id] {
                                TextField("输入该应用的语气说明…", text: Binding(
                                    get: {
                                        if case .custom(let value) = settings.appTones[app.id] { return value }
                                        return ""
                                    },
                                    set: { settings.setTone(.custom($0), for: app.id) }
                                ))
                                .textFieldStyle(.roundedBorder)
                                .padding(.leading, 34)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, 26)
            .padding(.bottom, 24)
        }
    }

    private var apps: [Preferences.AppIdentity] {
        let suggested = ["com.apple.mail": "邮件", "com.tencent.xinWeChat": "微信", "com.apple.Notes": "备忘录"]
        let present = Set(settings.recentApps.map(\.id))
        let defaults = suggested.keys.sorted().filter { !present.contains($0) }
            .map { Preferences.AppIdentity(id: $0, name: suggested[$0] ?? $0) }
        return settings.recentApps + defaults
    }
}
