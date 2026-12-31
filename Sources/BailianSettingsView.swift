import SwiftUI

struct BailianSettings: View {
    @ObservedObject var controller: VoiceController
    @ObservedObject var settings: Preferences
    var onKeyChanged: () -> Void = {}
    @State private var workspace = ""
    @State private var key = ""
    @State private var message = ""
    @State private var messageTone: StatusBadge.Tone = .neutral
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("百炼服务 · 华北 2（北京）")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AdaptivePalette.secondaryText)
                .padding(.horizontal, 4)

            SettingsCard(padding: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("业务空间 ID")
                        .font(.system(size: 13, weight: .medium))
                    // Keep workspace ID unprompted and the only unmasked promptless field for SettingsPasteTests.
                    TextField(text: $workspace) {
                        EmptyView()
                    }
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("业务空间 ID")
                    Text("填写百炼华北 2（北京）的业务空间 ID，或输入 dashscope.aliyuncs.com。")
                        .font(.caption)
                        .foregroundStyle(AdaptivePalette.secondaryText)
                }

                Divider()

                VStack(alignment: .leading, spacing: 5) {
                    Text("API Key")
                        .font(.system(size: 13, weight: .medium))
                    SecureField("API Key", text: $key, prompt: Text("留空以保留已保存的密钥"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }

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
                .padding(.top, 2)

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
            }

            Text("音频和待处理文本按功能需要发送到百炼。API Key 安全保存在系统钥匙串中。")
                .font(.caption)
                .foregroundStyle(AdaptivePalette.secondaryText)
                .padding(.horizontal, 4)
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
            setMessage("请输入有效的业务空间 ID 或 *.aliyuncs.com 域名。", tone: .error)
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
