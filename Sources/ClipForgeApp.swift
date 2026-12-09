import SwiftUI

@main
struct ClipForgeApp: App {
    @State private var store = ProjectStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .task { await Demo.runIfRequested(store: store) }
        }
    }
}
