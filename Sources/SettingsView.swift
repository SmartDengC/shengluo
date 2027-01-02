import AppKit
import AVFoundation
import SwiftUI

struct SettingsView: View {
    @ObservedObject var controller: VoiceController
    @ObservedObject var settings: Preferences
    @State private var selectedTab: SettingsTab = .general
    @State private var hasSavedKey = false

    private enum SettingsTab: String, CaseIterable, Identifiable {
        case general, language, tone, shortcuts, dictionary, history

        var id: Self { self }

        var title: String {
            switch self {
            case .general: "通用"
            case .language: "语言"
            case .tone: "应用语气"
            case .shortcuts: "快捷键"
            case .dictionary: "词典"
            case .history: "历史"
            }
        }

        var icon: String {
            switch self {
            case .general: "gearshape.fill"
            case .language: "globe"
            case .tone: "text.bubble.fill"
            case .shortcuts: "command"
            case .dictionary: "book.closed.fill"
            case .history: "clock.fill"
            }
        }

        var tint: Color {
            switch self {
            case .general: Color(red: 0.44, green: 0.48, blue: 0.56)
            case .language: AdaptivePalette.translate
            case .tone: AdaptivePalette.dictate
            case .shortcuts: AdaptivePalette.ask
            case .dictionary: AdaptivePalette.rewrite
            case .history: AdaptivePalette.readyTint
            }
        }

        static let primary: [Self] = [.general, .language, .tone, .shortcuts]
        static let data: [Self] = [.dictionary, .history]
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.4"
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle()
                .fill(AdaptivePalette.cardBorder.opacity(0.08))
                .frame(width: 1)
            detailPane
        }
        .frame(width: 780, height: 580)
        .onAppear { refreshKeyStatus() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 18) {
            // App identity header (leaves clean breathing room beneath the transparent titlebar lights).
            HStack(spacing: 10) {
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 34, height: 34)
                } else {
                    Image(systemName: "waveform")
                        .font(.title2)
                        .frame(width: 34, height: 34)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("声落")
                        .font(.system(size: 14, weight: .semibold))
                    Text("v\(appVersion)")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(AdaptivePalette.secondaryText)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 38)

            VStack(alignment: .leading, spacing: 16) {
                sidebarGroup("设置", tabs: SettingsTab.primary)
                sidebarGroup("内容与数据", tabs: SettingsTab.data)
            }
            .padding(.horizontal, 10)

            Spacer()

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(allReady ? AdaptivePalette.ready : AdaptivePalette.attention)
                        .frame(width: 6.5, height: 6.5)
                    Text(allReady ? "所有服务就绪" : "尚有待配置项")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(AdaptivePalette.secondaryText)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .frame(width: 196)
        .frame(maxHeight: .infinity)
        .background(AdaptivePalette.sidebarBackground)
    }

    private func sidebarGroup(_ title: String, tabs: [SettingsTab]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(AdaptivePalette.secondaryText.opacity(0.85))
                .padding(.horizontal, 8)
                .padding(.bottom, 2)
            ForEach(tabs) { tab in
                let isSelected = selectedTab == tab
                Button {
                    selectedTab = tab
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(isSelected ? .white : tab.tint)
                            .frame(width: 22, height: 22)
                            .background(
                                isSelected ? tab.tint : tab.tint.opacity(0.14),
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                        Text(tab.title)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(Color.primary)
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(
                        isSelected ? AdaptivePalette.sidebarSelection : Color.clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var detailPane: some View {
        Group {
            switch selectedTab {
            case .general:
                GeneralSettingsView(
                    controller: controller,
                    settings: settings,
                    hasSavedKey: hasSavedKey,
                    onKeyChanged: refreshKeyStatus
                )
            case .language:
                LanguageSettings(settings: settings)
            case .tone:
                ToneSettings(settings: settings)
            case .shortcuts:
                ShortcutSettings(controller: controller, settings: settings)
            case .dictionary:
                DictionarySettings(settings: settings)
            case .history:
                HistorySettings(controller: controller, settings: settings, playback: controller.historyPlayback)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AdaptivePalette.detailBackground)
    }

    private var allReady: Bool {
        controller.microphone == .authorized && controller.accessibility && !settings.workspace.isEmpty && hasSavedKey
    }

    private func refreshKeyStatus() {
        hasSavedKey = (try? Credential.read()) != nil
    }
}

private struct GeneralSettingsView: View {
    @ObservedObject var controller: VoiceController
    @ObservedObject var settings: Preferences
    let hasSavedKey: Bool
    let onKeyChanged: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                TabHeader(
                    title: "通用",
                    subtitle: "管理权限、百炼模型凭证和日常听写偏好。"
                )

                // Quick readiness overview strip.
                HStack(spacing: 10) {
                    ReadinessPill(
                        title: "麦克风",
                        ready: controller.microphone == .authorized,
                        icon: "mic.fill"
                    )
                    ReadinessPill(
                        title: "辅助功能",
                        ready: controller.accessibility,
                        icon: "accessibility"
                    )
                    ReadinessPill(
                        title: "百炼服务",
                        ready: !settings.workspace.isEmpty && hasSavedKey,
                        icon: "cloud.fill"
                    )
                }

                // System permissions.
                VStack(alignment: .leading, spacing: 8) {
                    Text("系统权限")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AdaptivePalette.secondaryText)
                        .padding(.horizontal, 4)

                    SettingsCard(padding: 0) {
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
                        Divider().padding(.leading, 50)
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
                }

                BailianSettings(controller: controller, settings: settings, onKeyChanged: onKeyChanged)

                // Dictation preferences.
                VStack(alignment: .leading, spacing: 8) {
                    Text("语音输入")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AdaptivePalette.secondaryText)
                        .padding(.horizontal, 4)

                    SettingsCard(padding: 14) {
                        Toggle(isOn: $settings.smartDictation) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("智能听写").font(.system(size: 13, weight: .medium))
                                Text("自动补标点、去除口头禅并整理口述纠正。")
                                    .font(.caption)
                                    .foregroundStyle(AdaptivePalette.secondaryText)
                            }
                        }
                        .toggleStyle(.switch)

                        Divider()

                        Toggle(isOn: $settings.soundEnabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("提示音").font(.system(size: 13, weight: .medium))
                                Text("开始和结束录音时播放简短提示音。")
                                    .font(.caption)
                                    .foregroundStyle(AdaptivePalette.secondaryText)
                            }
                        }
                        .toggleStyle(.switch)

                        Divider()

                        Stepper(value: $settings.silenceTimeoutSeconds, in: 0...Int(Recording.maxDuration), step: 1) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("静默自动结束 · \(settings.silenceTimeoutSeconds) 秒")
                                    .font(.system(size: 13, weight: .medium))
                                Text("麦克风持续安静时结束录音。0 秒关闭。")
                                    .font(.caption)
                                    .foregroundStyle(AdaptivePalette.secondaryText)
                            }
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 6) {
                            Text("个人风格")
                                .font(.system(size: 13, weight: .medium))
                            TextField("个人风格", text: $settings.styleDescription, prompt: Text("例如保留口语语气，少用感叹号"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                            Text("用于指导润色与改写时的表达偏好，留空则使用默认风格。")
                                .font(.caption)
                                .foregroundStyle(AdaptivePalette.secondaryText)
                        }
                    }
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, 26)
            .padding(.bottom, 24)
        }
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
        let tint = granted ? AdaptivePalette.ready : AdaptivePalette.attention
        return HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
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
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct ReadinessPill: View {
    let title: String
    let ready: Bool
    let icon: String

    var body: some View {
        let tint = ready ? AdaptivePalette.ready : AdaptivePalette.attention
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)
                .background(tint.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                Text(ready ? "已就绪" : "待配置")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(tint)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AdaptivePalette.cardBackground)
                .shadow(color: .black.opacity(0.035), radius: 2, y: 1)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(tint.opacity(ready ? 0.16 : 0.30), lineWidth: 0.75)
        }
    }
}
