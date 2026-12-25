import CoreGraphics
import Foundation

/// Zoom mode shared by the canvases. `percent` is relative to the fitted size (100 = fit).
public enum CanvasZoom: Equatable, Sendable {
    case fit
    case actual
    case percent(Double)
}

/// State reported by a canvas whenever its zoom changes.
public struct CanvasZoomState: Equatable, Sendable {
    public let zoom: CanvasZoom
    public let label: String
    public let effectivePercent: Int?
    public let actual: Bool
    public let isFit: Bool

    public init(
        zoom: CanvasZoom,
        label: String,
        effectivePercent: Int?,
        actual: Bool,
        isFit: Bool
    ) {
        self.zoom = zoom
        self.label = label
        self.effectivePercent = effectivePercent
        self.actual = actual
        self.isFit = isFit
    }
}

/// One context-menu entry a canvas can show; the owning view decides titles, rules and actions.
public struct CanvasMenuItem {
    public let title: String
    public let isEnabled: Bool
    public let isSeparator: Bool
    public let action: () -> Void

    public init(title: String, isEnabled: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.isEnabled = isEnabled
        self.isSeparator = false
        self.action = action
    }

    private init(separator: Bool) {
        self.title = ""
        self.isEnabled = false
        self.isSeparator = separator
        self.action = {}
    }

    public static func separator() -> CanvasMenuItem {
        CanvasMenuItem(separator: true)
    }
}

public enum CanvasMath {
    /// Python's round(): ties go to the even neighbour.
    public static func roundHalfEven(_ value: Double) -> Double {
        guard value.isFinite else { return value }
        let lower = floor(value)
        let diff = value - lower
        if diff < 0.5 { return lower }
        if diff > 0.5 { return lower + 1 }
        let half = lower / 2.0
        let isEven = half == floor(half)
        return isEven ? lower : lower + 1
    }

    /// The whole source frame fitted inside the well with its aspect kept.
    public static func fitRect(well: CGRect, sourceWidth: Double, sourceHeight: Double) -> CGRect {
        guard sourceWidth > 0, sourceHeight > 0 else { return well }
        let scale = min(well.width / sourceWidth, well.height / sourceHeight)
        let dw = sourceWidth * scale
        let dh = sourceHeight * scale
        return CGRect(
            x: well.midX - dw / 2.0,
            y: well.midY - dh / 2.0,
            width: dw,
            height: dh
        )
    }
}

// MARK: - Measure canvas

/// Geometry and hit rules of the anchor rectangle canvas.
public enum MeasureGeometry {
    public static let padX = 26.0
    public static let padTop = 20.0
    public static let padBottom = 20.0
    public static let handleSize = 8.0
    public static let handlePick = 8.0
    public static let zoomMin = 10.0
    public static let zoomMax = 800.0
    public static let zoomStep = 25.0

    public struct Display: Equatable, Sendable {
        public let rect: CGRect
        public let scale: Double

        public init(rect: CGRect, scale: Double) {
            self.rect = rect
            self.scale = scale
        }
    }

    public enum Handle: Int, CaseIterable, Sendable {
        case nw, n, ne, e, se, s, sw, w
    }

    public enum HitMode: Equatable, Sendable {
        case handle(Handle)
        case move
        case new
    }

    public static func displayGeometry(
        viewSize: CGSize,
        previewSize: CGSize,
        zoom: Double = 100.0,
        pan: CGPoint = .zero
    ) -> Display {
        let ww = Double(viewSize.width)
        let wh = Double(viewSize.height)
        let pw = max(1.0, Double(previewSize.width))
        let ph = max(1.0, Double(previewSize.height))
        let avail = CGRect(
            x: padX,
            y: padTop,
            width: max(10.0, ww - 2.0 * padX),
            height: max(10.0, wh - padTop - padBottom)
        )
        let fit = min(avail.width / pw, avail.height / ph)
        let scale = fit * max(0.01, zoom) / 100.0
        let dw = pw * scale
        let dh = ph * scale
        let left = avail.minX + avail.width / 2.0 - dw / 2.0 + Double(pan.x)
        let top = avail.minY + avail.height / 2.0 - dh / 2.0 + Double(pan.y)
        return Display(rect: CGRect(x: left, y: top, width: dw, height: dh), scale: scale)
    }

    /// Maps one device-pixel point to full-resolution image coordinates, clamped
    /// to the image.
    public static func widgetToImage(
        devicePoint: CGPoint,
        viewSize: CGSize,
        previewSize: CGSize,
        imageSize: CGSize,
        zoom: Double = 100.0,
        pan: CGPoint = .zero,
        backingScale: Double = 1.0,
        step: Int = 1
    ) -> CGPoint {
        let ratio = backingScale > 0 ? backingScale : 1.0
        let lx = Double(devicePoint.x) / ratio
        let ly = Double(devicePoint.y) / ratio
        let d = displayGeometry(viewSize: viewSize, previewSize: previewSize, zoom: zoom, pan: pan)
        let px = (lx - d.rect.minX) / d.scale
        let py = (ly - d.rect.minY) / d.scale
        let ix = px * Double(step)
        let iy = py * Double(step)
        let maxX = Double(imageSize.width)
        let maxY = Double(imageSize.height)
        return CGPoint(x: min(max(0.0, ix), maxX), y: min(max(0.0, iy), maxY))
    }

    /// Maps one logical view point to full-resolution image coordinates.
    public static func imagePoint(
        logicalPoint: CGPoint,
        viewSize: CGSize,
        previewSize: CGSize,
        imageSize: CGSize,
        zoom: Double = 100.0,
        pan: CGPoint = .zero,
        step: Int = 1
    ) -> CGPoint {
        widgetToImage(
            devicePoint: logicalPoint,
            viewSize: viewSize,
            previewSize: previewSize,
            imageSize: imageSize,
            zoom: zoom,
            pan: pan,
            backingScale: 1.0,
            step: step
        )
    }

    public static func imageToWidget(
        imagePoint: CGPoint,
        display: Display,
        step: Int
    ) -> CGPoint {
        let s = Double(max(1, step))
        return CGPoint(
            x: display.rect.minX + (Double(imagePoint.x) / s) * display.scale,
            y: display.rect.minY + (Double(imagePoint.y) / s) * display.scale
        )
    }

    /// The eight handle centres of a widget-space rectangle: nw, n, ne, e, se, s, sw, w.
    public static func handlePoints(in roi: CGRect) -> [CGPoint] {
        let cx = roi.midX
        let cy = roi.midY
        return [
            CGPoint(x: roi.minX, y: roi.minY),
            CGPoint(x: cx, y: roi.minY),
            CGPoint(x: roi.maxX, y: roi.minY),
            CGPoint(x: roi.maxX, y: cy),
            CGPoint(x: roi.maxX, y: roi.maxY),
            CGPoint(x: cx, y: roi.maxY),
            CGPoint(x: roi.minX, y: roi.maxY),
            CGPoint(x: roi.minX, y: cy),
        ]
    }

    /// Hit test in logical view coordinates: a handle within 8 pt of its centre
    /// wins (in nw…w order), then inside the rectangle is a move, else a new box.
    public static func hitMode(point: CGPoint, roi: CGRect?) -> HitMode {
        guard let roi else { return .new }
        let handles = handlePoints(in: roi)
        for (index, handle) in Handle.allCases.enumerated() {
            let p = handles[index]
            if abs(Double(point.x - p.x)) <= handlePick && abs(Double(point.y - p.y)) <= handlePick {
                return .handle(handle)
            }
        }
        if roi.contains(point) { return .move }
        return .new
    }

    public static func widgetRoi(box: CGRect, display: Display, step: Int) -> CGRect {
        let p0 = imageToWidget(imagePoint: CGPoint(x: box.minX, y: box.minY), display: display, step: step)
        let p1 = imageToWidget(imagePoint: CGPoint(x: box.maxX, y: box.maxY), display: display, step: step)
        return CGRect(
            x: p0.x,
            y: p0.y,
            width: max(1.0, p1.x - p0.x),
            height: max(1.0, p1.y - p0.y)
        )
    }

    /// Zoom percent (relative to fit) at which one preview pixel is one device pixel.
    public static func actualZoomPercent(
        viewSize: CGSize,
        previewSize: CGSize,
        backingScale: Double
    ) -> Double {
        let fit = displayGeometry(viewSize: viewSize, previewSize: previewSize, zoom: 100.0).scale
        let dpr = max(backingScale, 1e-12)
        return 100.0 * (1.0 / dpr) / max(fit, 1e-9)
    }

    public static func effectivePercent(
        viewSize: CGSize,
        previewSize: CGSize,
        zoomPercent: Double?,
        backingScale: Double,
        step: Int
    ) -> Int {
        let d = displayGeometry(viewSize: viewSize, previewSize: previewSize, zoom: zoomPercent ?? 100.0)
        let scale = d.scale * max(backingScale, 1e-12) / Double(max(1, step))
        return max(1, Int(CanvasMath.roundHalfEven(100.0 * scale)))
    }
}

// MARK: - Perspective grid (calibration.Grid / chart_model)

/// Camera-style projective mapping between the 6x4 patch grid and frame pixels.
public struct Homography: Equatable, Sendable {
    public var m: [Double]

    public init?(_ values: [Double]) {
        guard values.count == 9 else { return nil }
        self.m = values
    }

    private static func multiply(_ a: [Double], _ b: [Double]) -> [Double] {
        var out = [Double](repeating: 0, count: 9)
        for r in 0..<3 {
            for c in 0..<3 {
                var sum = 0.0
                for k in 0..<3 { sum += a[r * 3 + k] * b[k * 3 + c] }
                out[r * 3 + c] = sum
            }
        }
        return out
    }

    private static func inverse(_ a: [Double]) -> [Double]? {
        let det = a[0] * (a[4] * a[8] - a[5] * a[7])
            - a[1] * (a[3] * a[8] - a[5] * a[6])
            + a[2] * (a[3] * a[7] - a[4] * a[6])
        guard abs(det) > 1e-18 else { return nil }
        let inv = [
            (a[4] * a[8] - a[5] * a[7]),
            (a[2] * a[7] - a[1] * a[8]),
            (a[1] * a[5] - a[2] * a[4]),
            (a[5] * a[6] - a[3] * a[8]),
            (a[0] * a[8] - a[2] * a[6]),
            (a[2] * a[3] - a[0] * a[5]),
            (a[3] * a[7] - a[4] * a[6]),
            (a[1] * a[6] - a[0] * a[7]),
            (a[0] * a[4] - a[1] * a[3]),
        ]
        return inv.map { $0 / det }
    }

    private static func normalise(_ pts: [CGPoint]) -> [Double] {
        var cx = 0.0
        var cy = 0.0
        for p in pts {
            cx += Double(p.x)
            cy += Double(p.y)
        }
        let n = Double(max(1, pts.count))
        cx /= n
        cy /= n
        var dist = 0.0
        for p in pts {
            dist += ((Double(p.x) - cx) * (Double(p.x) - cx) + (Double(p.y) - cy) * (Double(p.y) - cy)).squareRoot()
        }
        dist /= n
        let s = dist > 1e-12 ? (2.0).squareRoot() / dist : 1.0
        return [s, 0, -s * cx, 0, s, -s * cy, 0, 0, 1]
    }

    private static func apply(_ matrix: [Double], _ p: CGPoint) -> CGPoint {
        let x = Double(p.x)
        let y = Double(p.y)
        let w = matrix[6] * x + matrix[7] * y + matrix[8]
        return CGPoint(
            x: (matrix[0] * x + matrix[1] * y + matrix[2]) / w,
            y: (matrix[3] * x + matrix[4] * y + matrix[5]) / w
        )
    }

    /// Homography from four or more correspondences (normalised DLT with h33 = 1).
    public static func dlt(from src: [CGPoint], to dst: [CGPoint]) -> Homography? {
        guard src.count == dst.count, src.count >= 4 else { return nil }
        let ts = normalise(src)
        let td = normalise(dst)
        let sn = src.map { apply(ts, $0) }
        let dn = dst.map { apply(td, $0) }
        var rows: [[Double]] = []
        for (a, b) in zip(sn, dn) {
            let x = Double(a.x)
            let y = Double(a.y)
            let u = Double(b.x)
            let v = Double(b.y)
            rows.append([x, y, 1, 0, 0, 0, -u * x, -u * y, u])
            rows.append([0, 0, 0, x, y, 1, -v * x, -v * y, v])
        }
        // Normal equations keep the over-determined case (>= 5 points) well posed;
        // with exactly four points the system is square.
        var mat = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 8)
        if rows.count == 8 {
            for i in 0..<8 {
                for j in 0..<9 { mat[i][j] = rows[i][j] }
            }
        } else {
            for i in 0..<8 {
                for j in 0..<8 {
                    var sum = 0.0
                    for row in rows { sum += row[i] * row[j] }
                    mat[i][j] = sum
                }
                var sum = 0.0
                for row in rows { sum += row[i] * row[8] }
                mat[i][8] = sum
            }
        }
        // Gaussian elimination with partial pivoting.
        var h = [Double](repeating: 0, count: 8)
        for col in 0..<8 {
            var pivot = col
            for r in (col + 1)..<8 where abs(mat[r][col]) > abs(mat[pivot][col]) {
                pivot = r
            }
            guard abs(mat[pivot][col]) > 1e-14 else { return nil }
            if pivot != col { mat.swapAt(pivot, col) }
            let div = mat[col][col]
            for j in col..<9 { mat[col][j] /= div }
            for r in 0..<8 where r != col {
                let factor = mat[r][col]
                if factor == 0 { continue }
                for j in col..<9 { mat[r][j] -= factor * mat[col][j] }
            }
        }
        for i in 0..<8 { h[i] = mat[i][8] }
        let hn = [h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7], 1.0]
        let tdInv = inverse(td) ?? [1, 0, 0, 0, 1, 0, 0, 0, 1]
        let full = multiply(multiply(tdInv, hn), ts)
        guard abs(full[8]) > 1e-12 else { return nil }
        return Homography(full.map { $0 / full[8] })
    }

    public func apply(_ point: CGPoint) -> CGPoint? {
        let x = Double(point.x)
        let y = Double(point.y)
        let w = m[6] * x + m[7] * y + m[8]
        guard abs(w) >= 1e-12 else { return nil }
        return CGPoint(
            x: (m[0] * x + m[1] * y + m[2]) / w,
            y: (m[3] * x + m[4] * y + m[5]) / w
        )
    }

    public var inverted: Homography? {
        guard let inv = Homography.inverse(m), abs(inv[8]) > 1e-18 else { return nil }
        return Homography(inv.map { $0 / inv[8] })
    }

    /// (column, row) of the four corner patches 1, 6, 19 and 24.
    public static let gridSource: [CGPoint] = [
        CGPoint(x: 0, y: 0),
        CGPoint(x: 5, y: 0),
        CGPoint(x: 0, y: 3),
        CGPoint(x: 5, y: 3),
    ]

    /// Homography grid (column, row) -> frame pixel (x, y) from the four corners.
    public static func chartGrid(corners: [CGPoint]) -> Homography? {
        guard corners.count == 4 else { return nil }
        return dlt(from: gridSource, to: corners)
    }

    /// Patch centres in frame pixels, patches 1...24 (column-major: p = row * 6 + col + 1).
    public func patchCentres() -> [CGPoint] {
        var out: [CGPoint] = []
        out.reserveCapacity(24)
        for p in 0..<24 {
            let c = Double(p % 6)
            let r = Double(p / 6)
            if let point = apply(CGPoint(x: c, y: r)) { out.append(point) }
        }
        return out
    }

    public func patchPitch(column: Int, row: Int) -> Double {
        guard let centre = apply(CGPoint(x: Double(column), y: Double(row))) else { return 0 }
        var lengths: [Double] = []
        for (dc, dr) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
            let c = column + dc
            let r = row + dr
            guard (0..<6).contains(c), (0..<4).contains(r) else { continue }
            guard let neighbour = apply(CGPoint(x: Double(c), y: Double(r))) else { continue }
            lengths.append((Double(neighbour.x - centre.x) * Double(neighbour.x - centre.x)
                + Double(neighbour.y - centre.y) * Double(neighbour.y - centre.y)).squareRoot())
        }
        guard !lengths.isEmpty else { return 0 }
        return lengths.reduce(0, +) / Double(lengths.count)
    }

    /// Patch window (x0, y0, x1, y1) in frame pixels; the square side is
    /// `window` times the local pitch of the grid.
    public func windowRect(column: Int, row: Int, window: Double) -> CGRect {
        let centre = apply(CGPoint(x: Double(column), y: Double(row))) ?? .zero
        let half = 0.5 * window * patchPitch(column: column, row: row)
        let x0 = CanvasMath.roundHalfEven(Double(centre.x) - half)
        let y0 = CanvasMath.roundHalfEven(Double(centre.y) - half)
        let x1 = CanvasMath.roundHalfEven(Double(centre.x) + half)
        let y1 = CanvasMath.roundHalfEven(Double(centre.y) + half)
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    public static let windowHalfMax = 0.4

    /// True when all four corners of the pixel window map back within 0.40 grid
    /// units of the patch centre.
    public func windowInside(column: Int, row: Int, rect: CGRect) -> Bool {
        guard let inv = inverted else { return false }
        let pts = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.maxY),
        ]
        for p in pts {
            guard let g = inv.apply(p) else { return false }
            if abs(Double(g.x) - Double(column)) > Homography.windowHalfMax { return false }
            if abs(Double(g.y) - Double(row)) > Homography.windowHalfMax { return false }
        }
        return true
    }
}

public enum ChartCanvasSpec {
    public static let handlePatches = [1, 6, 19, 24]
    public static let handleRadius = 9.0
    public static let handleHoverRadius = 10.5
    public static let handlePickRadius = 14.0
    public static let handleBadgeOffset = 19.0
    public static let firstTimeCueText = "Place 19 on white and 24 on black"
    public static let zoomMin = 10.0
    public static let zoomMax = 800.0
    public static let zoomStep = 25.0
    public static let chartMargin = 0.08
    public static let padX = 24.0
    public static let padY = 16.0
    public static let defaultWindow = 0.45
}

/// Display geometry of the chart grid canvas.
public struct ChartCanvasGeometry: Equatable, Sendable {
    public var frameSize: CGSize
    public var viewSize: CGSize
    public var zoom: Double?
    public var actual: Bool
    public var pan: CGPoint
    public var backingScale: Double

    public init(
        frameSize: CGSize,
        viewSize: CGSize,
        zoom: Double? = nil,
        actual: Bool = false,
        pan: CGPoint = .zero,
        backingScale: Double = 1.0
    ) {
        self.frameSize = frameSize
        self.viewSize = viewSize
        self.zoom = zoom
        self.actual = actual
        self.pan = pan
        self.backingScale = backingScale
    }

    public var fitAvail: CGRect {
        let w = Double(viewSize.width)
        let h = Double(viewSize.height)
        return CGRect(
            x: ChartCanvasSpec.padX,
            y: ChartCanvasSpec.padY,
            width: max(10.0, w - 2.0 * ChartCanvasSpec.padX),
            height: max(10.0, h - 2.0 * ChartCanvasSpec.padY)
        )
    }

    public var fitScale: Double {
        let avail = fitAvail
        let fw = max(1.0, Double(frameSize.width))
        let fh = max(1.0, Double(frameSize.height))
        return min(avail.width / fw, avail.height / fh)
    }

    public var displayScale: Double {
        if actual { return 1.0 / max(backingScale, 1e-12) }
        let pct = zoom ?? 100.0
        return fitScale * pct / 100.0
    }

    public var imageRect: CGRect {
        let scale = displayScale
        let avail = fitAvail
        let dw = Double(frameSize.width) * scale
        let dh = Double(frameSize.height) * scale
        let px = zoom == nil ? 0.0 : Double(pan.x)
        let py = zoom == nil ? 0.0 : Double(pan.y)
        return CGRect(
            x: avail.midX - dw / 2.0 + px,
            y: avail.midY - dh / 2.0 + py,
            width: dw,
            height: dh
        )
    }

    public func toScreen(_ framePoint: CGPoint) -> CGPoint {
        let rect = imageRect
        let fw = max(1.0, Double(frameSize.width))
        let fh = max(1.0, Double(frameSize.height))
        return CGPoint(
            x: rect.minX + Double(framePoint.x) / fw * rect.width,
            y: rect.minY + Double(framePoint.y) / fh * rect.height
        )
    }

    public func toFrame(_ screenPoint: CGPoint) -> CGPoint {
        let rect = imageRect
        let w = max(1.0, Double(rect.width))
        let h = max(1.0, Double(rect.height))
        return CGPoint(
            x: (Double(screenPoint.x) - Double(rect.minX)) / w * Double(frameSize.width),
            y: (Double(screenPoint.y) - Double(rect.minY)) / h * Double(frameSize.height)
        )
    }

    public var trueScalePercent: Double {
        if actual { return 100.0 }
        return 100.0 * displayScale * max(backingScale, 1e-12)
    }

    public var effectivePercent: Int {
        max(1, Int(CanvasMath.roundHalfEven(trueScalePercent)))
    }

    public func zoomLabel(hasImage: Bool) -> String {
        hasImage ? "\(effectivePercent)%" : "Fit"
    }

    public var relativePercent: Double {
        if actual { return actualZoomPercent }
        if zoom == nil { return 100.0 }
        return zoom ?? 100.0
    }

    public var actualZoomPercent: Double {
        let dpr = max(backingScale, 1e-12)
        return 100.0 / max(fitScale * dpr, 1e-12)
    }

    public func screenHandles(corners: [CGPoint]) -> [CGPoint] {
        corners.map { toScreen($0) }
    }

    /// Index 0...3 of the handle nearest `point` within the pick radius, or nil.
    public func handle(at point: CGPoint, corners: [CGPoint]) -> Int? {
        var best: Int?
        var bestDistance = ChartCanvasSpec.handlePickRadius
        for (index, handle) in screenHandles(corners: corners).enumerated() {
            let d = (Double(handle.x - point.x) * Double(handle.x - point.x)
                + Double(handle.y - point.y) * Double(handle.y - point.y)).squareRoot()
            if d <= bestDistance {
                best = index
                bestDistance = d
            }
        }
        return best
    }

    /// 1-based patch number under a screen point, or nil.
    public func patch(at point: CGPoint, corners: [CGPoint]) -> Int? {
        let handles = screenHandles(corners: corners)
        guard let h = Homography.dlt(from: Homography.gridSource, to: handles),
              let inv = h.inverted,
              let p = inv.apply(point) else { return nil }
        let col = Double(p.x)
        let row = Double(p.y)
        let c = Int(CanvasMath.roundHalfEven(col))
        let r = Int(CanvasMath.roundHalfEven(row))
        guard (0..<6).contains(c), (0..<4).contains(r) else { return nil }
        if abs(col - Double(c)) > 0.5 || abs(row - Double(r)) > 0.5 { return nil }
        return r * 6 + c + 1
    }

    /// Visible part of the frame in frame pixels, or nil when empty.
    public func visibleFrameRect() -> CGRect? {
        let view = CGRect(x: 0, y: 0, width: viewSize.width, height: viewSize.height)
        let inter = imageRect.intersection(view)
        guard !inter.isNull, inter.width > 0.5, inter.height > 0.5 else { return nil }
        let a = toFrame(CGPoint(x: inter.minX, y: inter.minY))
        let b = toFrame(CGPoint(x: inter.maxX, y: inter.maxY))
        let fx0 = min(max(0.0, Double(a.x)), Double(frameSize.width))
        let fx1 = min(max(0.0, Double(b.x)), Double(frameSize.width))
        let fy0 = min(max(0.0, Double(a.y)), Double(frameSize.height))
        let fy1 = min(max(0.0, Double(b.y)), Double(frameSize.height))
        guard fx1 - fx0 >= 1.0, fy1 - fy0 >= 1.0 else { return nil }
        return CGRect(x: fx0, y: fy0, width: fx1 - fx0, height: fy1 - fy0)
    }

    /// Full-resolution crop the canvas needs when the preview is magnified
    /// beyond its native resolution, or nil when the current crop covers it.
    public func cropRequest(
        step: Int,
        cropRect: CGRect?,
        cropImageSize: CGSize?,
        pendingCrop: CGRect?
    ) -> CGRect? {
        guard step > 1, frameSize.width > 0, frameSize.height > 0 else { return nil }
        let scale = Double(imageRect.width) / max(1.0, Double(frameSize.width))
        if scale * Double(step) * max(backingScale, 1e-12) <= 1.02 { return nil }
        guard let vis = visibleFrameRect() else { return nil }
        if let cr = cropRect, let size = cropImageSize, size.width > 0, size.height > 0,
           cr.minX <= vis.minX + 0.5, cr.minY <= vis.minY + 0.5,
           cr.maxX >= vis.maxX - 0.5, cr.maxY >= vis.maxY - 0.5 {
            return nil
        }
        if let p = pendingCrop,
           p.minX <= vis.minX, p.minY <= vis.minY, p.maxX >= vis.maxX, p.maxY >= vis.maxY {
            return nil
        }
        let padX = max(24.0, Double(vis.width) * 0.15)
        let padY = max(24.0, Double(vis.height) * 0.15)
        let x0 = Int(max(0.0, floor(Double(vis.minX) - padX)))
        let y0 = Int(max(0.0, floor(Double(vis.minY) - padY)))
        let x1 = Int(min(Double(frameSize.width), ceil(Double(vis.maxX) + padX)))
        let y1 = Int(min(Double(frameSize.height), ceil(Double(vis.maxY) + padY)))
        guard x1 - x0 >= 1, y1 - y0 >= 1 else { return nil }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}

public struct ChartFit: Equatable, Sendable {
    public let zoom: Double
    public let pan: CGPoint

    public init(zoom: Double, pan: CGPoint) {
        self.zoom = zoom
        self.pan = pan
    }
}

public extension ChartCanvasGeometry {
    /// Fit the patch windows (or the corner box) into the canvas.
    static func fitChart(
        viewSize: CGSize,
        frameSize: CGSize,
        rects: [CGRect],
        corners: [CGPoint]
    ) -> ChartFit? {
        var xs: [Double] = []
        var ys: [Double] = []
        for r in rects {
            xs.append(Double(r.minX))
            xs.append(Double(r.maxX))
            ys.append(Double(r.minY))
            ys.append(Double(r.maxY))
        }
        if xs.isEmpty || ys.isEmpty {
            for c in corners {
                xs.append(Double(c.x))
                ys.append(Double(c.y))
            }
        }
        guard let x0 = xs.min(), let x1 = xs.max(),
              let y0 = ys.min(), let y1 = ys.max() else { return nil }
        let bw = max(1e-6, x1 - x0)
        let bh = max(1e-6, y1 - y0)
        let fit = ChartCanvasGeometry(frameSize: frameSize, viewSize: viewSize).fitScale
        let avail = ChartCanvasGeometry(frameSize: frameSize, viewSize: viewSize).fitAvail
        let scale = min(
            avail.width / (bw * (1.0 + 2.0 * ChartCanvasSpec.chartMargin)),
            avail.height / (bh * (1.0 + 2.0 * ChartCanvasSpec.chartMargin))
        )
        let pct = max(
            ChartCanvasSpec.zoomMin,
            min(ChartCanvasSpec.zoomMax, 100.0 * scale / max(fit, 1e-9))
        )
        let scaled = fit * pct / 100.0
        let cx = 0.5 * (x0 + x1)
        let cy = 0.5 * (y0 + y1)
        let pan = CGPoint(
            x: (Double(frameSize.width) / 2.0 - cx) * scaled,
            y: (Double(frameSize.height) / 2.0 - cy) * scaled
        )
        return ChartFit(zoom: pct, pan: pan)
    }
}

// MARK: - Frame preview canvas (FramePreviewCanvas)

/// Geometry of the large preview picture and its caption strip.
public struct FramePreviewGeometry: Equatable, Sendable {
    public static let barHeight = 26.0
    public static let padX = 28.0
    public static let padTop = 16.0
    public static let padBottom = barHeight + 12.0
    public static let zoomMin = 10
    public static let zoomMax = 800
    public static let zoomStep = 25

    public var viewSize: CGSize
    public var imageSize: CGSize
    public var fullSize: CGSize?
    public var zoom: Int?
    public var actual: Bool
    public var pan: CGPoint
    public var backingScale: Double

    public init(
        viewSize: CGSize,
        imageSize: CGSize,
        fullSize: CGSize? = nil,
        zoom: Int? = nil,
        actual: Bool = false,
        pan: CGPoint = .zero,
        backingScale: Double = 1.0
    ) {
        self.viewSize = viewSize
        self.imageSize = imageSize
        self.fullSize = fullSize
        self.zoom = zoom
        self.actual = actual
        self.pan = pan
        self.backingScale = backingScale
    }

    public var availRect: CGRect {
        let w = Double(viewSize.width)
        let h = Double(viewSize.height)
        return CGRect(
            x: FramePreviewGeometry.padX,
            y: FramePreviewGeometry.padTop,
            width: max(10.0, w - 2.0 * FramePreviewGeometry.padX),
            height: max(10.0, h - FramePreviewGeometry.padTop - FramePreviewGeometry.padBottom)
        )
    }

    public var fitRatio: Double {
        let lw = Double(imageSize.width)
        let lh = Double(imageSize.height)
        guard lw > 0, lh > 0 else { return 0 }
        let avail = availRect
        return min(avail.width / lw, avail.height / lh)
    }

    public var targetRect: CGRect {
        let avail = availRect
        let lw = Double(imageSize.width)
        let lh = Double(imageSize.height)
        if actual {
            let dpr = max(backingScale, 1e-12)
            let dw: Double
            let dh: Double
            if let full = fullSize, full.width > 0, full.height > 0 {
                dw = Double(full.width) / dpr
                dh = Double(full.height) / dpr
            } else {
                dw = lw / dpr
                dh = lh / dpr
            }
            return CGRect(
                x: avail.midX - dw / 2.0 + Double(pan.x),
                y: avail.midY - dh / 2.0 + Double(pan.y),
                width: dw,
                height: dh
            )
        }
        let fit = min(avail.width / max(lw, 1.0), avail.height / max(lh, 1.0))
        let pct = Double(zoom ?? 100)
        let scale = fit * pct / 100.0
        let dw = lw * scale
        let dh = lh * scale
        return CGRect(
            x: avail.midX - dw / 2.0 + Double(pan.x),
            y: avail.midY - dh / 2.0 + Double(pan.y),
            width: dw,
            height: dh
        )
    }

    public var effectivePercent: Int? {
        let lw = Double(imageSize.width)
        let lh = Double(imageSize.height)
        guard lw > 0, lh > 0 else { return nil }
        if actual { return 100 }
        guard let full = fullSize, full.width > 0 else { return nil }
        let scale = fitRatio * 100.0 * (Double(zoom ?? 100) / 100.0)
        let dispW = lw * scale / 100.0 * max(backingScale, 1e-12)
        return max(1, Int(CanvasMath.roundHalfEven(dispW / Double(full.width) * 100.0)))
    }

    public var zoomLabel: String {
        if let pct = effectivePercent { return "\(pct)%" }
        return zoom == nil ? "Fit" : "\u{2013}"
    }

    public var needsFullRes: Bool {
        let lw = Double(imageSize.width)
        let lh = Double(imageSize.height)
        guard lw > 0, lh > 0 else { return actual }
        if actual || zoom == nil { return actual }
        let dispW = lw * fitRatio * 100.0 * Double(zoom ?? 100) / 10000.0 * max(backingScale, 1e-12)
        return dispW >= lw || (zoom ?? 0) >= 100
    }
}

// MARK: - Contact sheet and film strip layout

/// Column math of the contact sheet and the film-strip slice.
public enum ContactSheetGeometry {
    public static let gap = 8.0
    public static let vgap = 4.0
    public static let pad = 3.0
    public static let captionHeight = 20.0
    public static let horizontalInset = 28.0
    public static let verticalInset = 4.0
    public static let fillUpperWidth = 480.0
    public static let splitScale = 0.125
    public static let splitMinTarget = 108.0
    public static let splitMaxTarget = 176.0
    public static let defaultAspect = 1.5
    public static let sheetMinHeight = 124.0
    public static let previewMinHeight = 200.0
    public static let defaultSheetMinHeight = 148.0
    public static let filmStripTileHeight = 80.0
    public static let filmStripSpacing = 8.0
    public static let filmStripMargin = 12.0

    public struct Columns: Equatable, Sendable {
        public let cols: Int
        public let tileWidth: Double

        public init(cols: Int, tileWidth: Double) {
            self.cols = cols
            self.tileWidth = tileWidth
        }
    }

    public static func portraitFactor(aspect: Double) -> Double {
        aspect >= 1.0 ? 1.0 : 0.78
    }

    public static func tileHeight(tileWidth: Double, aspect: Double) -> Double {
        let a = aspect > 0 ? aspect : defaultAspect
        return CanvasMath.roundHalfEven((tileWidth - 2.0 * pad) / a) + 2.0 * pad + captionHeight
    }

    /// Full-field sheet: smallest column count whose rows fit `fieldHeight`, else the widest.
    public static func fullField(
        fieldWidth: Double,
        fieldHeight: Double,
        count: Int,
        aspect: Double,
        loBase: Double
    ) -> Columns {
        let g = gap
        let pf = portraitFactor(aspect: aspect)
        let lo = CanvasMath.roundHalfEven(loBase * pf)
        let hi = CanvasMath.roundHalfEven(fillUpperWidth * pf)
        let cMin = max(1, Int(ceil((fieldWidth + g) / (hi + g))))
        let cMax = max(cMin, Int(floor((fieldWidth + g) / (lo + g))))
        if fieldHeight > 0 && count > 0 {
            for cols in cMin...cMax {
                let tileW = floor((fieldWidth - Double(cols - 1) * g) / Double(cols))
                let rows = (count + cols - 1) / cols
                let total = Double(rows) * tileHeight(tileWidth: tileW, aspect: aspect)
                    + Double(max(0, rows - 1)) * vgap
                if total <= fieldHeight {
                    return Columns(cols: cols, tileWidth: tileW)
                }
            }
        }
        let tileW = floor((fieldWidth - Double(cMax - 1) * g) / Double(cMax))
        return Columns(cols: cMax, tileWidth: tileW)
    }

    /// Split sheet below the preview (Conversion Setup).
    public static func splitSheet(fieldWidth: Double, aspect: Double) -> Columns {
        let pf = portraitFactor(aspect: aspect)
        let base = min(
            max(CanvasMath.roundHalfEven(fieldWidth * splitScale), splitMinTarget),
            splitMaxTarget
        )
        let target = CanvasMath.roundHalfEven(base * pf)
        let cols = max(1, Int(floor((fieldWidth + gap) / (target + gap))))
        let tileW = floor((fieldWidth - Double(cols - 1) * gap) / Double(cols))
        return Columns(cols: cols, tileWidth: max(0, tileW))
    }

    /// Height the split sheet needs for its rows.
    public static func idealSheetHeight(totalWidth: Double, count: Int, aspect: Double) -> Double {
        let fieldWidth = max(0.0, totalWidth - horizontalInset)
        let cols = splitSheet(fieldWidth: fieldWidth, aspect: aspect)
        let rows = count > 0 ? max(1, (count + cols.cols - 1) / cols.cols) : 1
        let tileH = tileHeight(tileWidth: cols.tileWidth, aspect: aspect)
        return verticalInset + Double(rows) * tileH + Double(max(0, rows - 1)) * vgap
    }

    /// Default sheet height before the user drags the divider.
    public static func defaultSheetHeight(
        totalWidth: Double,
        totalHeight: Double,
        count: Int,
        aspect: Double
    ) -> Double {
        let ideal = idealSheetHeight(totalWidth: totalWidth, count: count, aspect: aspect)
        let upper = min(totalHeight - previewMinHeight, CanvasMath.roundHalfEven(0.38 * totalHeight))
        return max(defaultSheetMinHeight, min(ideal, upper))
    }

    public static func tilePixels(tileWidth: Double, aspect: Double, backingScale: Double) -> Int {
        let a = aspect > 0 ? aspect : defaultAspect
        let pixels = max(0.0, tileWidth - 2.0 * pad) * max(backingScale, 0.0) / min(1.0, a)
        return max(0, Int(CanvasMath.roundHalfEven(pixels)))
    }

    /// Formats a frame label from a format string ("{:04d}", "{:02d}.exr").
    public static func formatLabel(format: String, number: Int) -> String {
        guard let open = format.range(of: "{:"), let close = format.range(of: "}", range: open.upperBound..<format.endIndex) else {
            return format
        }
        let spec = format[open.upperBound..<close.lowerBound]
        let prefix = String(format[..<open.lowerBound])
        let suffix = String(format[close.upperBound...])
        var digits = ""
        for ch in spec where ch.isNumber { digits.append(ch) }
        let width = Int(digits) ?? 0
        let body = width > 0 ? String(format: "%0\(width)d", number) : "\(number)"
        return prefix + body + suffix
    }

    /// Tile width for a film-strip tile of the given height.
    public static func filmStripTileWidth(aspect: Double, tileHeight: Double = 80.0) -> Int {
        let a = aspect > 0 ? aspect : defaultAspect
        let raw = (tileHeight - captionHeight - 2.0 * pad) * a
        return max(40, Int(raw) + Int(2.0 * pad))
    }

    /// Indices of the film-strip tiles shown around the selected frame.
    public static func filmStripSlice(
        tileWidths: [Int],
        selectedIndex: Int,
        viewWidth: Double
    ) -> ClosedRange<Int>? {
        guard !tileWidths.isEmpty else { return nil }
        let usable = max(1.0, viewWidth - 2.0 * filmStripMargin)
        let spacing = filmStripSpacing
        let sel = min(max(0, selectedIndex), tileWidths.count - 1)
        var left = sel
        var right = sel
        var used = Double(tileWidths[sel])
        while true {
            var grew = false
            if right + 1 < tileWidths.count,
               used + spacing + Double(tileWidths[right + 1]) <= usable {
                right += 1
                used += spacing + Double(tileWidths[right])
                grew = true
            }
            if left - 1 >= 0,
               used + spacing + Double(tileWidths[left - 1]) <= usable {
                left -= 1
                used += spacing + Double(tileWidths[left])
                grew = true
            }
            if !grew { break }
        }
        return left...right
    }
}
