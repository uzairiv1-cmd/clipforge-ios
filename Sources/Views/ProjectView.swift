import SwiftUI

struct ProjectView: View {
    @Environment(ProjectStore.self) private var store
    let projectID: UUID
    @State private var showRedo = false
    @State private var openClip: UUID?
    @State private var showTranscript = false

    var body: some View {
        if let project = store.project(projectID) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header(project)
                    if project.status == .done {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 16) {
                            ForEach(project.clips) { clip in
                                Button { openClip = clip.id } label: {
                                    ClipCard(project: project, clip: clip)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding()
            }
            .background(Color.black)
            .navigationTitle(project.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if project.status == .done || project.status == .failed {
                    Button("Redo") { showRedo = true }
                }
            }
            .sheet(isPresented: $showRedo) { RedoSheet(project: project) }
            .navigationDestination(item: $openClip) { id in ClipDetailView(projectID: projectID, clipID: id) }
            .navigationDestination(isPresented: $showTranscript) { TranscriptView(project: project) }
            .onAppear {
                if Demo.screen == "clip", openClip == nil, let first = project.clips.first { openClip = first.id }
                if Demo.screen == "transcript" { showTranscript = true }
            }
        } else {
            ContentUnavailableView("Project deleted", systemImage: "trash")
        }
    }

    @ViewBuilder
    private func header(_ p: Project) -> some View {
        switch p.status {
        case .queued, .processing:
            VStack(alignment: .leading, spacing: 10) {
                Text(p.message).font(.headline)
                ProgressView(value: p.progress).tint(Theme.accent)
                Text("Keep ClipForge open while it works. Your screen stays on until it's done.")
                    .font(.caption).foregroundStyle(Theme.muted)
            }
            .padding()
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
        case .failed:
            VStack(alignment: .leading, spacing: 10) {
                Label("Something went wrong", systemImage: "exclamationmark.triangle").font(.headline).foregroundStyle(.red)
                Text(p.error ?? "Unknown error").font(.subheadline)
                Button("Retry") { store.retry(p.id) }.buttonStyle(PrimaryButtonStyle())
            }
            .padding()
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
        case .done:
            VStack(alignment: .leading, spacing: 10) {
                Text("\(p.clips.count) clips from a \(formatTime(p.duration)) video · picked by \(p.method ?? "offline scorer")")
                    .font(.footnote).foregroundStyle(Theme.muted)
                Button { showTranscript = true } label: {
                    Label("Transcript and subtitles", systemImage: "text.quote")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }
}

struct ClipCard: View {
    @Environment(ProjectStore.self) private var store
    let project: Project
    let clip: Clip

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            FileImage(url: store.url(project, clip.thumbnail))
                .aspectRatio(9 / 16, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(alignment: .topLeading) { ScoreBadge(score: clip.score).padding(8) }
                .overlay(alignment: .bottomTrailing) {
                    Text("\(Int(clip.duration.rounded())) s")
                        .font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.black.opacity(0.6), in: Capsule()).padding(8)
                }
            Text(clip.title).font(.subheadline.weight(.semibold)).lineLimit(2).foregroundStyle(.white)
            if clip.youtubeURL != nil {
                Label("On YouTube", systemImage: "checkmark.circle.fill").font(.caption2).foregroundStyle(.green)
            }
        }
    }
}

/// Re-run with other settings. The transcript is reused, so this is much faster.
struct RedoSheet: View {
    @Environment(ProjectStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let project: Project
    @State private var settings: ProjectSettings

    init(project: Project) {
        self.project = project
        _settings = State(initialValue: project.settings)
    }

    var body: some View {
        NavigationStack {
            Form { SettingsForm(settings: $settings) }
                .navigationTitle("Make new clips")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Start") { store.retry(project.id, settings: settings); dismiss() }.bold()
                    }
                }
        }
    }
}
