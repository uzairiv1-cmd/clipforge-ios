import Foundation

/// One caption state on screen: a few words, one of them highlighted.
public struct CaptionEvent: Hashable, Sendable {
    public var start: Double   // seconds from clip start
    public var end: Double
    public var words: [String]
    public var active: Int
}

public enum CaptionTimeline {
    /// Groups words into short lines (up to `maxWords`, breaking at pauses and punctuation)
    /// and emits one event per spoken word with that word highlighted.
    public static func events(words: [Word], clipStart: Double, clipEnd: Double,
                              maxWords: Int = 3, uppercase: Bool = true) -> [CaptionEvent] {
        let rel: [Word] = words
            .filter { $0.end > clipStart && $0.start < clipEnd }
            .map { w in
                Word(start: max(0, w.start - clipStart), end: min(clipEnd, w.end) - clipStart,
                     text: uppercase ? w.text.uppercased() : w.text)
            }
        var groups: [[Word]] = []
        var cur: [Word] = []
        for w in rel {
            if let last = cur.last {
                let gap = w.start - last.end
                let punct = last.text.last.map { ".?!,".contains($0) } ?? false
                if cur.count >= maxWords || gap > 0.6 || punct {
                    groups.append(cur)
                    cur = []
                }
            }
            cur.append(w)
        }
        if !cur.isEmpty { groups.append(cur) }

        var events: [CaptionEvent] = []
        for g in groups {
            let texts = g.map(\.text)
            for (i, w) in g.enumerated() {
                let end = i + 1 < g.count ? g[i + 1].start : w.end + 0.15
                if end > w.start {
                    events.append(CaptionEvent(start: w.start, end: end, words: texts, active: i))
                }
            }
        }
        return events
    }

    /// Index of the event showing at time `t`, if any.
    public static func index(in events: [CaptionEvent], at t: Double) -> Int? {
        var lo = 0
        var hi = events.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if events[mid].end <= t { lo = mid + 1 } else if events[mid].start > t { hi = mid - 1 } else { return mid }
        }
        return nil
    }
}
