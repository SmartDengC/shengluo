import AppKit
import SwiftUI

struct HistoryOptimizeSheet: View {
    @ObservedObject var session: HistoryOptimizeSession
    @ObservedObject var settings: Preferences
    @ObservedObject var playback: HistoryTranslationPlayback
    let client: () throws -> Bailian
    let onClose: () -> Void
    @State private var copied = false
    @State private var copiedTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .foregroundStyle(AdaptivePalette.rewrite)
                    .frame(width: 28, height: 28)
                    .background(AdaptivePalette.rewrite.opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("优化口述结果").font(.headline)
                    Text("对照原文和优化稿，需要时再写回这条历史。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            labeled("原文") {
                ScrollView {
                    Text(session.original)
                        .font(.callout)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 64, maxHeight: 92)
            }

            Picker("目标语言", selection: Binding(
                get: { session.target },
                set: { session.select($0) }
            )) {
                ForEach(HistoryOptimizeTarget.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("切换后会按新目标重新优化。")

            HStack(alignment: .firstTextBaseline) {
                Text("优化稿")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                let isPlaying = playback.entryID == session.id
                Button {
                    if let text = session.result?.text {
                        playback.toggleText(text, language: session.speechLanguage, id: session.id, client: client)
                    }
                } label: {
                    Label(isPlaying ? (playback.isPreparing ? "生成中" : "停止") : "播放优化稿",
                          systemImage: isPlaying
                            ? (playback.isPreparing ? "ellipsis" : "stop.fill")
                            : "speaker.wave.2")
                }
                .controlSize(.small)
                .disabled(!session.canApply)
                .help("用百炼语音朗读优化稿")
            }

            Group {
                if session.isLoading {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在优化…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
                } else if let error = session.error {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(AdaptivePalette.error)
                        Button("重试") { session.retry() }
                            .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
                } else if let result = session.result {
                    ScrollView {
                        Text(result.text)
                            .font(.callout)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 72, maxHeight: 110)
                } else {
                    Text(" ")
                        .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.primary.opacity(0.06), lineWidth: 0.75)
            }

            labeled("用词说明") {
                if session.isLoading {
                    Text("优化完成后会列出值得学习的改动。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else if let result = session.result {
                    if result.notes.isEmpty {
                        Text("原文已经通顺，没有需要调整的用词。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(result.notes.enumerated()), id: \.offset) { _, note in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        Text(note.from)
                                            .strikethrough()
                                        Image(systemName: "arrow.right")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        Text(note.to)
                                            .fontWeight(.medium)
                                    }
                                    .font(.callout)
                                    .textSelection(.enabled)
                                    if !note.reason.isEmpty {
                                        Text(note.reason)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .textSelection(.enabled)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if let playbackError = playback.error {
                Text(playbackError)
                    .font(.caption)
                    .foregroundStyle(AdaptivePalette.error)
            } else if let notice = session.notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(AdaptivePalette.ready)
            }

            HStack {
                Spacer()
                Button(copied ? "已复制" : "复制优化稿") {
                    if let text = session.result?.text, copyText(text) {
                        copied = true
                        session.notice = "已复制优化稿。"
                        copiedTask?.cancel()
                        copiedTask = Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            guard !Task.isCancelled else { return }
                            copied = false
                        }
                    }
                }
                .disabled(!session.canApply)
                Button("写回历史") {
                    playback.stop()
                    _ = session.writeBack(to: settings)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!session.canApply)
                Button("关闭") {
                    playback.stop()
                    session.cancel()
                    onClose()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 560, height: 520)
        .onAppear { session.start() }
        .onDisappear {
            copiedTask?.cancel()
            playback.stop()
            session.cancel()
        }
        .onChange(of: session.target) { _, _ in
            playback.stop()
            copied = false
        }
    }

    private func labeled<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            content()
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(.primary.opacity(0.06), lineWidth: 0.75)
                }
        }
    }
}
