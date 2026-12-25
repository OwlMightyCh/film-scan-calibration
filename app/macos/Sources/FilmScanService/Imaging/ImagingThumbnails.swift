import CScanCore
import CryptoKit
import Darwin
import Foundation

/// Cache naming for a frame thumbnail.
public struct ThumbnailCacheInfo: Equatable, Sendable {
    public let key: String
    public let fileName: String
    public let cachePath: String
    public let family: String
}

/// A thumbnail result: the RGB pixels, the cache file written or read, and
/// its key.
public struct Thumbnail: Sendable {
    public let image: RGBImage
    public let cachePath: String
    public let key: String
}

public extension Imaging {
    /// colorchecker_calibration_gui.py:28 THUMB_STEP.
    static let thumbnailStep = 16

    /// The app preview cached as PNG under
    /// app_<stem>_<key>.png in cacheDir. step defaults to THUMB_STEP (16); a
    /// maxSide scales the step to the long side and resizes with LANCZOS when
    /// either side still exceeds it.
    static func thumbnail(
        path: String, cacheDir: String, step: Int? = nil, maxSide: Int? = nil
    ) throws -> Thumbnail {
        let info = try thumbnailCacheInfo(
            path: path, cacheDir: cacheDir, step: step, maxSide: maxSide)
        if let cached = try? readPNGAsRGB(path: info.cachePath) {
            return Thumbnail(image: cached, cachePath: info.cachePath, key: info.key)
        }
        var image = try decodePreviewRGB(path: path, step: step ?? thumbnailStep, maxSide: maxSide)
        if let maxSide = maxSide {
            let limit = maxSide
            if image.width > limit || image.height > limit {
                let w = image.width
                let h = image.height
                let newW: Int
                let newH: Int
                if w >= h {
                    newW = limit
                    newH = max(
                        1, Int((Double(h * limit) / Double(w)).rounded(.toNearestOrEven)))
                } else {
                    newW = max(
                        1, Int((Double(w * limit) / Double(h)).rounded(.toNearestOrEven)))
                    newH = limit
                }
                image = try resizeLanczos(image, width: newW, height: newH)
            }
        }
        try createCacheDirectory(cacheDir)
        try writePNG(path: info.cachePath, image: image)
        return Thumbnail(image: image, cachePath: info.cachePath, key: info.key)
    }

    /// The cache file name and key calibration.thumbnail uses for the file's
    /// current stat, roll family and arguments.
    static func thumbnailCacheInfo(
        path: String, cacheDir: String, step: Int? = nil, maxSide: Int? = nil
    ) throws -> ThumbnailCacheInfo {
        let st = try fileStat(path)
        let family = rollFilmFamily(path)
        let tag = family == "reversal" ? "reversal" : "negative"
        let sideTag = maxSide.map { "|\($0)" } ?? ""
        let text = "\(pathName(path))|\(st.size)|\(st.mtimeNs)|\(tag)|app-preview-v2\(sideTag)"
        let key = sha1Prefix12(text)
        let stem = PyPath.stem(path)
        let fileName = "app_\(stem)_\(key).png"
        return ThumbnailCacheInfo(
            key: key, fileName: fileName, cachePath: joinPath(cacheDir, fileName),
            family: family)
    }

    /// The calibration frame preview
    /// cached as cal_<stem>_<key>.png in cacheDir, long side up to maxSide
    /// (default 1024) with a LANCZOS resize when needed.
    static func calibThumbnail(
        path: String, cacheDir: String, maxSide: Int = 1024
    ) throws -> RGBImage {
        let info = try calibThumbCacheInfo(path: path, cacheDir: cacheDir, maxSide: maxSide)
        if let cached = try? readPNGAsRGB(path: info.cachePath) {
            return cached
        }
        let rgb = try decodePreviewRGB(path: path, step: nil, maxSide: maxSide)
        var image = rgb
        if maxSide != 0 && max(image.width, image.height) > maxSide {
            let w = image.width
            let h = image.height
            let newW: Int
            let newH: Int
            if w >= h {
                newW = maxSide
                newH = max(
                    1, Int((Double(h * maxSide) / Double(w)).rounded(.toNearestOrEven)))
            } else {
                newW = max(
                    1, Int((Double(w * maxSide) / Double(h)).rounded(.toNearestOrEven)))
                newH = maxSide
            }
            image = try resizeLanczos(image, width: newW, height: newH)
        }
        try createCacheDirectory(cacheDir)
        try writePNG(path: info.cachePath, image: image)
        return image
    }

    /// The cache file name and key a calibration thumbnail uses.
    static func calibThumbCacheInfo(
        path: String, cacheDir: String, maxSide: Int = 1024
    ) throws -> ThumbnailCacheInfo {
        let st = try fileStat(path)
        let family = rollFilmFamily(path)
        let tag = family == "reversal" ? "reversal" : "negative"
        let text = "\(pathName(path))|\(st.size)|\(st.mtimeNs)|\(tag)|\(maxSide)|cal-preview-step"
        let key = sha1Prefix12(text)
        let stem = PyPath.stem(path)
        let fileName = "cal_\(stem)_\(key).png"
        return ThumbnailCacheInfo(
            key: key, fileName: fileName, cachePath: joinPath(cacheDir, fileName),
            family: family)
    }

    /// The app's cache folder for frame
    /// previews of a roll folder (<home>/Library/Caches/Film Scan/previews/
    /// <folder name>-<digest>).
    static func thumbnailCacheDir(roll: String) throws -> String {
        let path = PyPath.expandUser(roll)
        let resolved = PyPath.realPath(path)
        let digest = String(sha1Hex(resolved).prefix(12))
        let root = Paths.homeDirectory() + "/Library/Caches/Film Scan/previews"
        let name = pathName(path)
        let base = name.isEmpty ? "roll" : name
        return root + "/\(base)-\(digest)"
    }

    private static func decodePreviewRGB(
        path: String, step: Int?, maxSide: Int?
    ) throws -> RGBImage {
        var out: UnsafeMutablePointer<Float>?
        var h: Int32 = 0
        var w: Int32 = 0
        let readCode = ScanCore.withCString(path) { sc_exr_read($0, &out, &h, &w, nil) }
        try ScanCore.check(readCode, what: "scancore exr_read")
        defer {
            if let pointer = out { sc_free(UnsafeMutableRawPointer(pointer)) }
        }
        guard let pointer = out, h > 0, w > 0 else {
            throw ServiceError.runtime("EXR: empty image")
        }
        var actualStep = step ?? thumbnailStep
        if let maxSide = maxSide {
            let longSide = max(Int(h), Int(w))
            if maxSide > 0 && longSide > 0 {
                actualStep = max(
                    1, Int(floor(Double(longSide) / Double(maxSide))))
            } else {
                actualStep = 1
            }
        }
        let reversal = isReversalPath(path)
        let (image, _, _) = try previewPointer(
            pointer, height: Int(h), width: Int(w), step: actualStep, reversal: reversal)
        return image
    }

    private static func createCacheDirectory(_ directory: String) throws {
        do {
            try FileManager.default.createDirectory(
                atPath: directory, withIntermediateDirectories: true)
        } catch {
            throw ServiceError.os(error.localizedDescription)
        }
    }

    private static func fileStat(_ path: String) throws -> (size: Int64, mtimeNs: Int64) {
        var info = stat()
        let status = path.withCString { stat($0, &info) }
        if status != 0 {
            throw ServiceError.os(String(cString: strerror(errno)))
        }
        let mtime = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000
            + Int64(info.st_mtimespec.tv_nsec)
        return (Int64(info.st_size), mtime)
    }

    private static func sha1Hex(_ text: String) -> String {
        let digest = Array(Insecure.SHA1.hash(data: Data(text.utf8)))
        var out = ""
        out.reserveCapacity(digest.count * 2)
        for byte in digest {
            out += String(format: "%02x", byte)
        }
        return out
    }

    private static func sha1Prefix12(_ text: String) -> String {
        String(sha1Hex(text).prefix(12))
    }
}
