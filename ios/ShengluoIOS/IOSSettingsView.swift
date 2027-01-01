import SwiftUI
import UIKit

struct IOSSettingsView: View {
    @ObservedObject var controller: IOSVoiceController
    @ObservedObject private var settings: IOSPreferences
    @State private var apiKey = ""
    @State private var keyStatus: String?

    init(controller: IOSVoiceController) {
        self.controller = controller
        self.settings = controller.settings
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("百炼服务凭证（北京地域）") {
                    TextField("业务空间 ID 或 dashscope.aliyuncs.com", text: $settings.workspace)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("API Key", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    HStack {
                        Button("保存 API Key") {
                            saveAPIKey()
                        }
                        Spacer()
                        Button {
                            Task { await controller.checkConnection() }
                        } label: {
                            if controller.isCheckingConnection {
                                ProgressView()
                            } else {
                                Text("测试文本服务")
                            }
                        }
                        .disabled(controller.isCheckingConnection)
                    }
                    if let keyStatus {
                        Text(keyStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let status = controller.connectionStatus {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(status.contains("正常") ? .green : .red)
                    }
                }

                Section {
                    Toggle("键盘内直接听写（试用）", isOn: $settings.directKeyboardCaptureEnabled)

                    if !settings.directKeyboardCaptureEnabled {
                        Picker("后台语音保活时长", selection: $settings.voiceKeepAliveDuration) {
                            ForEach(VoiceKeepAliveDuration.allCases) { item in
                                Text(item.title).tag(item)
                            }
                        }
                    }

                    if controller.isKeepAliveArmed {
                        Button("立即关闭当前后台保活", role: .destructive) {
                            controller.shutdownKeyboardSession()
                        }
                    }
                } header: {
                    Text("键盘听写")
                } footer: {
                    Text(settings.directKeyboardCaptureEnabled
                         ? "在当前 App 内开始和停止听写，单次最长 60 秒。切换输入法或收起键盘时会关闭麦克风。"
                         : "开启保活后，可以在声落键盘连续听写。切换输入法或收起声落键盘时会关闭后台麦克风。")
                }

                Section("识别与偏好") {
                    Toggle("在语音首页显示智能整理入口", isOn: $settings.smartDictation)
                    Toggle("触感反馈", isOn: $settings.hapticsEnabled)
                    Toggle("结果自动发送至语音键盘", isOn: $settings.autoInsertFromKeyboard)
                    Picker("录音识别语种", selection: $settings.sourceLanguage) {
                        Text("自动检测").tag(TranslationLanguage?.none)
                        ForEach(TranslationLanguage.allCases) { lang in
                            Text(lang.title).tag(Optional(lang))
                        }
                    }
                    Picker("默认翻译目标", selection: Binding(
                        get: { settings.language },
                        set: { settings.selectTarget($0) }
                    )) {
                        ForEach(settings.targetLanguages) { lang in
                            Text(lang.title).tag(lang)
                        }
                    }
                    Picker("保留历史时长", selection: $settings.historyRetention) {
                        ForEach(HistoryRetention.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    Toggle("保存历史记录", isOn: $settings.historyEnabled)
                    Text("待恢复的录音会保留至完成或在历史中手动删除。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("个人风格说明") {
                    TextField("例如：口语化但保留专业术语", text: $settings.styleDescription, axis: .vertical)
                        .lineLimit(2...4)
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. 打开系统「设置」→「通用」→「键盘」→「键盘」→「添加新键盘…」")
                        Text("2. 选择「声落」")
                        Text("3. 点击「声落」并开启「允许完全访问」")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    Button("打开系统设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                } header: {
                    Text("启用 iPhone 语音键盘")
                }
            }
            .navigationTitle("设置")
            .onAppear {
                if apiKey.isEmpty, let existing = try? IOSCredential.read() {
                    apiKey = existing
                }
            }
        }
    }

    private func saveAPIKey() {
        do {
            if apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try IOSCredential.delete()
                keyStatus = "已清除 API Key。"
            } else {
                try IOSCredential.save(apiKey)
                keyStatus = "API Key 已安全保存至系统钥匙串。"
            }
        } catch {
            keyStatus = error.localizedDescription
        }
    }
}
