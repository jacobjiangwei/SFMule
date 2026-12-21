import SwiftUI

@main struct MyApp: App {
    @State private var store = AppStore()

    var body: some Scene {
        WindowGroup("SFMule") {
            ContentView(store: store)
                .frame(minWidth: 1020, minHeight: 660)
                .task { await store.bootstrap() }
                .onOpenURL { url in Task { await store.openDeepLink(url) } }
        }
        .defaultSize(width: 1280, height: 820)
        .windowResizability(.contentMinSize)

        Settings {
            SettingsView(store: store)
        }
    }
}
