import CScanCore
import Foundation

/// raw_to_exr_personal.py:2780 valid_seconds and :2657 parse_shutter_input.
enum ShutterInput {
    static func validSeconds(_ value: Double, _ label: String) throws -> Double {
        if !value.isFinite || value <= 0 {
            throw ConvertPy.systemExit(
                "\(label): exposure \(ConvertPy.floatRepr(value)) s is not a finite "
                + "positive time")
        }
        return value
    }

    static func parseExposureSpec(_ spec: String) throws -> Double {
        let text = PyText.strip(spec)
        var seconds: Double
        do {
            if text.contains("/") {
                let parts = text.split(separator: "/", omittingEmptySubsequences: false)
                guard parts.count == 2, let num = pythonFloat(String(parts[0])),
                      let den = pythonFloat(String(parts[1])) else {
                    throw ConvertPy.systemExit(
                        "exposure override \(ConvertPy.reprString(spec)) is not a time: "
                        + "use seconds (0.5) or a fraction (1/125)")
                }
                seconds = num / den
            } else {
                guard let value = pythonFloat(text) else {
                    throw ConvertPy.systemExit(
                        "exposure override \(ConvertPy.reprString(spec)) is not a time: "
                        + "use seconds (0.5) or a fraction (1/125)")
                }
                seconds = value
            }
        } catch let error as ServiceError where error.type == "SystemExit" {
            throw error
        } catch {
            throw ConvertPy.systemExit(
                "exposure override \(ConvertPy.reprString(spec)) is not a time: "
                + "use seconds (0.5) or a fraction (1/125)")
        }
        return try validSeconds(seconds, "exposure override \(ConvertPy.reprString(spec))")
    }

    /// Python float(text) for the numeric forms the converter accepts.
    static func pythonFloat(_ text: String) -> Double? {
        var scalars = Array(PyText.strip(text).unicodeScalars)
        if scalars.isEmpty { return nil }
        var index = 0
        var sign = ""
        if scalars[index] == "+" || scalars[index] == "-" {
            sign = String(Character(scalars[index]))
            index += 1
        }
        let rest = String(String.UnicodeScalarView(scalars[index...])).lowercased()
        if rest == "inf" || rest == "infinity" { return Double(sign + "inf") }
        if rest == "nan" { return sign == "-" ? -Double.nan : Double.nan }
        var cleaned = ""
        var seenDigit = false
        var seenDot = false
        var seenExp = false
        var expDigits = false
        var previousUnderscore = false
        var i = 0
        let chars = Array(rest)
        while i < chars.count {
            let ch = chars[i]
            if ch.isNumber {
                cleaned.append(ch)
                seenDigit = true
                previousUnderscore = false
                if seenExp { expDigits = true }
            } else if ch == "." && !seenDot && !seenExp {
                seenDot = true
                cleaned.append(ch)
            } else if (ch == "e" || ch == "E") && seenDigit && !seenExp {
                seenExp = true
                cleaned.append("e")
                if i + 1 < chars.count && (chars[i + 1] == "+" || chars[i + 1] == "-") {
                    cleaned.append(chars[i + 1])
                    i += 1
                }
            } else if ch == "_" && seenDigit && !previousUnderscore {
                previousUnderscore = true
            } else {
                return nil
            }
            i += 1
        }
        if !seenDigit || previousUnderscore || (seenExp && !expDigits) { return nil }
        if cleaned.hasPrefix(".") { cleaned = "0" + cleaned }
        if cleaned.hasSuffix(".") { cleaned += "0" }
        guard let value = Double(sign + cleaned) else { return nil }
        scalars = []
        return value
    }

    /// Engine parse_shutter_input: "125" -> 1/125, "1/30", "2s".
    static func parseShutter(_ text: String) throws -> Double {
        var out: Double = 0
        let code = text.withCString { sc_parse_shutter_input($0, &out) }
        if code != Int32(SC_OK) {
            let message = ScanCore.lastError()
            throw ConvertPy.systemExit(message.isEmpty ? "shutter entry is not a time" : message)
        }
        return out
    }
}

/// raw_to_exr_personal.py:1895 parse_frame_arg.
enum FrameArgument {
    enum Override {
        case none
        case scalar(Double)
        case perChannel([String: Double])
    }

    static func parse(_ arg: String) throws -> (path: String, override: Override) {
        guard arg.contains("@") else { return (arg, .none) }
        guard let at = arg.lastIndex(of: "@") else { return (arg, .none) }
        let path = String(arg[..<at])
        let spec = String(arg[arg.index(after: at)...])
        if spec.contains("=") {
            var per: [String: Double] = [:]
            for part in spec.split(separator: ",", omittingEmptySubsequences: false) {
                let text = String(part)
                let ch: String
                let value: String
                if let eq = text.firstIndex(of: "=") {
                    ch = PyText.strip(String(text[..<eq])).uppercased()
                    value = String(text[text.index(after: eq)...])
                } else {
                    ch = PyText.strip(text).uppercased()
                    value = ""
                }
                if !["R", "G", "B"].contains(ch) {
                    throw ConvertPy.valueError(
                        "\(arg): per-channel override names \(ConvertPy.reprString(ch)), "
                        + "not one of R, G, B")
                }
                per[ch] = try ShutterInput.parseExposureSpec(value)
            }
            return (path, .perChannel(per))
        }
        return (path, .scalar(try ShutterInput.parseExposureSpec(spec)))
    }

    static func overrideFor(_ override: Override, _ channel: String) -> Double? {
        switch override {
        case .none: return nil
        case .scalar(let value): return value
        case .perChannel(let per): return per[channel]
        }
    }
}

/// raw_to_exr_personal.py:2704 missing_exposures and :2740 ensure_exposures
/// for the converter's merged EXR frames.
struct MeasuredFrame {
    var name: String
    var path: String
    var height: Int
    var width: Int
}

enum AnchorMeasure {
    static let mergedExtensions: Set<String> = [".tif", ".tiff", ".exr"]
    static let channels = ["R", "G", "B"]

    // MARK: - merged frame metadata

    /// raw_to_exr_personal.py:2679 merged_frame_meta.
    static func mergedFrameMeta(_ path: String) -> JSONObject {
        let suffix = ConvertPath.suffix(path).lowercased()
        if suffix == ".exr" {
            guard let raw = try? ExrFile.captureMetadata(path), !raw.isEmpty,
                  let value = try? JSONCodec.parse(raw),
                  case .object(let object) = value else { return JSONObject() }
            return object
        }
        if suffix == ".tif" || suffix == ".tiff" {
            if let text = TIFFMetadata.description(path),
               let value = try? JSONCodec.parse(text),
               case .object(let object) = value {
                return object
            }
        }
        return JSONObject()
    }

    /// raw_to_exr_personal.py:2697 merged_frame_exposures.
    static func mergedFrameExposures(_ path: String) -> [String: JSONValue] {
        let meta = mergedFrameMeta(path)
        var out: [String: JSONValue] = [:]
        var exposure: JSONObject? = nil
        if let value = meta["exposure_s"], value.isTruthy,
           case .object(let object) = value {
            exposure = object
        }
        for ch in channels {
            out[ch] = exposure?[ch] ?? .null
        }
        return out
    }

    /// raw_to_exr_personal.py:2704 missing_exposures for merged frames.
    static func missingExposures(_ frameArgs: [String],
                                 exifLookup: (String) -> Double?) -> [(Int, String?, String)] {
        var missing: [(Int, String?, String)] = []
        for (index, arg) in frameArgs.enumerated() {
            guard let parsed = try? FrameArgument.parse(arg) else { continue }
            let suffix = ConvertPath.suffix(parsed.path).lowercased()
            if mergedExtensions.contains(suffix) {
                let known = mergedFrameExposures(parsed.path)
                for ch in channels {
                    if FrameArgument.overrideFor(parsed.override, ch) == nil {
                        if case .null = known[ch] ?? .null {
                            missing.append((index, ch, parsed.path))
                        }
                    }
                }
            } else if case .none = parsed.override {
                if exifLookup(parsed.path) == nil {
                    missing.append((index, nil, parsed.path))
                }
            }
        }
        return missing
    }

    /// raw_to_exr_personal.py:2740 ensure_exposures; ask returns the raw
    /// answer or throws cancellation.
    static func ensureExposures(_ name: String, _ frameArgs: [String]?,
                                ask: (String) throws -> String) throws -> [String]? {
        guard let frameArgs = frameArgs else { return nil }
        let missing = missingExposures(frameArgs) { path in
            let table = ExifTable.read([path])
            return table[path]?.exposureValue
        }
        if missing.isEmpty { return frameArgs }
        var answers: [Int: [String?: Double]] = [:]
        var answerOrder: [Int] = []
        for (index, channel, path) in missing {
            var label = "The \(name) frame \(ConvertPath.name(path))"
            if let channel = channel { label += ", channel \(channel)," }
            let answer = try ask(label)
            if answer.isEmpty {
                throw ConvertPy.systemExit(
                    "\(name): no shutter speed given for \(ConvertPath.name(path))"
                    + (channel.map { " channel \($0)" } ?? "") + " — aborting.")
            }
            let seconds = try ShutterInput.parseShutter(answer)
            if answers[index] == nil {
                answers[index] = [:]
                answerOrder.append(index)
            }
            answers[index]?[channel] = seconds
        }
        var out = frameArgs
        for index in answerOrder {
            guard let given = answers[index] else { continue }
            let parsed = try FrameArgument.parse(frameArgs[index])
            if let scalar = given[nil] {
                out[index] = "\(parsed.path)@\(ConvertPy.floatRepr(scalar))"
                continue
            }
            var per: [String: Double] = [:]
            switch parsed.override {
            case .none: break
            case .scalar(let value): for ch in channels { per[ch] = value }
            case .perChannel(let map): per = map
            }
            for (key, value) in given {
                if let key = key { per[key] = value }
            }
            let parts = channels.compactMap { ch -> String? in
                guard let value = per[ch] else { return nil }
                return "\(ch)=\(ConvertPy.floatRepr(value))"
            }
            out[index] = "\(parsed.path)@" + parts.joined(separator: ",")
        }
        return out
    }

    // MARK: - ROI validation

    /// raw_to_exr_personal.py:1925 resolve_roi.
    static func resolveROI(height: Int, width: Int, roi: JSONValue) throws -> [Int] {
        var value = roi
        if case .null = value { value = .double(0.5) }
        switch value {
        case .bool(let flag):
            return try resolveROIFraction(flag ? 1.0 : 0.0, height: height, width: width)
        case .int(let number):
            return try resolveROIFraction(Double(number), height: height, width: width)
        case .double(let number):
            return try resolveROIFraction(number, height: height, width: width)
        case .string(let text):
            let values = try intSequence(text.unicodeScalars.map { String($0) })
            return try roiFromBox(values, height: height, width: width)
        case .array(let items):
            let values = try items.map { try ConvertPy.intValue($0) }
            return try roiFromBox(values, height: height, width: width)
        case .object(let object):
            let values = try object.keys.map { try ConvertPy.intValue(.string($0)) }
            return try roiFromBox(values, height: height, width: width)
        case .null:
            throw ConvertPy.typeError("'NoneType' object is not iterable")
        }
    }

    private static func intSequence(_ items: [String]) throws -> [Int] {
        var out: [Int] = []
        for item in items { out.append(try ConvertPy.parseIntText(item)) }
        return out
    }

    private static func resolveROIFraction(_ fraction: Double, height: Int,
                                           width: Int) throws -> [Int] {
        if !(fraction > 0 && fraction <= 1) {
            throw ConvertPy.valueError(
                "ROI fraction must be in (0, 1], got \(ConvertPy.floatRepr(fraction))")
        }
        let mx = Int(Double(width) * (1 - fraction) / 2)
        let my = Int(Double(height) * (1 - fraction) / 2)
        return [mx, my, width - mx, height - my]
    }

    private static func roiFromBox(_ values: [Int], height: Int,
                                   width: Int) throws -> [Int] {
        if values.count < 4 {
            throw ConvertPy.valueError(
                "not enough values to unpack (expected 4, got \(values.count))")
        }
        if values.count > 4 {
            throw ConvertPy.valueError(
                "too many values to unpack (expected 4)")
        }
        var x0 = values[0]
        var y0 = values[1]
        var x1 = values[2]
        var y1 = values[3]
        if x0 > x1 { swap(&x0, &x1) }
        if y0 > y1 { swap(&y0, &y1) }
        x0 = min(max(0, x0), width)
        x1 = min(max(0, x1), width)
        y0 = min(max(0, y0), height)
        y1 = min(max(0, y1), height)
        if x1 - x0 < 16 || y1 - y0 < 16 {
            throw ConvertPy.valueError(
                "ROI box too small after clamping to \(width)x\(height): "
                + "(\(x0), \(y0), \(x1), \(y1))")
        }
        return [x0, y0, x1, y1]
    }

    static func validateROIs(_ answer: JSONValue,
                             sizes: [(String, Int, Int)]) throws -> JSONObject {
        guard case .object(let object) = answer else {
            throw ConvertPy.valueError(
                "ROIs must be an object mapping frame name to [x0, y0, x1, y1]")
        }
        var resolved = JSONObject()
        var problems: [String] = []
        for (name, height, width) in sizes {
            guard let box = object[name] else {
                problems.append("\(name): no ROI given")
                continue
            }
            do {
                let values = try resolveROI(height: height, width: width, roi: box)
                resolved[name] = .array(values.map { .int($0) })
            } catch let error as ServiceError
                where error.type == "ValueError" || error.type == "TypeError" {
                problems.append("\(name): \(error.message)")
            }
        }
        if !problems.isEmpty {
            throw ConvertPy.valueError(problems.joined(separator: "; "))
        }
        return resolved
    }

    // MARK: - run_extraction

    struct ExtractionOutput {
        let record: JSONObject
        let logLines: [String]
    }

    /// raw_to_exr_personal.py:2327 run_extraction over
    /// sc_measure_run_extraction, with the record rebuilt in Python's key
    /// order and its print lines.
    static func runExtraction(plain: [String]?, dmin: [String], dmax: [String]?,
                              rollID: String, jsonPath: String,
                              rois: JSONObject, filmFamily: String) throws -> ExtractionOutput {
        var request = JSONObject()
        request["roll_id"] = .string(rollID)
        request["film_family"] = .string(filmFamily)
        request["rois"] = .object(rois)
        request["plain"] = plain.map { .array($0.map { .string($0) }) } ?? .null
        request["dmin"] = .array(dmin.map { .string($0) })
        request["dmax"] = dmax.map { .array($0.map { .string($0) }) } ?? .null
        let requestText = ConvertPy.jsonDumps(.object(request))
        var out: UnsafeMutablePointer<CChar>?
        let code = requestText.withCString { sc_measure_run_extraction($0, &out) }
        defer { if let out = out { sc_free(UnsafeMutableRawPointer(out)) } }
        if code != Int32(SC_OK) {
            let message = ScanCore.lastError()
            throw ConvertPy.systemExit(message.isEmpty ? "measurement failed" : message)
        }
        guard let pointer = out,
              let value = try? JSONCodec.parse(String(cString: pointer)),
              case .object(let raw) = value else {
            throw ConvertPy.runtimeError("measurement returned no record")
        }
        let record = orderedRecord(raw)
        let recordText = ConvertPy.jsonDumps(.object(record), indent: 1, ensureASCII: true)
        let outURLPath = ConvertPath.normalized(jsonPath)
        try ConvertFS.writeText(outURLPath, recordText)
        var lines: [String] = []
        lines.append("roll \(rollID) (narrowband, \(filmFamily)):")
        if let dminValues = record["dmin"] {
            lines.append("  Dmin (plain-light scale, datasheet comparison): "
                         + ConvertPy.repr(dminValues))
        } else {
            lines.append("  no plain-light set: plain-light-scale densities and LED "
                         + "crosstalk not recorded")
        }
        if let exrScale = record["dmin_exr_scale"] {
            lines.append("  Dmin (EXR scale, baked into the roll): "
                         + ConvertPy.repr(exrScale))
        }
        if let dmaxArgs = dmax, !dmaxArgs.isEmpty {
            if let dmaxValues = record["dmax"] {
                lines.append("  Dmax: " + ConvertPy.repr(dmaxValues))
            }
            if let above = record["dmax_above_base"] {
                var snrParts: [String] = []
                if case .object(let object)? = record["dmax_snr"] {
                    for ch in channels {
                        guard case .object(let channel)? = object[ch] else { continue }
                        let value: Double
                        switch channel["patch_mean"] ?? .null {
                        case .double(let number): value = number
                        case .int(let number): value = Double(number)
                        default: value = Double.nan
                        }
                        // patch_snr's round(np.float64) prints as numpy 2's
                        // np.float64(...) repr in the run_extraction log.
                        snrParts.append("\(ConvertPy.reprString(ch)): np.float64(\(ConvertPy.floatRepr(value)))")
                    }
                }
                lines.append("  Dmax above base: " + ConvertPy.repr(above)
                             + "  SNR(mean): {" + snrParts.joined(separator: ", ") + "}")
            }
        }
        if case .array(let warnings)? = record["warnings"] {
            for item in warnings {
                lines.append("  WARNING: " + ConvertPy.str(item))
            }
        }
        lines.append("wrote \(outURLPath)")
        return ExtractionOutput(record: record, logLines: lines)
    }

    /// Rebuilds the C++ record in Python's insertion order.
    static func orderedRecord(_ raw: JSONObject) -> JSONObject {
        func value(_ key: String) -> JSONValue? { raw[key] }
        var ordered = JSONObject()
        let topOrder = [
            "roll_id", "measured", "mode", "film_family", "density_convention",
            "dmin_exr_scale", "dmin_exr_scale_note", "frames", "dmin",
            "flat_field_note", "led_crosstalk", "led_crosstalk_note", "dmax",
            "dmax_above_base", "dmax_snr", "dmax_black_handling", "warnings",
        ]
        for key in topOrder {
            guard let item = value(key) else { continue }
            switch key {
            case "dmin_exr_scale":
                ordered[key] = .object(orderedChannelValues(item))
            case "frames":
                if case .object(let frames) = item {
                    ordered[key] = .object(orderedFrames(frames))
                } else {
                    ordered[key] = item
                }
            case "dmin", "dmax", "dmax_above_base":
                ordered[key] = .object(orderedChannelValues(item))
            case "dmax_snr":
                ordered[key] = .object(orderedSNR(item))
            case "led_crosstalk":
                ordered[key] = .object(orderedCrosstalk(item))
            default:
                ordered[key] = item
            }
        }
        // Any key the schema did not name keeps its place at the end.
        for (key, item) in raw.pairs where ordered[key] == nil {
            ordered[key] = item
        }
        return ordered
    }

    private static func orderedChannelValues(_ value: JSONValue) -> JSONObject {
        var out = JSONObject()
        if case .object(let object) = value {
            for ch in channels {
                if let item = object[ch] { out[ch] = item }
            }
            for (key, item) in object.pairs where out[key] == nil {
                out[key] = item
            }
        }
        return out
    }

    private static func orderedFrames(_ frames: JSONObject) -> JSONObject {
        var out = JSONObject()
        for name in ["dmin", "plain", "dmax"] {
            if let frame = frames[name] { out[name] = .object(orderedFrame(frame)) }
        }
        for (key, item) in frames.pairs where out[key] == nil {
            out[key] = item
        }
        return out
    }

    private static func orderedFrame(_ frame: JSONValue) -> JSONObject {
        guard case .object(let object) = frame else { return JSONObject() }
        var out = JSONObject()
        for ch in channels {
            if let channel = object[ch] {
                out[ch] = .object(orderedChannel(channel))
            }
        }
        for (key, item) in object.pairs where out[key] == nil {
            out[key] = item
        }
        return out
    }

    private static let channelKeyOrder = [
        "rate", "mean_adu", "std_adu", "n_pixels", "exposure_s", "iso",
        "white_frac", "adu_unit", "file", "source", "flat_field_applied",
        "roi_px", "bimodal", "cfa_response",
    ]

    private static func orderedChannel(_ channel: JSONValue) -> JSONObject {
        guard case .object(let object) = channel else { return JSONObject() }
        var out = JSONObject()
        for key in channelKeyOrder {
            if let item = object[key] { out[key] = item }
        }
        for (key, item) in object.pairs where out[key] == nil {
            out[key] = item
        }
        return out
    }

    private static func orderedSNR(_ value: JSONValue) -> JSONObject {
        guard case .object(let object) = value else { return JSONObject() }
        var out = JSONObject()
        for ch in channels {
            guard let item = object[ch] else { continue }
            var channel = JSONObject()
            if case .object(let inner) = item {
                for key in ["per_pixel", "patch_mean"] {
                    if let v = inner[key] { channel[key] = v }
                }
                for (key, v) in inner.pairs where channel[key] == nil {
                    channel[key] = v
                }
            }
            out[ch] = .object(channel)
        }
        return out
    }

    private static func orderedCrosstalk(_ value: JSONValue) -> JSONObject {
        guard case .object(let object) = value else { return JSONObject() }
        var out = JSONObject()
        for led in channels {
            guard let item = object[led] else { continue }
            var row = JSONObject()
            if case .object(let inner) = item {
                for cam in channels {
                    if let v = inner[cam] { row[cam] = v }
                }
                for (key, v) in inner.pairs where row[key] == nil { row[key] = v }
            }
            out[led] = .object(row)
        }
        return out
    }

    // MARK: - anchor_from_record

    enum AnchorOutcome {
        case ok(JSONObject)
        case blocked(String)
    }

    /// raw_to_exr_personal.py:1001 anchor_from_record through
    /// sc_anchor_from_record, with the Python key order.
    static func anchorFromRecord(_ record: JSONObject, jsonName: String) -> AnchorOutcome {
        let recordText = ConvertPy.jsonDumps(.object(record))
        var out: UnsafeMutablePointer<CChar>?
        let code = recordText.withCString { rec in
            jsonName.withCString { name in
                sc_anchor_from_record(rec, name, &out)
            }
        }
        defer { if let out = out { sc_free(UnsafeMutableRawPointer(out)) } }
        if code != Int32(SC_OK) {
            let message = ScanCore.lastError()
            return .blocked(message.isEmpty ? "anchor_from_record failed" : message)
        }
        guard let pointer = out,
              let value = try? JSONCodec.parse(String(cString: pointer)),
              case .object(let object) = value else {
            return .blocked("anchor_from_record returned no anchor")
        }
        var anchor = JSONObject()
        for key in ["dmin_exr_scale", "gain"] {
            var values = JSONObject()
            if case .object(let inner)? = object[key] {
                for ch in channels {
                    if let v = inner[ch] { values[ch] = v }
                }
            }
            anchor[key] = .object(values)
        }
        anchor["anchor_json"] = object["anchor_json"] ?? .string(jsonName)
        anchor["rule"] = object["rule"] ?? .string(ConversionConstants.anchorRule)
        return .ok(anchor)
    }
}

/// TIFF ImageDescription (tag 270) for merged TIFF metadata.
enum TIFFMetadata {
    static func description(_ path: String) -> String? {
        guard let data = try? ConvertFS.readData(path) else { return nil }
        let bytes = [UInt8](data)
        guard bytes.count >= 8 else { return nil }
        let little: Bool
        if bytes[0] == 0x49 && bytes[1] == 0x49 { little = true }
        else if bytes[0] == 0x4D && bytes[1] == 0x4D { little = false }
        else { return nil }
        func u16(_ at: Int) -> Int? {
            guard at >= 0, at + 2 <= bytes.count else { return nil }
            return little ? Int(bytes[at]) | Int(bytes[at + 1]) << 8
                : Int(bytes[at]) << 8 | Int(bytes[at + 1])
        }
        func u32(_ at: Int) -> Int? {
            guard at >= 0, at + 4 <= bytes.count else { return nil }
            if little {
                return Int(bytes[at]) | Int(bytes[at + 1]) << 8
                    | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
            }
            return Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16
                | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
        }
        guard u16(2) == 42, let ifd = u32(4), let count = u16(ifd) else { return nil }
        for i in 0..<count {
            let entry = ifd + 2 + i * 12
            guard u16(entry) == 270, u16(entry + 2) == 2, let n = u32(entry + 4) else {
                continue
            }
            let start = n <= 4 ? entry + 8 : (u32(entry + 8) ?? -1)
            guard start >= 0, start + n <= bytes.count else { return nil }
            var textBytes = Array(bytes[start..<(start + n)])
            while let last = textBytes.last, last == 0 { textBytes.removeLast() }
            return String(decoding: textBytes, as: UTF8.self)
        }
        return nil
    }
}
