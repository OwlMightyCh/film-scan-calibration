import CoreGraphics
import Foundation

/// Smoothing, spline and tick math of the RGB distribution histogram.
public enum HistogramMath {
    public static let defaultSigma = 1.5
    public static let curveHeightFraction = 0.86

    /// Normalised Gaussian kernel of radius ceil(4 * sigma).
    public static func gaussianKernel(sigma: Double = 1.5) -> [Double] {
        let radius = Int(ceil(4.0 * sigma))
        var k: [Double] = []
        k.reserveCapacity(2 * radius + 1)
        for i in -radius...radius {
            let x = Double(i)
            k.append(exp(-0.5 * pow(x / sigma, 2.0)))
        }
        let total = k.reduce(0, +)
        return total > 0 ? k.map { $0 / total } : k
    }

    /// Gaussian-smoothed bin counts, zero-padded at the ends like
    /// `np.convolve(counts, kernel, mode: "same")` for counts no shorter than the kernel.
    public static func gaussianSmoothed(_ counts: [Double], sigma: Double = 1.5) -> [Double] {
        let kernel = gaussianKernel(sigma: sigma)
        let n = counts.count
        guard n > 0 else { return [] }
        guard n >= kernel.count else {
            return counts.map { _ in 0.0 }
        }
        let radius = kernel.count / 2
        var out = [Double](repeating: 0.0, count: n)
        for i in 0..<n {
            var acc = 0.0
            for j in 0..<kernel.count {
                let src = i + j - radius
                if src >= 0 && src < n {
                    acc += counts[src] * kernel[j]
                }
            }
            out[i] = acc
        }
        return out
    }

    /// The plotted points of one channel: x across the plot, y from the square
    /// root of the count relative to the common peak.
    public static func curvePoints(
        counts: [Double],
        plot: CGRect,
        peak: Double
    ) -> [CGPoint] {
        let n = counts.count
        guard n > 0 else { return [] }
        let top = peak > 0 ? peak : 1.0
        let width = max(1, n)
        return counts.enumerated().map { idx, value in
            let x = Double(plot.minX) + (Double(idx) + 0.5) / Double(width) * Double(plot.width)
            let y = Double(plot.maxY)
                - max(0.0, value / top).squareRoot() * curveHeightFraction * Double(plot.height)
            return CGPoint(x: x, y: y)
        }
    }

    public struct CubicSegment: Equatable, Sendable {
        public let control1: CGPoint
        public let control2: CGPoint
        public let end: CGPoint

        public init(control1: CGPoint, control2: CGPoint, end: CGPoint) {
            self.control1 = control1
            self.control2 = control2
            self.end = end
        }
    }

    /// Fritsch-Carlson monotone cubic spline through points, so smoothed bins
    /// never overshoot below the baseline.
    public static func monotoneCubicSegments(
        points: [CGPoint],
        baselineY: Double
    ) -> [CubicSegment] {
        let n = points.count
        guard n >= 2 else { return [] }
        var dx = [Double](repeating: 0, count: n - 1)
        var dy = [Double](repeating: 0, count: n - 1)
        var slopes = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            dx[i] = Double(points[i + 1].x) - Double(points[i].x)
            dy[i] = Double(points[i + 1].y) - Double(points[i].y)
            slopes[i] = dx[i] > 1e-9 ? dy[i] / dx[i] : 0.0
        }
        var tangents = [Double](repeating: 0, count: n)
        tangents[0] = slopes[0]
        tangents[n - 1] = slopes[n - 2]
        for i in 1..<(n - 1) {
            if slopes[i - 1] * slopes[i] <= 0.0 {
                tangents[i] = 0.0
            } else {
                tangents[i] = 0.5 * (slopes[i - 1] + slopes[i])
            }
        }
        for i in 0..<(n - 1) {
            if abs(slopes[i]) < 1e-9 {
                tangents[i] = 0.0
                tangents[i + 1] = 0.0
            } else {
                let a = tangents[i] / slopes[i]
                let b = tangents[i + 1] / slopes[i]
                let h = (a * a + b * b).squareRoot()
                if h > 3.0 {
                    let s = 3.0 / h
                    tangents[i] = s * a * slopes[i]
                    tangents[i + 1] = s * b * slopes[i]
                }
            }
        }
        var segments: [CubicSegment] = []
        segments.reserveCapacity(n - 1)
        for i in 0..<(n - 1) {
            let step = dx[i] / 3.0
            let x0 = Double(points[i].x)
            let y0 = Double(points[i].y)
            let x1 = Double(points[i + 1].x)
            let y1 = Double(points[i + 1].y)
            let c1 = CGPoint(
                x: x0 + step,
                y: min(baselineY, y0 + tangents[i] * step)
            )
            let c2 = CGPoint(
                x: x1 - step,
                y: min(baselineY, y1 - tangents[i + 1] * step)
            )
            segments.append(CubicSegment(control1: c1, control2: c2, end: points[i + 1]))
        }
        return segments
    }

    // MARK: - Log-axis tick labels

    private static func formatLogValue(_ value: Double, digits: Int) -> String {
        var v = value
        if abs(v) < 0.5 * pow(10.0, Double(-digits)) { v = 0.0 }
        var text = String(format: "%.\(digits)f", v)
        if text.hasPrefix("-"), let parsed = Double(text), parsed == 0.0 {
            text.removeFirst()
        }
        return text
    }

    /// Three log-scale labels whose decimals come from the range; no negative zero.
    public static func formatLogTicks(_ ticks: [Double?]) -> [String] {
        if ticks.count != 3 || ticks.contains(where: { $0 == nil }) {
            return ["-", "-", "-"]
        }
        let values = ticks.map { $0 ?? 0.0 }
        var digits = 1
        while digits < 6 {
            let shown = values.map { formatLogValue($0, digits: digits) }
            if Set(shown).count == shown.count { break }
            digits += 1
        }
        let shown = values.map { formatLogValue($0, digits: digits) }
        return shown.map { $0 + " log" }
    }

    /// Bottom-axis labels from the histogram bins (first, middle and last edge).
    public static func logTickLabels(edges: [Double]) -> [String] {
        guard let first = edges.first, let last = edges.last else {
            return formatLogTicks([nil, nil, nil])
        }
        let ticks: [Double?] = [0.0, 0.5, 1.0].map { frac in
            let edge = first + (last - first) * frac
            return log10(max(edge, 1e-9))
        }
        return formatLogTicks(ticks)
    }
}
