import SwiftUI

struct ShortcutSettings: View {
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
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                TabHeader(
                    title: "全局快捷键",
                    subtitle: "在任意应用中按下快捷键开始说话，再按一次结束录音。录音或处理中按 Esc 可随时取消。"
                )

                SettingsCard(padding: 14) {
                    Toggle("听写和翻译支持按住说话", isOn: $settings.holdToTalk)
                    Text("按下开始录音。按住至少 400 毫秒后松手结束，短按则再按一次结束。")
                        .font(.caption)
                        .foregroundStyle(AdaptivePalette.secondaryText)
                }

                SettingsCard(padding: 0) {
                    ForEach(Array(VoiceAction.allCases.enumerated()), id: \.element.id) { index, action in
                        if index > 0 {
                            Divider().padding(.leading, 56)
                        }
                        HStack(spacing: 12) {
                            Image(systemName: action.symbolName)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(action.tintColor)
                                .frame(width: 30, height: 30)
                                .background(action.tintColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(action.title)
                                    .font(.system(size: 13.5, weight: .medium))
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
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }
                }

                if let error = controller.shortcutError {
                    SettingsCard(padding: 12) {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(AdaptivePalette.attention)
                            Text(error)
                                .foregroundStyle(AdaptivePalette.attention)
                                .font(.callout)
                        }
                    }
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, 26)
            .padding(.bottom, 24)
        }
        .sheet(item: $editing) { action in
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Image(systemName: action.symbolName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(action.tintColor)
                        .frame(width: 32, height: 32)
                        .background(action.tintColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("修改「\(action.title)」快捷键").font(.headline)
                        Text(action.summary).font(.caption).foregroundStyle(AdaptivePalette.secondaryText)
                    }
                }

                HStack {
                    Text("当前预览")
                        .font(.callout)
                        .foregroundStyle(AdaptivePalette.secondaryText)
                    Spacer()
                    KeycapRow(label: previewLabel)
                }
                .padding(12)
                .background(AdaptivePalette.cardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(AdaptivePalette.cardBorder.opacity(0.08), lineWidth: 0.75)
                }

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
                        .foregroundStyle(AdaptivePalette.error)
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
            .frame(width: 430)
        }
    }
}
