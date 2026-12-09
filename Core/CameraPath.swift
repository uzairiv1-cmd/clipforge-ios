import Foundation

/// Turns noisy face detections into a steady virtual camera for 9:16 cropping.
public enum CameraPath {
    /// - Parameters:
    ///   - times: detection times (seconds from clip start)
    ///   - xs: face centre in source pixels, nil where no face was found
    ///   - frames: number of output frames
    ///   - fps: output frame rate
    ///   - sourceWidth: width of the (upright) source frame
    ///   - cropWidth: width of the crop window
    /// - Returns: left edge of the crop window for every frame
    public static func offsets(times: [Double], xs: [Double?], frames: Int, fps: Double,
                               sourceWidth: Double, cropWidth: Double) -> [Double] {
        let centered = (sourceWidth - cropWidth) / 2
        guard frames > 0 else { return [] }
        guard let firstKnown = xs.compactMap({ $0 }).first, times.count == xs.count, !times.isEmpty else {
            return Array(repeating: centered, count: frames)
        }
        // Hold the last known position through gaps.
        var filled: [Double] = []
        var last = firstKnown
        for x in xs {
            if let x { last = x }
            filled.append(last)
        }
        // Median of 5 removes one-off false detections.
        let k = 2
        let med: [Double] = filled.indices.map { i in
            let window = (max(0, i - k)...min(filled.count - 1, i + k)).map { filled[$0] }.sorted()
            return window[window.count / 2]
        }
        // Dead zone: only move when the subject drifts away from the middle.
        let dead = cropWidth * 0.12
        var cam: [Double] = []
        var cur = med[0]
        for v in med {
            if abs(v - cur) > dead { cur = v - (v > cur ? 1 : -1) * dead * 0.5 }
            cam.append(cur)
        }
        // Resample to the output frame rate, then ease (about a quarter-second time constant).
        let alpha = 1 - exp(-1 / (fps * 0.25))
        var out: [Double] = []
        out.reserveCapacity(frames)
        var s = interpolate(times, cam, at: 0)
        for f in 0..<frames {
            let v = interpolate(times, cam, at: Double(f) / fps)
            s += alpha * (v - s)
            out.append(min(max(s - cropWidth / 2, 0), max(sourceWidth - cropWidth, 0)))
        }
        return out
    }

    static func interpolate(_ xs: [Double], _ ys: [Double], at t: Double) -> Double {
        guard let firstX = xs.first, let lastX = xs.last else { return 0 }
        if t <= firstX { return ys[0] }
        if t >= lastX { return ys[ys.count - 1] }
        var lo = 0
        var hi = xs.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if xs[mid] <= t { lo = mid } else { hi = mid }
        }
        let span = xs[hi] - xs[lo]
        let f = span > 0 ? (t - xs[lo]) / span : 0
        return ys[lo] + (ys[hi] - ys[lo]) * f
    }
}
