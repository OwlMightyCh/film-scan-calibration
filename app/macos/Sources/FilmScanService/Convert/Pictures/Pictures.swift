import CScanCore
import CoreGraphics
import Foundation
import ImageIO

/// Frame pictures: quick previews from embedded JPEGs and true
/// previews from the raw samples, decoded through ScanCore.
public enum Pictures {
    private struct RGBImage {
        var pixels: [UInt8]
        var width: Int
        var height: Int
    }

    /// Decode three capture
    /// files (R, G, B), scan mode, quality "quick" or "true", and max side
    /// (nil: none). Thread-safe; each call uses its own decoders and buffers.
    public static func decode(
        files: [String],
        mode: String,
        quality: String,
        maxSide: Int? = nil
    ) throws -> Picture {
        guard quality == "quick" || quality == "true" else {
            throw ServiceError.value(
                "unknown picture quality: \(PyText.pythonReprString(quality))")
        }
        if quality == "true" {
            guard files.count == 3 else {
                throw ServiceError.value("true needs three capture files (R, G, B)")
            }
            return try decodeTrue(files: files, mode: mode, maxSide: maxSide)
        }
        guard files.count == 3 else {
            throw ServiceError.value("quick needs three capture files (R, G, B)")
        }
        return try decodeQuick(files: files, maxSide: maxSide)
    }

    // ------------------------------------------------------------- true path

    private static func decodeTrue(
        files: [String], mode: String, maxSide: Int?
    ) throws -> Picture {
        let maxSideValue = Int32(clamping: maxSide ?? 0)
        var outPixels: UnsafeMutablePointer<UInt8>?
        var outH: Int32 = 0
        var outW: Int32 = 0
        var outFullW: Int32 = 0
        var outFullH: Int32 = 0
        let code: Int32 = ScanCore.withCString(files[0]) { p0 in
            ScanCore.withCString(files[1]) { p1 in
                ScanCore.withCString(files[2]) { p2 in
                    ScanCore.withCString(mode) { modeC in
                        let paths: [UnsafePointer<CChar>?] = [p0, p1, p2]
                        return paths.withUnsafeBufferPointer { buffer in
                            sc_picture_true(
                                buffer.baseAddress, modeC, maxSideValue, 1,
                                &outPixels, &outH, &outW, &outFullW, &outFullH)
                        }
                    }
                }
            }
        }
        defer {
            if let pointer = outPixels {
                sc_free(UnsafeMutableRawPointer(pointer))
            }
        }
        if code != Int32(SC_OK) {
            throw pictureError(code: code, what: "scancore picture_true")
        }
        let width = Int(outW)
        let height = Int(outH)
        let count = width * height * 3
        var pixels: [UInt8] = []
        if count > 0, let pointer = outPixels {
            pixels = Array(UnsafeBufferPointer(start: pointer, count: count))
        }
        return Picture(
            pixels: pixels, width: width, height: height,
            fullSize: PictureSize(width: Int(outFullW), height: Int(outFullH)))
    }

    // ------------------------------------------------------------ quick path

    private static func decodeQuick(files: [String], maxSide: Int?) throws -> Picture {
        var shape: (height: Int, width: Int)?
        var rgb: [Float] = []
        for (index, path) in files.enumerated() {
            let name = ConvertText.pathName(path)
            if isTiffPath(path) {
                throw ServiceError(
                    "NoQuickPicture", "\(name) is a TIFF, which has no embedded JPEG")
            }
            let jpeg = try extractThumbnail(path: path, name: name)
            let decoded = try decodeJPEG(jpeg)
            let preview = try quickResize(decoded, maxSide: maxSide)
            if let current = shape {
                if current.height != preview.height || current.width != preview.width {
                    throw ServiceError.value(
                        "captures differ in preview size: (\(current.height), \(current.width))"
                            + " vs (\(preview.height), \(preview.width))")
                }
            } else {
                shape = (preview.height, preview.width)
                rgb = [Float](repeating: 0, count: preview.width * preview.height * 3)
            }
            let count = preview.width * preview.height
            let code: Int32 = preview.pixels.withUnsafeBufferPointer { srcBuf in
                rgb.withUnsafeMutableBufferPointer { dstBuf in
                    sc_picture_quick_channel(
                        srcBuf.baseAddress, count, Int32(index),
                        dstBuf.baseAddress!.advanced(by: index), 3)
                }
            }
            if code != Int32(SC_OK) {
                throw pictureError(code: code, what: "scancore picture_quick_channel")
            }
        }
        let height = shape?.height ?? 0
        let width = shape?.width ?? 0
        let pixels = try displayMirrored(rgb, height: height, width: width)
        return Picture(pixels: pixels, width: width, height: height, fullSize: nil)
    }

    private static func extractThumbnail(path: String, name: String) throws -> Data {
        var handle: OpaquePointer?
        let openCode = ScanCore.withCString(path) { sc_raw_open_preview($0, &handle) }
        guard openCode == Int32(SC_OK), let raw = handle else {
            let inner = ScanCore.lastError()
            throw rawPyError(code: openCode, inner: inner)
        }
        defer { sc_raw_close(raw) }
        var out: UnsafeMutablePointer<UInt8>?
        var length: Int = 0
        var format: Int32 = 0
        let code = sc_raw_thumbnail(raw, &out, &length, &format)
        if code != Int32(SC_OK) {
            let message = ScanCore.lastError()
            if code == Int32(SC_ERR_UNSUPPORTED)
                && (message == "no thumbnail" || message == "unsupported thumbnail")
            {
                throw ServiceError(
                    "NoQuickPicture", "\(name) has no embedded JPEG preview")
            }
            throw rawPyError(code: code, inner: message)
        }
        defer {
            if let pointer = out {
                sc_free(UnsafeMutableRawPointer(pointer))
            }
        }
        // rawpy.ThumbFormat.JPEG is 1; anything else is not a JPEG preview.
        guard format == 1, let pointer = out, length > 0 else {
            throw ServiceError("NoQuickPicture", "\(name) has no embedded JPEG preview")
        }
        return Data(bytes: pointer, count: length)
    }

    private static func rawPyError(code: Int32, inner: String) -> ServiceError {
        if code == Int32(SC_ERR_INVALID) {
            return ServiceError.value(inner)
        }
        if code == Int32(SC_ERR_MEMORY) {
            return ServiceError("MemoryError", inner)
        }
        let type: String
        switch code {
        case Int32(SC_ERR_IO): type = "LibRawIOError"
        case Int32(SC_ERR_UNSUPPORTED): type = "LibRawFileUnsupportedError"
        default: type = "LibRawError"
        }
        let message = inner.hasPrefix("b'") ? inner : "b'\(inner)'"
        return ServiceError(type, message)
    }

    private static func pictureError(code: Int32, what: String) -> ServiceError {
        let message = ScanCore.lastError()
        switch code {
        case Int32(SC_ERR_INVALID):
            return ServiceError.value(message.isEmpty ? what : message)
        case Int32(SC_ERR_MEMORY):
            return ServiceError("MemoryError", message.isEmpty ? what : message)
        default:
            if message.hasPrefix("b'") {
                return ServiceError(rawPyType(for: code), message)
            }
            if code == Int32(SC_ERR_IO) {
                return ServiceError.os(message.isEmpty ? what : message)
            }
            return ServiceError.runtime(message.isEmpty ? what : message)
        }
    }

    private static func rawPyType(for code: Int32) -> String {
        switch code {
        case Int32(SC_ERR_IO): return "LibRawIOError"
        case Int32(SC_ERR_UNSUPPORTED): return "LibRawFileUnsupportedError"
        default: return "LibRawError"
        }
    }

    private static func displayMirrored(
        _ rgb: [Float], height: Int, width: Int
    ) throws -> [UInt8] {
        let count = height * width * 3
        if count == 0 { return [] }
        var out: UnsafeMutablePointer<UInt8>?
        let code: Int32 = rgb.withUnsafeBufferPointer { buffer in
            sc_picture_display(buffer.baseAddress, Int32(height), Int32(width), &out)
        }
        defer {
            if let pointer = out {
                sc_free(UnsafeMutableRawPointer(pointer))
            }
        }
        if code != Int32(SC_OK) {
            throw pictureError(code: code, what: "scancore picture_display")
        }
        guard let pointer = out else { return [] }
        return Array(UnsafeBufferPointer(start: pointer, count: count))
    }

    // ------------------------------------------------------- JPEG and resizing

    /// Through sc_picture_quick_resize: PIL's draft and
    /// thumbnail size and average rules on the decoded JPEG pixels.
    private static func quickResize(_ image: RGBImage, maxSide: Int?) throws -> RGBImage {
        let maxSideValue = Int32(clamping: maxSide ?? 0)
        var out: UnsafeMutablePointer<UInt8>?
        var outH: Int32 = 0
        var outW: Int32 = 0
        let code: Int32 = image.pixels.withUnsafeBufferPointer { buffer in
            sc_picture_quick_resize(
                buffer.baseAddress, Int32(image.height), Int32(image.width),
                maxSideValue, &out, &outH, &outW)
        }
        defer {
            if let pointer = out {
                sc_free(UnsafeMutableRawPointer(pointer))
            }
        }
        if code != Int32(SC_OK) {
            throw pictureError(code: code, what: "scancore picture_quick_resize")
        }
        let width = Int(outW)
        let height = Int(outH)
        let count = width * height * 3
        var pixels: [UInt8] = []
        if count > 0, let pointer = out {
            pixels = Array(UnsafeBufferPointer(start: pointer, count: count))
        }
        return RGBImage(pixels: pixels, width: width, height: height)
    }

    private static func packRGB(
        _ source: UnsafePointer<UInt8>, height: Int, width: Int, stride: Int,
        bytesPerPixel: Int, channelOffset: Int, gray: Bool
    ) throws -> [UInt8] {
        var out: UnsafeMutablePointer<UInt8>?
        let code = sc_picture_pack_rgb(
            source, Int32(height), Int32(width), Int32(stride),
            Int32(bytesPerPixel), Int32(channelOffset), gray ? 1 : 0, &out)
        defer {
            if let pointer = out {
                sc_free(UnsafeMutableRawPointer(pointer))
            }
        }
        if code != Int32(SC_OK) {
            throw pictureError(code: code, what: "scancore picture_pack_rgb")
        }
        guard let pointer = out else { return [] }
        return Array(UnsafeBufferPointer(start: pointer, count: width * height * 3))
    }

    private static func decodeJPEG(_ data: Data) throws -> RGBImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw ServiceError.runtime("cannot decode embedded JPEG preview")
        }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else {
            throw ServiceError.runtime("cannot decode embedded JPEG preview")
        }
        // The CGImage sample bytes are the decoded JPEG values in the image's
        // own colour space; reading them directly applies no colour profile and
        // ignores EXIF orientation, as PIL's Image.open does.
        if image.bitsPerComponent == 8, let space = image.colorSpace,
           let provider = image.dataProvider, let cf = provider.data
        {
            let bytes = CFDataGetBytePtr(cf)!
            let rowBytes = image.bytesPerRow
            if space.model == .monochrome, image.bitsPerPixel == 8 {
                let out = try packRGB(
                    bytes, height: height, width: width, stride: rowBytes,
                    bytesPerPixel: 1, channelOffset: 0, gray: true)
                return RGBImage(pixels: out, width: width, height: height)
            }
            if space.model == .rgb,
               image.bitmapInfo.intersection(.byteOrderMask).isEmpty
            {
                let bytesPerPixel = image.bitsPerPixel / 8
                var channelOffset = -1
                if image.bitsPerPixel == 32 {
                    switch image.alphaInfo {
                    case .none, .noneSkipLast: channelOffset = 0
                    case .noneSkipFirst: channelOffset = 1
                    default: channelOffset = -1
                    }
                } else if image.bitsPerPixel == 24 && image.alphaInfo == .none {
                    channelOffset = 0
                }
                if channelOffset >= 0 {
                    let out = try packRGB(
                        bytes, height: height, width: width, stride: rowBytes,
                        bytesPerPixel: bytesPerPixel, channelOffset: channelOffset,
                        gray: false)
                    return RGBImage(pixels: out, width: width, height: height)
                }
            }
        }
        // Fallback for other layouts: draw into the image's own colour space
        // (no conversion to a display profile) and keep the RGB bytes.
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let space = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        let drawn: Bool = rgba.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else {
            throw ServiceError.runtime("cannot decode embedded JPEG preview")
        }
        let out: [UInt8] = try rgba.withUnsafeBufferPointer { buffer in
            try packRGB(
                buffer.baseAddress!, height: height, width: width, stride: width * 4,
                bytesPerPixel: 4, channelOffset: 0, gray: false)
        }
        return RGBImage(pixels: out, width: width, height: height)
    }

    // ---------------------------------------------------------------- paths

    private static func isTiffPath(_ path: String) -> Bool {
        let name = ConvertText.pathName(path)
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        let suffix = name[dot...].lowercased()
        return suffix == ".tif" || suffix == ".tiff"
    }
}
