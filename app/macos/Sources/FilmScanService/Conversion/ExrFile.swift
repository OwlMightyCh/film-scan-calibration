import CScanCore
import Foundation

/// OpenEXR files through `scancore_exr.h`: RGB pixels, the capture_metadata
/// attribute alone, and half-float RGB writes with the roll header.
public enum ExrFile {
    public struct Pixels {
        public let height: Int
        public let width: Int
        public let rgb: [Float]
        public let metadata: String?
    }

    /// Reads an RGB scanline OpenEXR (HALF or FLOAT, NONE/ZIPS/ZIP) to
    /// height x width x 3 float32, with its capture_metadata when present.
    public static func read(_ path: String) throws -> Pixels {
        var buffer: UnsafeMutablePointer<Float>?
        var height: Int32 = 0
        var width: Int32 = 0
        var metadata: UnsafeMutablePointer<CChar>?
        let code = path.withCString { cpath in
            sc_exr_read(cpath, &buffer, &height, &width, &metadata)
        }
        defer {
            if let pointer = buffer { sc_free(UnsafeMutableRawPointer(pointer)) }
            if let pointer = metadata { sc_free(UnsafeMutableRawPointer(pointer)) }
        }
        try ScanCore.check(code, what: "EXR read failed")
        let meta = metadata.map { String(cString: $0) }
        guard let pixels = buffer, height > 0, width > 0 else {
            return Pixels(height: Int(height), width: Int(width), rgb: [],
                          metadata: meta)
        }
        let count = Int(height) * Int(width) * 3
        let rgb = Array(UnsafeBufferPointer(start: pixels, count: count))
        return Pixels(height: Int(height), width: Int(width), rgb: rgb,
                      metadata: meta)
    }

    /// The capture_metadata string of an EXR header, nil when the header has
    /// no such attribute. Pixels are not decoded.
    public static func captureMetadata(_ path: String) throws -> String? {
        var out: UnsafeMutablePointer<CChar>?
        let code = path.withCString { cpath in
            sc_exr_capture_metadata(cpath, &out)
        }
        defer {
            if let pointer = out { sc_free(UnsafeMutableRawPointer(pointer)) }
        }
        try ScanCore.check(code, what: "EXR header read failed")
        guard let pointer = out else { return nil }
        return String(cString: pointer)
    }

    /// Writes height x width x 3 binary16 bits as a ZIP scanline OpenEXR with
    /// the header of the roll files. `threads < 1` uses one compression
    /// worker.
    public static func writeHalf(path: String, half: [UInt16], height: Int,
                                 width: Int, captureMetadata: String,
                                 threads: Int) throws {
        try half.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else {
                throw ServiceError.value("no pixel data to write")
            }
            try writeHalf(path: path, half: base, height: height, width: width,
                          captureMetadata: captureMetadata, threads: threads)
        }
    }

    public static func writeHalf(path: String, half: UnsafePointer<UInt16>,
                                 height: Int, width: Int, captureMetadata: String,
                                 threads: Int) throws {
        let code = path.withCString { cpath in
            captureMetadata.withCString { cmeta in
                sc_exr_write_half(cpath, half, Int32(height), Int32(width), cmeta,
                                  Int32(threads))
            }
        }
        try ScanCore.check(code, what: "EXR write failed")
    }
}
