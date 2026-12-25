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

    /// calibration.session_method: minilab with a valid minilab object.
    static func sessionMethod(_ session: JSONObject) -> String {
        if session["minilab"]?.objectValue != nil { return "minilab" }
        if let method = session["method"]?.stringValue,
           method == "greys" || method == "minilab" {
            return method
        }
        return "chart"
    }

    /// calibration.session_strength: the saved matrix strength, 1.0 when
    /// absent or invalid.
    static func sessionStrength(_ session: JSONObject) -> Double {
        guard let mini = session["minilab"]?.objectValue else { return 1.0 }
        return CalibrationMinilab.validStrength(mini["strength"])
    }

    /// calibration.session_scanner: the saved Print table of a session:
    /// sp3000 when named, else own.
    static func sessionScanner(_ session: JSONObject) -> String {
        if let mini = session["minilab"]?.objectValue,
           mini["scanner"] == .string("sp3000") {
            return "sp3000"
        }
        return "own"
    }

    /// calibration.write_session_strength: session.json with `minilab` last.
    static func writeSessionStrength(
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
        if !session.contains("method") { session["method"] = .string("greys") }
        session.remove("minilab")
        var mini = JSONObject()
        mini["strength"] = .double(strength)
        if scanner == "sp3000" {
            mini["scanner"] = .string("sp3000")
        }
        session["minilab"] = .object(mini)
        try CalibrationMinilab.writeAtomic(
            path: path,
            text: JSONCodec.encode(
                .object(session), pretty: true, indent: 1, ensureASCII: true))
    }

    /// calibration.write_session_gamma: session.json with `grade_gamma`
    /// directly before `minilab`, removed when nil.
    static func writeSessionGamma(outDir: String, gamma: Double?) throws {
        let path = PyPath.join(PyPath.posixPathString(outDir), "session.json")
        var existing: JSONObject? = nil
        if let text = PyFile.readText(path),
           let parsed = try? JSONCodec.parse(text),
           case .object(let object) = parsed {
            existing = object
        }
        if existing == nil && gamma == nil { return }
        var session = existing ?? JSONObject([("method", .string("greys"))])
        let hadMinilab = session.contains("minilab")
        let mini = session["minilab"]
        session.remove("minilab")
        session.remove("grade_gamma")
        if let gamma = gamma { session["grade_gamma"] = .double(gamma) }
        if hadMinilab { session["minilab"] = mini ?? .null }
        try CalibrationMinilab.writeAtomic(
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
        if run["method"] == .string("greys") || run["method"] == .string("minilab") {
            session["method"] = .string("greys")
        }
        return session
    }

    /// The saved session plus its sorted
    /// exclusion key (1...24, duplicates collapsed) when the run has one.
    public static func sessionFromRun(_ run: JSONObject) throws -> JSONObject {
        var session = try sessionBase(fromRun: run)
        if run.contains("exclude") {
            session["exclude"] = .array(try excludedValues(run["exclude"]))
        }
        if run["method"] == .string("minilab") {
            var mini = JSONObject()
            mini["strength"] = .double(1.0)
            session["minilab"] = .object(mini)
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
