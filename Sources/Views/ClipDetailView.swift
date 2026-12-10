import AVKit
import SwiftUI

struct ClipDetailView: View {
    @Environment(ProjectStore.self) private var store
    let projectID: UUID
    let clipID: UUID

    @State private var player: AVPlayer?
    @State private var status: String?
    @State private var busy = false
    @State private var showYouTube = false

    var body: some View {
        if let project = store.project(projectID), let clip = project.clips.first(where: { $0.id == clipID }) {
            let file = store.url(project, clip.file)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VideoPlayer(player: player)
                        .aspectRatio(9 / 16, contentMode: .fit)
                        .frame(maxWidth: 340)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .frame(maxWidth: .infinity)

                    HStack {
                        ScoreBadge(score: clip.score)
                        Text("\(formatTime(clip.start)) – \(formatTime(clip.end)) · \(Int(clip.duration.rounded())) s · \(clip.reframe)")
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                    Text(clip.title).font(.title3.bold())
                    if !clip.hook.isEmpty { Text("“\(clip.hook)”").font(.subheadline).foregroundStyle(Theme.muted) }
                    if !clip.hashtags.isEmpty { Text(clip.hashtagLine).font(.footnote).foregroundStyle(.blue) }

                    VStack(spacing: 10) {
                        ShareLink(item: file, subject: Text(clip.title), message: Text(clip.postCaption)) {
                            Label("Share to TikTok, Instagram…", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(PrimaryButtonStyle())

                        CopyCaptionButton(caption: clip.postCaption)

                        HStack(spacing: 10) {
                            Button {
                                Task { await save(file) }
                            } label: {
                                Label("Save to Photos", systemImage: "photo.badge.plus").frame(maxWidth: .infinity)
                            }
                            Button {
                                showYouTube = true
                            } label: {
                                Label("YouTube", systemImage: "play.rectangle.fill").frame(maxWidth: .infinity)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .disabled(busy)

                        if let srt = clip.subtitles {
                            ShareLink(item: store.url(project, srt)) {
                                Label("Subtitles for this clip (.srt)", systemImage: "captions.bubble")
                            }
                            .font(.subheadline)
                        }

                        Button {
                            UIPasteboard.general.string = clip.postCaption
                            status = "Caption copied. Paste it when you post."
                        } label: {
                            Label("Copy title and hashtags", systemImage: "doc.on.doc")
                        }
                        .font(.subheadline)
                    }

                    if let url = clip.youtubeURL, let link = URL(string: url) {
                        Link(destination: link) { Label("View on YouTube", systemImage: "checkmark.circle.fill") }
                            .foregroundStyle(.green)
                    }
                    if busy { ProgressView() }
                    if let status { Text(status).font(.footnote).foregroundStyle(Theme.muted) }

                    DisclosureGroup("Why this clip") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(clip.reason)
                            Text(clip.text).italic().foregroundStyle(Theme.muted)
                        }
                        .font(.footnote)
                        .padding(.top, 6)
                    }
                    .tint(.white)
                }
                .padding()
            }
            .background(Color.black)
            .navigationTitle("Clip \(clip.number)")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { if player == nil { player = AVPlayer(url: file) } }
            .onDisappear { player?.pause() }
            .sheet(isPresented: $showYouTube) {
                YouTubeUploadSheet(clip: clip, file: file) { url in
                    store.setYouTubeURL(project: projectID, clip: clipID, url: url)
                    status = "Uploaded to YouTube."
                }
            }
        }
    }

    private func save(_ file: URL) async {
        busy = true
        defer { busy = false }
        do {
            try await PhotoSaver.save(video: file)
            status = "Saved to your Photos."
        } catch {
            status = error.localizedDescription
        }
    }
}

struct YouTubeUploadSheet: View {
    @Environment(\.dismiss) private var dismiss
    let clip: Clip
    let file: URL
    let onDone: (String) -> Void

    @State private var title: String
    @State private var description: String
    @State private var privacy = "private"
    @State private var uploading = false
    @State private var error: String?
    private let youtube = YouTube.shared

    init(clip: Clip, file: URL, onDone: @escaping (String) -> Void) {
        self.clip = clip
        self.file = file
        self.onDone = onDone
        _title = State(initialValue: clip.title)
        _description = State(initialValue: [clip.hook, clip.hashtagLine].filter { !$0.isEmpty }.joined(separator: "\n\n"))
    }

    var body: some View {
        NavigationStack {
            Form {
                if !youtube.isConnected {
                    Section {
                        Text("Connect your YouTube channel in Settings first. Or use Share to post with the YouTube app.")
                            .foregroundStyle(Theme.muted)
                    }
                } else {
                    Section(youtube.channelName.map { "Posting to \($0)" } ?? "YouTube Shorts") {
                        TextField("Title", text: $title)
                        TextField("Description", text: $description, axis: .vertical).lineLimit(3...8)
                        Picker("Who can watch", selection: $privacy) {
                            Text("Private").tag("private")
                            Text("Unlisted").tag("unlisted")
                            Text("Public").tag("public")
                        }
                    }
                    Section {
                        Button {
                            Task { await upload() }
                        } label: {
                            HStack { if uploading { ProgressView() }; Text(uploading ? "Uploading…" : "Upload") }
                        }
                        .disabled(uploading || title.isEmpty)
                    } footer: {
                        if let error { Text(error).foregroundStyle(.red) }
                        else { Text("Until Google reviews your API project, uploads stay private whatever you choose.") }
                    }
                }
            }
            .navigationTitle("Upload to YouTube")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }

    private func upload() async {
        uploading = true
        error = nil
        defer { uploading = false }
        do {
            let url = try await youtube.upload(video: file, title: title, description: description,
                                               tags: clip.hashtags.map { $0.replacingOccurrences(of: "#", with: "") },
                                               privacy: privacy)
            onDone(url)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
