import CScanCore
import Foundation

struct MergeTask {
    let index: Int
    let files: [String]
    let role: String?

    var label: String {
        role ?? String(format: "%04d", index + 1)
    }
}

/// Thread-safe counters for the "native path" log line.
final class MergeCounts {
    private let lock = NSLock()
    private var nativeCount = 0
    private var engineCount = 0
    private var reasons = Set<String>()

    func record(_ outcome: String, _ reason: String? = nil) {
        lock.lock()
        if outcome == "native" {
            nativeCount += 1
        } else {
            engineCount += 1
            if let reason = reason, !reason.isEmpty { reasons.insert(reason) }
        }
        lock.unlock()
    }

    func snapshot() -> (native: Int, engine: Int, reasons: [String]) {
        lock.lock()
        defer { lock.unlock() }
        return (nativeCount, engineCount,
                reasons.sorted(by: ConversionDestination.pythonLess))
    }
}

/// One EXIF record as ExifTool -n reports it, parsed from sc_read_exif.
struct ExifEntry {
    var exposure: JSONValue = .null
    var iso: JSONValue = .null
    var fNumber: JSONValue = .null

    static func number(_ value: JSONValue) -> Double? {
        switch value {
        case .int(let number): return Double(number)
        case .double(let number): return number
        default: return nil
        }
    }

    var exposureValue: Double? { ExifEntry.number(exposure) }
}

enum ExifTable {
    /// batch_exif(paths): one sc_read_exif call; values keep JSON types.
    static func read(_ paths: [String]) -> [String: ExifEntry] {
        var out: [String: ExifEntry] = [:]
        if paths.isEmpty { return out }
        var request = "["
        for (i, path) in paths.enumerated() {
            if i > 0 { request += ", " }
            request += ConvertPy.jsonDumps(.string(path))
        }
        request += "]"
        var text: UnsafeMutablePointer<CChar>?
        let code = request.withCString { json in
            sc_read_exif(json, &text)
        }
        defer { if let text = text { sc_free(UnsafeMutableRawPointer(text)) } }
        var parsed: JSONObject?
        if code == Int32(SC_OK), let pointer = text,
           let value = try? JSONCodec.parse(String(cString: pointer)),
           case .object(let object) = value {
            parsed = object
        }
        for path in paths {
            var entry = ExifEntry()
            if let record = parsed?[path], case .object(let object) = record {
                if let value = object["exposure_s"] { entry.exposure = value }
                if let value = object["iso"] { entry.iso = value }
                if let value = object["f_number"] { entry.fNumber = value }
            }
            out[path] = entry
        }
        // ExifTool reads EXIF from TIFF captures; LibRaw only opens camera
        // raws, so a TIFF whose tags sc_read_exif did not see is read here.
        let allExist = paths.allSatisfy { ConvertFS.exists($0) }
        if allExist {
            for path in paths {
                let suffix = ConvertPath.suffix(path).lowercased()
                if suffix != ".tif" && suffix != ".tiff" { continue }
                guard var entry = out[path] else { continue }
                if case .null = entry.exposure, case .null = entry.iso,
                   case .null = entry.fNumber {
                    if let tags = TIFFExif.read(path) {
                        if let exposure = tags.exposure { entry.exposure = exposure }
                        if let iso = tags.iso { entry.iso = iso }
                        if let fNumber = tags.fNumber { entry.fNumber = fNumber }
                    }
                }
                out[path] = entry
            }
        }
        return out
    }
}

/// EXIF tags from the TIFF/Exif IFDs (ExposureTime, FNumber, ISO).
enum TIFFExif {
    struct Tags {
        var exposure: JSONValue?
        var iso: JSONValue?
        var fNumber: JSONValue?
    }

    private static func rational(_ num: UInt32, _ den: UInt32) -> Double? {
        if den == 0 { return nil }
        return Double(num) / Double(den)
    }

    /// ExifTool -j -n writes a whole rational as an integer (4/1 -> 4).
    private static func exifNumber(_ value: Double) -> JSONValue {
        if value.isFinite && value == value.rounded(.towardZero) &&
            abs(value) < 9.0e15 {
            return .int(Int(value))
        }
        return .double(value)
    }

    static func read(_ path: String) -> Tags? {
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
        func s32(_ at: Int) -> Int? {
            guard at >= 0, at + 4 <= bytes.count else { return nil }
            let value = u32(at) ?? 0
            return value > 0x7fffffff ? value - 0x100000000 : value
        }
        func unitSize(_ type: Int) -> Int {
            switch type {
            case 1, 2, 6, 7: return 1
            case 3, 8: return 2
            case 4, 9, 11, 13: return 4
            case 5, 10, 12, 16, 17, 18: return 8
            default: return 0
            }
        }
        func valueOffset(entry: Int, type: Int, count: Int) -> Int? {
            let size = unitSize(type)
            if size == 0 { return nil }
            if count * size <= 4 { return entry + 8 }
            return u32(entry + 8)
        }
        func readInts(entry: Int, type: Int, count: Int) -> [Int] {
            guard let start = valueOffset(entry: entry, type: type, count: count) else {
                return []
            }
            var out: [Int] = []
            let size = unitSize(type)
            for i in 0..<min(count, 8) {
                let at = start + i * size
                switch type {
                case 1, 6, 7: out.append(Int(bytes[at]))
                case 3, 8: out.append(u16(at) ?? 0)
                case 4, 13: out.append(u32(at) ?? 0)
                case 9: out.append(s32(at) ?? 0)
                default: break
                }
            }
            return out
        }
        func readRationals(entry: Int, type: Int, count: Int) -> [Double] {
            guard let start = valueOffset(entry: entry, type: type, count: count) else {
                return []
            }
            var out: [Double] = []
            for i in 0..<min(count, 4) {
                let at = start + i * 8
                let num = u32(at) ?? 0
                let den = u32(at + 4) ?? 0
                let value: Double?
                if type == 10 {
                    let sn = (u32(at) ?? 0) > 0x7fffffff ? Double((u32(at) ?? 0) - 0x100000000) : Double(num)
                    let sd = den > 0x7fffffff ? Double(den - 0x100000000) : Double(den)
                    value = sd == 0 ? nil : sn / sd
                } else {
                    value = rational(UInt32(truncatingIfNeeded: num), UInt32(truncatingIfNeeded: den))
                }
                if let value = value { out.append(value) }
            }
            return out
        }
        var tags = Tags()
        var visited = Set<Int>()
        var queue: [Int] = []
        if let ifd = u32(4) { queue.append(ifd) }
        while let ifd = queue.popLast() {
            if visited.contains(ifd) { continue }
            visited.insert(ifd)
            guard let count = u16(ifd), count < 4096 else { continue }
            for i in 0..<count {
                let entry = ifd + 2 + i * 12
                guard let tag = u16(entry), let type = u16(entry + 2),
                      let n = u32(entry + 4) else { continue }
                switch tag {
                case 34665, 34853:
                    if let next = u32(entry + 8) ?? nil { queue.append(next) }
                case 0x829A:  // ExposureTime == 33434
                    if let value = readRationals(entry: entry, type: type, count: n).first {
                        tags.exposure = exifNumber(value)
                    }
                case 0x829D:  // FNumber == 33437
                    if let value = readRationals(entry: entry, type: type, count: n).first {
                        tags.fNumber = exifNumber(value)
                    }
                case 0x8827:  // ISO == 34855
                    if type == 3 || type == 4 || type == 8 || type == 9 {
                        if let value = readInts(entry: entry, type: type, count: n).first {
                            tags.iso = .int(value)
                        }
                    } else if type == 5 || type == 10 {
                        if let value = readRationals(entry: entry, type: type, count: n).first {
                            tags.iso = .double(value)
                        }
                    }
                default:
                    break
                }
            }
            if let next = u16(ifd + 2 + count * 12), next != 0 {
                queue.append(next)
            }
        }
        if tags.exposure == nil && tags.iso == nil && tags.fNumber == nil {
            return nil
        }
        return tags
    }
}

    struct MergeContext {
        let setup: ConvertSetup
        let exifs: [String: ExifEntry]
        let flatModels: FlatModels?
        let counts: MergeCounts
        let ctx: JobContext
        let outputDirName: String
        let onFrameStarted: (Int) -> Void
        let exrThreads: Int
    }

/// The short-triplet and long-set merges of raw_to_exr_personal.py
/// over ScanCore.
enum ConvertMerge {
    // MARK: - half float

    /// ScanCore half_from_float (short.hpp): float32 to binary16 round to
    /// nearest even, NaN payload top bits preserved.
    static func halfFromFloat(_ value: Float) -> UInt16 {
        let u = value.bitPattern
        let sign = UInt16((u >> 16) & 0x8000)
        let abs = u & 0x7fffffff
        if abs > 0x7f800000 {
            let mant = abs & 0x7fffff
            return sign | 0x7c00 | 0x0200 | UInt16((mant >> 13) & 0x3ff)
        }
        if abs == 0x7f800000 { return sign | 0x7c00 }
        let exp = abs >> 23
        let mant = abs & 0x7fffff
        if abs < 0x38800000 {
            if exp == 0 { return sign }
            let sig = mant | 0x800000
            let shift = 126 - Int(exp)
            if shift >= 32 { return sign }
            var q = sig >> UInt32(shift)
            let rem = sig & ((UInt32(1) << UInt32(shift)) - 1)
            let halfBit = UInt32(1) << UInt32(shift - 1)
            if rem > halfBit || (rem == halfBit && (q & 1) != 0) { q += 1 }
            return sign | UInt16(truncatingIfNeeded: q)
        }
        var he = Int(exp) - 112
        var hm = (mant + 0x0fff + ((mant >> 13) & 1)) >> 13
        if hm >= 0x400 {
            hm = 0
            he += 1
        }
        if he >= 31 { return sign | 0x7c00 }
        return sign | UInt16(he << 10) | UInt16(hm & 0x3ff)
    }

    // MARK: - orientation

    static func needsTurn(_ orientation: Orientation, rotate180: Bool) -> Bool {
        if orientation.mirror && orientation.turns == 0 { return false }
        if rotate180 && orientation.mirror && orientation.turns == 2 { return false }
        return true
    }

    /// Applies the engine's horizontal flip, optional 180 rotation, then
    /// orientation.apply's relative transform to half bits (height x width x
    /// 3 RGB).
    static func transformHalf(_ input: [UInt16], height: Int, width: Int,
                              orientation: Orientation,
                              rotate180: Bool) -> (height: Int, width: Int, bits: [UInt16]) {
        var bits = input
        var h = height
        var w = width
        func flipH() {
            var out = [UInt16](repeating: 0, count: bits.count)
            bits.withUnsafeBufferPointer { src in
                out.withUnsafeMutableBufferPointer { dst in
                    for y in 0..<h {
                        let row = y * w * 3
                        for x in 0..<w {
                            let s = row + x * 3
                            let d = row + (w - 1 - x) * 3
                            dst[d] = src[s]
                            dst[d + 1] = src[s + 1]
                            dst[d + 2] = src[s + 2]
                        }
                    }
                }
            }
            bits = out
        }
        func rotateHalfTurn() {
            var out = [UInt16](repeating: 0, count: bits.count)
            let pixels = h * w
            bits.withUnsafeBufferPointer { src in
                out.withUnsafeMutableBufferPointer { dst in
                    for p in 0..<pixels {
                        let q = pixels - 1 - p
                        dst[q * 3] = src[p * 3]
                        dst[q * 3 + 1] = src[p * 3 + 1]
                        dst[q * 3 + 2] = src[p * 3 + 2]
                    }
                }
            }
            bits = out
        }
        func rotate90ccw() {
            let nh = w
            let nw = h
            var out = [UInt16](repeating: 0, count: bits.count)
            bits.withUnsafeBufferPointer { src in
                out.withUnsafeMutableBufferPointer { dst in
                    for y in 0..<nh {
                        for x in 0..<nw {
                            let s = (x * w + (w - 1 - y)) * 3
                            let d = (y * nw + x) * 3
                            dst[d] = src[s]
                            dst[d + 1] = src[s + 1]
                            dst[d + 2] = src[s + 2]
                        }
                    }
                }
            }
            bits = out
            h = nh
            w = nw
        }
        flipH()
        if rotate180 { rotateHalfTurn() }
        if needsTurn(orientation, rotate180: rotate180) {
            if !orientation.mirror { flipH() }
            let k = ((4 - (orientation.turns % 4)) % 4)
            for _ in 0..<k { rotate90ccw() }
        }
        return (h, w, bits)
    }

    // MARK: - metadata

    struct ShortMetadataInput {
        var mode: String
        var paths: [String]
        var exifs: [String: ExifEntry]
        var flatFieldApplied: Bool
        var rotate180: Bool
        var anchor: JSONValue?
        var role: String?
        var orientation: Orientation
        var turn: Bool
    }

    static func exifField(_ entry: ExifEntry?, _ key: String) -> JSONValue {
        guard let entry = entry else { return .null }
        switch key {
        case "exposure_s": return entry.exposure
        case "iso": return entry.iso
        case "f_number": return entry.fNumber
        default: return .null
        }
    }

    static func channelExif(_ paths: [String], _ exifs: [String: ExifEntry],
                            _ key: String) -> JSONObject {
        var out = JSONObject()
        for (index, ch) in ["R", "G", "B"].enumerated() {
            out[ch] = exifField(exifs[paths[index]], key)
        }
        return out
    }

    static func shortMetadata(_ input: ShortMetadataInput) -> JSONObject {
        var meta = JSONObject()
        meta["generator"] = .string("raw_to_exr.py")
        meta["kind"] = .string("trichrome_merge")
        meta["mode"] = .string(input.mode)
        var sourceFiles = JSONObject()
        for (index, ch) in ["R", "G", "B"].enumerated() {
            sourceFiles[ch] = .string(ConvertPath.name(input.paths[index]))
        }
        meta["source_files"] = .object(sourceFiles)
        meta["exposure_s"] = .object(channelExif(input.paths, input.exifs, "exposure_s"))
        meta["iso"] = .object(channelExif(input.paths, input.exifs, "iso"))
        meta["f_number"] = .object(channelExif(input.paths, input.exifs, "f_number"))
        meta["flat_field_applied"] = .bool(input.flatFieldApplied)
        if input.turn {
            meta["horizontal_flip"] = .bool(input.orientation.mirror)
            meta["rotate_180"] = .bool(input.orientation.turns == 2)
        } else {
            meta["horizontal_flip"] = .bool(true)
            meta["rotate_180"] = .bool(input.rotate180)
        }
        meta["values"] = .string(input.anchor != nil ? ConversionConstants.valuesAnchored
                                                      : ConversionConstants.valuesLinear)
        if let anchor = input.anchor, !anchor.isNull {
            meta["roll_anchor"] = anchor
        }
        if let role = input.role, !role.isEmpty {
            meta["role"] = .string(role)
        }
        if input.turn {
            meta["rotate_cw_deg"] = .int(input.orientation.turns * 90)
        }
        return meta
    }

    // MARK: - short triplet

    private static let errorCommonCauses =
        "\n(Common causes: a macOS '._' sidecar from an SD card, an "
        + "iCloud-offloaded placeholder, or a truncated copy.)"

    static func requireSameSize(_ named: [(String, Int, Int)]) throws -> (Int, Int) {
        var sizes: [String: (Int, Int)] = [:]
        var order: [String] = []
        for (name, h, w) in named {
            if sizes[name] == nil { order.append(name) }
            sizes[name] = (h, w)
        }
        let values = Set(sizes.values.map { "\($0.0)x\($0.1)" })
        if values.count != 1 {
            let detail = order.map { name -> String in
                let (h, w) = sizes[name]!
                return "\(name) \(w)x\(h)"
            }.joined(separator: ", ")
            throw ConvertPy.systemExit(
                "Captures in one triplet differ in size (\(detail)): a mixed "
                + "capture, mode or crop. Not merged; every frame of a roll must "
                + "come from one body in one mode.")
        }
        if let first = order.first { return sizes[first]! }
        return (named.first?.1 ?? 0, named.first?.2 ?? 0)
    }

    /// merge_triplet (fast path attempt then engine path).
    static func shortTriplet(_ task: MergeTask, destDir: String,
                             anchor: JSONValue?, _ context: MergeContext) throws -> String {
        let setup = context.setup
        if task.role == nil && anchor != nil && !(anchor?.isNull ?? true) {
            context.onFrameStarted(task.index + 1)
        }
        let turn = needsTurn(setup.orientation, rotate180: setup.rotateFlag)
        let attempt: FastOutcome
        do {
            attempt = try fastTriplet(task, destDir: destDir, anchor: anchor,
                                      context: context)
        } catch let error as JobCancelled {
            throw error
        } catch {
            attempt = .fallback("fast path failed: \(formattedError(error))")
        }
        switch attempt {
        case .done(let line):
            context.counts.record("native")
            return line
        case .fallback(let reason):
            context.counts.record("engine", reason.isEmpty ? "native path unavailable" : reason)
        }
        return try engineTriplet(task, destDir: destDir, anchor: anchor, turn: turn,
                                 context: context)
    }

    enum FastOutcome {
        case done(String)
        case fallback(String)
    }

    private static func checkCancelled(_ ctx: JobContext) throws {
        if ctx.isStopped { throw JobCancelled() }
    }

    private static func fastTriplet(_ task: MergeTask, destDir: String,
                                    anchor: JSONValue?, context: MergeContext) throws -> FastOutcome {
        let setup = context.setup
        let mode = setup.modeArg
        if mode != "pixelshift" && mode != "superpixel" {
            return .fallback("unsupported mode")
        }
        if task.files.count != 3 { return .fallback("invalid triplet") }
        let paths = task.files
        let rawExtensions = FlatModels.rawExtensions
        if paths.contains(where: { !rawExtensions.contains(ConvertPath.suffix($0).lowercased()) }) {
            return .fallback("unsupported input extension")
        }
        try checkCancelled(context.ctx)
        var gainBuffer: OwnedFloatBuffer? = nil
        if let flatModels = context.flatModels {
            var height: Int32 = 0
            var width: Int32 = 0
            let shapeCode = paths[0].withCString { path in
                mode.withCString { sc_convert_merged_shape(path, $0, &height, &width) }
            }
            if shapeCode != Int32(SC_OK) || height <= 0 || width <= 0 {
                return .fallback("fast path failed: RuntimeError: \(ScanCore.lastError())")
            }
            do {
                gainBuffer = try flatModels.gains(height: Int(height), width: Int(width))
            } catch {
                return .fallback("fast path failed: \(formattedError(error))")
            }
        }
        var anchorValues: [Float]? = nil
        if let anchor = anchor, !anchor.isNull {
            guard let gain = anchor["gain"], case .object(let object) = gain,
                  let r = ExifEntry.number(object["R"] ?? .null),
                  let g = ExifEntry.number(object["G"] ?? .null),
                  let b = ExifEntry.number(object["B"] ?? .null) else {
                return .fallback("fast path failed: KeyError: 'gain'")
            }
            anchorValues = [Float(r), Float(g), Float(b)]
        }
        let request = "{\"mode\": \(ConvertPy.jsonDumps(.string(mode))), "
            + "\"rotate_180\": \(setup.rotateFlag ? "true" : "false")}"
        let orientationJSON = ConvertPy.jsonDumps(.object(setup.orientation.toRequest()))
        let allocated = paths.map { strdup($0) }
        defer { for pointer in allocated { if let pointer = pointer { free(pointer) } } }
        let pathPointers: [UnsafePointer<CChar>?] = allocated.map { pointer in
            pointer.map { UnsafePointer($0) }
        }
        var outHalf: UnsafeMutablePointer<UInt16>?
        var outHeight: Int32 = 0
        var outWidth: Int32 = 0
        let threads = Int32(context.exrThreads)
        let code: Int32 = request.withCString { req in
            orientationJSON.withCString { orient in
                pathPointers.withUnsafeBufferPointer { pathPtr in
                    anchorValues?.withUnsafeBufferPointer { anchorPtr in
                        sc_merge_short_files(req, pathPtr.baseAddress,
                                             gainBuffer?.pointer,
                                             anchorPtr.baseAddress, orient, threads,
                                             &outHalf, &outHeight, &outWidth)
                    } ?? sc_merge_short_files(req, pathPtr.baseAddress,
                                              gainBuffer?.pointer, nil, orient, threads,
                                              &outHalf, &outHeight, &outWidth)
                }
            }
        }
        defer { if let outHalf = outHalf { sc_free(UnsafeMutableRawPointer(outHalf)) } }
        if code != Int32(SC_OK) {
            let message = ScanCore.lastError()
            if code == Int32(SC_ERR_RANGE) { return .fallback("half-float overflow") }
            if code == Int32(SC_ERR_UNSUPPORTED) {
                return .fallback(message.isEmpty ? "unsupported raw layout" : message)
            }
            return .fallback("fast path failed: RuntimeError: \(message)")
        }
        try checkCancelled(context.ctx)
        guard let halfPointer = outHalf, outHeight > 0, outWidth > 0 else {
            return .fallback("half-float result missing")
        }
        let turn = needsTurn(setup.orientation, rotate180: setup.rotateFlag)
        let meta = shortMetadataShort(mode: mode, paths: paths, exifs: context.exifs,
                                      flatFieldApplied: context.flatModels != nil,
                                      rotate180: setup.rotateFlag, anchor: anchor,
                                      role: task.role, orientation: setup.orientation,
                                      turn: turn)
        let metadata = ConvertPy.jsonDumps(.object(meta))
        let outPath = ConvertPath.join(destDir, "\(task.label).exr")
        do {
            try ExrFile.writeHalf(path: outPath, half: halfPointer,
                                  height: Int(outHeight), width: Int(outWidth),
                                  captureMetadata: metadata,
                                  threads: context.exrThreads)
        } catch {
            return .fallback("fast path failed: \(formattedError(error))")
        }
        let outW = Int(outWidth)
        let outH = Int(outHeight)
        var suffix = ""
        if turn {
            suffix = ", turned: \(setup.orientation.label)"
        } else if setup.rotateFlag {
            suffix = ", rotated 180"
        }
        let anchored = (anchor != nil && !(anchor?.isNull ?? true)) ? ", anchored" : ""
        let line = "[\(task.label)] \(ConvertPath.name(paths[0]))+\(ConvertPath.name(paths[1]))"
            + "+\(ConvertPath.name(paths[2])) -> \(context.outputDirName)/\(task.label).exr"
            + "  (\(outW)x\(outH), half-float linear EXR\(anchored)\(suffix))"
        return .done(line)
    }

    static func shortMetadataShort(mode: String, paths: [String],
                                   exifs: [String: ExifEntry], flatFieldApplied: Bool,
                                   rotate180: Bool, anchor: JSONValue?, role: String?,
                                   orientation: Orientation, turn: Bool) -> JSONObject {
        shortMetadata(ShortMetadataInput(mode: mode, paths: paths, exifs: exifs,
                                         flatFieldApplied: flatFieldApplied,
                                         rotate180: rotate180, anchor: anchor,
                                         role: role, orientation: orientation,
                                         turn: turn))
    }

    /// Engine merge_triplet (with its turn step folded into the final bits).
    private static func engineTriplet(_ task: MergeTask, destDir: String,
                                      anchor: JSONValue?, turn: Bool,
                                      context: MergeContext) throws -> String {
        let setup = context.setup
        let mode = setup.modeArg
        let paths = task.files
        let label = task.label
        guard paths.count == 3 else {
            throw ConvertPy.runtimeError("invalid triplet")
        }
        let names = paths.map { ConvertPath.name($0) }
        var planes: [[Float]] = []
        var shapes: [(Int, Int)] = []
        for (index, path) in paths.enumerated() {
            try checkCancelled(context.ctx)
            let image = try readEngineRGB01(path: path, mode: mode)
            let pixelCount = image.height * image.width
            var plane = [Float](repeating: 0, count: pixelCount)
            if index == 0 {
                for p in 0..<pixelCount { plane[p] = image.rgb[p * 3] }
            } else if index == 1 {
                for p in 0..<pixelCount { plane[p] = image.rgb[p * 3 + 1] }
            } else {
                for p in 0..<pixelCount { plane[p] = image.rgb[p * 3 + 2] }
            }
            planes.append(plane)
            shapes.append((image.height, image.width))
        }
        let named = (0..<3).map { (names[$0], shapes[$0].0, shapes[$0].1) }
        let (h, w) = try requireSameSize(named)
        let pixelCount = h * w
        var merged = [Float](repeating: 0, count: pixelCount * 3)
        planes[0].withUnsafeBufferPointer { r in
            planes[1].withUnsafeBufferPointer { g in
                planes[2].withUnsafeBufferPointer { b in
                    merged.withUnsafeMutableBufferPointer { dst in
                        for p in 0..<pixelCount {
                            dst[p * 3] = r[p]
                            dst[p * 3 + 1] = g[p]
                            dst[p * 3 + 2] = b[p]
                        }
                    }
                }
            }
        }
        planes = []
        if let flatModels = context.flatModels {
            let gain = try flatModels.gains(height: h, width: w)
            guard let gainPointer = gain.pointer else {
                throw ConvertPy.runtimeError("flat gain buffer missing")
            }
            merged.withUnsafeMutableBufferPointer { dst in
                for i in 0..<(pixelCount * 3) {
                    dst[i] = dst[i] * gainPointer[i]
                }
            }
        }
        if let anchor = anchor, !anchor.isNull {
            guard let gain = anchor["gain"], case .object(let object) = gain,
                  let r = ExifEntry.number(object["R"] ?? .null),
                  let g = ExifEntry.number(object["G"] ?? .null),
                  let b = ExifEntry.number(object["B"] ?? .null) else {
                throw ConvertPy.runtimeError("anchor gain missing")
            }
            let gains: [Float] = [Float(r), Float(g), Float(b)]
            merged.withUnsafeMutableBufferPointer { dst in
                for p in 0..<pixelCount {
                    dst[p * 3] = dst[p * 3] * gains[0]
                    dst[p * 3 + 1] = dst[p * 3 + 1] * gains[1]
                    dst[p * 3 + 2] = dst[p * 3 + 2] * gains[2]
                }
            }
        }
        try checkCancelled(context.ctx)
        // to_half on the merged float32 array, then the engine's flip,
        // rotate_180 and turn (all permutations of half bits).
        var badCount = [0, 0, 0]
        var hasMax = [false, false, false]
        var maxValue = [Float](repeating: 0, count: 3)
        var half = [UInt16](repeating: 0, count: pixelCount * 3)
        merged.withUnsafeBufferPointer { source in
            half.withUnsafeMutableBufferPointer { dst in
                for i in 0..<(pixelCount * 3) {
                    let value = source[i]
                    let bits = halfFromFloat(value)
                    dst[i] = bits
                    let channel = i % 3
                    if (bits & 0x7c00) == 0x7c00 { badCount[channel] += 1 }
                    if !value.isNaN && (!hasMax[channel] || value > maxValue[channel]) {
                        hasMax[channel] = true
                        maxValue[channel] = value
                    }
                }
            }
        }
        if badCount.contains(where: { $0 > 0 }) {
            let channels = ["R", "G", "B"]
            var detailParts: [String] = []
            for c in 0..<3 where badCount[c] > 0 {
                let shown = hasMax[c] ? Double(maxValue[c]) : Double.nan
                detailParts.append("\(channels[c]) \(badCount[c]) px (max \(ConvertPy.formatG(shown, precision: 4)))")
            }
            let detail = detailParts.joined(separator: ", ")
            var gainText = ""
            if let anchor = anchor, !anchor.isNull,
               let gain = anchor["gain"], case .object(let object) = gain {
                let r = ExifEntry.number(object["R"] ?? .null) ?? 0
                let g = ExifEntry.number(object["G"] ?? .null) ?? 0
                let b = ExifEntry.number(object["B"] ?? .null) ?? 0
                gainText = " at anchor gain R \(ConvertPy.formatG(r, precision: 4))"
                    + " G \(ConvertPy.formatG(g, precision: 4))"
                    + " B \(ConvertPy.formatG(b, precision: 4))"
            }
            throw ConvertPy.systemExit(
                "[\(label)] pixels half float cannot hold\(gainText): \(detail). Not written.")
        }
        let transformed = transformHalf(half, height: h, width: w,
                                        orientation: setup.orientation,
                                        rotate180: setup.rotateFlag)
        half = []
        let meta = shortMetadataShort(mode: mode, paths: paths, exifs: context.exifs,
                                      flatFieldApplied: context.flatModels != nil,
                                      rotate180: setup.rotateFlag, anchor: anchor,
                                      role: task.role, orientation: setup.orientation,
                                      turn: turn)
        let metadata = ConvertPy.jsonDumps(.object(meta))
        let outPath = ConvertPath.join(destDir, "\(label).exr")
        try ExrFile.writeHalf(path: outPath, half: transformed.bits,
                              height: transformed.height, width: transformed.width,
                              captureMetadata: metadata, threads: context.exrThreads)
        var suffix = ""
        if turn {
            suffix = ", turned: \(setup.orientation.label)"
        } else if setup.rotateFlag {
            suffix = ", rotated 180"
        }
        let anchored = (anchor != nil && !(anchor?.isNull ?? true)) ? ", anchored" : ""
        return "[\(label)] \(names[0])+\(names[1])+\(names[2])"
            + " -> \(context.outputDirName)/\(label).exr"
            + "  (\(transformed.width)x\(transformed.height), half-float linear EXR"
            + "\(anchored)\(suffix))"
    }

    private static func readEngineRGB01(path: String, mode: String) throws -> FlatModels.LoadedImage {
        let name = ConvertPath.name(path)
        let suffix = ConvertPath.suffix(path).lowercased()
        if FlatModels.tiffExtensions.contains(suffix) {
            if mode != "pixelshift" {
                throw ConvertPy.systemExit(
                    "Failed to read \(name): \(name): TIFF input belongs to pixelshift mode."
                    + errorCommonCauses)
            }
            let decoded = try FlatModels.readTIFFRGB01(path)
            return decoded
        }
        if FlatModels.rawExtensions.contains(suffix) {
            return try FlatModels.readRGB01(path: path, mode: mode)
        }
        let accepted = ".dng/.arw/.arq/.cr2/.cr3/.nef/.nrw/.raf/.tif/.tiff"
        throw ConvertPy.systemExit(
            "Failed to read \(name): \(name): unsupported extension \(suffix). Accepted: \(accepted)."
            + errorCommonCauses)
    }

    // MARK: - long set

    static func longFrame(_ task: MergeTask, destDir: String, anchor: JSONValue?,
                          _ context: MergeContext) throws -> String {
        let setup = context.setup
        if task.role == nil && anchor != nil && !(anchor?.isNull ?? true) {
            context.onFrameStarted(task.index + 1)
        }
        context.counts.record("engine", "long exposure set")
        let paths = task.files
        let label = task.label
        guard paths.count == 6 else { throw ConvertPy.runtimeError("invalid sextet") }
        var anchorValues: [Float]? = nil
        if let anchor = anchor, !anchor.isNull {
            guard let gain = anchor["gain"], case .object(let object) = gain,
                  let r = ExifEntry.number(object["R"] ?? .null),
                  let g = ExifEntry.number(object["G"] ?? .null),
                  let b = ExifEntry.number(object["B"] ?? .null) else {
                throw ConvertPy.runtimeError("anchor gain missing")
            }
            anchorValues = [Float(r), Float(g), Float(b)]
        }
        var orientationValue = setup.orientation.cStruct
        let modelsJSON: String? = context.flatModels?.modelsJSON
        var outHalf: UnsafeMutablePointer<UInt16>?
        var outHeight: Int32 = 0
        var outWidth: Int32 = 0
        var infoText: UnsafeMutablePointer<CChar>?
        try checkCancelled(context.ctx)
        var pathPointers: [UnsafePointer<CChar>?] = paths.map { path in
            UnsafePointer(strdup(path))
        }
        defer { for pointer in pathPointers { if let pointer = pointer { free(UnsafeMutablePointer(mutating: pointer)) } } }
        let code: Int32 = pathPointers.withUnsafeMutableBufferPointer { pathPtr in
            ScanCore.withOptionalCString(modelsJSON) { modelsPtr in
                anchorValues?.withUnsafeBufferPointer { anchorPtr in
                    sc_convert_long_frame(pathPtr.baseAddress, setup.modeArg, modelsPtr,
                                          anchorPtr.baseAddress, &orientationValue,
                                          setup.rotateFlag ? 1 : 0, label,
                                          context.ctx.cStopCallback, context.ctx.cContext,
                                          &outHalf, &outHeight, &outWidth, &infoText)
                } ?? sc_convert_long_frame(pathPtr.baseAddress, setup.modeArg, modelsPtr,
                                           nil, &orientationValue,
                                           setup.rotateFlag ? 1 : 0, label,
                                           context.ctx.cStopCallback, context.ctx.cContext,
                                           &outHalf, &outHeight, &outWidth, &infoText)
            }
        }
        defer {
            if let outHalf = outHalf { sc_free(UnsafeMutableRawPointer(outHalf)) }
            if let infoText = infoText { sc_free(UnsafeMutableRawPointer(infoText)) }
        }
        if code != Int32(SC_OK) {
            let message = ScanCore.lastError()
            if code == Int32(SC_ERR_CALIB_CANCELLED) { throw JobCancelled() }
            if ctxStopped(context) { throw JobCancelled() }
            if code == Int32(SC_ERR_INVALID) || code == Int32(SC_ERR_RANGE) ||
                code == Int32(SC_ERR_UNSUPPORTED) {
                throw ConvertPy.systemExit(message)
            }
            throw ConvertPy.runtimeError(message.isEmpty ? "long frame merge failed" : message)
        }
        guard let halfPointer = outHalf, outHeight > 0, outWidth > 0,
              let infoPointer = infoText else {
            throw ConvertPy.runtimeError("long frame merge returned no pixels")
        }
        let infoString = String(cString: infoPointer)
        guard let infoValue = try? JSONCodec.parse(infoString),
              case .array(var infos) = infoValue, infos.count == 3 else {
            throw ConvertPy.runtimeError("long frame merge returned bad info")
        }
        for i in 0..<3 {
            guard case .object(var info) = infos[i] else { continue }
            // Phase correlation returns +0.0 shift and negates
            // it to -0.0; ScanCore's own sum carries the opposite zero sign.
            if case .array(var shift)? = info["shift_px"] {
                for j in 0..<shift.count {
                    if let value = optionalNumber(shift[j]), value == 0 {
                        shift[j] = .double(-0.0)
                    }
                }
                info["shift_px"] = .array(shift)
            }
            info["long_source_file"] = .string(ConvertPath.name(paths[3 + i]))
            info["long_exposure_s"] = exifField(context.exifs[paths[3 + i]], "exposure_s")
            infos[i] = .object(info)
        }
        let turn = needsTurn(setup.orientation, rotate180: setup.rotateFlag)
        var meta = JSONObject()
        meta["generator"] = .string("raw_to_exr.py")
        meta["kind"] = .string("trichrome_merge")
        meta["mode"] = .string(setup.modeArg)
        var sourceFiles = JSONObject()
        for (index, ch) in ["R", "G", "B"].enumerated() {
            sourceFiles[ch] = .string(ConvertPath.name(paths[index]))
        }
        meta["source_files"] = .object(sourceFiles)
        let normalPaths = Array(paths[0..<3])
        meta["exposure_s"] = .object(channelExif(normalPaths, context.exifs, "exposure_s"))
        meta["iso"] = .object(channelExif(normalPaths, context.exifs, "iso"))
        meta["f_number"] = .object(channelExif(normalPaths, context.exifs, "f_number"))
        meta["flat_field_applied"] = .bool(context.flatModels != nil)
        if turn {
            meta["horizontal_flip"] = .bool(setup.orientation.mirror)
            meta["rotate_180"] = .bool(setup.orientation.turns == 2)
        } else {
            meta["horizontal_flip"] = .bool(true)
            meta["rotate_180"] = .bool(setup.rotateFlag)
        }
        meta["values"] = .string((anchor != nil && !(anchor?.isNull ?? true))
                                 ? ConversionConstants.valuesAnchored
                                 : ConversionConstants.valuesLinear)
        if let anchor = anchor, !anchor.isNull {
            meta["roll_anchor"] = anchor
        }
        var dense = JSONObject()
        for (index, ch) in ["R", "G", "B"].enumerated() {
            dense[ch] = infos[index]
        }
        meta["dense_end_merge"] = .object(dense)
        if turn {
            meta["rotate_cw_deg"] = .int(setup.orientation.turns * 90)
        }
        let metadata = ConvertPy.jsonDumps(.object(meta))
        let outPath = ConvertPath.join(destDir, "\(label).exr")
        try ExrFile.writeHalf(path: outPath, half: halfPointer,
                              height: Int(outHeight), width: Int(outWidth),
                              captureMetadata: metadata, threads: context.exrThreads)
        var notes: [String] = []
        for (index, ch) in ["R", "G", "B"].enumerated() {
            guard case .object(let info) = infos[index] else { continue }
            var note: String
            if let fallback = info["fallback"], fallback.isTruthy {
                note = "\(ch) FALLBACK: \(ConvertPy.str(fallback))"
            } else {
                let k = numberOf(info["k"])
                let shiftY = numberOf(info["shift_px"]?[0])
                let shiftX = numberOf(info["shift_px"]?[1])
                let maxDisp = numberOf(info["max_disp_px"])
                let fraction = numberOf(info["long_fraction"]) * 100.0
                note = "\(ch) k=\(ConvertPy.fixed(k, 2)) "
                    + "shift=(\(ConvertPy.signedFixed(shiftY, 2)),\(ConvertPy.signedFixed(shiftX, 2))) "
                    + "max \(ConvertPy.fixed(maxDisp, 2)) px "
                    + "long=\(ConvertPy.fixed(fraction, 1))%"
            }
            if let tile = optionalNumber(info["tile_rms_px"]), tile > 0.25 {
                note += " WARNING: tiles off the affine fit by \(ConvertPy.fixed(tile, 2)) px rms"
            }
            if let resid = optionalNumber(info["fit_max_resid_pct"]), resid > 5 {
                note += " WARNING: fit residual \(ConvertPy.fixed(resid, 1)) %"
            }
            notes.append(note)
        }
        let lnames = (3..<6).map { ConvertPath.name(paths[$0]) }
        let helmet = "\(ConvertPath.name(paths[0]))+\(ConvertPath.name(paths[1]))+\(ConvertPath.name(paths[2]))"
        let longNames = "\(lnames[0])+\(lnames[1])+\(lnames[2])"
        let anchored = (anchor != nil && !(anchor?.isNull ?? true)) ? ", anchored" : ""
        let rotated = (!turn && setup.rotateFlag) ? ", rotated 180" : ""
        var line = "[\(label)] \(helmet) (long \(longNames))"
            + " -> \(context.outputDirName)/\(label).exr"
            + "  (\(Int(outWidth))x\(Int(outHeight)), half-float linear EXR"
            + "\(anchored)\(rotated))  | " + notes.joined(separator: "; ")
        if turn {
            line += ", turned: \(setup.orientation.label)"
        }
        return line
    }

    static func numberOf(_ value: JSONValue?) -> Double {
        guard let value = value else { return 0 }
        switch value {
        case .int(let number): return Double(number)
        case .double(let number): return number
        case .bool(let flag): return flag ? 1 : 0
        default: return 0
        }
    }

    static func optionalNumber(_ value: JSONValue?) -> Double? {
        guard let value = value else { return nil }
        switch value {
        case .null: return nil
        case .int(let number): return Double(number)
        case .double(let number): return number
        default: return nil
        }
    }

    private static func ctxStopped(_ context: MergeContext) -> Bool {
        context.ctx.isStopped
    }
}

enum ConversionConstants {
    static let plainName = "plain"
    static let valuesLinear = "linear, black-subtracted, normalized to white level"
    static let valuesAnchored = "linear, black-subtracted, normalized to white level, "
        + "then multiplied by 10^dmin_exr_scale per channel (film base = 1.0)"
    static let bakedBlockNote = "dmin_exr_scale is applied to every EXR in this folder "
        + "(film base = 1.0)."
    static let anchorRule = "x 10^dmin_exr_scale per channel, applied before the "
        + "half-float write"
}
