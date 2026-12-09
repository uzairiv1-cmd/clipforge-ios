import Foundation
import Observation
import UIKit

/// All projects, saved as JSON next to their videos in Application Support/Projects/<id>/.
@MainActor
@Observable
final class ProjectStore {
    var projects: [Project] = []
    private(set) var runningID: UUID?
    private var queue: [UUID] = []

    let root: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = base.appendingPathComponent("Projects", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        load()
    }

    func folder(for project: Project) -> URL {
        root.appendingPathComponent(project.id.uuidString, isDirectory: true)
    }

    func url(_ project: Project, _ relative: String) -> URL {
        folder(for: project).appendingPathComponent(relative)
    }

    private func load() {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var loaded: [Project] = []
        for dir in dirs {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("project.json")),
                  var p = try? JSONDecoder().decode(Project.self, from: data) else { continue }
            if p.status == .processing || p.status == .queued {
                p.status = .failed
                p.error = "Processing was interrupted (the app was closed). Tap Retry."
            }
            loaded.append(p)
        }
        projects = loaded.sorted { $0.created > $1.created }
    }

    func save(_ project: Project) {
        let dir = folder(for: project)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(project) {
            try? data.write(to: dir.appendingPathComponent("project.json"), options: .atomic)
        }
    }

    func update(_ id: UUID, persist: Bool = false, _ change: (inout Project) -> Void) {
        guard let i = projects.firstIndex(where: { $0.id == id }) else { return }
        change(&projects[i])
        if persist { save(projects[i]) }
    }

    func project(_ id: UUID) -> Project? { projects.first { $0.id == id } }

    /// Moves the picked video into a new project folder and starts processing.
    @discardableResult
    func create(videoAt url: URL, name: String, settings: ProjectSettings,
                prepare: ((URL) throws -> Void)? = nil) throws -> Project {
        var project = Project(name: name, sourceFile: "source." + (url.pathExtension.isEmpty ? "mov" : url.pathExtension.lowercased()),
                              settings: settings)
        let dir = folder(for: project)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(project.sourceFile)
        do {
            try FileManager.default.moveItem(at: url, to: dest)
        } catch {
            try FileManager.default.copyItem(at: url, to: dest)
        }
        try prepare?(dir)
        project.message = "Waiting"
        projects.insert(project, at: 0)
        save(project)
        enqueue(project.id)
        return project
    }

    func retry(_ id: UUID, settings: ProjectSettings? = nil) {
        update(id, persist: true) {
            if let settings { $0.settings = settings }
            $0.status = .queued
            $0.error = nil
            $0.progress = 0
            $0.message = "Waiting"
        }
        enqueue(id)
    }

    func delete(_ id: UUID) {
        guard runningID != id, let p = project(id) else { return }
        queue.removeAll { $0 == id }
        try? FileManager.default.removeItem(at: folder(for: p))
        projects.removeAll { $0.id == id }
    }

    func setYouTubeURL(project id: UUID, clip clipID: UUID, url: String) {
        update(id, persist: true) { p in
            if let i = p.clips.firstIndex(where: { $0.id == clipID }) { p.clips[i].youtubeURL = url }
        }
    }

    var storageUsed: Int64 {
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in e {
            total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    // MARK: processing

    private func enqueue(_ id: UUID) {
        if !queue.contains(id) { queue.append(id) }
        runNext()
    }

    private func runNext() {
        guard runningID == nil, !queue.isEmpty else { return }
        let id = queue.removeFirst()
        guard let project = project(id) else { return runNext() }
        runningID = id
        update(id, persist: true) { $0.status = .processing; $0.message = "Starting" }
        UIApplication.shared.isIdleTimerDisabled = true
        let folder = folder(for: project)

        Task {
            // Ask iOS for extra time if the user leaves the app mid-way.
            let bg = UIApplication.shared.beginBackgroundTask(withName: "ClipForge processing")
            let pipeline = Pipeline(project: project, folder: folder) { [weak self] message, fraction in
                Task { @MainActor in
                    self?.update(id) { $0.message = message; $0.progress = fraction }
                }
            }
            do {
                let result = try await pipeline.run()
                update(id, persist: true) {
                    $0.clips = result.clips
                    $0.method = result.method
                    $0.duration = result.duration
                    $0.status = .done
                    $0.progress = 1
                    $0.message = "Done"
                }
            } catch {
                update(id, persist: true) {
                    $0.status = .failed
                    $0.error = error.localizedDescription
                }
            }
            UIApplication.shared.endBackgroundTask(bg)
            runningID = nil
            UIApplication.shared.isIdleTimerDisabled = !queue.isEmpty
            runNext()
        }
    }
}
