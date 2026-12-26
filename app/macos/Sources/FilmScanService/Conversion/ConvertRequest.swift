import Darwin
import Foundation

/// Conversion plan sizes and the request-to-argv rules.
enum ConvertPlan {
    static let longSetWorkers = 2

    /// Installed physical memory in bytes.
    static func memory() -> Int64? {
        let pages = sysconf(_SC_PHYS_PAGES)
        let size = sysconf(_SC_PAGE_SIZE)
        if pages <= 0 || size <= 0 { return nil }
        return Int64(pages) * Int64(size)
    }

    /// CPU count, or 1.
    static func cpuCount() -> Int {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let status = "hw.ncpu".withCString { name in
            sysctlbyname(name, &value, &size, nil, 0)
        }
        if status == 0 && value > 0 { return Int(value) }
        return ProcessInfo.processInfo.activeProcessorCount
    }

    static func framesAtOnce(_ kind: String, limit: Int? = nil) -> Int {
        let need: Double
        var cap: Int
        switch kind {
        case "fast":
            need = 1.5 * Double(1 << 30)
            cap = 2
        case "engine":
            need = 2.9 * Double(1 << 30)
            cap = 4
        case "superpixel":
            need = 0.9 * Double(1 << 30)
            cap = 4
        case "long":
            need = 3.8 * Double(1 << 30)
            cap = limit ?? 1
        default:
            return 1
        }
        cap = max(1, cap)
        guard let total = memory() else { return 1 }
        let scaled = Int(0.4 * Double(total) / need)
        return max(1, min(cap, scaled))
    }

    static func framesFor(_ request: JSONObject) -> Int {
        if let workers = request["workers"] {
            if case .int(let count) = workers, count > 0 { return count }
        }
        let longSet = request["long_set"]?.isTruthy ?? false
        if longSet {
            return framesAtOnce("long", limit: longSetWorkers)
        }
        if case .string("pixelshift")? = request["mode"] {
            return framesAtOnce("fast")
        }
        if case .string("superpixel")? = request["mode"] {
            return framesAtOnce("superpixel")
        }
        return framesAtOnce("engine")
    }
}

/// The parsed request fields the job works from.
struct ConvertSetup {
    let request: JSONObject
    let orientation: Orientation
    let workers: Int
    let outDir: String
    let rollName: String
    let engineRoll: String
    let modeValue: JSONValue?
    let modeArg: String
    let inDir: String
    let flats: JSONValue?
    let longSetRequested: Bool
    let filmFamily: JSONValue?
    let dminFrame: Int?
    let dmaxFrame: Int?
    let state: ExistingState
    let rawArgs: [String]

    var hasPlain: Bool { ConvertRequest.hasPlain(flats) }
    var engineLongSet: Bool { modeArg == "pixelshift" && longSetRequested }
    var isPixelShift: Bool { modeArg == "pixelshift" }
    var rotateFlag: Bool { modeArg == "pixelshift" && orientation.mirror && orientation.turns == 2 }
    var needsTurn: Bool {
        if orientation.isDefault { return false }
        if modeArg == "pixelshift" && orientation.mirror && orientation.turns == 2 {
            return false
        }
        return true
    }
}

struct ExistingState {
    var action: String
    var approved: Set<String>
    var suffix: String?
    var record: String?
}

enum ConvertRequest {
    static func requireRoll(_ request: JSONObject) throws -> String {
        guard let value = request["roll"] else {
            throw ServiceError("KeyError", "'roll'")
        }
        return ConvertPy.str(value)
    }

    static func frameNumber(_ request: JSONObject, _ name: String) -> Int? {
        for key in [name + "_frame", name] {
            guard let value = request[key] else { continue }
            switch value {
            case .null, .bool:
                continue
            case .int(let number):
                return number
            case .string(let text):
                let stripped = PyText.strip(text)
                let trimmed = String(stripped.drop(while: { $0 == "-" }))
                if !trimmed.isEmpty && trimmed.unicodeScalars.allSatisfy({
                    isDigit($0)
                }) {
                    return Int(stripped)
                }
                continue
            default:
                continue
            }
        }
        return nil
    }

    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.value >= 0x30 && scalar.value <= 0x39 { return true }
        let props = scalar.properties
        return props.generalCategory == .decimalNumber
    }

    static func hasPlain(_ flats: JSONValue?) -> Bool {
        guard let flats = flats else { return false }
        switch flats {
        case .null: return false
        case .bool(let flag): return flag
        case .int(let value): return value != 0
        case .double(let value): return value != 0
        case .string(let text):
            return !(text.isEmpty || text == "none" || text == "no-flats")
        case .array(let items): return !items.isEmpty
        case .object(let object): return !object.isEmpty
        }
    }

    static func engineRoll(_ request: JSONObject) throws -> String {
        if let existing = request["existing"], case .object(let object) = existing,
           case .string("keep_both")? = object["action"],
           let record = object["record"], case .string(let text) = record,
           !text.isEmpty {
            return ConvertPath.stem(text)
        }
        return try requireRoll(request)
    }

    static func resolveOutDir(_ request: JSONObject) throws -> String {
        if let out = request["out_dir"], out.isTruthy {
            return ConvertPath.expanded(ConvertPy.str(out))
        }
        let roll = try requireRoll(request)
        let library = ConvertPath.join(
            Paths.homeDirectory(), "Pictures/Linear scan")
        return ConvertPath.join(library, roll)
    }

    static func parseExisting(_ request: JSONObject) throws -> ExistingState {
        guard let existing = request["existing"], !existing.isNull else {
            return ExistingState(action: "none", approved: [], suffix: nil, record: nil)
        }
        guard case .object(let object) = existing else {
            throw ConvertPy.systemExit("existing must be an object or null")
        }
        guard let actionValue = object["action"] else {
            let text = ConvertPy.str(.null)
            throw ConvertPy.systemExit("unknown existing action: \(text)")
        }
        func unknownAction() -> ServiceError {
            ConvertPy.systemExit("unknown existing action: \(ConvertPy.repr(actionValue))")
        }
        guard case .string(let action) = actionValue else { throw unknownAction() }
        if action == "replace" {
            var remove: [JSONValue] = []
            if let value = object["remove"], value.isTruthy {
                guard case .array(let items) = value else {
                    throw ConvertPy.systemExit("existing remove must be a list of names")
                }
                remove = items
            }
            var approved = Set<String>()
            for item in remove { approved.insert(ConvertPy.str(item)) }
            return ExistingState(action: "replace", approved: approved,
                                 suffix: nil, record: nil)
        }
        if action == "keep_both" {
            let suffixValue = object["suffix"] ?? .null
            let recordValue = object["record"] ?? .null
            guard case .string(let suffix) = suffixValue, !suffix.isEmpty,
                  !suffix.contains("/"), !suffix.contains(":") else {
                throw ConvertPy.systemExit("existing keep_both needs a valid suffix")
            }
            guard case .string(let record) = recordValue, !record.isEmpty,
                  !record.contains("/"), !record.hasPrefix(".") else {
                throw ConvertPy.systemExit("existing keep_both needs a valid record name")
            }
            return ExistingState(action: "keep_both", approved: [], suffix: suffix,
                                 record: record)
        }
        throw unknownAction()
    }

    /// Builds the engine's argv-equivalent fields from the request, with
    /// the argument coercions.
    static func setup(_ request: JSONObject) throws -> ConvertSetup {
        let orientation = try Orientation.fromRequest(.object(request))
        let workers = ConvertPlan.framesFor(request)
        let outDir = try resolveOutDir(request)
        let rollName = try requireRoll(request)
        let engineRoll = try engineRoll(request)
        guard let modeValue = request["mode"] else {
            throw ServiceError("KeyError", "'mode'")
        }
        let modeArg = ConvertPy.str(modeValue)
        guard let inDirValue = request["in_dir"] else {
            throw ServiceError("KeyError", "'in_dir'")
        }
        let inDir = ConvertPath.expanded(ConvertPy.str(inDirValue))
        let flats = request["flats"]
        let longSet = request["long_set"]?.isTruthy ?? false
        let filmFamily = request["film_family"]
        let dmin = frameNumber(request, "dmin")
        let dmax = frameNumber(request, "dmax")
        let state = try parseExisting(request)
        return ConvertSetup(request: request, orientation: orientation,
                            workers: workers, outDir: outDir, rollName: rollName,
                            engineRoll: engineRoll, modeValue: modeValue,
                            modeArg: modeArg, inDir: inDir, flats: flats,
                            longSetRequested: longSet, filmFamily: filmFamily,
                            dminFrame: dmin, dmaxFrame: dmax, state: state, rawArgs: [])
    }

    /// Plan log line.
    static func planLine(frames: Int) -> String {
        let count = "\(frames) \(frames == 1 ? "frame" : "frames") at once"
        return "plan: \(count); native available"
    }

    /// First non-empty reason, whitespace collapsed.
    static func firstReason(_ reasons: [String]) -> String {
        for reason in reasons {
            let text = reason.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            if !text.isEmpty { return text }
        }
        return ""
    }

    /// Native path log line.
    static func pathLine(native: Int, engine: Int, reasons: [String]) -> String {
        let total = native + engine
        var line = "native path: \(native) of \(total) \(total == 1 ? "frame" : "frames")"
        if engine > 0 {
            let reason = firstReason(reasons.sorted(by: ConversionDestination.pythonLess))
            if !reason.isEmpty { line += " (\(reason))" }
        }
        return line
    }
}
