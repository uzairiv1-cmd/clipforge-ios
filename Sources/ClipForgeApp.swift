import SwiftUI

@main
struct ClipForgeApp: App {
    @State private var store = ProjectStore()

    var body: some Scene {
        WindowGroup {
            MainView()
                .environment(store)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .task {
                    await Demo.runIfRequested(store: store)
                    if let pair = Demo.pcPair { await PCLink.shared.use(pair) }
                }
        }
    }
}

/// Two tabs: projects made on this iPhone, and projects made by ClipForge on the user's PC (or in the free cloud).
struct MainView: View {
    enum Tab: Hashable { case iphone, pc }

    @State private var tab: Tab = Demo.screen?.hasPrefix("pc") == true ? .pc : .iphone
    @State private var pc = PCLink.shared

    var body: some View {
        TabView(selection: $tab) {
            SwiftUI.Tab("iPhone", systemImage: "iphone", value: Tab.iphone) { RootView() }
            SwiftUI.Tab(pc.isCloud ? "Cloud" : "PC", systemImage: pc.isCloud ? "cloud" : "desktopcomputer", value: Tab.pc) { PCView() }
        }
        .onOpenURL { url in
            // clipforge://pair?... from the QR code on the PC or in the cloud notebook (scanned with the Camera app).
            guard let link = PairLink.parse(url) else { return }
            tab = .pc
            Task { await pc.use(link) }
        }
        .onChange(of: pc.openPCTab) { _, open in
            if open { tab = .pc; pc.openPCTab = false }
        }
    }
}
