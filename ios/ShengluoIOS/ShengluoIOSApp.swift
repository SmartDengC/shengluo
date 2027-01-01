import SwiftUI

@main
struct ShengluoIOSApp: App {
    @StateObject private var controller = IOSVoiceController()

    var body: some Scene {
        WindowGroup {
            ContentView(controller: controller)
        }
    }
}

struct ContentView: View {
    @ObservedObject var controller: IOSVoiceController
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab = 0
    @State private var keyboardRecordingRequest: UUID?

    var body: some View {
        ZStack {
            TabView(selection: $selectedTab) {
                VoiceHomeView(controller: controller)
                    .tabItem {
                        Label("语音", systemImage: "waveform")
                    }
                    .tag(0)

                HistoryView(controller: controller, showVoice: { selectedTab = 0 })
                    .tabItem {
                        Label("历史", systemImage: "clock")
                    }
                    .tag(1)

                DictionaryView(settings: controller.settings)
                    .tabItem {
                        Label("词典", systemImage: "character.book.closed")
                    }
                    .tag(2)

                IOSSettingsView(controller: controller)
                    .tabItem {
                        Label("设置", systemImage: "gearshape")
                    }
                    .tag(3)
            }

            if controller.isPresentingKeyboardBounce {
                KeyboardBounceOverlay(controller: controller)
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        .onChange(of: controller.launchedFromKeyboard) { _, fromKeyboard in
            if fromKeyboard { selectedTab = 0 }
        }
        .onOpenURL { url in
            if KeyboardHandoff.isOpenAppURL(url) {
                selectedTab = 0
                controller.dismissKeyboardBounce()
                return
            }
            if let id = KeyboardHandoff.keyboardRecordingID(from: url) {
                selectedTab = 0
                controller.prepareKeyboardHandoff()
                keyboardRecordingRequest = id
                startRequestedKeyboardSession()
            } else {
                controller.dismissKeyboardBounce()
                controller.handleLaunchURL(url)
            }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .background {
                controller.stopTranslationPlayback()
                controller.handleAppDidEnterBackground()
            } else {
                if scenePhase == .active { controller.settings.pruneHistory() }
                if scenePhase == .active,
                   keyboardRecordingRequest == nil, !controller.isStartingKeyboardSession,
                   controller.keyboardSessionExpiresAt == nil {
                    controller.dismissKeyboardBounce()
                }
                startRequestedKeyboardSession()
            }
        }
    }

    private func startRequestedKeyboardSession() {
        guard let id = keyboardRecordingRequest, scenePhase != .background else { return }
        keyboardRecordingRequest = nil
        Task { await controller.startKeyboardSession(id: id) }
    }
}

private struct KeyboardBounceOverlay: View {
    @ObservedObject var controller: IOSVoiceController
    @Environment(\.colorScheme) private var colorScheme

    private var accent: Color {
        colorScheme == .dark
            ? Color(red: 0.60, green: 0.88, blue: 0.81)
            : Color(red: 0.06, green: 0.35, blue: 0.32)
    }

    private var headline: String {
        if controller.keyboardSessionError != nil {
            return "请手动切回原输入框"
        }
        if controller.keyboardSessionExpiresAt != nil {
            return "麦克风已就绪"
        }
        return "声落语音"
    }

    private var subtitle: String? {
        if let error = controller.keyboardSessionError {
            return error
        }
        if controller.keyboardSessionExpiresAt != nil {
            return "用左上角的系统返回入口或 App 切换器回到原输入框。看到「请说话」后开口。"
        }
        return nil
    }

    private var showFooterActions: Bool {
        controller.keyboardSessionError != nil || controller.keyboardSessionExpiresAt != nil
    }

    var body: some View {
        ZStack {
            Color(.systemBackground)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                Spacer()

                ZStack {
                    Circle()
                        .fill(accent.opacity(colorScheme == .dark ? 0.16 : 0.10))
                        .frame(width: 76, height: 76)
                    Image(systemName: "waveform")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(accent)
                        .symbolEffect(.pulse, isActive: controller.keyboardSessionError == nil)
                }

                VStack(spacing: 6) {
                    Text(headline)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.primary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                }

                Spacer()

                if showFooterActions {
                    HStack(spacing: 16) {
                        Button("取消") {
                            controller.shutdownKeyboardSession()
                        }
                        .foregroundStyle(.secondary)

                        Button("进入声落") {
                            controller.dismissKeyboardBounce()
                        }
                        .foregroundStyle(accent)
                    }
                    .font(.subheadline.weight(.medium))
                    .padding(.bottom, 32)
                }
            }
        }
    }
}
