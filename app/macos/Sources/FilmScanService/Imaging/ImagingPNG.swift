import CScanCore
import CoreGraphics
import Foundation
import ImageIO

/// PNG through ImageIO: 8-bit RGB and grey untagged (no colour profile),
/// atomic writes; 8-bit PNG reads to RGB with Pillow convert("RGB") semantics
/// (alpha dropped, palette expanded, greyscale replicated).
public extension Imaging {
    /// Writes an RGB image as an untagged 8-bit RGB PNG atomically.
    static func writePNG(path: String, image: RGBImage) throws {
        guard image.width > 0, image.height > 0,
              image.pixels.count == image.width * image.height * 3 else {
            throw ServiceError.value("image_ref needs H x W or H x W x 3 pixels, got " +
                                     "(\(image.height), \(image.width), 3)")
        }
        try writePNG(
            path: path, pixels: image.pixels, width: image.width, height: image.height,
            channels: 3)
    }

    /// Writes an 8-bit grey buffer as an untagged grayscale PNG atomically.
    static func writePNGGrey(
        path: String, pixels: [UInt8], width: Int, height: Int
    ) throws {
        guard width > 0, height > 0, pixels.count == width * height else {
            throw ServiceError.value("image_ref needs H x W or H x W x 3 pixels, got " +
                                     "(\(height), \(width), 1)")
        }
        try writePNG(path: path, pixels: pixels, width: width, height: height, channels: 1)
    }

    /// Writes an 8-bit RGB or grey buffer as an untagged PNG atomically.
    static func writePNG(
        path: String, pixels: [UInt8], width: Int, height: Int, channels: Int
    ) throws {
        guard channels == 1 || channels == 3 else {
            throw ServiceError.value("PNG write supports one or three channels")
        }
        guard width > 0, height > 0, pixels.count == width * height * channels else {
            throw ServiceError.value("pixel buffer size does not match the image")
        }
        let data = try encodePNG(
            pixels: pixels, width: width, height: height, channels: channels)
        do {
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            throw ServiceError.os(error.localizedDescription)
        }
    }

    /// Encodes an 8-bit RGB or grey image as PNG bytes through ImageIO with
    /// every ancillary chunk (colour profile, sRGB, gAMA, text and other
    /// metadata) dropped.
    static func encodePNG(
        pixels: [UInt8], width: Int, height: Int, channels: Int
    ) throws -> Data {
        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData) else {
            throw ServiceError.runtime("cannot create PNG pixel provider")
        }
        let space: CGColorSpace
        let bitsPerPixel: Int
        if channels == 1 {
            space = CGColorSpaceCreateDeviceGray()
            bitsPerPixel = 8
        } else {
            space = CGColorSpaceCreateDeviceRGB()
            bitsPerPixel = 24
        }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue)
        guard let image = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: bitsPerPixel,
            bytesPerRow: width * channels, space: space, bitmapInfo: bitmapInfo,
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else {
            throw ServiceError.runtime("cannot create PNG image")
        }
        let target = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            target, "public.png" as CFString, 1, nil)
        else {
            throw ServiceError.runtime("cannot create PNG destination")
        }
        CGImageDestinationAddImage(
            destination, image,
            [kCGImagePropertyPNGDictionary: [
                kCGImagePropertyPNGCompressionFilter: IMAGEIO_PNG_FILTER_NONE,
            ]] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ServiceError.runtime("cannot encode PNG image")
        }
        return stripAncillary(target as Data)
    }

    /// Keeps the PNG signature and critical chunks (uppercase first letter of
    /// the chunk type), dropping every ancillary chunk.
    private static func stripAncillary(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 8 else { return data }
        var out = Data(bytes[0..<8])
        var pos = 8
        while pos + 12 <= bytes.count {
            let length = (Int(bytes[pos]) << 24) | (Int(bytes[pos + 1]) << 16)
                | (Int(bytes[pos + 2]) << 8) | Int(bytes[pos + 3])
            let chunkEnd = pos + 12 + length
            if chunkEnd > bytes.count { break }
            let typeFirst = bytes[pos + 4]
            if (typeFirst & 0x20) == 0 {
                out.append(contentsOf: bytes[pos..<chunkEnd])
            }
            pos = chunkEnd
        }
        return out
    }

    /// Reads an 8-bit PNG to RGB as Pillow's Image.open(path).convert("RGB"):
    /// raw channel values (no colour management), alpha dropped, greyscale
    /// replicated, palette entries expanded.
    static func readPNGAsRGB(path: String) throws -> RGBImage {
        let url = URL(fileURLWithPath: path) as CFURL
        guard let source = CGImageSourceCreateWithURL(url, nil) else {
            throw ServiceError.os("cannot open image: \(path)")
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ServiceError.os("cannot identify image file: \(path)")
        }
        return try rgbFromCGImage(image)
    }

    /// Opens an image file and converts it to RGB like
    /// Pillow's Image.open(path).convert("RGB"). PNGs take the exact raw path;
    /// other formats are drawn through ImageIO.
    static func loadImageRGB(path: String) throws -> RGBImage {
        let url = URL(fileURLWithPath: path) as CFURL
        guard let source = CGImageSourceCreateWithURL(url, nil) else {
            throw ServiceError.os("cannot open image: \(path)")
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ServiceError.os("cannot identify image file: \(path)")
        }
        let type = CGImageSourceGetType(source) as String?
        if type == "public.png" {
            return try rgbFromCGImage(image)
        }
        return try drawImageToRGB(image)
    }

    private static func rgbFromCGImage(_ image: CGImage) throws -> RGBImage {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else {
            return RGBImage(pixels: [], width: width, height: height)
        }
        guard let provider = image.dataProvider,
              let data = provider.data,
              image.bitsPerComponent == 8,
              let colorSpace = image.colorSpace,
              colorSpace.model != .indexed else {
            return try drawImageToRGB(image)
        }
        let bytes = [UInt8](data as Data)
        let stride = image.bytesPerRow
        guard stride >= 0, bytes.count >= stride * height else {
            return try drawImageToRGB(image)
        }
        let bpp = image.bitsPerPixel
        var out = [UInt8](repeating: 0, count: width * height * 3)
        let alpha = image.alphaInfo
        switch bpp {
        case 8:
            for y in 0..<height {
                let base = y * stride
                for x in 0..<width {
                    let value = bytes[base + x]
                    let d = (y * width + x) * 3
                    out[d] = value
                    out[d + 1] = value
                    out[d + 2] = value
                }
            }
        case 16:
            for y in 0..<height {
                let base = y * stride
                for x in 0..<width {
                    let value = bytes[base + x * 2]
                    let d = (y * width + x) * 3
                    out[d] = value
                    out[d + 1] = value
                    out[d + 2] = value
                }
            }
        case 24:
            for y in 0..<height {
                let base = y * stride
                for x in 0..<width {
                    let s = base + x * 3
                    let d = (y * width + x) * 3
                    out[d] = bytes[s]
                    out[d + 1] = bytes[s + 1]
                    out[d + 2] = bytes[s + 2]
                }
            }
        case 32:
            let first = alpha == .first || alpha == .noneSkipFirst
                || alpha == .premultipliedFirst
            let offset = first ? 1 : 0
            for y in 0..<height {
                let base = y * stride
                for x in 0..<width {
                    let s = base + x * 4 + offset
                    let d = (y * width + x) * 3
                    out[d] = bytes[s]
                    out[d + 1] = bytes[s + 1]
                    out[d + 2] = bytes[s + 2]
                }
            }
        default:
            return try drawImageToRGB(image)
        }
        return RGBImage(pixels: out, width: width, height: height)
    }

    private static func drawImageToRGB(_ image: CGImage) throws -> RGBImage {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else {
            return RGBImage(pixels: [], width: width, height: height)
        }
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.noneSkipLast.rawValue
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: info) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else {
            throw ServiceError.runtime("cannot create bitmap context")
        }
        var out = [UInt8](repeating: 0, count: width * height * 3)
        for i in 0..<(width * height) {
            out[i * 3] = rgba[i * 4]
            out[i * 3 + 1] = rgba[i * 4 + 1]
            out[i * 3 + 2] = rgba[i * 4 + 2]
        }
        return RGBImage(pixels: out, width: width, height: height)
    }

    /// colorchecker_calibration.py:950 png_b64 on an image file: optional
    /// LANCZOS resize to `width` when the image is wider, PNG encode, and the
    /// "data:image/png;base64," URI text.
    static func pngDataURI(path: String, width: Int? = nil) throws -> String {
        let image = try loadImageRGB(path: path)
        return try pngDataURI(image: image, width: width)
    }

    /// png_b64 on pixel data already in memory.
    static func pngDataURI(image: RGBImage, width: Int? = nil) throws -> String {
        var result = image
        if let limit = width, limit != 0, image.width > limit {
            let targetHeight = max(
                1, Int((Double(image.height * limit) / Double(image.width))
                    .rounded(.toNearestOrEven)))
            result = try resizeLanczos(image, width: limit, height: targetHeight)
        }
        let data = try encodePNG(
            pixels: result.pixels, width: result.width, height: result.height, channels: 3)
        return "data:image/png;base64," + data.base64EncodedString()
    }
}
