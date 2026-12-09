import Foundation

/// One spoken word with its position in the source video, in seconds.
public struct Word: Codable, Hashable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String

    public init(start: Double, end: Double, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

/// A sentence-like run of words.
public struct Segment: Codable, Hashable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String
    public var words: [Word]

    public init(words: [Word]) {
        self.words = words
        start = words.first?.start ?? 0
        end = words.last?.end ?? 0
        text = words.map(\.text).joined(separator: " ")
    }
}

public struct Transcript: Codable, Sendable {
    public var language: String
    public var duration: Double
    public var segments: [Segment]

    public init(language: String, duration: Double, segments: [Segment]) {
        self.language = language
        self.duration = duration
        self.segments = segments
    }

    public var words: [Word] { segments.flatMap(\.words) }

    public func words(from start: Double, to end: Double) -> [Word] {
        words.filter { $0.end > start && $0.start < end }
    }

    /// Splits a flat word list into sentences: at . ? ! , at pauses over a second, or every 40 words.
    public static func build(words: [Word], language: String, duration: Double) -> Transcript {
        var segments: [Segment] = []
        var current: [Word] = []
        for word in words {
            if let last = current.last, word.start - last.end > 1.0 || current.count >= 40 {
                segments.append(Segment(words: current))
                current = []
            }
            current.append(word)
            if let ch = word.text.last, ".?!".contains(ch) {
                segments.append(Segment(words: current))
                current = []
            }
        }
        if !current.isEmpty { segments.append(Segment(words: current)) }
        return Transcript(language: language, duration: duration, segments: segments)
    }
}

public enum ReframeMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto, face, center, fit

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .auto: return "Auto"
        case .face: return "Follow face"
        case .center: return "Center crop"
        case .fit: return "Fit + blur"
        }
    }
}

/// A moment picked for a short, before rendering.
public struct ClipCandidate: Codable, Hashable, Sendable {
    public var start: Double
    public var end: Double
    public var title: String
    public var hook: String
    public var reason: String
    public var score: Int
    public var hashtags: [String]

    public init(start: Double, end: Double, title: String, hook: String = "", reason: String = "",
                score: Int = 50, hashtags: [String] = []) {
        self.start = start
        self.end = end
        self.title = title
        self.hook = hook
        self.reason = reason
        self.score = score
        self.hashtags = hashtags
    }

    public var duration: Double { end - start }

    public func overlaps(_ other: ClipCandidate) -> Bool {
        !(end <= other.start || start >= other.end)
    }
}

public func formatTime(_ t: Double) -> String {
    let total = max(0, t)
    let h = Int(total) / 3600
    let m = (Int(total) % 3600) / 60
    let s = total - Double(h * 3600 + m * 60)
    if h > 0 { return String(format: "%d:%02d:%04.1f", h, m, s) }
    return String(format: "%d:%04.1f", m, s)
}
