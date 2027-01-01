import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct HistorySettings: View {
    @ObservedObject var controller: VoiceController
    @ObservedObject var settings: Preferences
    @ObservedObject var playback: HistoryTranslationPlayback
    @State private var copied: UUID?
    @State private var copiedTask: Task<Void, Never>?
    @State private var message = ""
    @State private var messageTone: StatusBadge.Tone = .neutral
    @State private var optimizeSession: HistoryOptimizeSession?
    @StateObject private var optimizePlayback = HistoryTranslationPlayback()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                TabHeader(
                    title: "历史记录",
                    subtitle: "回放录音、百炼朗读或优化过往口述结果。"
                )
                StatusBadge(text: "\(settings.history.count) 条", tone: .neutral)
            }

            SettingsCard(padding: 12) {
                HStack(spacing: 12) {
                    Toggle("保留本机历史", isOn: $settings.historyEnabled)
                        .toggleStyle(.switch)
                        .help("关闭后清理已完成的历史。待恢复的录音仍可在这里查看和删除。")
                    Spacer()
                    Picker("保留时长", selection: $settings.historyRetention) {
                        ForEach(HistoryRetention.allCases) { Text($0.title).tag($0) }
                    }
                    .frame(width: 196)
                    .disabled(!settings.historyEnabled)
                }
                Divider()
                Toggle("保留原始音频以便重试和导出", isOn: $settings.keepAudio)
                    .font(.callout)
                    .toggleStyle(.switch)
                    .disabled(!settings.historyEnabled)
                    .help("此选项适用于已完成的录音。待恢复的录音和重试所需的选区会保留至完成或手动删除。")
            }

            if settings.history.isEmpty {
                ContentUnavailableView(
                    "暂无历史记录",
                    systemImage: "clock",
                    description: Text(settings.historyEnabled ? "完成一次语音听写或翻译后会显示在这里。" : "已关闭本机历史记录。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AdaptivePalette.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(AdaptivePalette.cardBorder.opacity(0.075), lineWidth: 0.75)
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(settings.history) { entry in
                            historyCard(entry)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            if let error = playback.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(StatusBadge.Tone.error.color)
            } else if !message.isEmpty {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(messageTone == .neutral ? Color.secondary : messageTone.color)
            }
        }
        .padding(.horizontal, 26)
        .padding(.top, 26)
        .padding(.bottom, 22)
        .onAppear { settings.pruneHistory() }
        .onDisappear {
            copiedTask?.cancel()
            playback.stop()
            optimizePlayback.stop()
            optimizeSession?.cancel()
        }
        .onChange(of: settings.history.contains { $0.id == playback.entryID }) { _, exists in
            if !exists, playback.entryID != nil { playback.stop() }
        }
        .sheet(item: $optimizeSession) { session in
            HistoryOptimizeSheet(
                session: session,
                settings: settings,
                playback: optimizePlayback,
                client: { try controller.client() },
                onClose: {
                    optimizePlayback.stop()
                    session.cancel()
                    optimizeSession = nil
                }
            )
        }
    }

    private func historyCard(_ entry: HistoryEntry) -> some View {
        let isPlaying = playback.entryID == entry.id
        let audioURL = settings.audio.location(for: entry)
        let playHelp = audioURL != nil ? "播放原始录音" : "用百炼语音朗读内容"
        let hasText = !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return SettingsCard(padding: 13) {
            HStack(spacing: 8) {
                HStack(spacing: 4.5) {
                    Image(systemName: entry.action.symbolName)
                        .font(.caption2.weight(.semibold))
                    Text(entry.action.title)
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(entry.action.tintColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(entry.action.tintColor.opacity(0.13), in: Capsule())

                Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(AdaptivePalette.secondaryText)

                Spacer()

                HStack(spacing: 10) {
                    Button {
                        playback.toggle(entry, fallback: settings.language, audioURL: audioURL) {
                            try controller.client()
                        }
                    } label: {
                        let activeTitle = playback.isPreparing ? "生成中" : "停止"
                        let activeIcon = playback.isPreparing ? "ellipsis" : "stop.fill"
                        Label(isPlaying ? activeTitle : "播放",
                              systemImage: isPlaying ? activeIcon : "speaker.wave.2")
                    }
                    .help(isPlaying ? "停止播放" : playHelp)
                    .disabled(controller.activeAction != nil || (audioURL == nil && !hasText))

                    Button {
                        playback.stop()
                        optimizePlayback.stop()
                        optimizeSession?.cancel()
                        let session = HistoryOptimizeSession(
                            entry: entry,
                            originalLanguage: HistoryTranslationPlayback.language(
                                for: entry, fallback: settings.language
                            ),
                            style: settings.textStyle(for: nil),
                            terms: settings.dictionary.all
                        ) {
                            try controller.client()
                        }
                        session.start()
                        optimizeSession = session
                    } label: {
                        Label("优化", systemImage: "sparkles")
                    }
                    .help("优化口述结果并给出用词说明")
                    .disabled(controller.activeAction != nil || !hasText)

                    if let url = audioURL {
                        Button {
                            controller.retryHistory(entry)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .help(entry.originalTranscript == nil ? "重试识别" : "重试处理")
                        .accessibilityLabel(entry.originalTranscript == nil ? "重试识别" : "重试处理")
                        .disabled(controller.activeAction != nil)

                        Button {
                            export(url, entry: entry)
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .help("导出音频…")
                        .accessibilityLabel("导出音频")
                    }

                    Button {
                        if copyText(entry.displayText) {
                            copied = entry.id
                            copiedTask?.cancel()
                            copiedTask = Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                guard !Task.isCancelled else { return }
                                if copied == entry.id { copied = nil }
                            }
                        }
                    } label: {
                        Image(systemName: copied == entry.id ? "checkmark" : "doc.on.doc")
                            .foregroundStyle(copied == entry.id ? AdaptivePalette.ready : Color.secondary)
                    }
                    .disabled(!hasText)
                    .help(copied == entry.id ? "已复制" : "复制")
                    .accessibilityLabel("复制")

                    Button(role: .destructive) {
                        settings.deleteHistory(entry.id)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .help("删除")
                    .accessibilityLabel("删除")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }

            Text(entry.displayText)
                .font(.system(size: 13))
                .lineSpacing(3.5)
                .textSelection(.enabled)
                .lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let original = entry.originalTranscript, original != entry.text {
                DisclosureGroup("原始转写") {
                    Text(original)
                        .textSelection(.enabled)
                }
                .font(.caption)
            }

            HStack {
                Text("效果评分")
                    .font(.caption)
                    .foregroundStyle(AdaptivePalette.secondaryText)
                StarRatingControl(rating: entry.rating) { value in
                    settings.rateHistory(entry.id, rating: value)
                }
                Spacer()
                if audioURL != nil {
                    Label("含原始录音", systemImage: "waveform")
                        .font(.caption2)
                        .foregroundStyle(AdaptivePalette.secondaryText)
                }
            }
        }
    }

    private func export(_ audio: URL, entry: HistoryEntry) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        panel.nameFieldStringValue = "声落-\(entry.id.uuidString.prefix(8)).wav"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    let fm = FileManager.default
                    let temp = destination.deletingLastPathComponent()
                        .appendingPathComponent(".shengluo-export-\(UUID().uuidString).wav")
                    defer { try? fm.removeItem(at: temp) }
                    try fm.copyItem(at: audio, to: temp)
                    if fm.fileExists(atPath: destination.path) {
                        _ = try fm.replaceItemAt(destination, withItemAt: temp)
                    } else {
                        try fm.moveItem(at: temp, to: destination)
                    }
                }.value
                message = "已导出音频。"
                messageTone = .ready
            } catch {
                message = "导出失败。\(error.localizedDescription)"
                messageTone = .error
            }
        }
    }
}
