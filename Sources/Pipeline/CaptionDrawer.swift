import CoreGraphics
import CoreText
import Foundation

/// Draws one caption line (white words, black outline, the active word in yellow) with Core Text,
/// which is safe to use from the video renderer's background threads.
final class CaptionDrawer: @unchecked Sendable {
    let width: Int
    let fontSize: CGFloat
    private let lock = NSLock()
    private var cache: [Int: CGImage] = [:]

    static let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
    static let yellow = CGColor(red: 1, green: 0.9, blue: 0, alpha: 1)
    static let black = CGColor(red: 0, green: 0, blue: 0, alpha: 1)

    init(width: Int = 1080, fontSize: CGFloat = 86) {
        self.width = width
        self.fontSize = fontSize
    }

    /// Cached image for event `index`.
    func image(for event: CaptionEvent, index: Int) -> CGImage? {
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[index] { return hit }
        if cache.count > 64 { cache.removeAll() }
        let img = draw(event)
        cache[index] = img
        return img
    }

    /// `outline`: black stroke only (drawn first); otherwise the white/yellow letters (drawn on top).
    private func line(_ event: CaptionEvent, size: CGFloat, outline: Bool = false) -> CTLine {
        let font = CTFontCreateWithName("HelveticaNeue-CondensedBlack" as CFString, size, nil)
        let text = NSMutableAttributedString()
        for (i, word) in event.words.enumerated() {
            var attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): i == event.active ? Self.yellow : Self.white,
            ]
            if outline {
                // Stroke width is a percentage of the font size; positive means outline only.
                attrs[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = Self.black
                attrs[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = 16.0
            }
            text.append(NSAttributedString(string: (i > 0 ? " " : "") + word, attributes: attrs))
        }
        return CTLineCreateWithAttributedString(text)
    }

    private func draw(_ event: CaptionEvent) -> CGImage? {
        var size = fontSize
        var ln = line(event, size: size)
        let maxWidth = CGFloat(width) * 0.9
        var bounds = CTLineGetBoundsWithOptions(ln, [])
        if bounds.width > maxWidth {
            size = max(36, size * maxWidth / bounds.width)
            ln = line(event, size: size)
            bounds = CTLineGetBoundsWithOptions(ln, [])
        }
        let height = Int(size * 1.9)
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let origin = CGPoint(x: (CGFloat(width) - bounds.width) / 2 - bounds.minX,
                             y: (CGFloat(height) - bounds.height) / 2 - bounds.minY)
        ctx.setShadow(offset: CGSize(width: 0, height: -5), blur: 10, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.7))
        ctx.textPosition = origin
        CTLineDraw(line(event, size: size, outline: true), ctx)
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.textPosition = origin
        CTLineDraw(ln, ctx)
        return ctx.makeImage()
    }
}
