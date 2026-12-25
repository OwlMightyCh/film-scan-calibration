import Foundation

/// One rendered roll frame: its EXR name and the before/after PNG paths.
struct CalibrationRollFrame {
    let name: String
    let before: String
    let after: String
}

struct CalibrationRollResult {
    let frames: [CalibrationRollFrame]
    let mismatches: [JSONObject]
}

/// The roll pass of colorchecker_calibration.py:870 and the skip lists of
/// roll_skip (:845) and the multi-roll skip.
enum CalibrationRolls {
    static let skipRoles: Set<String> = ["dmin", "dmax", "plain"]
    static let metaKeys = ["roll_anchor", "exposure_s", "iso"]
    static let decimate = 10

    // MARK: - Skip lists

    /// roll_skip: plain.exr and the D-min and D-max frames named in the roll's
    /// anchor JSON.
    static func rollSkip(rollPath: String, base: String) -> Set<String> {
        var skip: Set<String> = ["plain.exr"]
        let rollName = PyFile.name(rollPath)
        var jsonPath = PyFile.join(rollPath, rollName + ".json")
        if !PyFile.isFile(CalibrationEnv.accessPath(jsonPath, base: base)) {
            let names = (PyFile.entries(CalibrationEnv.accessPath(rollPath, base: base)) ?? [])
                .filter { $0.hasSuffix(".json") }
            if names.count == 1 {
                jsonPath = PyFile.join(rollPath, names[0])
            }
        }
        guard let text = PyFile.readText(CalibrationEnv.accessPath(jsonPath, base: base)),
              let value = try? JSONCodec.parse(text),
              let object = value.objectValue,
              let frames = object["frames"]?.objectValue else {
            return skip
        }
        for role in ["dmin", "dmax"] {
            guard let roleObject = frames[role]?.objectValue,
                  let rObject = roleObject["R"]?.objectValue,
                  let file = rObject["file"]?.stringValue, !file.isEmpty else {
                continue
            }
            skip.insert(file)
        }
        return skip
    }

    /// Multi-roll skip: files of other records than
    /// the chart's, plus the chart record's D-min.
    static func multiRollSkip(rollPath: String, chartArg: String?, base: String) -> Set<String> {
        guard !rollPath.isEmpty, let chartArg = chartArg, !chartArg.isEmpty else { return [] }
        let roll = rollPath
        let given = PyPath.posixPathString(chartArg)
        var chart = given
        if !PyFile.isFile(CalibrationEnv.accessPath(given, base: base)) {
            let leaf = chartArg.hasSuffix(".exr") ? chartArg : chartArg + ".exr"
            chart = PyFile.join(roll, leaf)
        }
        guard let chartRecord = Library.exrRecordName(
            CalibrationEnv.accessPath(chart, base: base), requireSuffix: true),
              !chartRecord.isEmpty else {
            return []
        }
        var extra = recordDmin(CalibrationEnv.accessPath(
            PyFile.join(roll, chartRecord), base: base))
        let entries = PyFile.entries(CalibrationEnv.accessPath(roll, base: base)) ?? []
        let exrs = PyFile.sorted(entries.filter { $0.hasSuffix(".exr") })
        for name in exrs {
            let path = CalibrationEnv.accessPath(PyFile.join(roll, name), base: base)
            guard let other = Library.exrRecordName(path, requireSuffix: true) else { continue }
            if other != chartRecord {
                extra.insert(name)
            }
        }
        return extra
    }

    static func recordDmin(_ accessPath: String) -> Set<String> {
        guard let text = PyFile.readText(accessPath),
              let value = try? JSONCodec.parse(text),
              let data = value.objectValue else {
            return []
        }
        var frames = JSONObject()
        if let found = data["frames"], found.isTruthy {
            guard let object = found.objectValue else { return [] }
            frames = object
        }
        var dmin = JSONObject()
        if let found = frames["dmin"], found.isTruthy {
            guard let object = found.objectValue else { return [] }
            dmin = object
        }
        var names = Set<String>()
        for (_, channel) in dmin.pairs {
            guard let object = channel.objectValue else { continue }
            if let file = object["file"]?.stringValue, !file.isEmpty {
                names.insert(file)
            }
        }
        return names
    }

    // MARK: - Metadata equality (meta_same, colorchecker_calibration.py:834)

    static func metaSame(_ a: JSONValue?, _ b: JSONValue?) -> Bool {
        let left = a ?? .null
        let right = b ?? .null
        if let l = left.objectValue, let r = right.objectValue {
            if Set(l.keys) != Set(r.keys) { return false }
            for key in l.keys {
                if !metaSame(l[key], r[key]) { return false }
            }
            return true
        }
        if let l = left.arrayValue, let r = right.arrayValue {
            if l.count != r.count { return false }
            for index in 0..<l.count {
                if !metaSame(l[index], r[index]) { return false }
            }
            return true
        }
        if let l = number(left), let r = number(right),
           !isBool(left), !isBool(right) {
            return mathIsClose(l, r)
        }
        return pythonEqual(left, right)
    }

    private static func isBool(_ value: JSONValue) -> Bool {
        if case .bool = value { return true }
        return false
    }

    private static func number(_ value: JSONValue) -> Double? {
        switch value {
        case .int(let number): return Double(number)
        case .double(let number): return number
        default: return nil
        }
    }

    /// math.isclose(a, b, rel_tol=1e-9, abs_tol=0.0).
    private static func mathIsClose(_ a: Double, _ b: Double) -> Bool {
        if a == b { return true }
        if a.isNaN || b.isNaN { return false }
        let diff = abs(a - b)
        let tolerance = 1e-9 * max(abs(a), abs(b))
        return diff <= tolerance
    }

    /// Python `a == b` for JSON values across types (True == 1, 1 == 1.0).
    private static func pythonEqual(_ a: JSONValue, _ b: JSONValue) -> Bool {
        switch (a, b) {
        case (.null, .null):
            return true
        case (.bool(let x), .bool(let y)):
            return x == y
        case (.string(let x), .string(let y)):
            return x == y
        case (.int(let x), .int(let y)):
            return x == y
        case (.double(let x), .double(let y)):
            return x == y
        case (.int(let x), .double(let y)):
            return Double(x) == y
        case (.double(let x), .int(let y)):
            return x == Double(y)
        case (.bool(let x), .int(let y)):
            return (x ? 1 : 0) == y
        case (.int(let x), .bool(let y)):
            return x == (y ? 1 : 0)
        case (.bool(let x), .double(let y)):
            return (x ? 1.0 : 0.0) == y
        case (.double(let x), .bool(let y)):
            return x == (y ? 1.0 : 0.0)
        default:
            return false
        }
    }

    // MARK: - Roll pass (colorchecker_calibration.py:870)

    /// Renders before/after PNGs for every EXR of the roll not skipped by
    /// name or role, into out/frames, and records metadata mismatches against
    /// the chart frame.
    static func rollPass(
        rollPath: String,
        outPath: String,
        base: String,
        skip: Set<String>,
        chartMeta: JSONObject?,
        renderBefore: ([Float], Int, Int) throws -> [UInt8],
        renderAfter: ([Float], Int, Int) throws -> [UInt8],
        onFrame: (Int, Int, String) -> Void
    ) throws -> CalibrationRollResult {
        let framesPath = PyFile.join(outPath, "frames")
        let framesAccess = CalibrationEnv.accessPath(framesPath, base: base)
        do {
            try FileManager.default.createDirectory(
                atPath: framesAccess, withIntermediateDirectories: true)
        } catch {
            throw ServiceError.os("[Errno \(errno)] \(String(cString: strerror(errno))): \(PyText.pythonReprString(framesAccess))")
        }
        let entries = PyFile.entries(CalibrationEnv.accessPath(rollPath, base: base)) ?? []
        let files = PyFile.sorted(entries.filter { $0.hasSuffix(".exr") && !skip.contains($0) })
        var frames: [CalibrationRollFrame] = []
        var mismatches: [JSONObject] = []
        let total = files.count
        for (index, name) in files.enumerated() {
            let k = index + 1
            let path = PyFile.join(rollPath, name)
            let image = try CalibrationEXR.read(CalibrationEnv.accessPath(path, base: base))
            let meta = try CalibrationEXR.metadataValue(image.metadata)
            if let metaValue = meta, metaValue.isTruthy {
                guard let metaObject = metaValue.objectValue else {
                    throw ServiceError(
                        "AttributeError",
                        "'\(PythonValue.typeName(metaValue))' object has no attribute 'get'")
                }
                if let role = metaObject["role"]?.stringValue, skipRoles.contains(role) {
                    continue
                }
                if let chart = chartMeta, !chart.isEmpty {
                    let diff = metaKeys.filter { key in
                        !metaSame(metaObject[key], chart[key])
                    }
                    if !diff.isEmpty {
                        var row = JSONObject()
                        row["frame"] = .string(name)
                        row["keys"] = .array(diff.map { .string($0) })
                        mismatches.append(row)
                    }
                }
            }
            let subHeight = (image.height + decimate - 1) / decimate
            let subWidth = (image.width + decimate - 1) / decimate
            var sub = [Float]()
            sub.reserveCapacity(subHeight * subWidth * 3)
            var y = 0
            while y < image.height {
                var x = 0
                while x < image.width {
                    let offset = (y * image.width + x) * 3
                    sub.append(image.pixels[offset])
                    sub.append(image.pixels[offset + 1])
                    sub.append(image.pixels[offset + 2])
                    x += decimate
                }
                y += decimate
            }
            let before = try renderBefore(sub, subHeight, subWidth)
            let after = try renderAfter(sub, subHeight, subWidth)
            let stem = PyPath.stem(name)
            let beforePath = PyFile.join(framesPath, stem + "_before.png")
            let afterPath = PyFile.join(framesPath, stem + "_after.png")
            try Imaging.writePNG(
                path: CalibrationEnv.accessPath(beforePath, base: base),
                image: RGBImage(pixels: before, width: subWidth, height: subHeight))
            try Imaging.writePNG(
                path: CalibrationEnv.accessPath(afterPath, base: base),
                image: RGBImage(pixels: after, width: subWidth, height: subHeight))
            frames.append(CalibrationRollFrame(name: name, before: beforePath, after: afterPath))
            onFrame(k, total, name)
        }
        return CalibrationRollResult(frames: frames, mismatches: mismatches)
    }

}
