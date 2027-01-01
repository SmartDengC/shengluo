import SwiftUI

struct HistoryView: View {
    @ObservedObject var controller: IOSVoiceController
    let showVoice: () -> Void
    @ObservedObject private var settings: IOSPreferences
    @StateObject private var playback = HistoryTranslationPlayback()
    @StateObject private var optimizePlayback = HistoryTranslationPlayback()
    @State private var query = ""
    @State private var optimizeSession: HistoryOptimizeSession?
    @Environment(\.scenePhase) private var scenePhase

    init(controller: IOSVoiceController, showVoice: @escaping () -> Void) {
        self.controller = controller
        self.showVoice = showVoice
        self.settings = controller.settings
    }

    private var filtered: [HistoryEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return settings.history }
        return settings.history.filter { $0.text.localizedCaseInsensitiveContains(trimmed) }
    }

    private var isBusy: Bool {
        controller.isRecording || controller.isBusy || controller.isStartingKeyboardSession
    }

    var body: some View {
        NavigationStack {
            List {
                if filtered.isEmpty {
                    ContentUnavailableView(
                        "暂无历史记录",
                        systemImage: "clock",
                        description: Text("完成听写、翻译或改写后，结果会保存在本机。")
                    )
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(filtered) { entry in
                        historyRow(entry)
                    }
                }
            }
            .navigationTitle("历史")
            .searchable(text: $query, prompt: "搜索历史内容")
            .toolbar {
                if !settings.history.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("清空", role: .destructive) {
                            settings.clearHistory()
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let error = playback.error {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal)
                        .padding(.bottom, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .onAppear { settings.pruneHistory() }
        .onDisappear {
            playback.stop()
            optimizePlayback.stop()
            optimizeSession?.cancel()
        }
        .onChange(of: scenePhase) {
            if scenePhase == .background {
                playback.stop()
                optimizePlayback.stop()
            }
        }
        .onChange(of: isBusy) { _, busy in
            if busy {
                playback.stop()
                optimizePlayback.stop()
                optimizeSession?.cancel()
                optimizeSession = nil
            }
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
                onCopy: { controller.copyToClipboard($0) },
                onClose: {
                    optimizePlayback.stop()
                    session.cancel()
                    optimizeSession = nil
                }
            )
        }
    }

    private func historyRow(_ entry: HistoryEntry) -> some View {
        let isPlaying = playback.entryID == entry.id
        let audioURL = settings.audio.location(for: entry)
        let hasText = !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(entry.action.title)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                    .foregroundStyle(Color.accentColor)
                Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    controller.stopTranslationPlayback()
                    optimizePlayback.stop()
                    playback.toggle(entry, fallback: settings.language, audioURL: audioURL) {
                        try controller.client()
                    }
                } label: {
                    Image(systemName: isPlaying
                          ? (playback.isPreparing ? "ellipsis" : "stop.fill")
                          : "speaker.wave.2")
                        .font(.caption)
                }
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .buttonStyle(.borderless)
                .disabled(isBusy || (audioURL == nil && !hasText))
                .accessibilityLabel(isPlaying ? (playback.isPreparing ? "生成中" : "停止") : "播放")

                Button {
                    controller.stopTranslationPlayback()
                    playback.stop()
                    optimizePlayback.stop()
                    optimizeSession?.cancel()
                    let session = HistoryOptimizeSession(
                        entry: entry,
                        originalLanguage: HistoryTranslationPlayback.language(
                            for: entry, fallback: settings.language
                        ),
                        style: settings.textStyle(),
                        terms: settings.dictionary.all
                    ) {
                        try controller.client()
                    }
                    session.start()
                    optimizeSession = session
                } label: {
                    Image(systemName: "sparkles")
                        .font(.caption)
                }
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .buttonStyle(.borderless)
                .disabled(isBusy || !hasText)
                .accessibilityLabel("优化")

                if entry.needsRecovery, audioURL != nil {
                    Button {
                        controller.retryHistory(entry)
                        showVoice()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .disabled(isBusy)
                    .accessibilityLabel(entry.originalTranscript == nil ? "重试识别" : "重试处理")
                }

                Button {
                    controller.copyToClipboard(entry.text)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption)
                }
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .buttonStyle(.borderless)
                .disabled(!hasText)
                .accessibilityLabel("复制")
            }
            if entry.action == .ask, hasText {
                VoiceAnswerView(entry.text)
            } else {
                Text(entry.displayText)
                    .font(.body)
                    .textSelection(.enabled)
            }
            if let original = entry.originalTranscript, original != entry.text {
                DisclosureGroup("原始转写") {
                    Text(original)
                        .textSelection(.enabled)
                }
                .font(.caption)
            }

        }
        .padding(.vertical, 4)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                settings.deleteHistory(entry.id)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }
}
