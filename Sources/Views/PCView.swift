import AVKit
import PhotosUI
import SwiftUI

/// The PC tab: projects made by ClipForge on the user's PC (or in the free cloud), live, and links sent to it.
struct PCView: View {
    @State private var pc = PCLink.shared
    @State private var showPair = false
    @State private var showCloud = false
    @State private var showNew = false
    @State private var path: [String] = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if !pc.isPaired {
                    PCEmptyState(connectPC: { showPair = true }, useCloud: { showCloud = true })
                } else {
                    list
                }
            }
            .background(Color.black)
            .navigationTitle(pc.isPaired ? pc.name : "PC & Cloud")
            .navigationDestination(for: String.self) { PCJobView(jobID: $0) }
            .toolbar {
                if pc.isPaired {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu {
                            if pc.isCloud, let home = pc.homePC {
                                Button { Task { await pc.useHomePC() } } label: { Label("Use \(home.name) again", systemImage: "desktopcomputer") }
                            }
                            Button { showCloud = true } label: {
                                Label(pc.isCloud ? "Connect to a new cloud code" : "Use the free cloud", systemImage: "cloud")
                            }
                            if !pc.isCloud {
                                Button { showPair = true } label: { Label("Connect another way", systemImage: "qrcode") }
                            }
                            Button(role: .destructive) { pc.forget() } label: {
                                Label(pc.isCloud ? "Disconnect the cloud" : "Disconnect this PC", systemImage: "xmark.circle")
                            }
                        } label: { Image(systemName: pc.isCloud ? "cloud" : "desktopcomputer") }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showNew = true } label: { Image(systemName: "plus") }
                    }
                }
            }
            .sheet(isPresented: $showPair) { PairSheet() }
            .sheet(isPresented: $showCloud) { PairSheet(cloud: true) }
            .sheet(isPresented: $showNew) { PCNewView() }
            .task {
                while !Task.isCancelled {
                    await pc.refresh()
                    if Demo.screen == "pc-new", !showNew, pc.state == .connected { showNew = true }
                    if Demo.screen == "pc-cloud-setup", !showCloud { showCloud = true }
                    if Demo.screen == "pc-job" || Demo.screen == "pc-clip", path.isEmpty, let first = pc.jobs.first { path = [first.id] }
                    let busy = pc.jobs.contains(where: \.isBusy)
                    try? await Task.sleep(for: .seconds(busy ? 2 : 6))
                }
            }
        }
    }

    private var list: some View {
        List {
            if case .unreachable(let message) = pc.state {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Not connected", systemImage: "wifi.exclamationmark").font(.headline).foregroundStyle(.orange)
                        Text(message).font(.footnote).foregroundStyle(Theme.muted)
                        Button("Try again") { Task { await pc.refresh() } }.font(.footnote.bold())
                    }
                    .padding(.vertical, 4)
                }
                .listRowBackground(Theme.panel)
            }
            if pc.jobs.isEmpty, pc.state == .connected {
                Section {
                    Text("No projects on your PC yet. Tap + to send it a YouTube (or any) link, or start one on the PC.")
                        .font(.subheadline).foregroundStyle(Theme.muted)
                }
                .listRowBackground(Theme.panel)
            }
            ForEach(pc.jobs) { job in
                NavigationLink(value: job.id) { PCJobRow(job: job) }
                    .listRowBackground(Theme.panel)
                    .swipeActions {
                        if !job.isBusy {
                            Button("Delete", role: .destructive) { Task { try? await pc.delete(job.id) } }
                        }
                    }
            }
        }
        .scrollContentBackground(.hidden)
        .refreshable { await pc.refresh() }
    }
}

private struct PCEmptyState: View {
    let connectPC: () -> Void
    let useCloud: () -> Void
    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "desktopcomputer.and.iphone")
                .font(.system(size: 46, weight: .bold))
                .foregroundStyle(Theme.accent)
            Text("Make clips on a PC or in the cloud").font(.title2.bold()).multilineTextAlignment(.center)
            Text("Send YouTube links (or videos) from your iPhone, watch the clips being made, and save them to Photos.")
                .font(.subheadline)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            VStack(spacing: 12) {
                Button(action: connectPC) { Label("Connect your PC", systemImage: "desktopcomputer") }
                    .buttonStyle(PrimaryButtonStyle())
                Text("Fastest. Your PC runs ClipForge; same Wi-Fi as the iPhone.")
                    .font(.caption).foregroundStyle(Theme.muted)
                Button(action: useCloud) { Label("Use the free cloud", systemImage: "cloud") }
                    .buttonStyle(PrimaryButtonStyle())
                    .padding(.top, 8)
                Text("Your PC can be off. Google lends a free graphics card for a few hours a day.")
                    .font(.caption).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            }
            .padding(.horizontal, 40)
            .padding(.top, 8)
            Spacer()
        }
    }
}

struct PCJobRow: View {
    let job: PCJob

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Theme.panel
                Image(systemName: job.status == "error" ? "exclamationmark.triangle" : job.isBusy ? "gearshape.2" : "film.stack")
                    .foregroundStyle(job.status == "error" ? .red : Theme.muted)
            }
            .frame(width: 46, height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                Text(job.label).font(.headline).lineLimit(2)
                switch job.status {
                case "done":
                    Text("Ready · " + Date(timeIntervalSince1970: job.created).formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(Theme.muted)
                case "error":
                    Text("Failed").font(.caption).foregroundStyle(.red)
                default:
                    Text(job.message).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                    ProgressView(value: job.progress).tint(Theme.accent)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// Connect by the desktop's QR code (through the Camera app) or by typing its address and code.
struct PairSheet: View {
    var cloud = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var pc = PCLink.shared
    @State private var address = ""
    @State private var code = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if cloud {
                    Section {
                        Button { openURL(PCLink.cloudNotebook) } label: {
                            Label("Open the cloud notebook", systemImage: "arrow.up.forward.app")
                        }
                        .bold()
                        Label("Sign in with a Google account. Choose **Runtime › Change runtime type › T4 GPU**, then **Run all**.", systemImage: "1.circle")
                        Label("After about 3 minutes a code appears at the bottom. On this iPhone, tap **Open in ClipForge**. On a computer, scan the code with the iPhone **Camera**.", systemImage: "2.circle")
                        Label("**Keep the Colab page open** while you use the app. Next time, run it again: the code changes each time.", systemImage: "3.circle")
                    } header: {
                        Text("Start the free cloud")
                    } footer: {
                        Text("Google lends a free graphics card for a few hours a day. Your PC can stay off.")
                    }
                } else {
                    Section {
                        Label("On your PC, start ClipForge and click **Connect iPhone**.", systemImage: "1.circle")
                        Label("Open the **Camera** app on this iPhone, point it at the code on the PC screen and tap **Open in ClipForge**.", systemImage: "2.circle")
                        Label("If iPhone asks to find devices on your local network, tap **Allow**.", systemImage: "3.circle")
                    } header: {
                        Text("Scan the code")
                    }
                }
                Section {
                    TextField(cloud ? "Address, e.g. https://…trycloudflare.com" : "Address, e.g. 192.168.1.20:8000", text: $address)
                        .keyboardType(cloud ? .URL : .numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Code", text: $code)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                    Button {
                        Task { await connect() }
                    } label: {
                        HStack { if busy { ProgressView() }; Text("Connect") }
                    }
                    .disabled(busy || address.isEmpty || code.isEmpty)
                } header: {
                    Text("Or type it in")
                } footer: {
                    if let error { Text(error).foregroundStyle(.red) }
                    else { Text(cloud ? "The address and code are shown under the QR code in the notebook."
                                      : "The address and code are shown under the QR code on the PC.") }
                }
            }
            .navigationTitle(cloud ? "Free cloud" : "Connect your PC")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .onChange(of: pc.state) { _, state in
                if state == .connected, pc.isCloud == cloud { dismiss() }
            }
        }
    }

    private func connect() async {
        guard let host = PairLink.normalizeHost(address), PairLink(host: host, token: "").isCloud == cloud || !cloud else {
            error = cloud ? "That address doesn't look right. It looks like https://some-words.trycloudflare.com."
                          : "That address doesn't look right. It looks like 192.168.1.20:8000."
            return
        }
        busy = true
        defer { busy = false }
        error = await pc.use(PairLink(host: host, token: code.trimmingCharacters(in: .whitespacesAndNewlines), name: cloud ? "Cloud" : "PC"))
        if error == nil { dismiss() }
    }
}

/// Send a link (or a video from Photos) to the PC or the cloud: it makes the clips.
struct PCNewView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var pc = PCLink.shared
    @State private var link = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var video: URL?
    @State private var videoSize: Int64 = 0
    @State private var loadingVideo = false
    @State private var sent: Double?
    @State private var settings = ProjectSettings()
    @State private var look = PCLook.saved
    @State private var previewImage: UIImage?
    @State private var previewFailed = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let video {
                        HStack {
                            Label(video.lastPathComponent, systemImage: "film")
                                .lineLimit(1)
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: videoSize, countStyle: .file))
                                .foregroundStyle(.secondary).font(.footnote)
                            Button { self.video = nil; photoItem = nil } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                    } else {
                        HStack {
                            TextField("Paste a YouTube (or any video) link", text: $link)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            if link.isEmpty {
                                Button("Paste") { link = UIPasteboard.general.string ?? "" }.font(.footnote)
                            }
                        }
                        PhotosPicker(selection: $photoItem, matching: .videos, preferredItemEncoding: .current) {
                            HStack {
                                Label("Or pick a video from Photos", systemImage: "photo.on.rectangle")
                                if loadingVideo { Spacer(); ProgressView() }
                            }
                        }
                    }
                } header: {
                    Text("Video")
                } footer: {
                    if let sent {
                        Text("Sending the video… \(Int(sent * 100))%")
                    } else if let error {
                        Text(error).foregroundStyle(.red)
                    } else if pc.isCloud {
                        Text("The cloud downloads the video and makes the clips. They show up here when they're ready. "
                             + "If YouTube blocks the cloud, pick the video from Photos instead (up to 100 MB).")
                    } else {
                        Text("\(pc.name) downloads the video and makes the clips. They show up here when they're ready.")
                    }
                }
                Section("Clips") {
                    Stepper("Number of clips: \(settings.numClips)", value: $settings.numClips, in: 1...20)
                    Stepper("Shortest: \(Int(settings.minLength)) s", value: $settings.minLength, in: 5...170, step: 5)
                        .onChange(of: settings.minLength) { _, v in if settings.maxLength < v + 10 { settings.maxLength = v + 10 } }
                    Stepper("Longest: \(Int(settings.maxLength)) s", value: $settings.maxLength, in: 15...180, step: 5)
                        .onChange(of: settings.maxLength) { _, v in if settings.minLength > v - 10 { settings.minLength = max(5, v - 10) } }
                }
                Section {
                    HStack(alignment: .top, spacing: 14) {
                        Group {
                            if let previewImage {
                                Image(uiImage: previewImage).resizable().scaledToFit()
                            } else {
                                ZStack {
                                    Theme.panel
                                    if previewFailed {
                                        Text("No preview").font(.caption2).foregroundStyle(.secondary)
                                    } else {
                                        ProgressView()
                                    }
                                }
                            }
                        }
                        .frame(width: 96, height: 170)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 10) {
                            Picker("Style", selection: $look.preset) {
                                ForEach(PCLook.presets, id: \.id) { Text($0.name).tag($0.id) }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            ColorPicker("Highlight", selection: highlightBinding, supportsOpacity: false)
                            Picker("Position", selection: positionBinding) {
                                Text("Style's own").tag("")
                                ForEach(PCLook.positions, id: \.id) { Text($0.name).tag($0.id) }
                            }
                            .pickerStyle(.menu)
                        }
                    }
                    Toggle("Animated captions", isOn: $settings.captions)
                    Toggle("Hook title at the top", isOn: $look.hookTitle)
                    Toggle("Progress bar", isOn: $look.progressBar)
                } header: {
                    Text("Caption style")
                } footer: {
                    Text("More choices (fonts, outline, words at once…) are in ClipForge on the PC.")
                }
                Section("Format") {
                    Picker("Shape", selection: $look.aspect) {
                        ForEach(PCLook.aspects, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    Picker("Framing", selection: $settings.mode) {
                        ForEach(ReframeMode.allCases) { Text($0.label).tag($0) }
                    }
                    TextField("Focus (optional), e.g. money advice, funny moments", text: $settings.focus, axis: .vertical)
                }
            }
            .navigationTitle(pc.isCloud ? "Make clips in the cloud" : "Make clips on \(pc.name)")
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                Task { await loadVideo(item) }
            }
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: look.preset) { _, _ in look.highlight = nil; look.position = nil }
            .task(id: look) {
                PCLook.saved = look
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                if let data = try? await pc.preview(look), let image = UIImage(data: data) {
                    previewImage = image
                } else if !Task.isCancelled {
                    previewFailed = previewImage == nil
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button { Task { await send() } } label: { if busy { ProgressView() } else { Text("Make clips").bold() } }
                        .disabled(busy || loadingVideo || (video == nil && link.trimmingCharacters(in: .whitespaces).isEmpty))
                }
            }
        }
    }

    private func send() async {
        busy = true
        error = nil
        defer { busy = false; sent = nil }
        do {
            if let video {
                sent = 0
                _ = try await pc.makeClips(video: video, settings: settings, look: look) { fraction in
                    Task { @MainActor in if sent != nil { sent = fraction } }
                }
                try? FileManager.default.removeItem(at: video)
            } else {
                _ = try await pc.makeClips(link: link, settings: settings, look: look)
            }
            dismiss()
        } catch {
            self.error = PCLink.explain(error)
        }
    }

    private func loadVideo(_ item: PhotosPickerItem) async {
        loadingVideo = true
        error = nil
        defer { loadingVideo = false }
        do {
            guard let movie = try await item.loadTransferable(type: PickedMovie.self) else { throw CocoaError(.fileReadUnknown) }
            let size = (try? FileManager.default.attributesOfItem(atPath: movie.url.path)[.size] as? NSNumber)?.int64Value ?? 0
            video = movie.url
            videoSize = size
            if pc.isCloud, size > PCLink.cloudUploadLimit {
                error = "This video is \(size / 1_000_000) MB. The cloud takes videos up to 100 MB from the iPhone: "
                    + "trim it in Photos, or paste its link instead."
            }
        } catch {
            self.error = "Couldn't load that video: \(error.localizedDescription)"
        }
    }

    private var highlightBinding: Binding<Color> {
        Binding(
            get: { Color(hex: look.highlightOrDefault) },
            set: { look.highlight = $0.hexString }
        )
    }

    private var positionBinding: Binding<String> {
        Binding(get: { look.position ?? "" }, set: { look.position = $0.isEmpty ? nil : $0 })
    }
}

extension Color {
    init(hex: String) {
        let v = Int(hex.dropFirst(), radix: 16) ?? 0xFFE500
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ x: CGFloat) -> Int { max(0, min(255, Int((x * 255).rounded()))) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }
}

/// One project on the PC: progress while it's made, then its clips.
struct PCJobView: View {
    let jobID: String
    @State private var pc = PCLink.shared
    @State private var job: PCJobDetail?
    @State private var error: String?
    @State private var demoClip: PCClip?

    var body: some View {
        List {
            if let job {
                Section {
                    switch job.status {
                    case "done":
                        Text("\(job.result?.clips.count ?? 0) \((job.result?.clips.count ?? 0) == 1 ? "clip" : "clips"), made on \(pc.name)").foregroundStyle(Theme.muted)
                    case "error":
                        Text(job.error ?? "Failed").foregroundStyle(.red).font(.footnote)
                    default:
                        VStack(alignment: .leading, spacing: 6) {
                            Text(job.message).foregroundStyle(Theme.muted)
                            ProgressView(value: job.progress).tint(Theme.accent)
                        }
                    }
                }
                .listRowBackground(Theme.panel)
                if let clips = job.result?.clips {
                    Section("Clips") {
                        ForEach(Array(clips.enumerated()), id: \.offset) { i, clip in
                            NavigationLink {
                                PCClipView(jobID: jobID, clip: clip)
                            } label: {
                                PCClipRow(jobID: jobID, clip: clip)
                            }
                            .listRowBackground(Theme.panel)
                        }
                    }
                }
            } else if let error {
                Text(error).foregroundStyle(.red).listRowBackground(Theme.panel)
            } else {
                ProgressView().listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.black)
        .navigationTitle(job?.label ?? "Project")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $demoClip) { PCClipView(jobID: jobID, clip: $0) }
        .task {
            while !Task.isCancelled {
                do {
                    job = try await pc.job(jobID)
                    error = nil
                } catch {
                    self.error = PCLink.explain(error)
                }
                if let job, job.status == "done" || job.status == "error" {
                    if Demo.screen == "pc-clip", demoClip == nil { demoClip = job.result?.clips.first }
                    break
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

struct PCClipRow: View {
    let jobID: String
    let clip: PCClip
    @State private var pc = PCLink.shared

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: clip.thumbnail.flatMap { pc.fileURL(job: jobID, path: $0) }) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                ZStack { Theme.panel; Image(systemName: "film").foregroundStyle(Theme.muted) }
            }
            .frame(width: 54, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 6) {
                Text(clip.title).font(.headline).lineLimit(3)
                HStack(spacing: 8) {
                    if let score = clip.score { ScoreBadge(score: Int(score)) }
                    if let d = clip.duration { Text(formatTime(d)).font(.caption).foregroundStyle(Theme.muted) }
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// Watch a clip from the PC, save it to Photos or share it.
struct PCClipView: View {
    let jobID: String
    let clip: PCClip
    @State private var pc = PCLink.shared
    @State private var player: AVPlayer?
    @State private var local: URL?
    @State private var localSubtitles: URL?
    @State private var saving = false
    @State private var message: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Group {
                    if let player {
                        VideoPlayer(player: player)
                    } else {
                        Theme.panel
                    }
                }
                .aspectRatio(9 / 16, contentMode: .fit)
                .frame(maxHeight: 520)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .frame(maxWidth: .infinity)

                Text(clip.title).font(.title3.bold())
                if let hook = clip.hook, !hook.isEmpty, hook != clip.title {
                    Text("“\(hook)”").foregroundStyle(Theme.muted)
                }
                if let tags = clip.hashtags, !tags.isEmpty {
                    Text(tags.joined(separator: " ")).font(.footnote).foregroundStyle(Theme.accent)
                }

                Button {
                    Task { await saveToPhotos() }
                } label: {
                    HStack { if saving { ProgressView().tint(Theme.accentInk) }; Text("Save to Photos") }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(saving)

                CopyCaptionButton(caption: clip.caption)

                if let local {
                    ShareLink(item: local, subject: Text(clip.title), message: Text(clip.caption)) {
                        Label("Share (TikTok, YouTube, Instagram…)", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                } else {
                    Label("Getting the clip from your PC…", systemImage: "arrow.down.circle")
                        .font(.footnote).foregroundStyle(Theme.muted)
                }
                if let localSubtitles {
                    ShareLink(item: localSubtitles) {
                        Label("Subtitles (.srt)", systemImage: "captions.bubble").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                if let message { Text(message).font(.footnote).foregroundStyle(Theme.muted) }
            }
            .padding()
        }
        .background(Color.black)
        .navigationTitle("Clip")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if let url = pc.fileURL(job: jobID, path: clip.file) { player = AVPlayer(url: url) }
            do {
                local = try await pc.download(job: jobID, path: clip.file)
                if let srt = clip.subtitles { localSubtitles = try? await pc.download(job: jobID, path: srt) }
            } catch {
                message = PCLink.explain(error)
            }
        }
        .onDisappear { player?.pause() }
    }

    private func saveToPhotos() async {
        saving = true
        defer { saving = false }
        do {
            let file: URL
            if let local { file = local } else { file = try await pc.download(job: jobID, path: clip.file); local = file }
            try await PhotoSaver.save(video: file)
            message = "Saved to Photos."
        } catch {
            message = PCLink.explain(error)
        }
    }
}
