import FilmScanCore
import SwiftUI

/// Smooth RGB distribution histogram: Gaussian-
/// smoothed bin counts drawn with a Fritsch-Carlson monotone cubic spline on the
/// common log-intensity axis, quartile guides and log ticks.
public struct RgbHistogramView: View {
    public var histograms: [String: [Double]]
    public var bins: [Double]
    public var state: String?
    public var pending: Bool
    public var height: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    public init(
        histograms: [String: [Double]] = [:],
        bins: [Double] = [],
        state: String? = nil,
        pending: Bool = false,
        height: CGFloat = 132
    ) {
        self.histograms = histograms
        self.bins = bins
        self.state = state
        self.pending = pending
        self.height = height
    }

    /// Convenience initialiser over a flow histogram payload
    /// (`{"histograms": {"R": [...], ...}, "bins": [...], "state": ...}`).
    public init(result: JSONValue?, pending: Bool = false, height: CGFloat = 132) {
        var parsed: [String: [Double]] = [:]
        var parsedBins: [Double] = []
        var parsedState: String?
        if let object = result?.object {
            if let hist = object["histograms"]?.object {
                for (key, value) in hist {
                    if let numbers = value.array {
                        parsed[key] = numbers.compactMap { $0.double }
                    }
                }
            }
            if let values = object["bins"]?.array {
                parsedBins = values.compactMap { $0.double }
            }
            parsedState = object["state"]?.string
        }
        self.init(
            histograms: parsed,
            bins: parsedBins,
            state: parsedState,
            pending: pending,
            height: height
        )
    }

    public var body: some View {
        let theme = Theme.resolved(mode: Theme.Mode.from(colorScheme))
        Canvas { context, size in
            draw(context: &context, size: size, theme: theme)
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("RGB intensity histogram")
    }

    private func channelKey(_ channel: String) -> String {
        switch channel {
        case "R": return "channel_r"
        case "G": return "channel_g"
        default: return "channel_b"
        }
    }

    private func channelTextKey(_ channel: String) -> String {
        switch channel {
        case "R": return "channel_r_text"
        case "G": return "channel_g_text"
        default: return "channel_b_text"
        }
    }

    private func draw(context: inout GraphicsContext, size: CGSize, theme: Theme) {
        let bounds = CGRect(origin: .zero, size: size)
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let boxPath = Path(roundedRect: r, cornerRadius: 4.0)
        let borderKey = state == "invalid" ? "status_error_border" : "border_default"
        context.fill(boxPath, with: .color(theme.color("bg_input")))
        context.stroke(boxPath, with: .color(theme.color(borderKey)), lineWidth: 1.0)

        let plot = CGRect(
            x: r.minX + 10.0,
            y: r.minY + 20.0,
            width: r.width - 20.0,
            height: r.height - 40.0
        )

        let guideColor = theme.color("border_subtle")
        for frac in [0.25, 0.5, 0.75] {
            var path = Path()
            let gx = plot.minX + plot.width * frac
            path.move(to: CGPoint(x: gx, y: plot.minY))
            path.addLine(to: CGPoint(x: gx, y: plot.maxY))
            context.stroke(path, with: .color(guideColor), lineWidth: 1.0)
        }
        var baseline = Path()
        baseline.move(to: CGPoint(x: plot.minX, y: plot.maxY))
        baseline.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
        context.stroke(baseline, with: .color(guideColor), lineWidth: 1.0)

        let noData = histograms.isEmpty || state == "invalid" || bins.isEmpty
        if noData {
            let message: String
            let messageColor: Color
            if pending {
                message = "Measuring\u{2026}"
                messageColor = theme.color("text_muted")
            } else if state == "invalid" {
                message = "Too few usable pixels to plot histogram"
                messageColor = theme.color("status_error_text")
            } else {
                message = "No measurement yet"
                messageColor = theme.color("text_muted")
            }
            context.draw(
                Text(message)
                    .font(.system(size: theme.fontSize("size_xs"), weight: .medium))
                    .foregroundStyle(messageColor),
                at: CGPoint(x: plot.midX, y: plot.midY),
                anchor: .center
            )
            context.draw(
                Text("R / G / B  no distribution")
                    .font(.system(size: 10.0, weight: .semibold))
                    .foregroundStyle(theme.color("text_muted")),
                at: CGPoint(x: r.minX + 10.0, y: r.minY + 3.0 + 7.0),
                anchor: .leading
            )
            return
        }

        var curves: [(String, [Double])] = []
        var peak = 0.0
        for channel in ["R", "G", "B"] {
            guard let counts = histograms[channel], !counts.isEmpty else { continue }
            curves.append((channel, counts))
            peak = max(peak, counts.max() ?? 0.0)
        }
        if peak <= 0 { peak = 1.0 }

        var drawn: [(String, Color, Path, Path)] = []
        for (channel, counts) in curves {
            let points = HistogramMath.curvePoints(counts: counts, plot: plot, peak: peak)
            guard let first = points.first, let last = points.last else { continue }
            let segments = HistogramMath.monotoneCubicSegments(
                points: points,
                baselineY: Double(plot.maxY)
            )
            var stroke = Path()
            stroke.move(to: first)
            for seg in segments {
                stroke.addCurve(to: seg.end, control1: seg.control1, control2: seg.control2)
            }
            var fill = Path()
            fill.move(to: CGPoint(x: first.x, y: plot.maxY))
            fill.addLine(to: first)
            for seg in segments {
                fill.addCurve(to: seg.end, control1: seg.control1, control2: seg.control2)
            }
            fill.addLine(to: CGPoint(x: last.x, y: plot.maxY))
            fill.closeSubpath()
            drawn.append((channel, theme.color(channelKey(channel)), fill, stroke))
        }

        for (_, color, fill, _) in drawn {
            let gradient = Gradient(colors: [
                color.opacity(46.0 / 255.0),
                color.opacity(6.0 / 255.0),
            ])
            context.fill(
                fill,
                with: .linearGradient(
                    gradient,
                    startPoint: CGPoint(x: 0, y: plot.minY),
                    endPoint: CGPoint(x: 0, y: plot.maxY)
                )
            )
        }
        for (_, color, _, stroke) in drawn {
            context.stroke(
                stroke,
                with: .color(color),
                style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round)
            )
        }

        for (index, channel) in ["R", "G", "B"].enumerated() {
            let lx = r.minX + 10.0 + CGFloat(index) * 18.0
            context.draw(
                Text(channel)
                    .font(.system(size: 10.0, weight: .semibold))
                    .foregroundStyle(theme.color(channelTextKey(channel))),
                at: CGPoint(x: lx, y: r.minY + 3.0 + 7.0),
                anchor: .leading
            )
        }

        let labels = HistogramMath.logTickLabels(edges: bins)
        let tickColor = theme.color("text_muted")
        let tickFont = Font.system(size: 10.0).monospacedDigit()
        let positions: [(CGFloat, UnitPoint)] = [
            (0.0, .leading),
            (0.5, .center),
            (1.0, .trailing),
        ]
        for (index, entry) in positions.enumerated() where index < labels.count {
            let tx = plot.minX + entry.0 * plot.width
            context.draw(
                Text(labels[index])
                    .font(tickFont)
                    .foregroundStyle(tickColor),
                at: CGPoint(x: tx, y: plot.maxY + 2.0 + 7.0),
                anchor: entry.1
            )
        }
    }
}
