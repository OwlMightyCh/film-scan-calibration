import CScanCore
import CoreGraphics
import CoreText
import Foundation

/// One patch window in frame pixels (x0, y0, x1, y1), as
/// colorchecker_calibration.Grid windows hold them.
public struct ChartRect: Equatable, Sendable {
    public let x0: Double
    public let y0: Double
    public let x1: Double
    public let y1: Double

    public init(x0: Double, y0: Double, x1: Double, y1: Double) {
        self.x0 = x0
        self.y0 = y0
        self.x1 = x1
        self.y1 = y1
    }

    public init(_ values: [Double]) {
        self.x0 = values.count > 0 ? values[0] : 0
        self.y0 = values.count > 1 ? values[1] : 0
        self.x1 = values.count > 2 ? values[2] : 0
        self.y1 = values.count > 3 ? values[3] : 0
    }
}

/// The crop window and sampling step colorchecker_calibration.py:805
/// write_chart_check derives from the grid homography.
public struct ChartCheckGeometry: Equatable, Sendable {
    public let x0: Int
    public let y0: Int
    public let x1: Int
    public let y1: Int
    public let step: Int

    public init(x0: Int, y0: Int, x1: Int, y1: Int, step: Int) {
        self.x0 = x0
        self.y0 = y0
        self.x1 = x1
        self.y1 = y1
        self.step = step
    }
}

/// The decimated float samples of a chart frame (height x width x 3 float32).
public struct ChartSubpixels: Equatable, Sendable {
    public let pixels: [Float]
    public let width: Int
    public let height: Int
}

public extension Imaging {
    /// write_chart_check geometry for a row-major 3x3 homography over a
    /// width x height frame.
    static func chartCheckGeometry(
        H: [Double], width: Int, height: Int
    ) throws -> ChartCheckGeometry {
        guard H.count == 9 else {
            throw ServiceError.value("H must be a 3x3 matrix")
        }
        var x0: Int32 = 0
        var y0: Int32 = 0
        var x1: Int32 = 0
        var y1: Int32 = 0
        var step: Int32 = 0
        let code: Int32 = H.withUnsafeBufferPointer { src in
            sc_imaging_chart_check_geometry(
                src.baseAddress, Int32(width), Int32(height),
                &x0, &y0, &x1, &y1, &step)
        }
        try ScanCore.check(code, what: "scancore imaging_chart_check_geometry")
        return ChartCheckGeometry(
            x0: Int(x0), y0: Int(y0), x1: Int(x1), y1: Int(y1), step: Int(step))
    }

    /// Convenience for a 3x3 matrix given as nested rows.
    static func chartCheckGeometry(
        H: [[Double]], width: Int, height: Int
    ) throws -> ChartCheckGeometry {
        guard H.count == 3, H.allSatisfy({ $0.count == 3 }) else {
            throw ServiceError.value("H must be a 3x3 matrix")
        }
        let flat = H.flatMap { $0 }
        return try chartCheckGeometry(H: flat, width: width, height: height)
    }

    /// Extracts img[y0:y1:step, x0:x1:step] from height x width x 3 float32
    /// pixels (the sub image write_chart_check renders).
    static func chartCheckSubpixels(
        pixels: [Float], height: Int, width: Int, geometry: ChartCheckGeometry
    ) throws -> ChartSubpixels {
        guard height >= 0, width >= 0,
              pixels.count == height * width * 3 else {
            throw ServiceError.value("chart frame needs H x W x 3 pixels")
        }
        guard geometry.step > 0 else {
            throw ServiceError.value("slice step cannot be zero")
        }
        let xs = sliceIndices(from: geometry.x0, to: geometry.x1, step: geometry.step, limit: width)
        let ys = sliceIndices(from: geometry.y0, to: geometry.y1, step: geometry.step, limit: height)
        var out = [Float]()
        out.reserveCapacity(xs.count * ys.count * 3)
        for y in ys {
            for x in xs {
                let s = (y * width + x) * 3
                out.append(pixels[s])
                out.append(pixels[s + 1])
                out.append(pixels[s + 2])
            }
        }
        return ChartSubpixels(pixels: out, width: xs.count, height: ys.count)
    }

    /// chartCheckSubpixels from a decoded FloatRGBImage (decodeChart.pixels).
    static func chartCheckSubpixels(
        image: FloatRGBImage, geometry: ChartCheckGeometry
    ) throws -> ChartSubpixels {
        let values = image.values
        return try chartCheckSubpixels(
            pixels: values, height: image.height, width: image.width, geometry: geometry)
    }

    private static func sliceIndices(
        from start: Int, to end: Int, step: Int, limit: Int
    ) -> [Int] {
        var lo = start
        var hi = end
        if lo < 0 { lo = max(0, limit + lo) }
        if hi < 0 { hi = max(0, limit + hi) }
        if lo > limit { lo = limit }
        if hi > limit { hi = limit }
        guard lo < hi, step > 0 else { return [] }
        var out: [Int] = []
        var index = lo
        while index < hi {
            out.append(index)
            index += step
        }
        return out
    }

    /// write_chart_check's drawing step after setup.render_before: draws the
    /// 24 patch windows (black outline width 3, then yellow outline width 1,
    /// as Pillow ImageDraw.rectangle does) and their white numbers with a
    /// black outline in a 16-point sans-serif font at box.x+3, box.y+2, then
    /// writes the PNG atomically.
    static func writeChartCheck(
        path: String, rendered: [UInt8], width: Int, height: Int,
        geometry: ChartCheckGeometry, rects: [ChartRect]
    ) throws {
        guard width > 0, height > 0, rendered.count == width * height * 3 else {
            throw ServiceError.value("rendered image needs H x W x 3 pixels")
        }
        guard geometry.step > 0 else {
            throw ServiceError.value("slice step cannot be zero")
        }
        let expectedWidth = geometry.x1 > geometry.x0
            ? (geometry.x1 - geometry.x0 + geometry.step - 1) / geometry.step : 0
        let expectedHeight = geometry.y1 > geometry.y0
            ? (geometry.y1 - geometry.y0 + geometry.step - 1) / geometry.step : 0
        if expectedWidth != width || expectedHeight != height {
            throw ServiceError.value(
                "rendered image size does not match the chart crop (\(expectedHeight) x \(expectedWidth))")
        }
        let step = Double(geometry.step)
        let ox = Double(geometry.x0)
        let oy = Double(geometry.y0)
        var boxes: [(Double, Double, Int, Int, Int, Int)] = []
        boxes.reserveCapacity(rects.count)
        for rect in rects {
            let bx0 = (rect.x0 - ox) / step
            let by0 = (rect.y0 - oy) / step
            let bx1 = (rect.x1 - ox) / step
            let by1 = (rect.y1 - oy) / step
            if bx1 < bx0 {
                throw ServiceError.value("x1 must be greater than or equal to x0")
            }
            if by1 < by0 {
                throw ServiceError.value("y1 must be greater than or equal to y0")
            }
            boxes.append((
                bx0, by0,
                Int(bx0.rounded(.towardZero)), Int(by0.rounded(.towardZero)),
                Int(bx1.rounded(.towardZero)), Int(by1.rounded(.towardZero))))
        }
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            rgba[i * 4] = rendered[i * 3]
            rgba[i * 4 + 1] = rendered[i * 3 + 1]
            rgba[i * 4 + 2] = rendered[i * 3 + 2]
            rgba[i * 4 + 3] = 255
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let white = CGColor(colorSpace: colorSpace, components: [1, 1, 1, 1]),
              let black = CGColor(colorSpace: colorSpace, components: [0, 0, 0, 1]) else {
            throw ServiceError.runtime("cannot create chart check colours")
        }
        let font = CTFontCreateWithName("Helvetica" as CFString, 16, nil)
        func attributes(_ color: CGColor) -> [NSAttributedString.Key: Any] {
            [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): false,
            ]
        }
        let blackAttributes = attributes(black)
        let whiteAttributes = attributes(white)
        let capHeight = Double(CTFontGetCapHeight(font))
        rgba.withUnsafeMutableBytes { raw in
            let base = raw.bindMemory(to: UInt8.self).baseAddress!
            let context = CGContext(
                data: base, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.setShouldAntialias(true)
            context?.setShouldSmoothFonts(false)
            for (index, box) in boxes.enumerated() {
                let (bx0, by0, ix0, iy0, ix1, iy1) = box
                drawRectangleOutline(
                    base, width: width, height: height, x0: ix0, y0: iy0, x1: ix1, y1: iy1,
                    ink: (0, 0, 0), lineWidth: 3)
                drawRectangleOutline(
                    base, width: width, height: height, x0: ix0, y0: iy0, x1: ix1, y1: iy1,
                    ink: (255, 255, 0), lineWidth: 1)
                drawLabel(
                    index + 1, bx0: bx0, by0: by0, fillAttributes: whiteAttributes,
                    strokeAttributes: blackAttributes, capHeight: capHeight,
                    context: context, height: height)
            }
        }
        var rgb = [UInt8](repeating: 0, count: width * height * 3)
        for i in 0..<(width * height) {
            rgb[i * 3] = rgba[i * 4]
            rgb[i * 3 + 1] = rgba[i * 4 + 1]
            rgb[i * 3 + 2] = rgba[i * 4 + 2]
        }
        try writePNG(path: path, image: RGBImage(pixels: rgb, width: width, height: height))
    }

    private static func drawLabel(
        _ number: Int, bx0: Double, by0: Double,
        fillAttributes: [NSAttributedString.Key: Any],
        strokeAttributes: [NSAttributedString.Key: Any], capHeight: Double,
        context: CGContext?, height: Int
    ) {
        guard let context = context else { return }
        let text = String(number)
        let x = bx0 + 3.0
        let y = by0 + 2.0
        // Anchor "la": ascender top at y; Pillow's default font places digit
        // ink 5 px below the ascender and rounds the fractional y.
        let top = (y + 0.5).rounded(.down) + 5.0
        let baseline = top + capHeight
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: strokeAttributes))
        // One-pixel black outline around the glyph, then the white fill.
        for dy in -1...1 {
            for dx in -1...1 where !(dx == 0 && dy == 0) {
                context.textPosition = CGPoint(
                    x: x + Double(dx), y: Double(height) - baseline - Double(dy))
                CTLineDraw(line, context)
            }
        }
        let fillLine = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: fillAttributes))
        context.textPosition = CGPoint(x: x, y: Double(height) - baseline)
        CTLineDraw(fillLine, context)
    }

    private static func setPixel(
        _ base: UnsafeMutablePointer<UInt8>, width: Int, height: Int,
        x: Int, y: Int, ink: (UInt8, UInt8, UInt8)
    ) {
        if x < 0 || x >= width || y < 0 || y >= height { return }
        let index = (y * width + x) * 4
        base[index] = ink.0
        base[index + 1] = ink.1
        base[index + 2] = ink.2
        base[index + 3] = 255
    }

    // Pillow 13's rectangle outline path: for each width layer it draws the
    // two horizontal edges (full original x span) and two vertical edges by
    // Pillow's with-endpoint-excluded line walk.
    private static func drawRectangleOutline(
        _ base: UnsafeMutablePointer<UInt8>, width: Int, height: Int,
        x0: Int, y0: Int, x1: Int, y1: Int, ink: (UInt8, UInt8, UInt8), lineWidth: Int
    ) {
        if lineWidth < 0 { return }
        let effective = lineWidth > 1 ? lineWidth : 1
        let ymin = min(y0, y1)
        let ymax = max(y0, y1)
        let verticalEnd = ymax - effective + 1
        let verticalStart = effective + ymin
        var yTop = ymin
        var yBottom = ymax
        var xLeft = x0
        var xRight = x1
        func hline(_ row: Int) {
            if row < 0 || row >= height || x0 >= width || x1 < 0 { return }
            let xa = max(0, min(x0, x1))
            let xb = min(width - 1, max(x0, x1))
            if xa >= width || xb < 0 || xa > xb { return }
            for x in xa...xb {
                setPixel(base, width: width, height: height, x: x, y: row, ink: ink)
            }
        }
        func vline(_ column: Int) {
            let dy = verticalEnd - verticalStart
            if dy == 0 { return }
            let direction = dy > 0 ? 1 : -1
            let count = abs(dy)
            var y = verticalStart
            for _ in 0..<count {
                setPixel(base, width: width, height: height, x: column, y: y, ink: ink)
                y += direction
            }
        }
        for _ in 0..<effective {
            hline(yTop)
            hline(yBottom)
            vline(xRight)
            vline(xLeft)
            xLeft += 1
            xRight -= 1
            yBottom -= 1
            yTop += 1
        }
    }
}
