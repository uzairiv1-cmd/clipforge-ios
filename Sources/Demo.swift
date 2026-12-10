import Foundation

/// Launch with `-demo` (used by the build robot): makes a project from a bundled test video and a
/// ready-made transcript, so the renderer can be checked in the simulator. `-screen <name>` opens a screen.
enum Demo {
    static let arguments = ProcessInfo.processInfo.arguments

    static var isOn: Bool { arguments.contains("-demo") }

    static var screen: String? {
        guard let i = arguments.firstIndex(of: "-screen"), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    /// `-demo-link <url>`: also downloads a video through the link importer, as a test of it.
    static var link: String? {
        guard let i = arguments.firstIndex(of: "-demo-link"), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    /// `-demo-pc <host:port> <code>`: pairs with a ClipForge desktop server (the build robot runs one).
    static var pcPair: PairLink? {
        guard let i = arguments.firstIndex(of: "-demo-pc"), i + 2 < arguments.count else { return nil }
        return PairLink(host: arguments[i + 1], token: arguments[i + 2])
    }

    @MainActor
    static func runIfRequested(store: ProjectStore) async {
        guard isOn, store.projects.isEmpty,
              let video = Bundle.main.url(forResource: "demo", withExtension: "mp4"),
              let transcript = Bundle.main.url(forResource: "demo-transcript", withExtension: "json") else { return }
        let modes: [(String, ReframeMode)] = [("Startup podcast, episode 12", .center), ("Founder interview", .auto)]
        for (name, mode) in modes {
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
            try? FileManager.default.copyItem(at: video, to: copy)
            var settings = ProjectSettings()
            settings.numClips = 3
            settings.minLength = 10
            settings.maxLength = 20
            settings.mode = mode
            settings.useAI = false
            _ = try? store.create(videoAt: copy, name: name, settings: settings) { dir in
                try FileManager.default.copyItem(at: transcript, to: dir.appendingPathComponent("transcript.json"))
            }
        }
        if let link, let url = try? LinkRules.downloadURL(for: link) {
            var settings = ProjectSettings()
            settings.numClips = 1
            settings.minLength = 10
            settings.maxLength = 20
            settings.mode = .fit
            settings.useAI = false
            do {
                let file = try await LinkDownloader { _, _ in }.download(url)
                _ = try store.create(videoAt: file, name: "Downloaded: " + LinkDownloader.name(for: url), settings: settings) { dir in
                    try FileManager.default.copyItem(at: transcript, to: dir.appendingPathComponent("transcript.json"))
                }
            } catch {
                print("DEMO LINK FAILED: \(error)")
            }
        }
    }
}
