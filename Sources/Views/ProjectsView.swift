import SwiftUI

struct RootView: View {
    @Environment(ProjectStore.self) private var store
    @State private var showNew = false
    @State private var showSettings = false
    @State private var path: [UUID] = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if store.projects.isEmpty {
                    EmptyState { showNew = true }
                } else {
                    List {
                        ForEach(store.projects) { p in
                            NavigationLink(value: p.id) { ProjectRow(project: p) }
                                .listRowBackground(Theme.panel)
                        }
                        .onDelete { idx in
                            for i in idx { store.delete(store.projects[i].id) }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Color.black)
            .navigationTitle("ClipForge")
            .navigationDestination(for: UUID.self) { ProjectView(projectID: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showNew = true } label: { Image(systemName: "plus") }
                }
            }
            .sheet(isPresented: $showNew) {
                NewProjectView { id in path = [id] }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
        }
        .onAppear {
            if let screen = Demo.screen, ["project", "clip", "transcript"].contains(screen), let first = store.projects.first {
                path = [first.id]
            }
            if Demo.screen == "new" { showNew = true }
            if Demo.screen == "settings" { showSettings = true }
        }
    }
}

private struct EmptyState: View {
    let action: () -> Void
    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "scissors")
                .font(.system(size: 46, weight: .bold))
                .foregroundStyle(Theme.accent)
            Text("Turn long videos into shorts").font(.title2.bold())
            Text("Pick a podcast, interview or stream from your Photos or Files. ClipForge finds the best moments, frames them vertically and adds captions, all on your iPhone.")
                .font(.subheadline)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button("New project", action: action)
                .buttonStyle(PrimaryButtonStyle())
                .padding(.horizontal, 48)
                .padding(.top, 8)
            Spacer()
        }
    }
}

struct ProjectRow: View {
    @Environment(ProjectStore.self) private var store
    let project: Project

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let first = project.clips.first {
                    FileImage(url: store.url(project, first.thumbnail))
                } else {
                    ZStack {
                        Theme.panel
                        Image(systemName: "film.stack").foregroundStyle(Theme.muted)
                    }
                }
            }
            .frame(width: 46, height: 82)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 4) {
                Text(project.name).font(.headline).lineLimit(2)
                switch project.status {
                case .done:
                    Text("\(project.clips.count) clips · \(formatTime(project.duration)) video")
                        .font(.caption).foregroundStyle(Theme.muted)
                case .failed:
                    Text("Failed").font(.caption).foregroundStyle(.red)
                case .processing, .queued:
                    Text(project.message).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                    ProgressView(value: project.progress).tint(Theme.accent)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
