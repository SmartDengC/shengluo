import SwiftUI

@main
struct ShengluoIOSApp: App {
    @StateObject private var controller = IOSVoiceController()

    var body: some Scene {
        WindowGroup {
            ContentView(controller: controller)
                .onOpenURL { url in
                    controller.handleLaunchURL(url)
                }
        }
    }
}

struct ContentView: View {
    @ObservedObject var controller: IOSVoiceController
    @State private var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            VoiceHomeView(controller: controller)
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
    }
}
