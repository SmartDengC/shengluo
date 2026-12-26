import SwiftUI
import UIKit

struct VoiceHomeView: View {
    @ObservedObject var controller: IOSVoiceController
    @ObservedObject private var settings: IOSPreferences
    @Environment(\.openURL) private var openURL

    init(controller: IOSVoiceController) {
        self.controller = controller
        self.settings = controller.settings
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    keyboardSessionCard

                    if controller.launchedFromKeyboard {
                        keyboardBanner
                    }

                    Picker("模式", selection: $controller.selectedAction) {
                        ForEach(VoiceAction.allCases) { action in
                            Text(action.title).tag(action)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(controller.isRecording || controller.isBusy)

                    if controller.selectedAction == .translate {
                        languageBar
                    }

                    if controller.selectedAction == .rewrite {
                        rewriteCard
                    }

                    recordingStage

                    statusContent
                }
                .padding()
            }
            .navigationTitle("声落")
            .background(Color(.systemGroupedBackground))
        }
    }

    private var keyboardSessionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("键盘听写", systemImage: "keyboard")
                    .font(.headline)
                Spacer()
                if let expires = controller.keyboardSessionExpiresAt {
                    Text(expires, style: .timer)
                        .font(.subheadline.monospacedDigit())
                }
            }

            if controller.keyboardSessionExpiresAt != nil {
                Text("会话已开启。切到备忘录或微信，在声落键盘里开始、停止和回填。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("关闭会话") { controller.endKeyboardSession() }
                    .buttonStyle(.bordered)
            } else {
                Text("开启后，声落会在后台使用麦克风 5 分钟。待命时的音频会丢弃，只转写你通过键盘开始和停止的片段。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button(controller.isStartingKeyboardSession ? "正在开启…" : "开启 5 分钟会话") {
                    Task { await controller.startKeyboardSession() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(controller.isStartingKeyboardSession || controller.isRecording || controller.isBusy)
            }
            if let message = controller.keyboardSessionError {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var keyboardBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "keyboard.badge.ellipsis")
                .foregroundStyle(.blue)
            Text("来自语音键盘：完成后返回原应用即可自动填入。")
                .font(.footnote)
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(12)
        .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }

    private var languageBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(settings.targetLanguages) { lang in
                    Button {
                        settings.selectTarget(lang)
                    } label: {
                        Text(settings.textStyle().target(lang))
                            .font(.subheadline.weight(lang == settings.language ? .semibold : .regular))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(
                                lang == settings.language ? Color.accentColor : Color(.secondarySystemGroupedBackground),
                                in: Capsule()
                            )
                            .foregroundStyle(lang == settings.language ? .white : .primary)
                    }
                }
            }
        }
    }

    private var rewriteCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("待改写原文")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button("粘贴") {
                    if let clip = UIPasteboard.general.string {
                        controller.rewriteInput = clip
                    }
                }
                .font(.footnote)
                Button("清空") {
                    controller.rewriteInput = ""
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            TextEditor(text: $controller.rewriteInput)
                .frame(minHeight: 100)
                .padding(6)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
            Toggle("只读模式（总结/解释，不改写）", isOn: $controller.rewriteReadOnly)
                .font(.footnote)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var recordingStage: some View {
        VStack(spacing: 16) {
            Button {
                Task { await controller.toggleRecording() }
            } label: {
                ZStack {
                    Circle()
                        .fill(controller.isRecording ? Color.red.opacity(0.16) : Color.accentColor.opacity(0.12))
                        .frame(width: 120 + CGFloat(controller.audioLevel) * 44,
                               height: 120 + CGFloat(controller.audioLevel) * 44)
                        .animation(.easeOut(duration: 0.08), value: controller.audioLevel)

                    Circle()
                        .fill(controller.isRecording ? Color.red : Color.accentColor)
                        .frame(width: 88, height: 88)
                        .shadow(color: .black.opacity(0.15), radius: 8, y: 4)

                    if controller.isBusy {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(1.3)
                    } else {
                        Image(systemName: controller.isRecording ? "stop.fill" : "mic.fill")
                            .font(.system(size: 32, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 170, height: 170)
            }
            .disabled(controller.isBusy || controller.isStartingKeyboardSession || controller.keyboardSessionExpiresAt != nil)

            Text(stageCaption)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if controller.isRecording || controller.isBusy {
                Button("取消", role: .cancel) {
                    controller.cancelRecording()
                }
                .font(.footnote)
            }
        }
        .padding(.vertical, 12)
    }

    private var stageCaption: String {
        switch controller.phase {
        case .idle:
            "点击开始\(controller.selectedAction.title)"
        case .recording(let action, _):
            "正在录音（\(action.title)），再次点击完成"
        case .transcribing:
            "正在转写语音…"
        case .processing:
            "正在处理文本…"
        case .result:
            "点击继续录制"
        case .error:
            "点击重新录制"
        }
    }

    @ViewBuilder
    private var statusContent: some View {
        switch controller.phase {
        case .result(let item):
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(item.detail)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        controller.dismissResult()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                }

                Text(item.text)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let url = item.searchURL {
                    Button {
                        openURL(url)
                    } label: {
                        Label("在浏览器中搜索", systemImage: "safari")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }

                HStack(spacing: 10) {
                    Button {
                        controller.copyToClipboard(item.text)
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        controller.stageForKeyboard(item.text, action: item.action)
                    } label: {
                        Label(item.savedForKeyboard ? "已存至键盘" : "发到键盘", systemImage: "keyboard")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))

        case .error(let err):
            VStack(alignment: .leading, spacing: 10) {
                Label(err.message, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.red)
                if let raw = err.rawTranscript {
                    Text("原始转写：\(raw)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                HStack {
                    if let raw = err.rawTranscript {
                        Button("复制原文") {
                            controller.copyToClipboard(raw)
                        }
                        .buttonStyle(.bordered)
                    }
                    if err.canRetry {
                        Button("重试") {
                            controller.retryLast()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))

        default:
            EmptyView()
        }
    }
}
