import Foundation

/// One decoded anchor frame as the ROI math sees it (roi.RoiFrame): pixel
/// size, the central box and clamp() in the frame's corner-box convention.
public protocol RoiFrameLike {
    var height: Int { get }
    var width: Int { get }
    func central() throws -> [Int]
    func clamp(_ box: JSONValue) throws -> [Int]
    func measure(_ box: [Int]) throws -> JSONObject
}

/// Python float()/int() coercions used by the ROI math, with Python's
/// exception types.
enum RoiPy {
    static func pythonFloat(_ value: JSONValue) throws -> Double {
        switch value {
        case .null:
            throw ServiceError.typeError(
                "float() argument must be a string or a real number, not 'NoneType'")
        case .bool(let flag):
            return flag ? 1.0 : 0.0
        case .int(let number):
            return Double(number)
        case .double(let number):
            return number
        case .string(let text):
            guard let parsed = PyText.parseFloatString(text) else {
                throw ServiceError.value(
                    "could not convert string to float: \(PyText.pythonReprString(text))")
            }
            return parsed
        case .array:
            throw ServiceError.typeError(
                "float() argument must be a string or a real number, not 'list'")
        case .object:
            throw ServiceError.typeError(
                "float() argument must be a string or a real number, not 'dict'")
        }
    }

    /// Python round(float(v)): ties to even; NaN is a ValueError, infinity an
    /// OverflowError.
    static func roundToInt(_ value: Double) throws -> Int {
        if value.isNaN {
            throw ServiceError.value("cannot convert float NaN to integer")
        }
        if value.isInfinite {
            throw ServiceError("OverflowError", "cannot convert float infinity to integer")
        }
        let rounded = value.rounded(.toNearestOrEven)
        if rounded >= 9.0e18 { return Int.max }
        if rounded <= -9.0e18 { return Int.min }
        return Int(rounded)
    }

    static func roundedJSON(_ value: JSONValue) throws -> Int {
        try roundToInt(try pythonFloat(value))
    }

    /// Python iteration over a JSON value: arrays yield their items, objects
    /// their keys and strings their code points.
    static func iterableValues(_ value: JSONValue) throws -> [JSONValue] {
        switch value {
        case .array(let items):
            return items
        case .object(let object):
            return object.keys.map { .string($0) }
        case .string(let text):
            return text.unicodeScalars.map { .string(String($0)) }
        default:
            let name: String
            switch value {
            case .null: name = "NoneType"
            case .bool: name = "bool"
            case .int: name = "int"
            case .double: name = "float"
            default: name = "object"
            }
            throw ServiceError.typeError("'\(name)' object is not iterable")
        }
    }

    /// Python unpacking of four converted values, in the
    /// conversion order: a bad early item fails before a length error and a
    /// fifth item is converted before the "too many" refusal.
    static func unpackFour(
        _ value: JSONValue, _ transform: (JSONValue) throws -> Int
    ) throws -> [Int] {
        let items: [JSONValue]
        do {
            items = try iterableValues(value)
        } catch let error as ServiceError where error.type == "TypeError" {
            if case .null = value {
                throw ServiceError.typeError("'NoneType' object is not iterable")
            }
            throw error
        }
        var out: [Int] = []
        for (index, item) in items.enumerated() {
            if index >= 4 {
                _ = try transform(item)
                throw ServiceError.value("too many values to unpack (expected 4)")
            }
            out.append(try transform(item))
        }
        if out.count < 4 {
            throw ServiceError.value(
                "not enough values to unpack (expected 4, got \(out.count))")
        }
        return out
    }
}

/// ROI rectangle math and verdict copy.
public enum RoiModel {
    public static let measureInterval = 0.2
    public static let minBox = 16
    public static let verdictUnimodal = "One clean population"
    public static let verdictBimodalDetail = "A second population is inside the rectangle."
    public static let verdictTooFew = "Too few usable pixels"
    public static let tooFewBlocker = "Move or enlarge the rectangle."
    public static let roiRoles = ["plain", "dmin", "dmax"]
    public static let roleAliases: [String: String] = [
        "plain": "plain", "flat": "plain",
        "dmin": "dmin", "d-min": "dmin",
        "dmax": "dmax", "d-max": "dmax",
    ]

    private static func coordinate(_ start: Int, _ extent: Int,
                                   subtract: Bool = false) throws -> Int {
        let (value, overflow) = subtract
            ? start.subtractingReportingOverflow(extent)
            : start.addingReportingOverflow(extent)
        guard !overflow else {
            throw ServiceError.os("Free space on the start-up disk.")
        }
        return value
    }

    /// [x, y, w, h] as [x0, y0, x1, y1].
    public static func rectToCorners(box: JSONValue) throws -> [Int] {
        let values = try RoiPy.unpackFour(box) { try RoiPy.roundedJSON($0) }
        return [values[0], values[1],
                try coordinate(values[0], values[2]),
                try coordinate(values[1], values[3])]
    }

    public static func rectToCorners(box: [Int]) throws -> [Int] {
        try rectToCorners(box: .array(box.map { .int($0) }))
    }

    /// [x0, y0, x1, y1] as [x, y, w, h].
    public static func cornersToRect(corners: JSONValue) throws -> [Int] {
        let values = try RoiPy.unpackFour(corners) { try RoiPy.roundedJSON($0) }
        return [values[0], values[1],
                try coordinate(values[2], values[0], subtract: true),
                try coordinate(values[3], values[1], subtract: true)]
    }

    public static func cornersToRect(corners: [Int]) throws -> [Int] {
        try cornersToRect(corners: .array(corners.map { .int($0) }))
    }

    public static func centralBoxFor(height: Int, width: Int) -> [Int] {
        let mx = Int(Double(width) * 0.25)
        let my = Int(Double(height) * 0.25)
        return [mx, my, width - 2 * mx, height - 2 * my]
    }

    /// The frame's central box as a
    /// rectangle, clamped when the frame cannot report its own.
    public static func centralRect(frame: RoiFrameLike) throws -> [Int] {
        do {
            return try cornersToRect(corners: frame.central())
        } catch let error as ServiceError
            where error.type == "ValueError" || error.type == "TypeError" {
            _ = error
            return try safeClampBox(
                frame: frame,
                raw: centralBoxFor(height: frame.height, width: frame.width))
        }
    }

    /// The central 50% expanded to
    /// the 16 px minimum and kept inside the frame.
    public static func clampedCentralBox(height: Int, width: Int) -> [Int] {
        let h = max(0, height)
        let w = max(0, width)
        if h <= 0 || w <= 0 { return [0, 0, 0, 0] }
        let box = centralBoxFor(height: h, width: w)
        var x0 = box[0]
        var y0 = box[1]
        var x1 = x0 + box[2]
        var y1 = y0 + box[3]
        if x1 - x0 < minBox {
            let cx = x0 + (x1 - x0) / 2
            x0 = max(0, min(max(0, w - minBox), cx - minBox / 2))
            x1 = min(w, x0 + minBox)
            x0 = max(0, x1 - minBox)
        }
        if y1 - y0 < minBox {
            let cy = y0 + (y1 - y0) / 2
            y0 = max(0, min(max(0, h - minBox), cy - minBox / 2))
            y1 = min(h, y0 + minBox)
            y0 = max(0, y1 - minBox)
        }
        return [x0, y0, x1 - x0, y1 - y0]
    }

    /// Clamp a raw rectangle through
    /// frame.clamp, expanding a tiny box.
    public static func safeClampBox(frame: RoiFrameLike, raw: JSONValue) throws -> [Int] {
        let corners = try rectToCorners(box: raw)
        do {
            let clamped = try frame.clamp(.array(corners.map { .int($0) }))
            return try cornersToRect(corners: .array(clamped.map { .int($0) }))
        } catch let error as ServiceError
            where error.type == "ValueError" || error.type == "TypeError" {
            _ = error
            let digits = try corners.map { try roundToInt(Double($0)) }
            var x0 = min(digits[0], digits[2])
            var x1 = max(digits[0], digits[2])
            var y0 = min(digits[1], digits[3])
            var y1 = max(digits[1], digits[3])
            let width = frame.width
            let height = frame.height
            x0 = min(max(0, x0), width)
            x1 = min(max(0, x1), width)
            y0 = min(max(0, y0), height)
            y1 = min(max(0, y1), height)
            if x1 - x0 < minBox {
                let cx = x0 + (x1 - x0) / 2
                x0 = max(0, min(max(0, width - minBox), cx - minBox / 2))
                x1 = min(width, x0 + minBox)
                x0 = max(0, x1 - minBox)
            }
            if y1 - y0 < minBox {
                let cy = y0 + (y1 - y0) / 2
                y0 = max(0, min(max(0, height - minBox), cy - minBox / 2))
                y1 = min(height, y0 + minBox)
                y0 = max(0, y1 - minBox)
            }
            do {
                let clamped = try frame.clamp(.array([x0, y0, x1, y1].map { .int($0) }))
                return try cornersToRect(corners: .array(clamped.map { .int($0) }))
            } catch let inner as ServiceError
                where inner.type == "ValueError" || inner.type == "TypeError" {
                let central = try frame.central()
                return try cornersToRect(corners: .array(central.map { .int($0) }))
            }
        }
    }

    public static func safeClampBox(frame: RoiFrameLike, raw: [Int]) throws -> [Int] {
        try safeClampBox(frame: frame, raw: .array(raw.map { .int($0) }))
    }

    private static func roundToInt(_ value: Double) throws -> Int {
        try RoiPy.roundToInt(value)
    }

    /// Interface verdict copy for one
    /// measure result.
    public static func verdictUI(_ result: JSONValue?) -> JSONObject {
        let object: JSONObject
        if let result = result, case .object(let value) = result {
            object = value
        } else {
            object = JSONObject()
        }
        return verdictUI(object)
    }

    public static func verdictUI(_ object: JSONObject) -> JSONObject {
        let state = object["state"]?.stringValue
        var raw = ""
        if let verdict = object["verdict"], verdict.isTruthy {
            raw = ConvertPy.str(verdict)
        }
        if state == "clean" {
            return [
                "pill": .string("Clean"),
                "pill_status": .string("pass"),
                "title": .string(verdictUnimodal),
                "detail": .string(""),
                "status": .string("pass"),
                "error": .bool(false),
            ]
        }
        if state == "bimodal" {
            let channels = bimodalChannels(raw)
            let title = channels.isEmpty ? "Bimodal" : "Bimodal (\(channels))"
            return [
                "pill": .string("Bimodal"),
                "pill_status": .string("warn"),
                "title": .string(title),
                "detail": .string(verdictBimodalDetail),
                "status": .string("warn"),
                "error": .bool(false),
            ]
        }
        return [
            "pill": .string("Too few"),
            "pill_status": .string("error"),
            "title": .string(verdictTooFew),
            "detail": .string(""),
            "status": .string("error"),
            "error": .bool(true),
        ]
    }

    private static func bimodalChannels(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: "BIMODAL\\s*\\(([^)]+)\\)", options: [.caseInsensitive])
        else { return "" }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let captured = Range(match.range(at: 1), in: text) else {
            return ""
        }
        let parts = String(text[captured]).split(
            separator: ",", omittingEmptySubsequences: false)
        let channels = parts.map { PyText.strip(String($0)).uppercased() }
            .filter { !$0.isEmpty }
        return channels.joined(separator: ", ")
    }
}
