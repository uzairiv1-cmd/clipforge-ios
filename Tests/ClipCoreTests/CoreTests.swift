import XCTest
@testable import ClipCore

final class CoreTests: XCTestCase {
    /// 10 sentences of 8 words, 0.4s per word, 0.6s pause between sentences.
    func sampleWords() -> [Word] {
        var words: [Word] = []
        var t = 0.5
        let sentences = [
            "Why do most startups fail in year one?", "The truth is nobody talks about cash flow.",
            "I lost a million dollars on my first company.", "Here is the biggest mistake founders make today.",
            "They hire too fast and burn the money.", "So what should you actually do instead now?",
            "Stay small until it really starts to hurt.", "That is the secret nobody talks about here.",
            "Let me tell you a crazy story now.", "We almost went bankrupt twice that same year.",
        ]
        for s in sentences {
            for w in s.split(separator: " ") {
                words.append(Word(start: t, end: t + 0.35, text: String(w)))
                t += 0.4
            }
            t += 0.6
        }
        return words
    }

    func testBuildSplitsSentences() {
        let tr = Transcript.build(words: sampleWords(), language: "en", duration: 60)
        XCTAssertEqual(tr.segments.count, 10)
        XCTAssertTrue(tr.segments[0].text.hasSuffix("?"))
        XCTAssertEqual(tr.words.count, sampleWords().count)
    }

    func testHeuristicPicksNonOverlappingWindowsInRange() {
        let tr = Transcript.build(words: sampleWords(), language: "en", duration: 60)
        let picks = Heuristic.pick(Heuristic.candidates(tr, minLen: 8, maxLen: 15), count: 3)
        XCTAssertFalse(picks.isEmpty)
        for (i, a) in picks.enumerated() {
            XCTAssertGreaterThanOrEqual(a.duration, 8)
            XCTAssertLessThanOrEqual(a.duration, 15)
            for b in picks[(i + 1)...] { XCTAssertFalse(a.overlaps(b)) }
        }
    }

    func testSnapLandsOnWordEdges() {
        let tr = Transcript.build(words: sampleWords(), language: "en", duration: 60)
        let c = Heuristic.snap(ClipCandidate(start: 0.7, end: 4.1, title: "x"), to: tr, pad: 0)
        XCTAssertTrue(tr.words.contains { $0.start == c.start })
        XCTAssertTrue(tr.words.contains { $0.end == c.end })
    }

    func testCameraHoldsStillAndFollows() {
        let times = stride(from: 0.0, to: 10.0, by: 0.25).map { $0 }
        var xs: [Double?] = times.map { $0 < 5 ? 500 : 1400 }
        xs[10] = nil
        xs[12] = 1800 // one false detection
        let path = CameraPath.offsets(times: times, xs: xs, frames: 300, fps: 30, sourceWidth: 1920, cropWidth: 606)
        XCTAssertEqual(path.count, 300)
        let steady = Array(path[30..<140])
        XCTAssertEqual(steady.max()! - steady.min()!, 0, accuracy: 0.5)
        XCTAssertGreaterThan(path[299], 900)
        XCTAssertTrue(path.allSatisfy { $0 >= 0 && $0 <= 1920 - 606 })
    }

    func testCameraCentersWithoutFaces() {
        let path = CameraPath.offsets(times: [0, 1], xs: [nil, nil], frames: 10, fps: 30, sourceWidth: 1920, cropWidth: 606)
        XCTAssertEqual(path, Array(repeating: 657, count: 10))
    }

    func testCaptionEvents() {
        let words = sampleWords()
        let ev = CaptionTimeline.events(words: words, clipStart: 0.5, clipEnd: 4.0)
        XCTAssertFalse(ev.isEmpty)
        XCTAssertEqual(ev[0].start, 0, accuracy: 0.001)
        XCTAssertEqual(ev[0].words, ["WHY", "DO", "MOST"])
        XCTAssertTrue(ev.allSatisfy { $0.words.count <= 3 && $0.end > $0.start })
        XCTAssertEqual(CaptionTimeline.index(in: ev, at: 0.1), 0)
        XCTAssertNil(CaptionTimeline.index(in: ev, at: 100))
    }
}

final class LinkAndSubtitleTests: XCTestCase {
    func testDropboxGetsRawDownload() throws {
        let url = try LinkRules.downloadURL(for: "https://www.dropbox.com/scl/fi/abc/talk.mp4?rlkey=x&dl=0")
        XCTAssertTrue(url.absoluteString.contains("dl=1"))
        XCTAssertFalse(url.absoluteString.contains("dl=0"))
        XCTAssertTrue(url.absoluteString.contains("rlkey=x"))
    }

    func testGoogleDriveBecomesDirect() throws {
        let url = try LinkRules.downloadURL(for: "https://drive.google.com/file/d/1AbC_dEf/view?usp=sharing")
        XCTAssertEqual(url.host, "drive.usercontent.google.com")
        XCTAssertTrue(url.absoluteString.contains("id=1AbC_dEf"))
    }

    func testPlainLinkAndMissingScheme() throws {
        XCTAssertEqual(try LinkRules.downloadURL(for: "  example.com/a/talk.mp4 ").absoluteString, "https://example.com/a/talk.mp4")
        XCTAssertThrowsError(try LinkRules.downloadURL(for: "hello"))
    }

    func testStreamingSitesExplained() {
        XCTAssertThrowsError(try LinkRules.downloadURL(for: "https://youtu.be/abc")) { error in
            XCTAssertEqual(error as? LinkRules.Problem, .streamingSite("YouTube"))
        }
        XCTAssertThrowsError(try LinkRules.downloadURL(for: "https://m.youtube.com/watch?v=x"))
        XCTAssertThrowsError(try LinkRules.downloadURL(for: "https://www.tiktok.com/@a/video/1"))
    }

    func testSrt() {
        let words = [
            Word(start: 10.0, end: 10.4, text: "Hello"), Word(start: 10.5, end: 10.9, text: "there."),
            Word(start: 12.0, end: 12.5, text: "Second"), Word(start: 12.6, end: 13.0, text: "line"),
        ]
        let cues = Subtitles.cues(words: words, from: 10)
        XCTAssertEqual(cues.map(\.text), ["Hello there.", "Second line"])
        XCTAssertEqual(cues[0].start, 0, accuracy: 0.001)
        let srt = Subtitles.srt(cues)
        XCTAssertTrue(srt.hasPrefix("1\n00:00:00,000 --> 00:00:00,900\nHello there.\n"))
        XCTAssertTrue(srt.contains("2\n00:00:02,000 --> 00:00:03,000\nSecond line"))
    }

    func testLongCueBecomesTwoLines() {
        let text = "Why do most startups fail in their first year of business?"
        let wrapped = Subtitles.twoLines(text)
        let lines = wrapped.split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines.allSatisfy { $0.count <= 42 })
        XCTAssertEqual(wrapped.replacingOccurrences(of: "\n", with: " "), text)
    }
}

final class PairLinkTests: XCTestCase {
    func testParsesTheDesktopQRCode() {
        let url = URL(string: "clipforge://pair?host=192.168.1.20%3A8000&token=abc_DEF-123&name=Gaming%20PC")!
        XCTAssertEqual(PairLink.parse(url), PairLink(host: "192.168.1.20:8000", token: "abc_DEF-123", name: "Gaming PC"))
    }

    func testRejectsOtherLinks() {
        XCTAssertNil(PairLink.parse(URL(string: "https://example.com/pair?host=1.2.3.4&token=x")!))
        XCTAssertNil(PairLink.parse(URL(string: "clipforge://pair?host=192.168.1.20:8000")!))
        XCTAssertNil(PairLink.parse(URL(string: "clipforge://pair?host=&token=abc")!))
    }

    func testTypedAddresses() {
        XCTAssertEqual(PairLink.normalizeHost("192.168.1.20"), "192.168.1.20:8000")
        XCTAssertEqual(PairLink.normalizeHost(" http://192.168.1.20:8123/ "), "192.168.1.20:8123")
        XCTAssertNil(PairLink.normalizeHost("192.168.1.20:99999"))
        XCTAssertNil(PairLink.normalizeHost("not an address"))
        XCTAssertNil(PairLink.normalizeHost(""))
    }

    func testCloudAddresses() {
        let url = URL(string: "clipforge://pair?host=https%3A%2F%2Fbrave-fox-123.trycloudflare.com&token=abc&name=Cloud")!
        let link = PairLink.parse(url)
        XCTAssertEqual(link, PairLink(host: "https://brave-fox-123.trycloudflare.com", token: "abc", name: "Cloud"))
        XCTAssertEqual(link?.isCloud, true)
        XCTAssertEqual(link?.baseURL.absoluteString, "https://brave-fox-123.trycloudflare.com")
        XCTAssertEqual(PairLink.normalizeHost("Brave-Fox-123.trycloudflare.com/"), "https://brave-fox-123.trycloudflare.com")
        XCTAssertNil(PairLink.normalizeHost("https://evil.com/path"))
        let home = PairLink(host: "192.168.1.20:8000", token: "t")
        XCTAssertFalse(home.isCloud)
        XCTAssertEqual(home.baseURL.absoluteString, "http://192.168.1.20:8000")
    }
}
