import CScanCore
import Darwin
import Foundation

/// One folder or exposure check row.
public struct Check: Equatable, Sendable {
    public var level: String
    public var code: String
    public var text: String
    public var frame: Int?

    public init(level: String, code: String, text: String, frame: Int? = nil) {
        self.level = level
        self.code = code
        self.text = text
        self.frame = frame
    }

    public init(json: JSONValue) {
        level = json["level"]?.stringValue ?? ""
        code = json["code"]?.stringValue ?? ""
        text = json["text"]?.stringValue ?? ""
        frame = json["frame"]?.intValue
    }

    public func toJSON() -> JSONObject {
        var out = JSONObject()
        out["level"] = .string(level)
        out["code"] = .string(code)
        out["text"] = .string(text)
        out["frame"] = .intOrNull(frame)
        return out
    }

    public static func list(json: JSONValue?) -> [Check] {
        guard case .array(let items)? = json else { return [] }
        return items.map { Check(json: $0) }
    }
}

/// One capture set of a preflight: the captures of
/// one frame, or the three flat captures).
public struct CaptureSet: Equatable, Sendable {
    public var files: [String]
    public var flat: Bool
    public var frame: Int?

    public init(files: [String], flat: Bool = false, frame: Int? = nil) {
        self.files = files
        self.flat = flat
        self.frame = frame
    }

    public init(json: JSONValue) {
        files = CaptureSet.strings(json["files"])
        flat = json["flat"]?.isTruthy ?? false
        frame = json["frame"]?.intValue
    }

    public func toJSON() -> JSONObject {
        var out = JSONObject()
        out["files"] = .array(files.map { .string($0) })
        out["flat"] = .bool(flat)
        out["frame"] = .intOrNull(frame)
        return out
    }

    static func strings(_ value: JSONValue?) -> [String] {
        guard case .array(let items)? = value else { return [] }
        return items.compactMap { $0.stringValue }
    }
}

/// The scan files, frames, flats, checks and sets.
public struct Preflight: Equatable, Sendable {
    public var files: [String]
    public var frames: [[String]]
    public var flats: [String]?
    public var checks: [Check]
    public var sets: [CaptureSet]

    public init(
        files: [String] = [], frames: [[String]] = [], flats: [String]? = nil,
        checks: [Check] = [], sets: [CaptureSet] = []
    ) {
        self.files = files
        self.frames = frames
        self.flats = flats
        self.checks = checks
        self.sets = sets
    }

    public init(json: JSONValue) {
        files = CaptureSet.strings(json["files"])
        if case .array(let rawFrames)? = json["frames"] {
            frames = rawFrames.map { CaptureSet.strings($0) }
        } else {
            frames = []
        }
        if let rawFlats = json["flats"], !rawFlats.isNull {
            flats = CaptureSet.strings(rawFlats)
        } else {
            flats = nil
        }
        checks = Check.list(json: json["checks"])
        if case .array(let rawSets)? = json["sets"] {
            sets = rawSets.map { CaptureSet(json: $0) }
        } else {
            sets = []
        }
    }

    public func toJSON() -> JSONObject {
        var out = JSONObject()
        out["files"] = .array(files.map { .string($0) })
        out["frames"] = .array(frames.map { .array($0.map { .string($0) }) })
        out["flats"] = flats.map { .array($0.map { .string($0) }) } ?? .null
        out["checks"] = .array(checks.map { .object($0.toJSON()) })
        out["sets"] = .array(sets.map { .object($0.toJSON()) })
        return out
    }
}

/// The `flats` argument of check_folder: nil, "last", a list of paths, or any
/// other JSON value (which sc_roll_check_folder judges as invalid or empty).
public enum FlatsArgument: Equatable, Sendable {
    case none
    case last
    case paths([String])
    case raw(JSONValue)

    var jsonValue: JSONValue {
        switch self {
        case .none: return .null
        case .last: return .string("last")
        case .paths(let paths): return .array(paths.map { .string($0) })
        case .raw(let value): return value
        }
    }
}

/// Preflight checks over the ScanCore roll functions, plus the camera
/// tables and roll-name rule the interface reads.
public enum PreflightCheck {
    /// Folder check through sc_roll_check_folder.
    public static func checkFolder(
        folder: String, mode: String, flats: FlatsArgument = .none,
        longSet: Bool = false, dminFrame: Int? = nil, dmaxFrame: Int? = nil
    ) throws -> Preflight {
        let flatsText = try flatsCString(flats)
        let dmin = Int32(clamping: dminFrame ?? 0)
        let dmax = Int32(clamping: dmaxFrame ?? 0)
        let result = try ScanCore.withCString(folder) { folderC in
            try ScanCore.withCString(mode) { modeC in
                try ScanCore.withOptionalCString(flatsText) { flatsC in
                    try ScanCore.callJSON("scancore roll_check_folder") { out in
                        sc_roll_check_folder(
                            folderC, modeC, flatsC, longSet ? 1 : 0,
                            dmin, dmax, out)
                    }
                }
            }
        }
        guard case .object = result else {
            throw ServiceError.runtime("scancore roll_check_folder: result is not an object")
        }
        return Preflight(json: result)
    }

    private static func flatsCString(_ flats: FlatsArgument) throws -> String? {
        switch flats {
        case .none:
            return nil
        case .last:
            return JSONCodec.encode(.string("last"))
        case .paths(let paths):
            return JSONCodec.encode(.array(paths.map { .string($0) }))
        case .raw(let value):
            // Native wrappers stringify list elements before encoding flats.
            if case .array(let items) = value {
                return JSONCodec.encode(.array(items.map { .string(pythonString($0)) }))
            }
            return JSONCodec.encode(value)
        }
    }

    /// shutil.which("exiftool"): the executable on PATH, or nil.
    static func exiftoolPath() -> String? {
        guard let path = ProcessInfo.processInfo.environment["PATH"] else { return nil }
        for directory in path.split(separator: ":", omittingEmptySubsequences: false) {
            let base = directory.isEmpty ? "." : String(directory)
            let candidate = base.hasSuffix("/") ? base + "exiftool"
                : base + "/" + "exiftool"
            if ConvertDestination.isFile(candidate) &&
                candidate.withCString({ access($0, X_OK) }) == 0 {
                return candidate
            }
        }
        return nil
    }

    /// EXIF records for a list of paths: sc_read_exif, with TIFF files also
    /// read from their TIFF IFD tags (exiftool reads TIFF EXIF,
    /// which LibRaw does not parse for plain TIFF images).
    static func exifMap(files: [String]) throws -> JSONObject {
        var payload = JSONObject()
        payload["paths"] = .array(files.map { .string($0) })
        let request = JSONCodec.encode(.object(payload))
        let baseText = try ScanCore.withCString(request) { requestC in
            try ScanCore.callString("scancore read_exif") { out in
                sc_read_exif(requestC, out)
            } ?? "{}"
        }
        let base = (try? JSONCodec.parse(baseText))?.objectValue ?? JSONObject()
        var map = JSONObject()
        for path in files {
            let record = base[path]?.objectValue
            var exposure = record?["exposure_s"] ?? .null
            var iso = record?["iso"] ?? .null
            var fNumber = record?["f_number"] ?? .null
            if isTIFFPath(path), let parsed = tiffExif(path) {
                if let value = parsed.exposure { exposure = value }
                if let value = parsed.iso { iso = value }
                if let value = parsed.fNumber { fNumber = value }
            }
            var out = JSONObject()
            out["exposure_s"] = exposure
            out["iso"] = iso
            out["f_number"] = fNumber
            map[path] = .object(out)
        }
        return map
    }

    static func isTIFFPath(_ path: String) -> Bool {
        let lower = path.lowercased()
        return lower.hasSuffix(".tif") || lower.hasSuffix(".tiff")
    }

    /// TIFF IFD EXIF tags ExposureTime (33434), FNumber (33437) and ISO
    /// (34855), following the Exif IFD pointer (34665).
    static func tiffExif(_ path: String) -> (exposure: JSONValue?, iso: JSONValue?,
                                            fNumber: JSONValue?)? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path),
                                   options: .mappedIfSafe) else { return nil }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer)
            -> (exposure: JSONValue?, iso: JSONValue?, fNumber: JSONValue?)? in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            let count = raw.count
            guard count >= 8 else { return nil }
            let little: Bool
            if base[0] == 0x49 && base[1] == 0x49 {
                little = true
            } else if base[0] == 0x4D && base[1] == 0x4D {
                little = false
            } else {
                return nil
            }
            func u16(_ offset: Int) -> Int? {
                guard offset >= 0, offset + 2 <= count else { return nil }
                return little
                    ? Int(base[offset]) | Int(base[offset + 1]) << 8
                    : Int(base[offset]) << 8 | Int(base[offset + 1])
            }
            func u32(_ offset: Int) -> Int? {
                guard offset >= 0, offset + 4 <= count else { return nil }
                let value: UInt32
                if little {
                    value = UInt32(base[offset]) | UInt32(base[offset + 1]) << 8 |
                        UInt32(base[offset + 2]) << 16 | UInt32(base[offset + 3]) << 24
                } else {
                    value = UInt32(base[offset]) << 24 | UInt32(base[offset + 1]) << 16 |
                        UInt32(base[offset + 2]) << 8 | UInt32(base[offset + 3])
                }
                return Int(value)
            }
            guard u16(2) == 42 else { return nil }
            guard let first = u32(4) else { return nil }
            var exposure: JSONValue?
            var iso: JSONValue?
            var fNumber: JSONValue?
            var visited = Set<Int>()

            func rational(_ offset: Int, signed: Bool) -> JSONValue? {
                guard let num = u32(offset), let den = u32(offset + 4) else { return nil }
                let numerator = signed ? Int64(Int32(bitPattern: UInt32(num))) : Int64(num)
                let denominator = signed ? Int64(Int32(bitPattern: UInt32(den))) : Int64(den)
                if denominator == 0 {
                    return .string(numerator != 0 ? "inf" : "undef")
                }
                let value = Double(numerator) / Double(denominator)
                var chars = [CChar](repeating: 0, count: 64)
                let text: String = withVaList([value]) { arguments in
                    _ = vsnprintf(&chars, chars.count, "%.10g", arguments)
                    return String(cString: chars)
                }
                if !text.contains(".") && !text.lowercased().contains("e") {
                    if let integer = Int64(text) { return .int(Int(integer)) }
                }
                guard let number = Double(text), number.isFinite else { return nil }
                return .double(number)
            }

            func parseIFD(_ start: Int, exif: Bool, depth: Int) {
                guard start >= 0, start + 2 <= count,
                      !visited.contains(start), depth < 4 else { return }
                visited.insert(start)
                guard let entries = u16(start) else { return }
                var subIFD: Int?
                for index in 0..<entries {
                    let entry = start + 2 + index * 12
                    guard entry + 12 <= count else { break }
                    guard let tag = u16(entry), let type = u16(entry + 2),
                          let num = u32(entry + 4) else { continue }
                    let unit: Int
                    switch type {
                    case 1, 2, 6, 7: unit = 1
                    case 3, 8: unit = 2
                    case 4, 9, 11: unit = 4
                    case 5, 10, 12: unit = 8
                    default: continue
                    }
                    let size = unit * num
                    let valueOffset = size <= 4 ? entry + 8 : (u32(entry + 8) ?? -1)
                    if tag == 34665 && !exif {
                        subIFD = u32(entry + 8)
                        continue
                    }
                    if tag == 33434 && exposure == nil && size >= 8 {
                        exposure = rational(valueOffset, signed: type == 10)
                    } else if tag == 33437 && fNumber == nil && size >= 8 {
                        fNumber = rational(valueOffset, signed: type == 10)
                    } else if tag == 34855 && iso == nil {
                        if type == 3, let v = u16(valueOffset) {
                            iso = .int(v)
                        } else if type == 4, let v = u32(valueOffset) {
                            iso = .int(v)
                        } else if type == 1, valueOffset >= 0, valueOffset < count {
                            iso = .int(Int(base[valueOffset]))
                        }
                    }
                }
                if let sub = subIFD {
                    parseIFD(sub, exif: true, depth: depth + 1)
                }
                let nextOffset = start + 2 + entries * 12
                if let next = u32(nextOffset), next != 0, depth == 0 {
                    parseIFD(next, exif: false, depth: depth + 1)
                }
            }
            parseIFD(first, exif: false, depth: 0)
            return (exposure, iso, fNumber)
        }
    }

    /// Exposure checks: EXIF through sc_read_exif, checks
    /// through sc_roll_check_exposures; exiftool_missing when exiftool is not
    /// on PATH.
    public static func checkExposures(_ preflight: Preflight) throws -> [Check] {
        if preflight.files.isEmpty { return [] }
        let preflightText = JSONCodec.encode(.object(preflight.toJSON()))
        let exifText: String? = exiftoolPath() == nil
            ? nil : try JSONCodec.encode(.object(exifMap(files: preflight.files)))
        let result = try ScanCore.withCString(preflightText) { preflightC in
            try ScanCore.withOptionalCString(exifText) { exifC in
                try ScanCore.callJSON("scancore roll_check_exposures") { out in
                    sc_roll_check_exposures(preflightC, exifC, out)
                }
            }
        }
        return Check.list(json: result)
    }

    /// One record per input path in
    /// input order with the three EXIF fields (null when missing).
    public static func frameExif(files: [String]) throws -> [JSONObject] {
        if files.isEmpty { return [] }
        let map = try exifMap(files: files)
        return files.map { path in
            let record = map[path]?.objectValue
            var out = JSONObject()
            out["path"] = .string(path)
            for key in ["exposure_s", "iso", "f_number"] {
                if let value = record?[key], !value.isNull {
                    out[key] = ConvertText.jsonable(value)
                } else {
                    out[key] = .null
                }
            }
            return out
        }
    }

    public static func rollProblem(_ name: String?) -> String? {
        guard let name = name, !name.isEmpty else {
            return "a roll name is required"
        }
        if name.contains("/") || name.hasPrefix(".") {
            return PyText.pythonReprString(name)
                + " is not one folder name (no '/', no leading '.')"
        }
        return nil
    }

    public static func cameraNames() throws -> [String] {
        Cameras.cameraNames(root: try Paths.projectRoot())
    }

    public static func cameraLabel(_ name: String?) -> String {
        Cameras.cameraLabel(name)
    }

    public static func orderCameras(_ names: [String]) -> [String] {
        Cameras.orderCameras(Set(names))
    }
}

/// Destination and check.
public typealias DestinationResult = Destination

/// Conflicts and conflicts.
public typealias ConflictsResult = Conflicts

/// Output folder checks and existing-file conflicts, forwarded
/// to the single implementations in Destination and Library.
public enum ConvertDestination {
    static func isFile(_ path: String) -> Bool {
        PyFile.isFile(path)
    }

    /// Anchor records (names only).
    static func anchorRecordNames(_ folder: String) -> [String] {
        Library.anchorRecords(folder).map { PyFile.name($0) }
    }

    public static func check(folder: String?, subfolder: String?,
                             createFolder: Bool = false) -> DestinationResult {
        Destination.check(folder: folder, subfolder: subfolder,
                          createFolder: createFolder)
    }

    public static func conflicts(path: String, roll: String, frames: Int,
                                 plain: Bool) -> ConflictsResult {
        Destination.conflicts(path: path, roll: roll, frames: frames, plain: plain)
    }

    public static func nextFreeFolder(_ path: String) -> String {
        Destination.nextFreeFolder(path)
    }
}
