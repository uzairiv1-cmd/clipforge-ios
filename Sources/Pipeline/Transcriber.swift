import AVFoundation
import Foundation
import Speech

enum TranscribeError: LocalizedError {
    case noAudio
    case language(String)
    case notAllowed

    var errorDescription: String? {
        switch self {
        case .noAudio: return "This video has no sound to transcribe."
        case .language(let id): return "On-device transcription doesn't support the language “\(id)”. Pick another in Settings."
        case .notAllowed: return "Speech recognition is turned off for ClipForge. Turn it on in Settings › Privacy & Security › Speech Recognition."
        }
    }
}

/// On-device speech-to-text with word timings (Apple's SpeechAnalyzer, iOS 26).
enum Transcriber {
    static func languageLocale(_ id: String) -> Locale {
        id.isEmpty ? Locale.current : Locale(identifier: id)
    }

    static func supportedLanguages() async -> [Locale] {
        await SpeechTranscriber.supportedLocales.sorted { $0.identifier < $1.identifier }
    }

    /// Writes the video's soundtrack to an .m4a file the speech engine can read.
    static func extractAudio(from video: URL, to out: URL) async throws {
        let asset = AVURLAsset(url: video)
        guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else { throw TranscribeError.noAudio }
        try? FileManager.default.removeItem(at: out)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw TranscribeError.noAudio
        }
        try await session.export(to: out, as: .m4a)
    }

    static func requestPermission() async throws {
        let status: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
        }
        if status == .denied || status == .restricted { throw TranscribeError.notAllowed }
    }

    static func transcribe(audio: URL, duration: Double, language: String,
                           progress: @escaping @Sendable (Double, String) -> Void) async throws -> Transcript {
        try await requestPermission()
        let wanted = languageLocale(language)
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) else {
            throw TranscribeError.language(wanted.identifier)
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: [.audioTimeRange])
        // The language model is downloaded once (needs internet the first time), then works offline.
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            progress(0, "Downloading the speech model for \(locale.identifier)")
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let file = try AVAudioFile(forReading: audio)

        let collector = Task { () throws -> [Word] in
            var words: [Word] = []
            for try await result in transcriber.results {
                for run in result.text.runs {
                    let piece = String(result.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !piece.isEmpty else { continue }
                    guard let range = run.audioTimeRange else {
                        // Untimed punctuation: attach it to the previous word.
                        if !words.isEmpty { words[words.count - 1].text += piece }
                        continue
                    }
                    let isPunctuation = piece.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) }
                    if isPunctuation, !words.isEmpty {
                        words[words.count - 1].text += piece
                    } else {
                        words.append(Word(start: range.start.seconds, end: range.end.seconds, text: piece))
                    }
                }
                if duration > 0 {
                    progress(min(1, result.range.end.seconds / duration), "Transcribing")
                }
            }
            return words
        }
        try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
        let words = try await collector.value
        return Transcript.build(words: words.sorted { $0.start < $1.start }, language: locale.identifier, duration: duration)
    }
}
