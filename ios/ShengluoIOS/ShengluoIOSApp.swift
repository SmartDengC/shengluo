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
    @State private var keyboardSessionRequested = false
    @State private var showKeyboardReturnHint = false

    var body: some View {
        TabView(selection: $selectedTab) {
            VoiceHomeView(controller: controller, showKeyboardReturnHint: showKeyboardReturnHint)
                .tabItem {
                    Label("语音", systemImage: "waveform")
                }
                .tag(0)

            HistoryView(controller: controller)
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
        .onChange(of: controller.launchedFromKeyboard) { _, fromKeyboard in
            if fromKeyboard { selectedTab = 0 }
        }
        .onOpenURL { url in
            if url == KeyboardHandoff.startKeyboardSessionURL {
                selectedTab = 0
                showKeyboardReturnHint = true
                keyboardSessionRequested = true
                startRequestedKeyboardSession()
            } else {
                controller.handleLaunchURL(url)
            }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .background {
                showKeyboardReturnHint = false
                controller.stopTranslationPlayback()
            }
            startRequestedKeyboardSession()
        }
    }

    private func startRequestedKeyboardSession() {
        guard keyboardSessionRequested, scenePhase == .active else { return }
        keyboardSessionRequested = false
        Task { await controller.startKeyboardSession() }
    }
}
