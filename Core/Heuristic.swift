import Foundation

/// Offline scorer: finds sentence-aligned windows with dense speech and attention-grabbing words.
public enum Heuristic {
    static let hookWords: Set<String> = [
        "never", "always", "secret", "mistake", "truth", "actually", "crazy", "insane", "biggest", "worst",
        "best", "why", "how", "nobody", "everyone", "money", "million", "billion", "love", "hate", "fail",
        "failed", "wrong", "stop", "must", "need", "shocking", "honestly", "imagine", "problem", "story",
    ]

    static func hookCount(_ text: String) -> Int {
        text.lowercased()
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { hookWords.contains($0) }
            .count
    }

    /// All candidate windows, best first (they may overlap).
    public static func candidates(_ transcript: Transcript, minLen: Double, maxLen: Double) -> [ClipCandidate] {
        let segs = transcript.segments
        guard !segs.isEmpty, maxLen > minLen else { return [] }
        let target = (minLen + maxLen) / 2
        var out: [ClipCandidate] = []
        for i in segs.indices {
            let first = segs[i]
            var j = i
            var parts: [String] = []
            while j < segs.count, segs[j].end - first.start <= maxLen {
                parts.append(segs[j].text)
                j += 1
            }
            guard j > i else { continue }
            let end = segs[j - 1].end
            let dur = end - first.start
            guard dur >= minLen else { continue }
            let text = parts.joined(separator: " ")
            let words = Double(text.split(separator: " ").count)
            let wps = words / max(dur, 1)
            let hooks = Double(hookCount(text))
            let opener = first.text
            var score = min(wps / 3.0, 1.0) * 40
            score += min(hooks / 6, 1.0) * 30
            score += (opener.contains("?") || opener.contains("!")) ? 10 : 0
            score += hookCount(opener) > 0 ? 10 : 0
            score += 10 - min(abs(dur - target) / target * 10, 10)
            out.append(ClipCandidate(
                start: first.start, end: end, title: String(opener.prefix(60)), hook: opener,
                reason: "Picked by the offline scorer: dense speech and strong words.", score: Int(min(score, 99))
            ))
        }
        return out.sorted { $0.score > $1.score }
    }

    /// The best `count` windows that don't overlap.
    public static func pick(_ candidates: [ClipCandidate], count: Int) -> [ClipCandidate] {
        var chosen: [ClipCandidate] = []
        for c in candidates.sorted(by: { $0.score > $1.score }) where !chosen.contains(where: { $0.overlaps(c) }) {
            chosen.append(c)
            if chosen.count >= count { break }
        }
        return chosen
    }

    /// Moves clip edges onto real word boundaries, so no word is cut in half, plus a little padding.
    public static func snap(_ clip: ClipCandidate, to transcript: Transcript, pad: Double = 0.15) -> ClipCandidate {
        var c = clip
        let words = transcript.words
        if let first = words.first(where: { $0.start >= c.start - 0.5 }) { c.start = first.start }
        if let last = words.last(where: { $0.end <= c.end + 0.5 }) { c.end = last.end }
        c.start = max(0, c.start - pad)
        c.end = transcript.duration > 0 ? min(transcript.duration, c.end + pad) : c.end + pad
        return c
    }
}
