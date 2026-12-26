import CScanCore
import Darwin
import Foundation

/// One 8-bit RGB image buffer, height x width x 3, row-major.
public struct RGBImage: Equatable, Sendable {
    public let pixels: [UInt8]
    public let width: Int
    public let height: Int

    public init(pixels: [UInt8], width: Int, height: Int) {
        self.pixels = pixels
        self.width = width
        self.height = height
    }
}

/// A decoded float32 RGB frame owned by ScanCore (height x width x 3). Use
/// `pixels` as the pointer for `sc_chart_grid_from_pixels`; released on deinit.
public final class FloatRGBImage: @unchecked Sendable {
    public let pixels: UnsafeMutablePointer<Float>?
    public let width: Int
    public let height: Int

    init(pointer: UnsafeMutablePointer<Float>?, width: Int, height: Int) {
        self.pixels = pointer
        self.width = width
        self.height = height
    }

    deinit {
        if let pointer = pixels {
            sc_free(UnsafeMutableRawPointer(pointer))
        }
    }

    /// A copy as a Swift array (width * height * 3 values, RGB order).
    public var values: [Float] {
        guard let pointer = pixels, width > 0, height > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: pointer, count: width * height * 3))
    }
}

/// One sampled RGB preview and, for negative frames, its density limits.
public struct FramePreview: Equatable, Sendable {
    public let image: RGBImage
    public let lo: [Double]?
    public let hi: [Double]?
    public let reversal: Bool
}

/// Previews, crops and the decode of a chart frame.
/// Called by the calibrate and roll flows; the pixel arithmetic
/// follows the ScanCore Imaging kernels.
public enum Imaging {
    // MARK: - Roll family

    /// True when the roll holding `path` carries film_family "reversal".
    public static func isReversalPath(_ path: String) -> Bool {
        Library.isReversalPath(path)
    }

    /// "reversal" or "negative" for the roll folder holding `path`.
    public static func rollFilmFamily(_ path: String) -> String {
        Library.rollFilmFamily(path: path)
    }

    static func pathName(_ path: String) -> String {
        PyFile.name(path)
    }

    static func joinPath(_ folder: String, _ name: String) -> String {
        PyFile.join(folder, name)
    }

    // MARK: - Previews

    /// Reversal preview on height x width x 3 float32
    /// pixels with every step-th row and column.
    public static func reversalPreview(
        pixels: [Float], height: Int, width: Int, step: Int = 1
    ) throws -> RGBImage {
        try previewPixels(pixels, height: height, width: width, step: step, reversal: true).0
    }

    /// Negative preview on height x width x 3 float32
    /// pixels with every step-th row and column; returns the preview and the
    /// per-channel density limits.
    public static func negativePreview(
        pixels: [Float], height: Int, width: Int, step: Int = 1
    ) throws -> (image: RGBImage, lo: [Double], hi: [Double]) {
        let (image, lo, hi) = try previewPixels(
            pixels, height: height, width: width, step: step, reversal: false)
        return (image, lo ?? [0, 0, 0], hi ?? [1, 1, 1])
    }

    /// The preview of an EXR frame using the roll family of `exrPath`.
    public static func preview(exrPath: String, step: Int = 1) throws -> FramePreview {
        let reversal = isReversalPath(exrPath)
        var out: UnsafeMutablePointer<Float>?
        var h: Int32 = 0
        var w: Int32 = 0
        let readCode = ScanCore.withCString(exrPath) { sc_exr_read($0, &out, &h, &w, nil) }
        try ScanCore.check(readCode, what: "scancore exr_read")
        defer {
            if let pointer = out { sc_free(UnsafeMutableRawPointer(pointer)) }
        }
        guard let pointer = out, h > 0, w > 0 else {
            throw ServiceError.runtime("EXR: empty image")
        }
        let (image, lo, hi) = try previewPointer(
            pointer, height: Int(h), width: Int(w), step: step, reversal: reversal)
        return FramePreview(image: image, lo: lo, hi: hi, reversal: reversal)
    }

    static func previewPointer(
        _ pointer: UnsafePointer<Float>?, height: Int, width: Int, step: Int, reversal: Bool
    ) throws -> (RGBImage, [Double]?, [Double]?) {
        var outPixels: UnsafeMutablePointer<UInt8>?
        var outH: Int32 = 0
        var outW: Int32 = 0
        var lo = [0.0, 0.0, 0.0]
        var hi = [1.0, 1.0, 1.0]
        var hasLimits: Int32 = 0
        let code: Int32 = lo.withUnsafeMutableBufferPointer { loBuf in
            hi.withUnsafeMutableBufferPointer { hiBuf in
                sc_imaging_preview(
                    pointer, Int32(height), Int32(width), Int32(step),
                    reversal ? 1 : 0, &outPixels, &outH, &outW,
                    loBuf.baseAddress, hiBuf.baseAddress, &hasLimits)
            }
        }
        try ScanCore.check(code, what: "scancore imaging_preview")
        let count = Int(outH) * Int(outW) * 3
        let image = RGBImage(
            pixels: copyBytes(outPixels, count: count), width: Int(outW), height: Int(outH))
        return (image, hasLimits != 0 ? lo : nil, hasLimits != 0 ? hi : nil)
    }

    private static func previewPixels(
        _ pixels: [Float], height: Int, width: Int, step: Int, reversal: Bool
    ) throws -> (RGBImage, [Double]?, [Double]?) {
        guard height >= 0, width >= 0 else {
            throw ServiceError.value("image dimensions must be non-negative")
        }
        guard pixels.count == height * width * 3 else {
            throw ServiceError.value("preview needs an H x W x 3 array")
        }
        return try pixels.withUnsafeBufferPointer { buffer in
            try previewPointer(
                buffer.baseAddress, height: height, width: width, step: step,
                reversal: reversal)
        }
    }

    // MARK: - Density helpers

    /// Density limits on height x width x channels float64
    /// densities (channels >= 3; only the first three channels are read).
    public static func densityLimits(
        density: [Double], height: Int, width: Int, channels: Int = 3
    ) throws -> (lo: [Double], hi: [Double]) {
        if channels < 3 {
            throw ServiceError.value("density array must have three channels")
        }
        guard height >= 0, width >= 0 else {
            throw ServiceError.value("image dimensions must be non-negative")
        }
        guard density.count == height * width * channels else {
            throw ServiceError.value("density array shape mismatch")
        }
        var lo = [0.0, 0.0, 0.0]
        var hi = [1.0, 1.0, 1.0]
        let code: Int32 = lo.withUnsafeMutableBufferPointer { loBuf in
            hi.withUnsafeMutableBufferPointer { hiBuf in
                density.withUnsafeBufferPointer { src in
                    sc_imaging_density_limits(
                        src.baseAddress, Int32(height), Int32(width), Int32(channels),
                        loBuf.baseAddress, hiBuf.baseAddress)
                }
            }
        }
        try ScanCore.check(code, what: "scancore imaging_density_limits")
        return (lo, hi)
    }

    /// Density preview on height x width x channels
    /// float64 densities (channels >= 3).
    public static func densityPreview(
        density: [Double], height: Int, width: Int, channels: Int = 3,
        lo: [Double], hi: [Double]
    ) throws -> RGBImage {
        if channels < 3 {
            throw ServiceError.value("density array must have three channels")
        }
        guard lo.count == 3, hi.count == 3 else {
            throw ServiceError.value("density limits need three channels")
        }
        guard height >= 0, width >= 0,
              density.count == height * width * channels else {
            throw ServiceError.value("density array shape mismatch")
        }
        var outPixels: UnsafeMutablePointer<UInt8>?
        var loCopy = lo
        var hiCopy = hi
        let code: Int32 = loCopy.withUnsafeMutableBufferPointer { loBuf in
            hiCopy.withUnsafeMutableBufferPointer { hiBuf in
                density.withUnsafeBufferPointer { src in
                    sc_imaging_density_preview(
                        src.baseAddress, Int32(height), Int32(width), Int32(channels),
                        loBuf.baseAddress, hiBuf.baseAddress, &outPixels)
                }
            }
        }
        try ScanCore.check(code, what: "scancore imaging_density_preview")
        let image = RGBImage(
            pixels: copyBytes(outPixels, count: height * width * 3),
            width: width, height: height)
        return image
    }

    // MARK: - Chart frame decode

    /// The decoded chart frame for the grid plus its preview,
    /// without the Grid. `pixels` is the float32 EXR frame to
    /// pass to sc_chart_grid_from_pixels with corners and the window; the
    /// preview is sampled every `previewStep` rows and columns and uses the
    /// frame's roll family (lo/hi are nil for reversal frames).
    public struct ChartDecode: Sendable {
        public let width: Int
        public let height: Int
        public let pixels: FloatRGBImage
        public let preview: RGBImage
        public let previewStep: Int
        public let previewLo: [Double]?
        public let previewHi: [Double]?
    }

    /// Decode one EXR chart frame.
    public static func decodeChart(path: String) throws -> ChartDecode {
        let reversal = isReversalPath(path)
        var outPixels: UnsafeMutablePointer<Float>?
        var outH: Int32 = 0
        var outW: Int32 = 0
        var outPreview: UnsafeMutablePointer<UInt8>?
        var outPH: Int32 = 0
        var outPW: Int32 = 0
        var outStep: Int32 = 0
        var lo = [0.0, 0.0, 0.0]
        var hi = [1.0, 1.0, 1.0]
        var hasLimits: Int32 = 0
        let code: Int32 = lo.withUnsafeMutableBufferPointer { loBuf in
            hi.withUnsafeMutableBufferPointer { hiBuf in
                ScanCore.withCString(path) { pathC in
                    sc_imaging_decode_chart(
                        pathC, reversal ? 1 : 0, &outPixels, &outH, &outW,
                        &outPreview, &outPH, &outPW, &outStep,
                        loBuf.baseAddress, hiBuf.baseAddress, &hasLimits)
                }
            }
        }
        try ScanCore.check(code, what: "scancore imaging_decode_chart")
        let width = Int(outW)
        let height = Int(outH)
        let pixels = FloatRGBImage(pointer: outPixels, width: width, height: height)
        let preview = RGBImage(
            pixels: copyBytes(outPreview, count: Int(outPH) * Int(outPW) * 3),
            width: Int(outPW), height: Int(outPH))
        return ChartDecode(
            width: width, height: height, pixels: pixels, preview: preview,
            previewStep: Int(outStep),
            previewLo: hasLimits != 0 ? lo : nil,
            previewHi: hasLimits != 0 ? hi : nil)
    }

    // MARK: - Chart crop

    public struct ChartCrop: Sendable {
        public let x0: Int
        public let y0: Int
        public let x1: Int
        public let y1: Int
        public let image: RGBImage
    }

    /// Full-resolution crop of a chart frame with the
    /// preview's mapping; lo/hi nil recomputes the density limits.
    public static func decodeCrop(
        path: String, x0: Int, y0: Int, x1: Int, y1: Int,
        lo: [Double]? = nil, hi: [Double]? = nil
    ) throws -> ChartCrop {
        let reversal = isReversalPath(path)
        let useLimits = lo != nil && hi != nil
        var loCopy = lo ?? [0.0, 0.0, 0.0]
        var hiCopy = hi ?? [1.0, 1.0, 1.0]
        var outPixels: UnsafeMutablePointer<UInt8>?
        var outH: Int32 = 0
        var outW: Int32 = 0
        var rx0: Int32 = 0
        var ry0: Int32 = 0
        var rx1: Int32 = 0
        var ry1: Int32 = 0
        let code: Int32 = loCopy.withUnsafeMutableBufferPointer { loBuf in
            hiCopy.withUnsafeMutableBufferPointer { hiBuf in
                ScanCore.withCString(path) { pathC in
                    sc_imaging_decode_crop(
                        pathC, reversal ? 1 : 0, Int32(x0), Int32(y0), Int32(x1), Int32(y1),
                        useLimits ? loBuf.baseAddress : nil,
                        useLimits ? hiBuf.baseAddress : nil,
                        &outPixels, &outH, &outW, &rx0, &ry0, &rx1, &ry1)
                }
            }
        }
        try ScanCore.check(code, what: "scancore imaging_decode_crop")
        let image = RGBImage(
            pixels: copyBytes(outPixels, count: Int(outH) * Int(outW) * 3),
            width: Int(outW), height: Int(outH))
        return ChartCrop(
            x0: Int(rx0), y0: Int(ry0), x1: Int(rx1), y1: Int(ry1), image: image)
    }

    // MARK: - Pillow LANCZOS resize

    /// Pillow Image.resize(..., Resampling.LANCZOS) on height x width x
    /// channels (1 grey or 3 RGB) uint8 samples, exact pixels.
    public static func resizeLanczos(
        pixels: [UInt8], height: Int, width: Int, channels: Int,
        outHeight: Int, outWidth: Int
    ) throws -> [UInt8] {
        guard height > 0, width > 0, outHeight > 0, outWidth > 0,
              channels == 1 || channels == 3 else {
            throw ServiceError.value("invalid image dimensions or channels")
        }
        guard pixels.count == height * width * channels else {
            throw ServiceError.value("pixel buffer size does not match the image")
        }
        var out: UnsafeMutablePointer<UInt8>?
        let code: Int32 = pixels.withUnsafeBufferPointer { src in
            sc_imaging_resize_lanczos(
                src.baseAddress, Int32(height), Int32(width), Int32(channels),
                Int32(outHeight), Int32(outWidth), &out)
        }
        try ScanCore.check(code, what: "scancore imaging_resize_lanczos")
        return copyBytes(out, count: outHeight * outWidth * channels)
    }

    /// Pillow LANCZOS resize of an RGB image.
    public static func resizeLanczos(
        _ image: RGBImage, width: Int, height: Int
    ) throws -> RGBImage {
        guard image.pixels.count == image.width * image.height * 3 else {
            throw ServiceError.value("pixel buffer size does not match the image")
        }
        let pixels = try resizeLanczos(
            pixels: image.pixels, height: image.height, width: image.width, channels: 3,
            outHeight: height, outWidth: width)
        return RGBImage(pixels: pixels, width: width, height: height)
    }

    // MARK: - Anchor crop

    /// Anchor crop on an RGB uint8 preview: box scaled by `step`,
    /// clamped to the image, then enlarged by integer nearest-neighbour repeat
    /// when both sides are below 320 (factor up to 8). Returns the RGB crop.
    public static func anchorCrop(
        pixels: [UInt8], width: Int, height: Int, channels: Int = 3,
        step: Int, box: [Int]
    ) throws -> RGBImage {
        guard box.count == 4 else {
            throw ServiceError.value("box needs four coordinates")
        }
        guard channels >= 1, width >= 0, height >= 0,
              pixels.count == width * height * channels else {
            throw ServiceError.value("pixel buffer size does not match the image")
        }
        if width == 0 || height == 0 {
            throw ServiceError.value("empty preview image")
        }
        let effectiveStep = max(1, step)
        let x0 = box[0], y0 = box[1], x1 = box[2], y1 = box[3]
        let sx0 = max(0, min(width - 1, floorDiv(x0, effectiveStep)))
        let sy0 = max(0, min(height - 1, floorDiv(y0, effectiveStep)))
        let sx1 = max(sx0 + 1, min(width, ceilDivPython(x1, effectiveStep)))
        let sy1 = max(sy0 + 1, min(height, ceilDivPython(y1, effectiveStep)))
        var cropW = sx1 - sx0
        var cropH = sy1 - sy0
        if cropW <= 0 || cropH <= 0 {
            cropW = width
            cropH = height
            // fall back to the whole image
            let rgb = packRGB(
                pixels: pixels, width: width, height: height, channels: channels,
                x0: 0, y0: 0, w: width, h: height)
            return try anchorEnlarge(rgb)
        }
        let crop = packRGB(
            pixels: pixels, width: width, height: height, channels: channels,
            x0: sx0, y0: sy0, w: cropW, h: cropH)
        return try anchorEnlarge(crop)
    }

    private static func anchorEnlarge(_ crop: RGBImage) throws -> RGBImage {
        if crop.width < 320 && crop.height < 320 {
            let factor = max(1, min(8, 320 / max(1, crop.width)))
            if factor > 1 {
                let outW = crop.width * factor
                let outH = crop.height * factor
                var out = [UInt8](repeating: 0, count: outW * outH * 3)
                for y in 0..<outH {
                    let sy = y / factor
                    for x in 0..<outW {
                        let sx = x / factor
                        let s = (sy * crop.width + sx) * 3
                        let d = (y * outW + x) * 3
                        out[d] = crop.pixels[s]
                        out[d + 1] = crop.pixels[s + 1]
                        out[d + 2] = crop.pixels[s + 2]
                    }
                }
                return RGBImage(pixels: out, width: outW, height: outH)
            }
        }
        return crop
    }

    private static func packRGB(
        pixels: [UInt8], width: Int, height: Int, channels: Int,
        x0: Int, y0: Int, w: Int, h: Int
    ) -> RGBImage {
        var out = [UInt8](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            for x in 0..<w {
                let s = ((y0 + y) * width + (x0 + x)) * channels
                let d = (y * w + x) * 3
                if channels == 1 {
                    let v = pixels[s]
                    out[d] = v
                    out[d + 1] = v
                    out[d + 2] = v
                } else {
                    out[d] = pixels[s]
                    out[d + 1] = pixels[s + 1]
                    out[d + 2] = pixels[s + 2]
                }
            }
        }
        return RGBImage(pixels: out, width: w, height: h)
    }

    private static func floorDiv(_ a: Int, _ b: Int) -> Int {
        let q = a / b
        let r = a % b
        return (r != 0 && ((r < 0) != (b < 0))) ? q - 1 : q
    }

    // Python: -(-x1 // step)
    private static func ceilDivPython(_ x: Int, _ step: Int) -> Int {
        -floorDiv(-x, step)
    }

    // MARK: - Shared helpers

    static func copyBytes(_ pointer: UnsafeMutablePointer<UInt8>?, count: Int) -> [UInt8] {
        guard let pointer = pointer else { return [] }
        defer { sc_free(UnsafeMutableRawPointer(pointer)) }
        if count <= 0 { return [] }
        return Array(UnsafeBufferPointer(start: pointer, count: count))
    }
}
