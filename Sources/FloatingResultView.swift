import AppKit
import SwiftUI

struct ResultView: View {
    @ObservedObject var controller: VoiceController
    let state: VoiceController.Presentation
    let selectLanguage: (TranslationLanguage) -> Void
    let finish: () -> Void
    let close: () -> Void
    let retry: () -> Void
    let replace: () -> Void
    let settings: () -> Void
    @State private var copied = false
    @State private var copiedTask: Task<Void, Never>?

    private var panelState: VoiceController.Presentation {
        if case .busy = controller.presentation.automaticPanelState {
            return controller.presentation.automaticPanelState
        }
        return state
    }

    var body: some View {
        Group {
            switch panelState {
            case .idle, .menuResult:
                EmptyView()
            case .busy(let title, _, let started):
                OperatingCapsuleStack(
                    action: controller.activeAction,
                    level: controller.audioLevel,
                    startedAt: started,
                    silenceCountdown: controller.silenceCountdown,
                    statusTitle: title,
                    language: controller.translateBannerLanguage,
                    languages: controller.settings.targetLanguages,
                    languageTitle: { controller.displayTitle(for: $0) },
                    selectLanguage: selectLanguage,
                    finish: finish,
                    cancel: close
                )
            case .result(let result):
                if let text = result.text {
                    richResultCard(result, text: text)
                } else {
                    compactToastCard(result)
                }
            }
        }
        .padding(FloatingPalette.shadowPadding)
        .onDisappear { copiedTask?.cancel() }
    }

    private func richResultCard(_ result: VoiceController.Result, text: String) -> some View {
        let accent = resultAccent(for: result)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(accent.opacity(0.18))
                        .frame(width: 28, height: 28)
                    Image(systemName: resultIcon(for: result))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(accent)
                }
                .accessibilityHidden(true)

                Text(result.title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.96))

                Spacer()

                if !result.detail.isEmpty {
                    Text(result.detail)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.48))
                        .lineLimit(1)
                }

                FloatingCloseButton(action: close)
            }

            ViewThatFits(in: .vertical) {
                Text(text)
                    .font(.system(size: 14.5))
                    .lineSpacing(5.5)
                    .foregroundStyle(Color.white.opacity(0.93))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, minHeight: 72, alignment: .topLeading)
                ScrollView {
                    Text(text)
                        .font(.system(size: 14.5))
                        .lineSpacing(5.5)
                        .foregroundStyle(Color.white.opacity(0.93))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            .frame(maxHeight: 380, alignment: .topLeading)
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.055))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.085), lineWidth: 0.75)
            }

            HStack(spacing: 10) {
                Button {
                    if copyText(text) {
                        copied = true
                        copiedTask?.cancel()
                        copiedTask = Task {
                            try? await Task.sleep(for: .seconds(1.8))
                            guard !Task.isCancelled else { return }
                            copied = false
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 12, weight: .semibold))
                        Text(copied ? "已复制" : "复制")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(copied ? Color(red: 0.38, green: 0.92, blue: 0.74) : Color.white.opacity(0.90))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(
                        Capsule()
                            .fill(copied ? Color(red: 0.20, green: 0.74, blue: 0.56).opacity(0.22) : Color.white.opacity(0.10))
                    )
                    .overlay {
                        Capsule()
                            .strokeBorder(
                                copied ? Color(red: 0.38, green: 0.92, blue: 0.74).opacity(0.45) : Color.white.opacity(0.13),
                                lineWidth: 0.8
                            )
                    }
                }
                .buttonStyle(PressScaleButtonStyle())

                Spacer()

                if let title = result.retryTitle {
                    pillActionButton(title, prominent: false, action: retry)
                }
                if let url = result.searchURL {
                    pillActionButton("在浏览器中搜索", icon: "safari", prominent: true) {
                        NSWorkspace.shared.open(url)
                    }
                }
                if result.canReplace {
                    pillActionButton("替换选区", icon: "arrow.triangle.2.circlepath", prominent: true, action: replace)
                }
                if result.needsSetup {
                    pillActionButton("打开设置", icon: "gearshape", prominent: true, action: settings)
                }
            }
        }
        .padding(18)
        .frame(width: 520)
        .fixedSize(horizontal: true, vertical: true)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [FloatingPalette.surfaceTop.opacity(0.97), FloatingPalette.surfaceBottom.opacity(0.98)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.06), Color.clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.20), Color.white.opacity(0.09)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.9
                )
        }
        .shadow(color: .black.opacity(0.44), radius: 14, y: 6)
    }

    private func compactToastCard(_ result: VoiceController.Result) -> some View {
        let tint: Color = result.needsSetup ? .orange : FloatingPalette.accent(for: .dictate)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: result.needsSetup ? "exclamationmark.circle.fill" : "waveform")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(result.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.96))
                    if !result.detail.isEmpty {
                        Text(result.detail)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.white.opacity(0.58))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                FloatingCloseButton(action: close)
            }
            if result.retryTitle != nil || result.needsSetup {
                HStack(spacing: 8) {
                    Spacer()
                    if let title = result.retryTitle {
                        pillActionButton(title, prominent: false, action: retry)
                    }
                    if result.needsSetup {
                        pillActionButton("打开设置", icon: "gearshape", prominent: true, action: settings)
                    }
                }
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
        .frame(width: 356)
        .fixedSize(horizontal: true, vertical: true)
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [FloatingPalette.surfaceTop.opacity(0.97), FloatingPalette.surfaceBottom.opacity(0.98)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        )
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.9)
        }
        .shadow(color: .black.opacity(0.40), radius: 12, y: 5)
    }

    private func pillActionButton(
        _ title: String,
        icon: String? = nil,
        prominent: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(prominent ? Color.black.opacity(0.90) : Color.white.opacity(0.90))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                Capsule()
                    .fill(prominent ? Color.white : Color.white.opacity(0.11))
            )
            .overlay {
                if !prominent {
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
                }
            }
        }
        .buttonStyle(PressScaleButtonStyle())
    }

    private func resultIcon(for result: VoiceController.Result) -> String {
        if result.searchURL != nil { return "magnifyingglass" }
        if result.canReplace { return "wand.and.stars" }
        if result.title.contains("回答") { return "sparkles" }
        return "waveform"
    }

    private func resultAccent(for result: VoiceController.Result) -> Color {
        if result.canReplace { return FloatingPalette.accent(for: .rewrite) }
        if result.title.contains("回答") || result.searchURL != nil { return FloatingPalette.accent(for: .ask) }
        return FloatingPalette.accent(for: .dictate)
    }
}

private struct FloatingCloseButton: View {
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color.white.opacity(isHovering ? 0.94 : 0.66))
                .frame(width: 24, height: 24)
                .background(Color.white.opacity(isHovering ? 0.20 : 0.10), in: Circle())
        }
        .buttonStyle(PressScaleButtonStyle(pressedScale: 0.90))
        .onHover { isHovering = $0 }
        .accessibilityLabel("关闭")
    }
}
