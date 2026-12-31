import Foundation

/// The calibration job work functions that the run stages submit:
/// build run, build replace run, staged path, rewrite report paths,
/// promote staged, discard staging, check output, next free output,
/// read result and load image.
enum CalibrateWork {
    private static let defaultSubfolder = "colorchecker_calibration"

    // MARK: - Value iteration and conversion

    /// `for item in value`: arrays, strings and object keys; a TypeError for
    /// the scalar types Python does not iterate.
    private static func iterate(_ value: JSONValue) throws -> [JSONValue] {
        switch value {
        case .array(let items):
            return items
        case .string(let text):
            return text.unicodeScalars.map { .string(String($0)) }
        case .object(let object):
            return object.keys.map { .string($0) }
        default:
            throw ServiceError.typeError(
                "'\(PythonValue.typeName(value))' object is not iterable")
        }
    }

    private static func subscriptItem(_ value: JSONValue, _ index: Int) throws -> JSONValue {
        switch value {
        case .array(let items):
            guard index < items.count else {
                throw ServiceError("IndexError", "list index out of range")
            }
            return items[index]
        case .string(let text):
            let scalars = Array(text.unicodeScalars)
            guard index < scalars.count else {
                throw ServiceError("IndexError", "string index out of range")
            }
            return .string(String(scalars[index]))
        case .object(let object):
            let key = String(index)
            guard let item = object[key] else { throw PythonValue.keyError(key) }
            return item
        default:
            throw ServiceError.typeError(
                "'\(PythonValue.typeName(value))' object is not subscriptable")
        }
    }

    /// `[[int(round(float(c[0]))), int(round(float(c[1])))] for c in corners]`.
    private static func convertCorners(_ raw: JSONValue?) throws -> [JSONValue] {
        guard let raw = raw, raw.isTruthy else { return [] }
        var out: [JSONValue] = []
        for corner in try iterate(raw) {
            var pair: [JSONValue] = []
            for index in 0..<2 {
                let item = try subscriptItem(corner, index)
                let number = try PythonValue.float(item)
                if number.isNaN {
                    throw ServiceError.value("cannot convert float NaN to integer")
                }
                if number.isInfinite {
                    throw ServiceError("OverflowError", "cannot convert float infinity to integer")
                }
                pair.append(.int(PythonValue.roundInt(number)))
            }
            out.append(.array(pair))
        }
        return out
    }

    /// `dict(choices, exclude=exclude)`: the choices in their order with the
    /// exclusion list appended.
    private static func choicesWithExclude(
        _ choices: JSONObject, exclude: [JSONValue]
    ) -> JSONObject {
        var out = JSONObject()
        for (key, value) in choices.pairs {
            out[key] = value
        }
        out["exclude"] = .array(exclude)
        return out
    }

    // MARK: - Build a run

    /// Save the run session and build the
    /// calibration argv, against a target folder and optionally a staging folder.
    static func workBuildRun(
        roll: String, data: JSONObject, outDir: String?, runDir: String?,
        home: String = Paths.homeDirectory()
    ) throws -> JSONObject {
        var choices = JSONObject()
        var excludeRaw: JSONValue = .array([])
        var sawExclude = false
        for (key, value) in data.pairs {
            if key == "exclude" {
                excludeRaw = value
                sawExclude = true
                continue
            }
            choices[key] = value
        }
        var exclude: [JSONValue] = []
        if sawExclude {
            for item in try iterate(excludeRaw) {
                exclude.append(.int(try PythonValue.int(item)))
            }
        }
        guard let frameValue = choices["frame"] else { throw PythonValue.keyError("frame") }
        let frame = PyFile.pathString(pythonString(frameValue))
        choices["frame"] = .string(frame)
        choices["corners"] = .array(try convertCorners(choices["corners"]))

        let rollPath = PyFile.pathString(roll)
        let target: String
        if let outDir = outDir {
            target = PyFile.expand(outDir)
        } else {
            target = PyFile.join(rollPath, defaultSubfolder)
        }
        let args: [String]
        if outDir == nil {
            try CalibrationSession.saveRun(
                roll: rollPath, run: choicesWithExclude(choices, exclude: exclude),
                outDir: nil, home: home)
            args = try CalibrationArgs.argv(
                roll: rollPath, choices: choices, exclude: exclude, outDir: nil, home: home)
        } else {
            if runDir == nil {
                try CalibrationSession.saveRun(
                    roll: rollPath, run: choicesWithExclude(choices, exclude: exclude),
                    outDir: target, home: home)
            }
            let argvDir = runDir.map { PyFile.expand($0) } ?? target
            args = try CalibrationArgs.argv(
                roll: rollPath, choices: choices, exclude: exclude, outDir: argvDir,
                home: home)
        }
        var serial = JSONObject()
        for (key, value) in choices.pairs {
            serial[key] = value
        }
        serial["frame"] = .string(frame)
        serial["exclude"] = .array(exclude)
        var result = JSONObject()
        result["roll"] = .string(roll)
        result["argv"] = .array(args.map { .string($0) })
        result["out_dir"] = .string(target)
        result["choices"] = .object(serial)
        result["exclude"] = .array(exclude)
        if runDir != nil {
            let serialised = choicesWithExclude(choices, exclude: exclude)
            result["session"] = .object(try CalibrationSession.sessionFromRun(serialised))
        }
        return result
    }

    /// The hidden folder beside the target.
    static func stagedPath(_ target: String) -> String {
        let expanded = PyFile.expand(target)
        return PyFile.join(PyPath.parent(expanded), ".calibration-new-" + PyFile.name(expanded))
    }

    /// A run whose engine writes to
    /// a hidden folder beside the target, with the session file written there.
    static func workBuildReplaceRun(
        roll: String, data: JSONObject, outDir: String,
        home: String = Paths.homeDirectory()
    ) throws -> JSONObject {
        let target = PyFile.expand(outDir)
        let staged = stagedPath(target)
        if PyFile.isDirectory(staged) {
            try? FileManager.default.removeItem(atPath: staged)
        }
        var request = try workBuildRun(
            roll: roll, data: data, outDir: target, runDir: staged, home: home)
        var session: JSONObject
        if let existing = request["session"]?.objectValue {
            session = existing
        } else {
            var serialised = JSONObject()
            if let choices = request["choices"]?.objectValue {
                for (key, value) in choices.pairs {
                    serialised[key] = value
                }
            }
            let exclude = request["exclude"]?.arrayValue ?? []
            serialised["exclude"] = .array(exclude)
            session = try CalibrationSession.sessionFromRun(serialised)
            request["session"] = .object(session)
        }
        try CalibrationSession.writeFile(outDir: staged, session: session)
        return request
    }

    // MARK: - Promote and discard

    /// Point report paths at the
    /// final folder instead of the hidden staging one.
    private static func rewriteReportPaths(outDir: String, staged: String, target: String) {
        var pairs: [(String, String)] = []
        for (old, new) in [
            (staged, target),
            (PyPath.realPath(staged), PyPath.realPath(target)),
        ] where !old.isEmpty && old != new && !pairs.contains(where: { $0.0 == old && $0.1 == new }) {
            pairs.append((old, new))
        }
        for name in ["report.json", "report.html"] {
            let path = PyFile.join(outDir, name)
            guard PyFile.isFile(path), let text = PyFile.readText(path) else { continue }
            var updated = text
            for (old, new) in pairs {
                updated = updated.replacingOccurrences(of: old, with: new)
            }
            if updated != text {
                _ = try? Data(updated.utf8).write(to: URL(fileURLWithPath: path))
            }
        }
    }

    private static func removePath(_ path: String) {
        if PyFile.isDirectory(path) && !isSymlink(path) {
            try? FileManager.default.removeItem(atPath: path)
        } else if PyFile.exists(path) || isSymlink(path) {
            _ = unlink(path)
        }
    }

    private static func isSymlink(_ path: String) -> Bool {
        var info = stat()
        guard path.withCString({ lstat($0, &info) }) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFLNK
    }

    private static func rename(_ from: String, _ to: String) throws {
        let status = from.withCString { old in
            to.withCString { new in
                renamePath(old, new)
            }
        }
        if status != 0 {
            let code = errno
            throw ServiceError.posix(code, from, to: to)
        }
    }

    private static func renamePath(_ old: UnsafePointer<CChar>, _ new: UnsafePointer<CChar>) -> Int32 {
        Darwin.rename(old, new)
    }

    private static func makeDirectory(_ path: String) throws {
        do {
            try FileManager.default.createDirectory(
                atPath: path, withIntermediateDirectories: true)
        } catch {
            throw ServiceError.os("\(error)")
        }
    }

    /// Move the hidden replacement
    /// results into the target, replacing the old report and previews only
    /// once the new ones are complete.
    static func workPromoteStaged(
        staged: String, target: String, session: JSONObject?
    ) throws -> String {
        let stagedPath = PyFile.pathString(staged)
        let targetPath = PyFile.pathString(target)
        guard PyFile.isDirectory(stagedPath) else {
            throw ServiceError.runtime("the new calibration results were not written")
        }
        var supplied = Set(PyFile.sortedEntries(stagedPath))
        let existed = PyFile.exists(targetPath)
        var backup: String?
        var installed: [String] = []
        var movedOut: [String] = []
        do {
            if let session = session, !supplied.contains("session.json") {
                try CalibrationSession.writeFile(outDir: stagedPath, session: session)
                supplied.insert("session.json")
            }
            try makeDirectory(targetPath)
            let parent = PyPath.parent(targetPath)
            let targetName = PyFile.name(targetPath)
            var candidate = PyFile.join(parent, ".calibration-old-" + targetName)
            var index = 2
            while PyFile.exists(candidate) {
                candidate = PyFile.join(
                    parent, ".calibration-old-\(targetName)-\(index)")
                index += 1
            }
            backup = candidate
            let children = PyFile.sortedEntries(stagedPath)
            for name in children {
                let child = PyFile.join(stagedPath, name)
                let dest = PyFile.join(targetPath, name)
                if PyFile.exists(dest) {
                    try makeDirectory(candidate)
                    try rename(dest, PyFile.join(candidate, name))
                    movedOut.append(name)
                }
                try rename(child, dest)
                installed.append(name)
            }
            for name in (["report.json", "report.html", "chart_check.png", "frames"]
                         + CalibrationColourMatrix.scanners.compactMap {
                             CalibrationColourMatrix.files[$0]
                         }
                         + CalibrationColourMatrix.scanners.compactMap {
                             CalibrationColourMatrix.oldFiles[$0]
                         })
            where !supplied.contains(name) {
                let dest = PyFile.join(targetPath, name)
                if PyFile.exists(dest) {
                    try makeDirectory(candidate)
                    try rename(dest, PyFile.join(candidate, name))
                    movedOut.append(name)
                }
            }
            rewriteReportPaths(outDir: targetPath, staged: stagedPath, target: targetPath)
        } catch {
            for name in installed.reversed() {
                removePath(PyFile.join(targetPath, name))
            }
            var restored = true
            if let backup = backup, PyFile.isDirectory(backup) {
                for name in movedOut.reversed() {
                    let item = PyFile.join(backup, name)
                    if !PyFile.exists(item) { continue }
                    let dest = PyFile.join(targetPath, name)
                    removePath(dest)
                    do {
                        try rename(item, dest)
                    } catch {
                        restored = false
                    }
                }
            }
            if !existed {
                _ = rmdir(targetPath)
            }
            if restored, let backup = backup, PyFile.isDirectory(backup) {
                try? FileManager.default.removeItem(atPath: backup)
            }
            try? FileManager.default.removeItem(atPath: stagedPath)
            throw error
        }
        if let backup = backup, PyFile.isDirectory(backup) {
            try? FileManager.default.removeItem(atPath: backup)
        }
        try? FileManager.default.removeItem(atPath: stagedPath)
        return targetPath
    }

    static func workDiscardStaging(_ staged: String) -> Bool {
        try? FileManager.default.removeItem(atPath: staged)
        return true
    }

    // MARK: - Output and results

    static func workNextFreeOutput(folder: String?, subfolder: String?) -> String {
        let base = PyFile.expand(folder ?? "None")
        let candidate: String
        if let subfolder = subfolder {
            candidate = PyFile.join(base, subfolder)
        } else {
            candidate = PyFile.join(base, defaultSubfolder)
        }
        return Destination.nextFreeFolder(candidate)
    }

    /// The report light token: the report's
    /// own light label, its light key or the run inputs' light.
    static func lightToken(outDir: String) -> String? {
        let path = PyFile.join(PyFile.pathString(outDir), "report.json")
        guard let text = PyFile.readText(path),
              let parsed = try? JSONCodec.parse(text),
              case .object(let report) = parsed else { return nil }
        var token: JSONValue?
        if let light = report["light"], case .object(let lightObject) = light {
            let label = lightObject["label"]
            let alternate = lightObject["light"]
            token = (label?.isTruthy ?? false) ? label : alternate
        }
        if !(token?.isTruthy ?? false),
           let inputs = report["inputs"], case .object(let inputsObject) = inputs {
            token = inputsObject["light"]
        }
        guard let token = token, token.isTruthy else { return nil }
        return pythonString(token)
    }

    static func workReadResult(
        outDir: String, catalogue: CalibrationCatalogue
    ) throws -> CalibrationResult {
        var result = try CalibrationResultReader.read(outDir: outDir, catalogue: catalogue)
        result.lightToken = lightToken(outDir: outDir)
        return result
    }

    static func workLoadImage(path: String) throws -> RGBImage {
        try Imaging.loadImageRGB(path: path)
    }
}
