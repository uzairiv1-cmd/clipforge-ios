import AVFoundation
import Foundation

/// Long video in, short clips out: transcribe, pick moments, reframe and render. Everything runs on the iPhone.
struct Pipeline {
    struct Result {
        var clips: [Clip]
        var method: String
        var duration: Double
    }

    let project: Project
    let folder: URL
    let progress: @Sendable (String, Double) -> Void

    init(project: Project, folder: URL, progress: @escaping @Sendable (String, Double) -> Void) {
        self.project = project
        self.folder = folder
        self.progress = progress
    }

    func run() async throws -> Result {
        let settings = project.settings
        let source = folder.appendingPathComponent(project.sourceFile)
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else { throw RenderError.noVideo }
        let geo = try await Renderer.geometry(of: videoTrack)

        // 1. Transcript (kept, so re-running with other settings skips this step)
        let transcriptURL = folder.appendingPathComponent("transcript.json")
        let transcript: Transcript
        if let data = try? Data(contentsOf: transcriptURL), let cached = try? JSONDecoder().decode(Transcript.self, from: data) {
            transcript = cached
            progress("Using the saved transcript", 0.40)
        } else {
            progress("Extracting audio", 0.02)
            let audio = folder.appendingPathComponent("audio.m4a")
            try await Transcriber.extractAudio(from: source, to: audio)
            let report = progress
            transcript = try await Transcriber.transcribe(audio: audio, duration: duration, language: settings.language) { f, msg in
                report(msg, 0.04 + 0.36 * f)
            }
            try? FileManager.default.removeItem(at: audio)
            try JSONEncoder().encode(transcript).write(to: transcriptURL, options: .atomic)
        }
        // Full-video transcript and subtitles, ready to share.
        try? Subtitles.transcriptText(transcript).write(to: folder.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
        try? Subtitles.srt(Subtitles.cues(words: transcript.words))
            .write(to: folder.appendingPathComponent("subtitles.srt"), atomically: true, encoding: .utf8)

        guard !transcript.segments.isEmpty else {
            throw NSError(domain: "ClipForge", code: 1, userInfo: [NSLocalizedDescriptionKey: "No speech was found in this video."])
        }

        // 2. Pick the moments
        progress("Finding the best moments", 0.42)
        var minLen = settings.minLength
        if transcript.duration > 0, transcript.duration < minLen * 1.2 { minLen = max(5, transcript.duration / 3) }
        let candidates = Heuristic.candidates(transcript, minLen: minLen, maxLen: max(settings.maxLength, minLen + 5))
        var pool = Heuristic.pick(candidates, count: settings.numClips * 3)
        var method = "offline scorer"
        if settings.useAI, AIReviewer.isAvailable {
            var reviewed: [ClipCandidate] = []
            var failures = 0
            for (i, c) in pool.enumerated() {
                progress("Apple Intelligence is reviewing moment \(i + 1) of \(pool.count)", 0.42 + 0.10 * Double(i) / Double(max(pool.count, 1)))
                let text = transcript.words(from: c.start, to: c.end).map(\.text).joined(separator: " ")
                do {
                    let r = try await AIReviewer.review(text: text, duration: c.duration, focus: settings.focus)
                    var updated = c
                    updated.title = r.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? c.title : String(r.title.prefix(80))
                    updated.hook = r.hook.isEmpty ? c.hook : r.hook
                    updated.reason = r.reason
                    updated.hashtags = Array(r.hashtags.map { $0.replacingOccurrences(of: "#", with: "").replacingOccurrences(of: " ", with: "") }
                        .filter { !$0.isEmpty }.prefix(5))
                    updated.score = Int((Double(min(max(r.score, 0), 100)) * 0.75 + Double(c.score) * 0.25).rounded())
                    reviewed.append(updated)
                } catch {
                    failures += 1   // e.g. the model declined: keep the offline score
                    reviewed.append(c)
                }
            }
            if failures < pool.count { method = "Apple Intelligence" }
            pool = reviewed
        }
        let picks = Heuristic.pick(pool, count: settings.numClips)
            .map { Heuristic.snap($0, to: transcript) }
            .sorted { $0.score > $1.score }
        guard !picks.isEmpty else {
            throw NSError(domain: "ClipForge", code: 2, userInfo: [NSLocalizedDescriptionKey:
                "No moments fit the length you chose. Try a shorter minimum length."])
        }

        // 3. Render
        let clipsDir = folder.appendingPathComponent("clips", isDirectory: true)
        try? FileManager.default.removeItem(at: clipsDir)
        try FileManager.default.createDirectory(at: clipsDir, withIntermediateDirectories: true)
        var clips: [Clip] = []
        let isWide = geo.upright.width / geo.upright.height > 9.0 / 16.0 + 0.01
        for (n, c) in picks.enumerated() {
            try Task.checkCancellation()
            let base = 0.52 + 0.46 * Double(n) / Double(picks.count)
            progress("Making clip \(n + 1) of \(picks.count)", base)

            var mode = settings.mode
            var offsets: [Double]?
            let cropW = (geo.upright.height * 9 / 16).rounded()
            let frames = Int((c.duration * Renderer.fps).rounded()) + 2
            if !isWide {
                mode = .fit
            } else if mode == .auto || mode == .face {
                progress("Clip \(n + 1): finding faces", base)
                let track = try await FaceTracker.track(asset: asset, start: c.start, end: c.end, sourceWidth: geo.upright.width)
                if mode == .auto { mode = track.coverage >= 0.35 ? .face : .fit }
                if mode == .face {
                    offsets = CameraPath.offsets(times: track.times, xs: track.xs, frames: frames, fps: Renderer.fps,
                                                 sourceWidth: geo.upright.width, cropWidth: cropW)
                }
            }
            if mode == .center {
                offsets = Array(repeating: (geo.upright.width - cropW) / 2, count: frames)
            }

            let words = transcript.words(from: c.start, to: c.end)
            let captions = settings.captions ? CaptionTimeline.events(words: words, clipStart: c.start, clipEnd: c.end) : []
            let name = String(format: "%02d", n + 1)
            let out = clipsDir.appendingPathComponent("\(name).mp4")
            progress("Clip \(n + 1): rendering", base + 0.02)
            try await Renderer.render(source: source, start: c.start, end: c.end, cropOffsets: offsets,
                                      captions: captions, output: out)
            try? await Renderer.thumbnail(of: out, at: min(1.0, c.duration / 2), to: clipsDir.appendingPathComponent("\(name).jpg"))
            try? Subtitles.srt(Subtitles.cues(words: words, from: c.start, to: c.end))
                .write(to: clipsDir.appendingPathComponent("\(name).srt"), atomically: true, encoding: .utf8)
            clips.append(Clip(number: n + 1, start: c.start, end: c.end, title: c.title, hook: c.hook, reason: c.reason,
                              score: c.score, hashtags: c.hashtags, file: "clips/\(name).mp4", thumbnail: "clips/\(name).jpg",
                              reframe: mode.label, text: words.map(\.text).joined(separator: " "),
                              subtitles: "clips/\(name).srt"))
        }
        return Result(clips: clips, method: method, duration: duration)
    }
}
