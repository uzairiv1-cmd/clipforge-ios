import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A video handed over by the Photos picker, copied into the app's temporary folder.
struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return Self(url: dest)
        }
    }
}

struct SettingsForm: View {
    @Binding var settings: ProjectSettings

    var body: some View {
        Section("Clips") {
            Stepper("Number of clips: \(settings.numClips)", value: $settings.numClips, in: 1...20)
            Stepper("Shortest: \(Int(settings.minLength)) s", value: $settings.minLength, in: 5...170, step: 5)
                .onChange(of: settings.minLength) { _, v in if settings.maxLength < v + 10 { settings.maxLength = v + 10 } }
            Stepper("Longest: \(Int(settings.maxLength)) s", value: $settings.maxLength, in: 15...180, step: 5)
                .onChange(of: settings.maxLength) { _, v in if settings.minLength > v - 10 { settings.minLength = max(5, v - 10) } }
        }
        Section {
            Picker("Framing", selection: $settings.mode) {
                ForEach(ReframeMode.allCases) { Text($0.label).tag($0) }
            }
            Toggle("Animated captions", isOn: $settings.captions)
        } header: {
            Text("Look")
        } footer: {
            Text("Auto follows the speaker's face when there is one, and otherwise shows the whole frame over a blurred background.")
        }
        Section {
            Toggle("Rank with Apple Intelligence", isOn: $settings.useAI)
            TextField("Focus (optional), e.g. money advice, funny moments", text: $settings.focus, axis: .vertical)
        } header: {
            Text("Choosing moments")
        } footer: {
            Text(AIReviewer.status)
        }
    }
}

struct NewProjectView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let onCreated: (UUID) -> Void

    @State private var settings = ProjectSettings()
    @State private var photoItem: PhotosPickerItem?
    @State private var showFiles = false
    @State private var picked: URL?
    @State private var name = ""
    @State private var duration: Double = 0
    @State private var loading = false
    @State private var error: String?
    @State private var link = ""
    @State private var downloadProgress: Double?
    @State private var downloadedBytes: Int64 = 0
    @State private var downloadTask: Task<Void, Never>?
    @State private var pc = PCLink.shared
    @State private var sendingToPC = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let downloadProgress {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Downloading… \(ByteCountFormatter.string(fromByteCount: downloadedBytes, countStyle: .file))")
                                .foregroundStyle(Theme.muted)
                            if downloadProgress >= 0 { ProgressView(value: downloadProgress) } else { ProgressView() }
                            Button("Stop download", role: .destructive) { downloadTask?.cancel() }.font(.footnote)
                        }
                    } else if loading {
                        HStack { ProgressView(); Text("Loading video…").foregroundStyle(Theme.muted) }
                    } else if picked != nil {
                        VStack(alignment: .leading, spacing: 4) {
                            TextField("Name", text: $name).font(.headline)
                            Text(formatTime(duration)).font(.caption).foregroundStyle(Theme.muted)
                        }
                    }
                    PhotosPicker(selection: $photoItem, matching: .videos, preferredItemEncoding: .current) {
                        Label(picked == nil ? "Choose from Photos" : "Choose another from Photos", systemImage: "photo.on.rectangle")
                    }
                    Button { showFiles = true } label: { Label("Choose from Files", systemImage: "folder") }
                } header: {
                    Text("Video")
                } footer: {
                    if let error { Text(error).foregroundStyle(.red) }
                }
                Section {
                    HStack {
                        TextField("Paste a video link", text: $link)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.go)
                            .onSubmit { startDownload() }
                        if link.isEmpty {
                            Button("Paste") { link = UIPasteboard.general.string ?? "" }.font(.footnote)
                        } else {
                            Button("Download") { startDownload() }.bold().disabled(downloadProgress != nil)
                        }
                    }
                    if let site = streamingSite {
                        if pc.isPaired {
                            Button {
                                Task { await sendToPC() }
                            } label: {
                                HStack {
                                    if sendingToPC { ProgressView() }
                                    Label("Make clips from this \(site) video on \(pc.name)", systemImage: "desktopcomputer")
                                }
                            }
                            .bold()
                            .disabled(sendingToPC)
                        } else {
                            Text("\(site) videos can't be downloaded on iPhone, but ClipForge on your PC can: connect it in the PC tab.")
                                .font(.footnote).foregroundStyle(Theme.muted)
                        }
                    }
                } header: {
                    Text("Or download from a link")
                } footer: {
                    Text("On iPhone: links to video files (Dropbox, Google Drive shared with anyone who has the link, links ending in .mp4 or .mov). YouTube, TikTok and other sites: through ClipForge on your PC.")
                }
                SettingsForm(settings: $settings)
            }
            .navigationTitle("New project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { downloadTask?.cancel(); cleanup(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Make clips") { create() }.bold().disabled(picked == nil || loading || downloadProgress != nil)
                }
            }
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                Task { await loadFromPhotos(item) }
            }
            .fileImporter(isPresented: $showFiles, allowedContentTypes: [.movie, .video, .mpeg4Movie, .quickTimeMovie]) { result in
                Task { await loadFromFiles(result) }
            }
        }
    }

    /// "YouTube" etc. when the pasted link is a site only the PC can download from.
    private var streamingSite: String? {
        guard !link.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        do {
            _ = try LinkRules.downloadURL(for: link)
            return nil
        } catch LinkRules.Problem.streamingSite(let site) {
            return site
        } catch {
            return nil
        }
    }

    private func sendToPC() async {
        sendingToPC = true
        defer { sendingToPC = false }
        do {
            _ = try await pc.makeClips(link: link, settings: settings, look: PCLook.saved)
            pc.openPCTab = true
            dismiss()
        } catch {
            self.error = PCLink.explain(error)
        }
    }

    private func startDownload() {
        guard downloadProgress == nil else { return }
        if streamingSite != nil, pc.isPaired { Task { await sendToPC() }; return }
        error = nil
        let url: URL
        do {
            url = try LinkRules.downloadURL(for: link)
        } catch {
            self.error = error.localizedDescription
            return
        }
        downloadProgress = -1
        downloadedBytes = 0
        downloadTask = Task {
            let downloader = LinkDownloader { fraction, bytes in
                Task { @MainActor in
                    downloadProgress = fraction
                    downloadedBytes = bytes
                }
            }
            do {
                let file = try await downloader.download(url)
                downloadProgress = nil
                await use(file, name: LinkDownloader.name(for: url))
                if picked != nil { link = "" }
            } catch is CancellationError {
                downloadProgress = nil
            } catch let e as URLError where e.code == .cancelled {
                downloadProgress = nil
            } catch {
                downloadProgress = nil
                self.error = "Couldn't download: \(error.localizedDescription)"
            }
        }
    }

    private func loadFromPhotos(_ item: PhotosPickerItem) async {
        loading = true
        defer { loading = false }
        do {
            guard let movie = try await item.loadTransferable(type: PickedMovie.self) else { throw CocoaError(.fileReadUnknown) }
            await use(movie.url, name: "Video \(Date().formatted(date: .abbreviated, time: .shortened))")
        } catch {
            self.error = "Couldn't load that video: \(error.localizedDescription)"
        }
    }

    private func loadFromFiles(_ result: Result<URL, Error>) async {
        loading = true
        defer { loading = false }
        do {
            let url = try result.get()
            let ok = url.startAccessingSecurityScopedResource()
            defer { if ok { url.stopAccessingSecurityScopedResource() } }
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + url.pathExtension)
            try FileManager.default.copyItem(at: url, to: dest)
            await use(dest, name: url.deletingPathExtension().lastPathComponent)
        } catch {
            self.error = "Couldn't open that file: \(error.localizedDescription)"
        }
    }

    private func use(_ url: URL, name: String) async {
        cleanup()
        let asset = AVURLAsset(url: url)
        let seconds = (try? await asset.load(.duration).seconds) ?? 0
        let hasVideo = ((try? await asset.loadTracks(withMediaType: .video)) ?? []).isEmpty == false
        guard hasVideo, seconds > 0 else {
            error = "That file isn't a video iOS can play. If it came from a link, make sure the link points to the video file itself."
            try? FileManager.default.removeItem(at: url)
            return
        }
        error = seconds < settings.minLength ? "This video is shorter than the shortest clip length." : nil
        picked = url
        duration = seconds
        self.name = name
    }

    private func cleanup() {
        if let picked { try? FileManager.default.removeItem(at: picked) }
        picked = nil
    }

    private func create() {
        guard let picked else { return }
        do {
            var s = settings
            s.language = UserDefaults.standard.string(forKey: "language") ?? ""
            let p = try store.create(videoAt: picked, name: name.isEmpty ? "Untitled" : name, settings: s)
            self.picked = nil
            dismiss()
            onCreated(p.id)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
