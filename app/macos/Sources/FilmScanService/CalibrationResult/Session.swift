import Foundation

/// Session helpers (colorchecker_calibration_gui.py load_session /
/// save_session). Session files are byte-for-byte Python json.dumps(indent=1).
public enum CalibrationSession {
    public static func defaultOutDir(
        roll: String, home: String = Paths.homeDirectory()
    ) -> String {
        let base = PyPath.expandUser(
            PyPath.posixPathString(roll), home: home)
        return PyPath.join(base, "colorchecker_calibration")
    }

    public static func isDefaultOut(
        roll: String, outDir: String?, home: String = Paths.homeDirectory()
    ) -> Bool {
        guard let outDir else { return true }
        let requested = CalibrationRollPath.resolve(
            PyPath.expandUser(PyPath.posixPathString(outDir), home: home), home: home)
        let fallback = CalibrationRollPath.resolve(
            defaultOutDir(roll: roll, home: home), home: home)
        return requested == fallback
    }

    /// colorchecker_calibration_gui.load_session.
    public static func guiLoadSession(roll: String) -> JSONObject {
        let directory = PyPath.join(
            PyPath.posixPathString(roll), "colorchecker_calibration")
        guard let value = CalibrationRollPath.readJSON(
            PyPath.join(directory, "session.json")),
              case .object(let object) = value else {
            return JSONObject()
        }
        return object
    }

    public static func load(
        roll: String, outDir: String? = nil, home: String = Paths.homeDirectory()
    ) -> JSONObject {
        if isDefaultOut(roll: roll, outDir: outDir, home: home) {
            return guiLoadSession(roll: roll)
        }
        guard let outDir else { return guiLoadSession(roll: roll) }
        let path = PyPath.join(PyPath.posixPathString(outDir), "session.json")
        if let value = CalibrationRollPath.readJSON(path),
           case .object(let object) = value {
            return object
        }
        return guiLoadSession(roll: roll)
    }

    public static func writeFile(outDir: String, session: JSONObject) throws {
        let directory = PyPath.posixPathString(outDir)
        do {
            try FileManager.default.createDirectory(
                atPath: directory, withIntermediateDirectories: true)
        } catch {
            throw ServiceError.os("\(error)")
        }
        let text = JSONCodec.encode(
            .object(session), pretty: true, indent: 1, ensureASCII: true)
        let target = PyPath.join(directory, "session.json")
        do {
            try Data(text.utf8).write(to: URL(fileURLWithPath: target))
        } catch {
            throw ServiceError.os("\(error)")
        }
    }

    /// colorchecker_calibration_gui.save_session.
    private static func guiSaveSession(roll: String, session: JSONObject) throws {
        let directory = PyPath.join(
            PyPath.posixPathString(roll), "colorchecker_calibration")
        try writeFile(outDir: directory, session: session)
    }

    /// calibration._read_session_file: session.json as an object, else {}.
    static func readSessionFile(outDir: String) -> JSONObject {
        let path = PyPath.join(PyPath.posixPathString(outDir), "session.json")
        guard let text = PyFile.readText(path),
              let parsed = try? JSONCodec.parse(text),
              case .object(let object) = parsed else { return JSONObject() }
        return object
    }

    /// calibration._session_matrix: the `matrix` object, else an old
    /// `minilab` object.
    static func sessionMatrix(_ session: JSONObject) -> JSONObject? {
        if let matrix = session["matrix"]?.objectValue { return matrix }
        if let old = session["minilab"]?.objectValue { return old }
        return nil
    }

    /// calibration.session_matrix_strength: the saved matrix strength, 1.0
    /// when absent or invalid.
    static func sessionMatrixStrength(_ session: JSONObject) -> Double {
        guard let matrix = sessionMatrix(session) else { return 1.0 }
        return CalibrationColourMatrix.validStrength(matrix["strength"])
    }

    /// calibration.session_matrix_scanner: the saved Print table of a
    /// session: the named table, else own.
    static func sessionMatrixScanner(_ session: JSONObject) -> String {
        if let matrix = sessionMatrix(session),
           case .string(let saved)? = matrix["scanner"],
           CalibrationColourMatrix.scanners.contains(saved) {
            return saved
        }
        return "own"
    }

    /// calibration.write_session_matrix: session.json with `matrix` last.
    static func writeSessionMatrix(
        outDir: String, strength: Double, scanner: String = "own"
    ) throws {
        let path = PyPath.join(PyPath.posixPathString(outDir), "session.json")
        var session: JSONObject
        if let text = PyFile.readText(path),
           let parsed = try? JSONCodec.parse(text),
           case .object(let object) = parsed {
            session = object
        } else {
            session = JSONObject()
        }
        session.remove("method")
        session.remove("minilab")
        session.remove("matrix")
        var saved = JSONObject()
        saved["strength"] = .double(strength)
        if scanner != "own" && CalibrationColourMatrix.scanners.contains(scanner) {
            saved["scanner"] = .string(scanner)
        }
        session["matrix"] = .object(saved)
        try CalibrationColourMatrix.writeAtomic(
            path: path,
            text: JSONCodec.encode(
                .object(session), pretty: true, indent: 1, ensureASCII: true))
    }

    /// calibration.write_session_gamma: session.json with `grade_gamma`
    /// directly before `matrix`, removed when nil.
    static func writeSessionGamma(outDir: String, gamma: Double?) throws {
        let path = PyPath.join(PyPath.posixPathString(outDir), "session.json")
        var existing: JSONObject? = nil
        if let text = PyFile.readText(path),
           let parsed = try? JSONCodec.parse(text),
           case .object(let object) = parsed {
            existing = object
        }
        if existing == nil && gamma == nil { return }
        var session = existing ?? JSONObject()
        session.remove("method")
        if let old = session["minilab"], old != .null,
           !session.contains("matrix") {
            session["matrix"] = old
        }
        session.remove("minilab")
        let hadMatrix = session.contains("matrix")
        let matrix = session["matrix"]
        session.remove("matrix")
        session.remove("grade_gamma")
        if let gamma = gamma { session["grade_gamma"] = .double(gamma) }
        if hadMatrix { session["matrix"] = matrix ?? .null }
        try CalibrationColourMatrix.writeAtomic(
            path: path,
            text: JSONCodec.encode(
                .object(session), pretty: true, indent: 1, ensureASCII: true))
    }

    /// The session base: the seven fields in save order.
    static func sessionBase(fromRun run: JSONObject) throws -> JSONObject {
        guard let frameValue = run["frame"] else { throw PythonValue.keyError("frame") }
        guard case .string(let frameText) = frameValue else {
            throw ServiceError.typeError(
                "expected str, bytes or os.PathLike object, not \(PythonValue.typeName(frameValue))")
        }
        guard let corners = run["corners"] else { throw PythonValue.keyError("corners") }
        guard let stock = run["stock"] else { throw PythonValue.keyError("stock") }
        guard let sensor = run["sensor"] else { throw PythonValue.keyError("sensor") }
        guard let light = run["light"] else { throw PythonValue.keyError("light") }
        guard let window = run["window"] else { throw PythonValue.keyError("window") }
        let lightAuto = (run["light_auto"] ?? .null).isTruthy
        var session = JSONObject()
        session["frame"] = .string(CalibrationRollPath.name(frameText))
        session["corners"] = corners
        session["stock"] = stock
        session["sensor"] = sensor
        session["light"] = light
        session["light_auto"] = .bool(lightAuto)
        session["window"] = window
        return session
    }

    /// The saved session plus its sorted
    /// exclusion key (1...24, duplicates collapsed) when the run has one.
    public static func sessionFromRun(_ run: JSONObject) throws -> JSONObject {
        var session = try sessionBase(fromRun: run)
        if run.contains("exclude") {
            session["exclude"] = .array(try excludedValues(run["exclude"]))
        }
        if let stock = run["stock"]?.stringValue,
           CalibrationEnv.c41Stocks.contains(stock) {
            var matrix = JSONObject()
            matrix["strength"] = .double(1.0)
            session["matrix"] = .object(matrix)
        }
        return session
    }

    public static func saveRun(
        roll: String, run: JSONObject, outDir: String? = nil,
        home: String = Paths.homeDirectory()
    ) throws {
        let session = try sessionFromRun(run)
        if isDefaultOut(roll: roll, outDir: outDir, home: home) {
            try guiSaveSession(roll: roll, session: session)
        } else {
            try writeFile(outDir: outDir ?? "", session: session)
        }
    }

    /// `for item in (r.get("exclude") or [])`: Python truthiness, iteration
    /// over arrays, strings and object keys, int(item) with its exceptions
    /// caught, and the 1...24 filter, sorted and deduplicated.
    private static func excludedValues(_ raw: JSONValue?) throws -> [JSONValue] {
        guard let raw, raw.isTruthy else { return [] }
        var items: [JSONValue] = []
        switch raw {
        case .array(let values):
            items = values
        case .string(let text):
            items = text.unicodeScalars.map { .string(String($0)) }
        case .object(let object):
            items = object.keys.map { .string($0) }
        default:
            let name: String
            switch raw {
            case .bool: name = "bool"
            case .int: name = "int"
            case .double: name = "float"
            default: name = "object"
            }
            throw ServiceError.typeError("'\(name)' object is not iterable")
        }
        var kept: [Int] = []
        for item in items {
            let value: Int
            do {
                value = try PythonValue.int(item)
            } catch let error as ServiceError
                where error.type == "ValueError" || error.type == "TypeError" {
                continue
            }
            if value >= 1 && value <= 24 { kept.append(value) }
        }
        let unique = Array(Set(kept)).sorted()
        return unique.map { .int($0) }
    }
}
