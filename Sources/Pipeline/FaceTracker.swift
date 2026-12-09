import AVFoundation
import Foundation
import Vision

/// Finds where the main face is, a few times a second, for the virtual camera.
enum FaceTracker {
    struct Track {
        var times: [Double]
        var xs: [Double?]      // face centre in upright source pixels
        var coverage: Double   // share of samples with a face
    }

    static func track(asset: AVAsset, start: Double, end: Double, sourceWidth: Double, fps: Double = 4) async throws -> Track {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        let tolerance = CMTime(seconds: 0.1, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        var times: [Double] = []
        var xs: [Double?] = []
        var hits = 0
        var previous: Double?
        var t = 0.0
        while start + t < end {
            try Task.checkCancellation()
            let time = CMTime(seconds: start + t, preferredTimescale: 600)
            var x: Double?
            if let image = try? await generator.image(at: time).image {
                let request = VNDetectFaceRectanglesRequest()
                try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                let faces = request.results ?? []
                // Biggest face wins; stay with the face we were on when sizes are close.
                let best = faces.max { a, b in
                    weight(a.boundingBox, previous) < weight(b.boundingBox, previous)
                }
                if let best {
                    hits += 1
                    previous = best.boundingBox.midX
                    x = Double(best.boundingBox.midX) * sourceWidth
                }
            }
            times.append(t)
            xs.append(x)
            t += 1 / fps
        }
        return Track(times: times, xs: xs, coverage: times.isEmpty ? 0 : Double(hits) / Double(times.count))
    }

    private static func weight(_ box: CGRect, _ previous: Double?) -> Double {
        let area = Double(box.width * box.height)
        guard let previous else { return area }
        return area - abs(Double(box.midX) - previous) * 0.05
    }
}
