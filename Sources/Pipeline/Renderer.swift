import AVFoundation
import CoreImage
import Foundation
import ImageIO

enum RenderError: LocalizedError {
    case noVideo
    case export(String)

    var errorDescription: String? {
        switch self {
        case .noVideo: return "The file has no video track."
        case .export(let m): return "Couldn't save the clip: \(m)"
        }
    }
}

/// Builds one 1080×1920 clip: cut, reframe (moving crop or blurred fit), burn in captions.
enum Renderer {
    static let outSize = CGSize(width: 1080, height: 1920)
    static let fps: Double = 30

    struct SourceGeometry {
        var natural: CGSize
        var upright: CGSize
        var orientation: CGImagePropertyOrientation
    }

    static func geometry(of track: AVAssetTrack) async throws -> SourceGeometry {
        let natural = try await track.load(.naturalSize)
        let t = try await track.load(.preferredTransform)
        let rect = CGRect(origin: .zero, size: natural).applying(t)
        let upright = CGSize(width: abs(rect.width), height: abs(rect.height))
        let orientation: CGImagePropertyOrientation
        if t.b == 1 && t.c == -1 { orientation = .right }
        else if t.b == -1 && t.c == 1 { orientation = .left }
        else if t.a == -1 && t.d == -1 { orientation = .down }
        else { orientation = .up }
        return SourceGeometry(natural: natural, upright: upright, orientation: orientation)
    }

    /// - Parameter cropOffsets: left edge of the crop window per output frame (upright pixels); nil = fit mode.
    static func render(source: URL, start: Double, end: Double, cropOffsets: [Double]?,
                       captions: [CaptionEvent], output: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw RenderError.noVideo }
        let audio = try await asset.loadTracks(withMediaType: .audio).first
        let geo = try await geometry(of: video)

        let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                end: CMTime(seconds: end, preferredTimescale: 600))
        let comp = AVMutableComposition()
        guard let cv = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw RenderError.noVideo
        }
        try cv.insertTimeRange(range, of: video, at: .zero)
        cv.preferredTransform = try await video.load(.preferredTransform)
        if let audio, let ca = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try ca.insertTimeRange(range, of: audio, at: .zero)
        }

        let frame = FrameComposer(geometry: geo, cropOffsets: cropOffsets, captions: captions)
        let composition = try await AVMutableVideoComposition.videoComposition(with: comp) { request in
            let image = frame.compose(request.sourceImage, at: request.compositionTime.seconds)
            request.finish(with: image, context: frame.context)
        }
        composition.renderSize = outSize
        composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))

        try? FileManager.default.removeItem(at: output)
        guard let export = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetHighestQuality) else {
            throw RenderError.export("no export session")
        }
        export.videoComposition = composition
        do {
            try await export.export(to: output, as: .mp4)
        } catch {
            throw RenderError.export(error.localizedDescription)
        }
    }

    static func thumbnail(of video: URL, at seconds: Double, to out: URL) async throws {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 360, height: 640)
        let image = try await gen.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, "public.jpeg" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        CGImageDestinationFinalize(dest)
    }
}

/// Per-frame drawing, called by AVFoundation on its own threads.
final class FrameComposer: @unchecked Sendable {
    let context = CIContext(options: [.cacheIntermediates: false])
    let geo: Renderer.SourceGeometry
    let offsets: [Double]?
    let captions: [CaptionEvent]
    let drawer = CaptionDrawer()
    let out = Renderer.outSize

    init(geometry: Renderer.SourceGeometry, cropOffsets: [Double]?, captions: [CaptionEvent]) {
        geo = geometry
        offsets = cropOffsets
        self.captions = captions
    }

    /// Makes the source image upright and moves it to the origin, whatever AVFoundation hands us.
    private func upright(_ src: CIImage) -> CIImage {
        var img = src
        let e = img.extent.size
        let swapped = abs(e.width - geo.upright.width) > 2 && abs(e.width - geo.upright.height) <= 2
        // Portrait phone videos are stored sideways; rotate them if they arrive that way.
        if swapped {
            img = img.oriented(geo.orientation)
        }
        return img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
    }

    func compose(_ source: CIImage, at t: Double) -> CIImage {
        let img = upright(source)
        let w = img.extent.width
        let h = img.extent.height
        let base: CIImage

        if let offsets, !offsets.isEmpty, w / h > out.width / out.height {
            let cropW = (h * out.width / out.height).rounded()
            let i = min(max(Int(t * Renderer.fps), 0), offsets.count - 1)
            let x = min(max(CGFloat(offsets[i]), 0), w - cropW)
            let scale = out.height / h
            base = img.cropped(to: CGRect(x: x, y: 0, width: cropW, height: h))
                .transformed(by: CGAffineTransform(translationX: -x, y: 0).concatenating(CGAffineTransform(scaleX: scale, y: scale)))
        } else {
            let canvas = CGRect(origin: .zero, size: out)
            let fill = max(out.width / w, out.height / h)
            let bg = img.transformed(by: CGAffineTransform(scaleX: fill, y: fill))
            let bgCentered = bg.transformed(by: CGAffineTransform(translationX: (out.width - bg.extent.width) / 2,
                                                                  y: (out.height - bg.extent.height) / 2))
            let blurred = bgCentered.clampedToExtent()
                .applyingGaussianBlur(sigma: 40)
                .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -0.7])
                .cropped(to: canvas)
            let fit = min(out.width / w, out.height / h)
            let fg = img.transformed(by: CGAffineTransform(scaleX: fit, y: fit))
            let fgCentered = fg.transformed(by: CGAffineTransform(translationX: (out.width - fg.extent.width) / 2,
                                                                  y: (out.height - fg.extent.height) / 2))
            base = fgCentered.composited(over: blurred)
        }

        var result = base.cropped(to: CGRect(origin: .zero, size: out))
        if let idx = CaptionTimeline.index(in: captions, at: t), let cg = drawer.image(for: captions[idx], index: idx) {
            // Lower third, clear of the platform's own buttons at the very bottom.
            let caption = CIImage(cgImage: cg).transformed(by: CGAffineTransform(translationX: 0, y: 480))
            result = caption.composited(over: result)
        }
        return result
    }
}
