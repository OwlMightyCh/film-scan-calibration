import CScanCore
import Foundation

/// RGB float pixels of an EXR file, read through ScanCore's EXR reader
/// (scancore_exr.h).
struct CalibrationEXRImage {
    let pixels: [Float]   // height * width * 3, row major
    let height: Int
    let width: Int
    let metadata: String?
}

enum CalibrationEXR {
    /// sc_exr_read: float32 RGB pixels and the capture_metadata string.
    static func read(_ path: String) throws -> CalibrationEXRImage {
        var rgb: UnsafeMutablePointer<Float>?
        var height: Int32 = 0
        var width: Int32 = 0
        var metadata: UnsafeMutablePointer<CChar>?
        let code = path.withCString { pointer in
            sc_exr_read(pointer, &rgb, &height, &width, &metadata)
        }
        defer {
            if let pointer = rgb { sc_free(UnsafeMutableRawPointer(pointer)) }
            if let pointer = metadata { sc_free(UnsafeMutableRawPointer(pointer)) }
        }
        try ScanCore.check(code, what: "sc_exr_read")
        guard let pointer = rgb, height > 0, width > 0 else {
            throw ServiceError.runtime("EXR has no RGB pixels: \(path)")
        }
        let count = Int(height) * Int(width) * 3
        let pixels = Array(UnsafeBufferPointer(start: pointer, count: count))
        let text = metadata.map { String(cString: $0) }
        return CalibrationEXRImage(
            pixels: pixels, height: Int(height), width: Int(width), metadata: text)
    }

    /// json.loads of a non-empty capture_metadata string; nil for absent or
    /// empty metadata (colorchecker_calibration.py:795 read_exr_rgb).
    static func metadataValue(_ raw: String?) throws -> JSONValue? {
        guard let raw = raw, !raw.isEmpty else { return nil }
        do {
            return try JSONCodec.parse(raw)
        } catch let error as JSONParseError {
            throw ServiceError("JSONDecodeError", error.message)
        } catch {
            throw ServiceError("JSONDecodeError", "\(error)")
        }
    }
}

/// One sc_calibrate_render request (scancore_calibrate.h).
struct CalibrationRenderSpec {
    let route: String
    let stock: String
    let sensor: String
    let paper: String?
    let before: Bool
    let values: JSONValue?
    let basis: String
    let gamma: Double
    let gain: Double
    let exposure: Double?
    let greyLift: String?
    let locus: Bool
    let crosstalk: Bool
    let project: String
    let pack: String
}

enum CalibrationRender {
    /// The route's render_before / render_after as 8-bit RGB pixels.
    static func render(
        _ spec: CalibrationRenderSpec, pixels: [Float], height: Int, width: Int
    ) throws -> [UInt8] {
        guard height > 0, width > 0, pixels.count == height * width * 3 else {
            throw ServiceError.runtime("render: pixels must be height x width x 3 float32")
        }
        var request = JSONObject()
        request["route"] = .string(spec.route)
        request["stock"] = .string(spec.stock)
        request["camera"] = .string(spec.sensor)
        request["paper"] = spec.paper.map { .string($0) } ?? .null
        request["basis"] = .string(spec.basis)
        request["project"] = .string(spec.project)
        request["pack"] = .string(spec.pack)
        request["before"] = .bool(spec.before)
        request["locus"] = .bool(spec.locus)
        if spec.route == "ecn2" {
            request["exposure"] = spec.exposure.map { CalibrationReportBuilder.jsonNumber($0) } ?? .null
            request["grey_lift"] = spec.greyLift.map { .string($0) } ?? .null
            request["crosstalk"] = .bool(spec.crosstalk)
        } else {
            var master = JSONObject()
            master["gamma"] = CalibrationReportBuilder.jsonNumber(spec.gamma)
            master["gain"] = CalibrationReportBuilder.jsonNumber(spec.gain)
            request["master"] = .object(master)
        }
        if let values = spec.values {
            request["values"] = values
        }
        let text = JSONCodec.encode(.object(request))
        var out = [UInt8](repeating: 0, count: height * width * 3)
        let code = text.withCString { requestC in
            pixels.withUnsafeBufferPointer { pixelBuffer in
                out.withUnsafeMutableBufferPointer { outBuffer in
                    sc_calibrate_render(
                        requestC, pixelBuffer.baseAddress, Int32(height), Int32(width),
                        outBuffer.baseAddress)
                }
            }
        }
        try ScanCore.check(code, what: "sc_calibrate_render")
        return out
    }
}
