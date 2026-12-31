import CScanCore
import Foundation

/// A malloc'd float buffer released with sc_free.
final class OwnedFloatBuffer {
    private(set) var pointer: UnsafeMutablePointer<Float>?
    let count: Int

    init(pointer: UnsafeMutablePointer<Float>?, count: Int) {
        self.pointer = pointer
        self.count = count
    }

    deinit {
        if let pointer = pointer { sc_free(UnsafeMutableRawPointer(pointer)) }
    }

    /// Releases ownership; the caller must sc_free the returned pointer.
    func take() -> UnsafeMutablePointer<Float>? {
        let result = pointer
        pointer = nil
        return result
    }
}

struct FlatModel {
    var coeffs: [Double]
    var degree: Int
}

/// raw_to_exr_personal.py:402 build_flat_models and report_gain over
/// ScanCore's fit and gain evaluation.
final class FlatModels {
    let models: [FlatModel]
    let modelsJSON: String
    private let lock = NSLock()
    private var gainCache: [String: OwnedFloatBuffer] = [:]

    init(models: [FlatModel], modelsJSON: String) {
        self.models = models
        self.modelsJSON = modelsJSON
    }

    /// eval_flat_gain of the three models at height x width, cached.
    func gains(height: Int, width: Int) throws -> OwnedFloatBuffer {
        let key = "\(height)x\(width)"
        lock.lock()
        if let cached = gainCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        var pointer: UnsafeMutablePointer<Float>?
        let code = modelsJSON.withCString { text in
            sc_convert_flat_gains(text, Int32(height), Int32(width), &pointer)
        }
        if code != Int32(SC_OK) {
            let message = ScanCore.lastError()
            if let pointer = pointer { sc_free(UnsafeMutableRawPointer(pointer)) }
            throw ConvertPy.runtimeError(message.isEmpty ? "flat gain evaluation failed" : message)
        }
        guard let buffer = pointer else {
            throw ConvertPy.runtimeError("flat gain evaluation failed")
        }
        let owned = OwnedFloatBuffer(pointer: buffer, count: height * width * 3)
        lock.lock()
        if let cached = gainCache[key] {
            lock.unlock()
            return cached
        }
        gainCache[key] = owned
        lock.unlock()
        return owned
    }

    static func isTIFF(_ path: String) -> Bool {
        let suffix = ConvertPath.suffix(path).lowercased()
        return suffix == ".tif" || suffix == ".tiff"
    }

    static let rawExtensions: Set<String> = [
        ".dng", ".arw", ".arq", ".cr2", ".cr3", ".nef", ".nrw", ".raf",
    ]
    static let tiffExtensions: Set<String> = [".tif", ".tiff"]

    struct LoadedImage {
        var height: Int
        var width: Int
        var rgb: [Float]
    }

    /// engine read() wrapper text for one failure.
    static func failedToRead(_ path: String, detail: String) -> ServiceError {
        ConvertPy.systemExit(
            "Failed to read \(ConvertPath.name(path)): \(detail)\n"
            + "(Common causes: a macOS '._' sidecar from an SD card, an "
            + "iCloud-offloaded placeholder, or a truncated copy.)")
    }

    /// Engine make_reader(mode) on rails files: RGB float32 height x width x 3.
    static func readRGB01(path: String, mode: String) throws -> LoadedImage {
        let name = ConvertPath.name(path)
        let suffix = ConvertPath.suffix(path).lowercased()
        if tiffExtensions.contains(suffix) {
            if mode != "pixelshift" {
                throw failedToRead(
                    path,
                    detail: "\(name): TIFF input belongs to pixelshift mode.")
            }
            return try readTIFFRGB01(path)
        }
        if rawExtensions.contains(suffix) {
            var out: UnsafeMutablePointer<Float>?
            var height: Int32 = 0
            var width: Int32 = 0
            let code = path.withCString { cpath in
                mode.withCString { cmode in
                    sc_raw_read_rgb01(cpath, cmode, Int32(ConvertPlan.cpuCount()),
                                      &out, &height, &width)
                }
            }
            defer {
                if let pointer = out { sc_free(UnsafeMutableRawPointer(pointer)) }
            }
            if code != Int32(SC_OK) {
                var detail = ScanCore.lastError()
                if code == Int32(SC_ERR_IO) {
                    if detail == "this file cannot be read as a camera raw." {
                        detail = "b'Input/output error'"
                    } else if detail != "this raw file's compression is not supported." {
                        detail = "b'" + detail + "'"
                    }
                }
                throw failedToRead(path, detail: detail)
            }
            guard let pointer = out, height > 0, width > 0 else {
                return LoadedImage(height: Int(height), width: Int(width), rgb: [])
            }
            let count = Int(height) * Int(width) * 3
            let rgb = Array(UnsafeBufferPointer(start: pointer, count: count))
            return LoadedImage(height: Int(height), width: Int(width), rgb: rgb)
        }
        let accepted = ".dng/.arw/.arq/.cr2/.cr3/.nef/.nrw/.raf/.tif/.tiff"
        throw failedToRead(
            path,
            detail: "\(name): unsupported extension \(suffix). Accepted: \(accepted).")
    }

    /// read_tiff_rgb01 over the uncompressed 16-bit RGB layout.
    static func readTIFFRGB01(_ path: String) throws -> LoadedImage {
        let name = ConvertPath.name(path)
        let bytes: Data
        do {
            bytes = try ConvertFS.readData(path)
        } catch {
            let info = error.serviceErrorInfo()
            throw failedToRead(path, detail: info.message)
        }
        guard let decoded = TIFF16RGB.decode(bytes) else {
            throw failedToRead(
                path,
                detail: "\(name): expected RGB TIFF, got shape (unknown)")
        }
        let h = decoded.height
        let w = decoded.width
        var rgb = [Float](repeating: 0, count: h * w * 3)
        let scale = Float(65535.0)
        for i in 0..<(h * w * 3) {
            rgb[i] = Float(decoded.pixels[i]) / scale
        }
        return LoadedImage(height: h, width: w, rgb: rgb)
    }

    /// convert_worker/raw_to_exr_personal.py:402 build_flat_models: fits the
    /// three channel models (flat idx, channel idx) and prints the report.
    /// Returns nil when flats is nil.
    static func build(flats: [String], mode: String,
                      log: (String) -> Void) throws -> FlatModels? {
        if flats.count != 3 {
            throw ConvertPy.systemExit(
                "Need exactly 3 flat frames (R, G, B); got \(flats.count).")
        }
        let channels = ["R", "G", "B"]
        for (index, path) in flats.enumerated() {
            if !ConvertFS.isFile(path) {
                throw ConvertPy.systemExit(
                    "\(channels[index]) flat frame is not a file: \(path)")
            }
        }
        log("  Flat assignment:  R=\(ConvertPath.name(flats[0]))  "
            + "G=\(ConvertPath.name(flats[1]))  B=\(ConvertPath.name(flats[2]))")
        var planes: [[Float]] = []
        var shapes: [(Int, Int)] = []
        for (index, path) in flats.enumerated() {
            let image = try readRGB01(path: path, mode: mode)
            let pixelCount = image.height * image.width
            var plane = [Float](repeating: 0, count: pixelCount)
            for p in 0..<pixelCount {
                plane[p] = image.rgb[p * 3 + index]
            }
            planes.append(plane)
            shapes.append((image.height, image.width))
        }
        var models: [FlatModel] = []
        let sameShape = shapes[0] == shapes[1] && shapes[1] == shapes[2]
        func gridRows(_ height: Int, _ width: Int) -> Int {
            ((height + 3) / 4) * ((width + 3) / 4)
        }
        if sameShape && gridRows(shapes[0].0, shapes[0].1) > 4096 {
            models = try fitModels(planes: planes, height: shapes[0].0,
                                   width: shapes[0].1)
        } else {
            for index in 0..<3 {
                let (height, width) = shapes[index]
                if gridRows(height, width) <= 4096 {
                    models.append(NumpyFlatFit.fit(plane: planes[index],
                                                   height: height, width: width))
                } else {
                    let single = try fitModels(
                        planes: [planes[index], planes[index], planes[index]],
                        height: height, width: width)
                    models.append(single[0])
                }
            }
        }
        for index in 0..<3 {
            let model = models[index]
            let (height, width) = shapes[index]
            try reportGain(name: ConvertPath.name(flats[index]), model: model,
                           height: height, width: width, log: log)
        }
        log("")
        let json = try modelsJSON(models)
        return FlatModels(models: models, modelsJSON: json)
    }

    private static func fitModels(planes: [[Float]], height: Int,
                                  width: Int) throws -> [FlatModel] {
        let count = height * width
        let pointers: [UnsafeMutablePointer<Float>] = planes.map { plane in
            let buffer = UnsafeMutablePointer<Float>.allocate(capacity: count)
            plane.withUnsafeBufferPointer { source in
                buffer.initialize(from: source.baseAddress!, count: count)
            }
            return buffer
        }
        defer { for pointer in pointers { pointer.deallocate() } }
        var constPointers: [UnsafePointer<Float>?] = pointers.map { UnsafePointer($0) }
        var out: UnsafeMutablePointer<CChar>?
        let code = constPointers.withUnsafeMutableBufferPointer { buffer in
            sc_flat_models(buffer.baseAddress, Int32(height), Int32(width), 4, 4, 1,
                           3.0, &out)
        }
        defer { if let out = out { sc_free(UnsafeMutableRawPointer(out)) } }
        if code != Int32(SC_OK) {
            let message = ScanCore.lastError()
            throw ConvertPy.runtimeError(message.isEmpty ? "flat model fit failed" : message)
        }
        guard let text = out.map({ String(cString: $0) }),
              let value = try? JSONCodec.parse(text),
              case .array(let items) = value else {
            throw ConvertPy.runtimeError("flat model fit returned no models")
        }
        var models: [FlatModel] = []
        for item in items {
            guard case .object(let object) = item,
                  case .array(let coeffs)? = object["coeffs"],
                  case .int(let degree)? = object["degree"] else {
                throw ConvertPy.runtimeError("flat model fit returned a bad model")
            }
            var values: [Double] = []
            for coeff in coeffs {
                switch coeff {
                case .double(let number): values.append(number)
                case .int(let number): values.append(Double(number))
                default: throw ConvertPy.runtimeError("flat model coeff is not a number")
                }
            }
            models.append(FlatModel(coeffs: values, degree: degree))
        }
        if models.count != 3 {
            throw ConvertPy.runtimeError("flat model fit returned a wrong count")
        }
        return models
    }

    private static func reportGain(name: String, model: FlatModel, height: Int,
                                   width: Int, log: (String) -> Void) throws {
        var out: UnsafeMutablePointer<Float>?
        let code = model.coeffs.withUnsafeBufferPointer { coeffs in
            sc_flat_gain(coeffs.baseAddress, Int32(model.degree),
                         Int32(height), Int32(width), 1e9, 256, &out)
        }
        defer { if let out = out { sc_free(UnsafeMutableRawPointer(out)) } }
        if code != Int32(SC_OK) {
            let message = ScanCore.lastError()
            throw ConvertPy.runtimeError(message.isEmpty ? "flat gain evaluation failed" : message)
        }
        guard let gain = out else {
            throw ConvertPy.runtimeError("flat gain evaluation failed")
        }
        let count = height * width
        var maximum: Float = gain[0]
        for i in 1..<count where gain[i] > maximum { maximum = gain[i] }
        var capped = 0
        for i in 0..<count where gain[i] > 3.0 { capped += 1 }
        let gmax = Double(maximum)
        var message = "   \(name): max corner gain x\(ConvertPy.fixed(gmax, 3)) "
            + "(\(ConvertPy.signedFixed(log2(gmax), 2)) stops)"
        let percent = Double(capped) / Double(count) * 100.0
        if percent > 0 {
            message += "  [WARNING: \(ConvertPy.fixed(percent, 2))% of pixels "
                + "exceed x\(ConvertPy.formatG(3.0)) cap]"
        }
        log(message)
    }

    static func modelsJSON(_ models: [FlatModel]) throws -> String {
        var array: [JSONValue] = []
        for model in models {
            var object = JSONObject()
            object["coeffs"] = .array(model.coeffs.map { .double($0) })
            object["degree"] = .int(model.degree)
            array.append(.object(object))
        }
        return ConvertPy.jsonDumps(.array(array))
    }
}

/// Minimal reader for the uncompressed classic 16-bit RGB TIFF that
/// tifffile writes and the converter's TIFF inputs use.
enum TIFF16RGB {
    struct Decoded {
        var height: Int
        var width: Int
        var pixels: [UInt16]
    }

    static func decode(_ data: Data) -> Decoded? {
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
        var width = 0
        var height = 0
        var samples = 1
        var bits = 0
        var compression = 1
        var photo = 2
        var stripOffset = 0
        var stripBytes = 0
        var sampleFormat = 1
        var rowsPerStrip = 0
        for i in 0..<count {
            let entry = ifd + 2 + i * 12
            guard let tag = u16(entry), let type = u16(entry + 2),
                  let n = u32(entry + 4) else { return nil }
            let size: Int
            switch type {
            case 1, 2, 6, 7: size = 1
            case 3, 8: size = 2
            case 4, 9, 11: size = 4
            default: size = 0
            }
            func value(_ index: Int = 0) -> Int? {
                let unit = size == 0 ? 1 : size
                let at = n * unit <= 4 ? entry + 8 + index * unit : (u32(entry + 8) ?? -1) + index * unit
                if unit == 2 { return u16(at) }
                if unit == 4 { return u32(at) }
                return at >= 0 && at < bytes.count ? Int(bytes[at]) : nil
            }
            switch tag {
            case 256: width = value() ?? 0
            case 257: height = value() ?? 0
            case 258: bits = value() ?? 0
            case 259: compression = value() ?? 1
            case 262: photo = value() ?? 2
            case 273: stripOffset = value() ?? 0
            case 277: samples = value() ?? 1
            case 278: rowsPerStrip = value() ?? 0
            case 279: stripBytes = value() ?? 0
            case 339: sampleFormat = value() ?? 1
            default: break
            }
        }
        _ = rowsPerStrip
        _ = stripBytes
        guard width > 0, height > 0, samples >= 3, bits == 16,
              compression == 1, photo == 2, sampleFormat == 1 else { return nil }
        let pixelCount = width * height * 3
        guard stripOffset >= 0, stripOffset + pixelCount * 2 <= bytes.count else {
            return nil
        }
        var pixels = [UInt16](repeating: 0, count: pixelCount)
        for i in 0..<pixelCount {
            let at = stripOffset + i * 2
            pixels[i] = little ? UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8
                : UInt16(bytes[at]) << 8 | UInt16(bytes[at + 1])
        }
        return Decoded(height: height, width: width, pixels: pixels)
    }
}
