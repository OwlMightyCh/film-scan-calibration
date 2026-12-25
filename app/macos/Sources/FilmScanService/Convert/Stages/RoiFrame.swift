import CScanCore
import Foundation

/// One frame preview written as a PNG reference: grey (channels 1) or RGB
/// (channels 3).
public struct RoiPreview: Equatable, Sendable {
    public let pixels: [UInt8]
    public let height: Int
    public let width: Int
    public let step: Int
    public let channels: Int

    public init(pixels: [UInt8], height: Int, width: Int, step: Int,
                channels: Int) {
        self.pixels = pixels
        self.height = height
        self.width = width
        self.step = step
        self.channels = channels
    }
}

/// One anchor frame decoded once for preview and ROI
/// measurement through the sc_roi_* calls.
public final class RoiFrame: @unchecked Sendable {
    private var handle: OpaquePointer?
    public let path: String
    public let height: Int
    public let width: Int

    public init(path: String) throws {
        self.path = path
        var opened: OpaquePointer? = nil
        var h: Int32 = 0
        var w: Int32 = 0
        let code = path.withCString { pathC in
            sc_roi_open(pathC, &opened, &h, &w)
        }
        do {
            try ScanCore.check(code, what: "scancore roi_open")
        } catch {
            // raw_to_exr_personal.py read_merged_arrays: OpenEXR raises
            // RuntimeError("Unable to open '<path>' for read").
            throw ServiceError(
                "RuntimeError",
                "Unable to open \(PyText.pythonReprString(path)) for read")
        }
        handle = opened
        height = Int(h)
        width = Int(w)
    }

    deinit { close() }

    public func close() {
        if let handle = handle {
            sc_roi_close(handle)
            self.handle = nil
        }
    }

    private func requireOpen() throws -> OpaquePointer {
        guard let handle = handle else {
            throw ServiceError.runtime("RoiFrame is closed")
        }
        return handle
    }

    private func preview(rgb: Bool) throws -> RoiPreview {
        let handle = try requireOpen()
        var out: UnsafeMutablePointer<UInt8>? = nil
        var h: Int32 = 0
        var w: Int32 = 0
        var step: Int32 = 0
        let code = sc_roi_preview(handle, rgb ? 1 : 0, &out, &h, &w, &step)
        try ScanCore.check(code, what: "scancore roi_preview")
        defer {
            if let out = out { sc_free(UnsafeMutableRawPointer(out)) }
        }
        let channels = rgb ? 3 : 1
        let count = h > 0 && w > 0
            ? Int(h) * Int(w) * channels : 0
        var pixels = [UInt8](repeating: 0, count: max(0, count))
        if count > 0, let pointer = out {
            pixels.withUnsafeMutableBytes { buffer in
                if let base = buffer.baseAddress {
                    memcpy(base, pointer, count)
                }
            }
        }
        return RoiPreview(
            pixels: pixels, height: Int(h), width: Int(w), step: Int(step),
            channels: channels)
    }

    /// Grey preview: (uint8 grey preview, downsample factor).
    public func preview() throws -> RoiPreview {
        try preview(rgb: false)
    }

    /// RGB preview: (uint8 RGB preview, downsample factor).
    public func previewRGB() throws -> RoiPreview {
        try preview(rgb: true)
    }

    /// Central box: resolve_roi(height, width, 0.5).
    public func central() throws -> [Int] {
        try RoiModel.rectToCorners(
            box: RoiModel.centralBoxFor(height: height, width: width))
    }

    /// Clamp a box: resolve_roi(height, width, box).
    public func clamp(_ box: JSONValue) throws -> [Int] {
        try AnchorMeasure.resolveROI(height: height, width: width, roi: box)
    }

    /// Measure: histograms on common bins, verdict text and
    /// state for the given ROI corners.
    public func measure(_ box: JSONValue) throws -> JSONObject {
        let handle = try requireOpen()
        let clamped: [Int]
        do {
            clamped = try AnchorMeasure.resolveROI(height: height, width: width, roi: box)
        } catch let error as ServiceError
            where error.type == "ValueError" || error.type == "TypeError" {
            var result = JSONObject()
            result["histograms"] = .object(JSONObject())
            result["bins"] = .array([])
            result["verdict"] = .string(error.message)
            result["state"] = .string("invalid")
            let raw = pythonRawBox(box)
            result["box"] = .array(raw.map { .int($0) })
            return result
        }
        let boxText = "[" + clamped.map { String($0) }.joined(separator: ",") + "]"
        var outJson: UnsafeMutablePointer<CChar>? = nil
        let code = boxText.withCString { boxC in
            sc_roi_measure(handle, boxC, &outJson)
        }
        defer {
            if let outJson = outJson { sc_free(UnsafeMutableRawPointer(outJson)) }
        }
        try ScanCore.check(code, what: "scancore roi_measure")
        guard let pointer = outJson else {
            throw ServiceError.runtime("scancore roi_measure: no JSON returned")
        }
        let parsed = try JSONCodec.parse(String(cString: pointer))
        guard let object = parsed.objectValue else {
            throw ServiceError.runtime("scancore roi_measure: result is not an object")
        }
        var result = JSONObject()
        let histograms = object["histograms"] ?? .object(JSONObject())
        if let histogramObject = histograms.objectValue, !histogramObject.isEmpty {
            // Python builds the histogram dict in channel order R, G, B; the
            // C++ JSON object sorts keys, so rebuild it in channel order R, G, B.
            var ordered = JSONObject()
            for channel in ["R", "G", "B"] where histogramObject[channel] != nil {
                ordered[channel] = histogramObject[channel]!
            }
            for (key, value) in histogramObject.pairs where ordered[key] == nil {
                ordered[key] = value
            }
            result["histograms"] = .object(ordered)
        } else {
            result["histograms"] = histograms
        }
        result["bins"] = object["bins"] ?? .array([])
        result["verdict"] = object["verdict"] ?? .null
        result["state"] = object["state"] ?? .null
        result["box"] = object["box"] ?? .null
        return result
    }

    public func measure(_ box: [Int]) throws -> JSONObject {
        try measure(.array(box.map { .int($0) }))
    }

    /// Raw box for an invalid measurement:
    /// [int(round(float(v))) for v in box], or [] when that conversion fails.
    private func pythonRawBox(_ box: JSONValue) -> [Int] {
        let items: [JSONValue]
        do {
            items = try RoiPy.iterableValues(box)
        } catch {
            return []
        }
        var out: [Int] = []
        for item in items {
            guard let value = try? RoiPy.pythonFloat(item) else { return [] }
            if value.isNaN { return [] }
            if value.isInfinite { return [] }
            let rounded = value.rounded(.toNearestOrEven)
            if rounded >= 9.0e18 {
                out.append(Int.max)
            } else if rounded <= -9.0e18 {
                out.append(Int.min)
            } else {
                out.append(Int(rounded))
            }
        }
        return out
    }
}

extension RoiFrame: RoiFrameLike {}
