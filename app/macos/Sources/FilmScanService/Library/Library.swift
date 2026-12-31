import Foundation

/// One roll found in the library folder.
public struct RollSummary: Equatable, Sendable {
    public let name: String
    public let path: String
    public let frames: Int
    public let measured: String?
    public let filmFamily: String?
    public let baked: Bool
    public let calibrated: Bool
    public let chartFrame: JSONValue?
    public let stock: JSONValue?

    public var measuredDate: String? { measured }
    public var chart: JSONValue? { chartFrame }

    public init(name: String, path: String, frames: Int, measured: String?,
                filmFamily: String?, baked: Bool = false, calibrated: Bool = false,
                chartFrame: JSONValue? = nil, stock: JSONValue? = nil) {
        self.name = name
        self.path = path
        self.frames = frames
        self.measured = measured
        self.filmFamily = filmFamily
        self.baked = baked
        self.calibrated = calibrated
        self.chartFrame = chartFrame
        self.stock = stock
    }
}

public typealias Roll = RollSummary

/// Rolls in the library folder, their
/// records, film family and the EXR header's anchor record name.
public enum Library {
    /// Sorted `*.json` paths in a folder; empty when the folder cannot be read.
    public static func jsonFiles(_ folder: String) -> [String] {
        let folderPath = PyFile.pathString(folder)
        return PyFile.sortedEntries(folderPath)
            .filter { $0.hasSuffix(".json") }
            .map { PyFile.join(folderPath, $0) }
    }

    /// preflight.anchor_records: every *.json holding dmin_exr_scale.
    public static func anchorRecords(_ folder: String) -> [String] {
        var found: [String] = []
        for path in jsonFiles(folder) {
            guard let value = PyFile.readJSON(path) else { continue }
            var holds = false
            switch value {
            case .object(let object):
                holds = object.contains("dmin_exr_scale")
            case .array(let items):
                holds = items.contains(.string("dmin_exr_scale"))
            case .string(let text):
                holds = text.contains("dmin_exr_scale")
            default:
                holds = false
            }
            if holds { found.append(path) }
        }
        return found
    }

    /// The record name an EXR header names.
    public static func exrRecordName(_ path: String, requireSuffix: Bool = false) -> String? {
        if requireSuffix && PyFile.suffix(path).lowercased() != ".exr" {
            return nil
        }
        guard let meta = try? ExrFile.captureMetadata(path), !meta.isEmpty,
              let value = try? JSONCodec.parse(meta),
              let data = value.objectValue,
              let anchor = data["roll_anchor"]?.objectValue,
              let name = anchor["anchor_json"]?.stringValue, !name.isEmpty else {
            return nil
        }
        return PyFile.name(name)
    }

    public static func rollJSONPath(_ folder: String, frame: String? = nil) -> String? {
        let folderPath = PyFile.pathString(folder)
        let direct = PyFile.join(folderPath, PyFile.name(folderPath) + ".json")
        if PyFile.isFile(direct) { return direct }
        let records = anchorRecords(folderPath)
        if records.count == 1 { return records[0] }
        if let frame = frame, records.count > 1 {
            if let name = exrRecordName(frame, requireSuffix: true), !name.isEmpty {
                for record in records where PyFile.name(record) == name {
                    return record
                }
                let candidate = PyFile.join(folderPath, name)
                if PyFile.isFile(candidate) { return candidate }
            }
            return nil
        }
        let jsons = jsonFiles(folderPath)
        return jsons.count == 1 ? jsons[0] : nil
    }

    /// "reversal" or "negative".
    public static func rollFilmFamily(_ folder: String, frame: String? = nil) -> String {
        guard let path = rollJSONPath(folder, frame: frame),
              let record = PyFile.readJSONObject(path),
              let family = record["film_family"]?.stringValue,
              family.lowercased() == "reversal" else {
            return "negative"
        }
        return "reversal"
    }

    /// The roll folder holding `path`,
    /// or the folder itself.
    public static func rollFilmFamily(path: String) -> String {
        if PyFile.isDirectory(path) { return rollFilmFamily(path) }
        return rollFilmFamily(PyFile.parent(path), frame: path)
    }

    public static func isReversalPath(_ path: String) -> Bool {
        rollFilmFamily(path: path) == "reversal"
    }

    private static func reportExists(_ outDir: String) -> Bool {
        PyFile.readJSONObject(PyFile.join(outDir, "report.json")) != nil
    }

    /// Subdirectories, sorted by name, symlinks excluded.
    private static func children(_ folder: String) -> [String] {
        var result: [String] = []
        for name in PyFile.sortedEntries(folder) {
            let path = PyFile.join(folder, name)
            if PyFile.isDirNoFollow(path) {
                result.append(path)
            }
        }
        return result
    }

    /// One roll summary and its newest timestamp, or nil.
    private static func roll(_ folder: String, calibrationDir: String?) -> (RollSummary, Double)? {
        let folderPath = PyFile.pathString(folder)
        let records = anchorRecords(folderPath)
        let exrs = PyFile.sortedEntries(folderPath)
            .filter { $0.hasSuffix(".exr") }
            .map { PyFile.join(folderPath, $0) }
            .filter { PyFile.isFile($0) }
        if records.isEmpty && exrs.isEmpty { return nil }
        var recordPath: String?
        if !records.isEmpty {
            let preferred = PyFile.name(folderPath) + ".json"
            recordPath = records.first { PyFile.name($0) == preferred } ?? records[0]
        }
        let record = recordPath.flatMap { PyFile.readJSONObject($0) } ?? JSONObject()
        let frames = exrs.filter { PyFile.name($0) != "plain.exr" }.count
        let outDir = calibrationDir ?? PyFile.join(folderPath, "colorchecker_calibration")
        let session = PyFile.readJSONObject(PyFile.join(outDir, "session.json")) ?? JSONObject()
        let measured = record["measured"]?.stringValue
        let family = record["film_family"]?.stringValue
        let summary = RollSummary(
            name: PyFile.name(folderPath),
            path: folderPath,
            frames: frames,
            measured: measured,
            filmFamily: family,
            baked: record.contains("baked_into_exrs"),
            calibrated: reportExists(outDir),
            chartFrame: optional(session["frame"]),
            stock: optional(session["stock"]))
        var stamps: [Double] = []
        if let stamp = PyFile.mtime(folderPath) { stamps.append(stamp) }
        if let recordPath = recordPath, let stamp = PyFile.mtime(recordPath) {
            stamps.append(stamp)
        }
        return (summary, stamps.max() ?? 0.0)
    }

    private static func optional(_ value: JSONValue?) -> JSONValue? {
        guard let value = value, !value.isNull else { return nil }
        return value
    }

    private static func calibrationMapping(
        _ calibrationDirs: [(key: String, dir: String)]
    ) -> [String: String] {
        var mapping: [String: String] = [:]
        for (key, dir) in calibrationDirs {
            mapping[PyFile.resolve(PyFile.expand(key))] = dir
        }
        return mapping
    }

    /// Rolls up to two folders below library, newest first.
    public static func listRolls(
        library: String,
        calibrationDirs: [(key: String, dir: String)] = []
    ) -> [RollSummary] {
        let base = PyFile.expand(library)
        if !PyFile.isDirectory(base) { return [] }
        let mapping = calibrationMapping(calibrationDirs)
        let depthOne = children(base)
        var candidates = depthOne
        for folder in depthOne {
            candidates.append(contentsOf: children(folder))
        }
        var found: [(roll: RollSummary, mtime: Double, index: Int)] = []
        for (index, folder) in candidates.enumerated() {
            let outDir = mapping[PyFile.resolve(folder)]
            if let result = roll(folder, calibrationDir: outDir) {
                found.append((result.0, result.1, index))
            }
        }
        found.sort { left, right in
            let leftMeasured = left.roll.measured ?? ""
            let rightMeasured = right.roll.measured ?? ""
            if leftMeasured != rightMeasured {
                return PyFile.stringLess(rightMeasured, leftMeasured)
            }
            if left.mtime != right.mtime { return left.mtime > right.mtime }
            if left.roll.name != right.roll.name {
                return PyFile.stringLess(right.roll.name, left.roll.name)
            }
            return left.index < right.index
        }
        return found.map { $0.roll }
    }

    /// Rolls for the given folders, in order;
    /// missing and non-roll folders are skipped.
    public static func listRecentRolls(
        paths: [String],
        calibrationDirs: [(key: String, dir: String)] = []
    ) -> [RollSummary] {
        let mapping = calibrationMapping(calibrationDirs)
        var found: [RollSummary] = []
        for raw in paths {
            let folder = PyFile.expand(raw)
            if !PyFile.isDirectory(folder) { continue }
            let outDir = mapping[PyFile.resolve(folder)]
            if let result = roll(folder, calibrationDir: outDir) {
                found.append(result.0)
            }
        }
        return found
    }
}
