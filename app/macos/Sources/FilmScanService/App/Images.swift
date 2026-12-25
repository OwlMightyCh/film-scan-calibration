import Darwin
import Foundation

/// One written PNG image reference.
public struct ImageRef: Equatable, Hashable, Sendable {
    public let png: String
    public let w: Int
    public let h: Int

    public init(png: String, w: Int, h: Int) {
        self.png = png
        self.w = w
        self.h = h
    }

    /// The {"png", "w", "h"} object the snapshots carry.
    public var jsonObject: JSONObject {
        var out = JSONObject()
        out["png"] = .string(png)
        out["w"] = .int(w)
        out["h"] = .int(h)
        return out
    }
}

/// Where image files go and the running number in their names. The service has
/// one, `shared`; a test that checks numbers or folder contents uses its own.
public final class ImageFolder: @unchecked Sendable {
    public static let shared = ImageFolder()
    fileprivate let lock = NSLock()
    fileprivate var path: String?
    private var counter = 0

    public init() {}

    fileprivate func nextNumber() -> Int {
        lock.lock()
        defer { lock.unlock() }
        counter += 1
        return counter
    }
}

/// Image files in the service cache folder: PNGs written
/// through ImageIO without ancillary chunks, named by a safe hint and a
/// running number.
public enum Images {
    /// Point image files at `path`, creating it if needed; returns the resolved
    /// folder path.
    @discardableResult
    public static func setCacheDir(
        _ path: String, folder: ImageFolder = .shared
    ) throws -> String {
        let expanded = PyPath.expandUser(path)
        let absolute: URL
        if expanded.hasPrefix("/") {
            absolute = URL(fileURLWithPath: expanded)
        } else {
            let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            absolute = URL(fileURLWithPath: expanded, relativeTo: cwd)
        }
        let directory = absolute.standardizedFileURL
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
        } catch {
            throw ServiceError.os(error.localizedDescription)
        }
        let resolved = resolvePath(directory.path)
        folder.lock.lock()
        folder.path = resolved
        folder.lock.unlock()
        return resolved
    }

    /// The cache folder: the one set with setCacheDir, else a fresh temporary
    /// folder (prefix "filmscan-images-").
    public static func cacheDir(folder: ImageFolder = .shared) throws -> String {
        folder.lock.lock()
        defer { folder.lock.unlock() }
        if let existing = folder.path { return existing }
        let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
        let base = FileManager.default.temporaryDirectory.path
        let trimmedBase = base.hasSuffix("/") ? String(base.dropLast()) : base
        let candidate = trimmedBase + "/filmscan-images-" + suffix
        do {
            try FileManager.default.createDirectory(
                atPath: candidate,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        } catch {
            throw ServiceError.os(error.localizedDescription)
        }
        let resolved = resolvePath(candidate)
        folder.path = resolved
        return resolved
    }

    /// Path.resolve(): realpath(3), so /var and symlinked folders resolve to
    /// the same spelling Python's Path.resolve() returns.
    private static func resolvePath(_ path: String) -> String {
        if let resolved = path.withCString({ realpath($0, nil) }) {
            let text = String(cString: resolved)
            free(UnsafeMutableRawPointer(resolved))
            return text
        }
        return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Characters outside [A-Za-z0-9_-] become
    /// "_", runs collapse, leading/trailing "_" drop, 48 characters at most,
    /// "image" when empty.
    public static func safeHint(_ nameHint: String?) -> String {
        let text = nameHint ?? ""
        var out = ""
        var pending = false
        for scalar in text.unicodeScalars {
            let v = scalar.value
            let allowed = (v >= 48 && v <= 57) || (v >= 65 && v <= 90)
                || (v >= 97 && v <= 122) || v == 95 || v == 45
            if allowed {
                if pending {
                    out.append("_")
                    pending = false
                }
                out.unicodeScalars.append(scalar)
            } else {
                pending = true
            }
        }
        var lower = out.startIndex
        var upper = out.endIndex
        while lower < upper && out[lower] == "_" {
            lower = out.index(after: lower)
        }
        while upper > lower {
            let previous = out.index(before: upper)
            if out[previous] == "_" {
                upper = previous
            } else {
                break
            }
        }
        let trimmed = String(out[lower..<upper])
        let cut = String(trimmed.prefix(48))
        return cut.isEmpty ? "image" : cut
    }

    /// Write a uint8 height x width (channels 1)
    /// or height x width x 3 / x 4 (alpha dropped) pixel buffer as a PNG.
    public static func imageRef(
        pixels: [UInt8], width: Int, height: Int, channels: Int, nameHint: String?,
        folder: ImageFolder = .shared
    ) throws -> ImageRef {
        guard width > 0, height > 0, channels == 1 || channels == 3 || channels == 4,
              pixels.count == width * height * channels else {
            throw ServiceError.value(
                "image_ref needs H x W or H x W x 3 pixels, got (\(height), \(width), \(channels))")
        }
        let count = width * height
        var gray: [UInt8]?
        var rgb: [UInt8]?
        switch channels {
        case 1:
            gray = pixels
        case 3:
            rgb = pixels
        default:
            var out = [UInt8](repeating: 0, count: count * 3)
            for i in 0..<count {
                out[i * 3] = pixels[i * 4]
                out[i * 3 + 1] = pixels[i * 4 + 1]
                out[i * 3 + 2] = pixels[i * 4 + 2]
            }
            rgb = out
        }
        let directory = try cacheDir(folder: folder)
        let hint = safeHint(nameHint)
        let number = folder.nextNumber()
        let filename = String(format: "%@-%05d.png", hint, number)
        let path = directory + "/" + filename
        if let gray = gray {
            try Imaging.writePNG(path: path, pixels: gray, width: width, height: height, channels: 1)
        } else if let rgb = rgb {
            try Imaging.writePNG(path: path, pixels: rgb, width: width, height: height, channels: 3)
        }
        return ImageRef(png: path, w: width, h: height)
    }

    public static func imageRef(
        gray pixels: [UInt8], width: Int, height: Int, nameHint: String?,
        folder: ImageFolder = .shared
    ) throws -> ImageRef {
        try imageRef(pixels: pixels, width: width, height: height, channels: 1,
                     nameHint: nameHint, folder: folder)
    }

    public static func imageRef(
        rgb pixels: [UInt8], width: Int, height: Int, nameHint: String?,
        folder: ImageFolder = .shared
    ) throws -> ImageRef {
        try imageRef(pixels: pixels, width: width, height: height, channels: 3,
                     nameHint: nameHint, folder: folder)
    }

    public static func imageRef(
        rgba pixels: [UInt8], width: Int, height: Int, nameHint: String?,
        folder: ImageFolder = .shared
    ) throws -> ImageRef {
        try imageRef(pixels: pixels, width: width, height: height, channels: 4,
                     nameHint: nameHint, folder: folder)
    }

    /// Clip 0-1 float32 values, scale by
    /// 255 with +0.5 and truncate to uint8, then write the PNG.
    public static func floatImageRef(
        values: [Float], width: Int, height: Int, channels: Int, nameHint: String?,
        folder: ImageFolder = .shared
    ) throws -> ImageRef {
        guard width > 0, height > 0, values.count == width * height * channels else {
            throw ServiceError.value(
                "image_ref needs H x W or H x W x 3 pixels, got (\(height), \(width), \(channels))")
        }
        var u8: [UInt8] = []
        u8.reserveCapacity(values.count)
        for value in values {
            if value.isNaN {
                u8.append(0)
                continue
            }
            var clamped = value
            if clamped < 0.0 { clamped = 0.0 }
            if clamped > 1.0 { clamped = 1.0 }
            let scaled = clamped * Float(255.0) + Float(0.5)
            let truncated = Int(scaled)
            if truncated <= 0 {
                u8.append(0)
            } else if truncated >= 255 {
                u8.append(255)
            } else {
                u8.append(UInt8(truncated))
            }
        }
        return try imageRef(
            pixels: u8, width: width, height: height, channels: channels,
            nameHint: nameHint, folder: folder)
    }
}
