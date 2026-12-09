import Foundation

/// Subtitle files (.srt) and plain transcripts from word timings.
public enum Subtitles {
    public struct Cue: Equatable, Sendable {
        public var start: Double
        public var end: Double
        public var text: String
    }

    /// Breaks a long cue into two balanced lines at a space.
    static func twoLines(_ text: String, line: Int = 42) -> String {
        guard text.count > line else { return text }
        let chars = Array(text)
        let spaces = chars.indices.filter { chars[$0] == " " }
        guard let mid = spaces.min(by: { abs(Double($0) - Double(chars.count) / 2) < abs(Double($1) - Double(chars.count) / 2) }) else {
            return text
        }
        return String(chars[..<mid]) + "\n" + String(chars[(mid + 1)...])
    }

    /// Readable cues (up to two lines of about 42 characters): split at sentence ends, pauses,
    /// length or 6 seconds. Times are made relative to `from`.
    public static func cues(words: [Word], from: Double = 0, to: Double = .infinity,
                            maxChars: Int = 84, maxDuration: Double = 6) -> [Cue] {
        let inRange = words.filter { $0.end > from && $0.start < to }
        var cues: [Cue] = []
        var cur: [Word] = []
        func flush() {
            guard let first = cur.first, let last = cur.last else { return }
            cues.append(Cue(start: max(0, first.start - from), end: min(to, last.end) - from,
                            text: twoLines(cur.map(\.text).joined(separator: " "))))
            cur = []
        }
        for w in inRange {
            if let first = cur.first, let last = cur.last {
                let length = cur.map(\.text.count).reduce(0, +) + cur.count + w.text.count
                if length > maxChars || w.end - first.start > maxDuration || w.start - last.end > 0.8 { flush() }
            }
            cur.append(w)
            if let ch = w.text.last, ".?!".contains(ch) { flush() }
        }
        flush()
        // Never let a cue run into the next one.
        for i in cues.indices.dropLast() where cues[i].end > cues[i + 1].start {
            cues[i].end = cues[i + 1].start
        }
        return cues
    }

    public static func srt(_ cues: [Cue]) -> String {
        cues.enumerated().map { i, c in
            "\(i + 1)\n\(timestamp(c.start)) --> \(timestamp(c.end))\n\(c.text)\n"
        }.joined(separator: "\n")
    }

    static func timestamp(_ t: Double) -> String {
        let ms = Int((max(0, t) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
    }

    /// Plain text with a timestamp per sentence, for reading or pasting into a description.
    public static func transcriptText(_ transcript: Transcript) -> String {
        transcript.segments.map { "[\(formatTime($0.start))] \($0.text)" }.joined(separator: "\n")
    }
}
