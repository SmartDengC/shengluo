import SwiftUI

struct HistoryOptimizeSheet: View {
    @ObservedObject var session: HistoryOptimizeSession
    @ObservedObject var settings: IOSPreferences
    @ObservedObject var playback: HistoryTranslationPlayback
    let client: () throws -> Bailian
    let onCopy: (String) -> Void
    let onClose: () -> Void
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    labeled("原文") {
                        Text(session.original)
                            .font(.body)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Picker("目标语言", selection: Binding(
                        get: { session.target },
                        set: { session.select($0) }
                    )) {
                        ForEach(HistoryOptimizeTarget.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    HStack {
                        Text("优化稿")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        let isPlaying = playback.entryID == session.id
                        Button {
                            if let text = session.result?.text {
                                playback.toggleText(
                                    text, language: session.speechLanguage, id: session.id, client: client
                                )
                            }
                        } label: {
                            Label(isPlaying ? (playback.isPreparing ? "生成中" : "停止") : "播放优化稿",
                                  systemImage: isPlaying
                                    ? (playback.isPreparing ? "ellipsis" : "stop.fill")
                                    : "speaker.wave.2")
                        }
                        .font(.caption)
                        .disabled(!session.canApply)
                    }

                    Group {
                        if session.isLoading {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("正在优化…")
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
                        } else if let error = session.error {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(error)
                                    .foregroundStyle(.red)
                                Button("重试") { session.retry() }
                            }
                            .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
                        } else if let result = session.result {
                            Text(result.text)
                                .font(.body)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))

                    labeled("用词说明") {
                        if session.isLoading {
                            Text("优化完成后会列出值得学习的改动。")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else if let result = session.result {
                            if result.notes.isEmpty {
                                Text("原文已经通顺，没有需要调整的用词。")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            } else {
                                VStack(alignment: .leading, spacing: 10) {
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
                                            .font(.subheadline)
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
                            .font(.footnote)
                            .foregroundStyle(.red)
                    } else if let notice = session.notice {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(.green)
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("优化口述结果")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        playback.stop()
                        session.cancel()
                        onClose()
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 12) {
                    Button(copied ? "已复制" : "复制优化稿") {
                        if let text = session.result?.text {
                            onCopy(text)
                            copied = true
                            session.notice = "已复制优化稿。"
                            Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                copied = false
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(!session.canApply)
                    Button("写回历史") {
                        playback.stop()
                        _ = session.writeBack(to: settings)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!session.canApply)
                }
                .padding()
                .frame(maxWidth: .infinity)
                .background(.bar)
            }
        }
        .onAppear { session.start() }
        .onDisappear {
            playback.stop()
            session.cancel()
        }
        .onChange(of: session.target) { _, _ in
            playback.stop()
            copied = false
        }
    }

    private func labeled<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}
