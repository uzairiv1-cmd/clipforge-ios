import SwiftUI

/// The whole video's transcript with timestamps, plus the transcript and subtitle files to share.
struct TranscriptView: View {
    @Environment(ProjectStore.self) private var store
    let project: Project
    @State private var transcript: Transcript?
    @State private var search = ""

    var body: some View {
        let folder = store.folder(for: project)
        let txt = folder.appendingPathComponent("transcript.txt")
        let srt = folder.appendingPathComponent("subtitles.srt")
        List {
            Section {
                ShareLink(item: txt) { Label("Share transcript (.txt)", systemImage: "doc.text") }
                ShareLink(item: srt) { Label("Share subtitles for the whole video (.srt)", systemImage: "captions.bubble") }
            } footer: {
                Text(".srt files work with YouTube Studio, CapCut, Premiere, DaVinci Resolve and most video players.")
            }
            Section {
                if let transcript {
                    ForEach(Array(filtered(transcript).enumerated()), id: \.offset) { _, seg in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(formatTime(seg.start)).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
                            Text(seg.text).font(.subheadline).textSelection(.enabled)
                        }
                    }
                } else {
                    Text("No transcript yet.").foregroundStyle(Theme.muted)
                }
            }
        }
        .navigationTitle("Transcript")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "Search the transcript")
        .task {
            let url = folder.appendingPathComponent("transcript.json")
            transcript = await Task.detached {
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? JSONDecoder().decode(Transcript.self, from: data)
            }.value
            // Projects made before transcripts were exported get the files now.
            if let transcript, !FileManager.default.fileExists(atPath: txt.path) {
                try? Subtitles.transcriptText(transcript).write(to: txt, atomically: true, encoding: .utf8)
                try? Subtitles.srt(Subtitles.cues(words: transcript.words)).write(to: srt, atomically: true, encoding: .utf8)
            }
        }
    }

    private func filtered(_ t: Transcript) -> [Segment] {
        search.isEmpty ? t.segments : t.segments.filter { $0.text.localizedCaseInsensitiveContains(search) }
    }
}
