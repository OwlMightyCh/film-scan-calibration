import Foundation

func conversionChangedMessage(_ name: String) -> String {
    "The output folder changed during the conversion: \(ConvertPath.name(name)) "
        + "appeared in the folder after you pressed Start. No existing file was "
        + "changed."
}

func keepBothNames(record: String, suffix: String, frames: Int, plain: Bool) -> [String] {
    var names: [String] = []
    if frames > 0 {
        for i in 1...frames {
            names.append(String(format: "%04d", i) + suffix + ".exr")
        }
    }
    if plain { names.append("plain" + suffix + ".exr") }
    names.append(record)
    return names
}

func conversionConflictProblem(outDir: String, roll: String, frames: Int,
                              plain: Bool, state: ExistingState) -> String? {
    if state.action == "keep_both" {
        let names = keepBothNames(record: state.record ?? "", suffix: state.suffix ?? "",
                                  frames: frames, plain: plain)
        for name in names {
            if ConvertFS.exists(ConvertPath.join(outDir, name)) {
                return name
            }
        }
        return nil
    }
    let cf = ConversionDestination.conflicts(outDir, roll: roll, frames: frames, plain: plain)
    let approved = state.action == "replace" ? state.approved : []
    for name in cf.remove where !approved.contains(name) {
        return name
    }
    return nil
}

/// raw_to_exr_personal.py:639 roll_name_problem.
func conversionRollNameProblem(_ name: String) -> String? {
    if name.isEmpty { return "a roll name is required" }
    if name.contains("/") || name.hasPrefix(".") {
        return "\(ConvertPy.reprString(name)) is not one folder name (no '/', no leading '.')"
    }
    return nil
}

/// raw_to_exr_personal.py:1074 promote with
/// keep_both and staged-set conflict handling.
enum ConvertPromote {
    struct RollResolution {
        let target: String
        let rollId: String
        let earlier: [String]
    }

    static func resolveRoll(engineRoll: String, outDir: String, rollName: String,
                            framesCount: Int, hasPlain: Bool,
                            state: ExistingState) throws -> RollResolution {
        if !engineRoll.isEmpty, let problem = conversionRollNameProblem(engineRoll) {
            throw ConvertPy.systemExit("--roll: \(problem).")
        }
        let target = ConvertPath.expanded(outDir)
        let rollId = engineRoll.isEmpty ? ConvertPath.name(target) : engineRoll
        if ConvertFS.exists(target) && !ConvertFS.isDir(target) {
            throw ConvertPy.systemExit("Not a folder: \(target)")
        }
        if let problem = conversionConflictProblem(outDir: target, roll: rollName,
                                                   frames: framesCount, plain: hasPlain,
                                                   state: state) {
            throw ConvertPy.systemExit(conversionChangedMessage(problem))
        }
        if state.action == "keep_both" {
            return RollResolution(target: target, rollId: rollId, earlier: [])
        }
        let cf = ConversionDestination.conflicts(target, roll: rollName,
                                              frames: framesCount, plain: hasPlain)
        let approved = state.action == "replace" ? state.approved : []
        let extra = cf.remove.filter { !approved.contains($0) }
        if let first = extra.first {
            throw ConvertPy.systemExit(conversionChangedMessage(first))
        }
        return RollResolution(target: target, rollId: rollId,
                              earlier: cf.remove.map { ConvertPath.join(target, $0) })
    }

    private static func oserrorRepr(_ error: Error) -> String {
        let info = error.serviceErrorInfo()
        let message = info.message
        if let open = message.range(of: "[Errno "), let close = message.range(of: "] ") {
            let code = String(message[open.upperBound..<close.lowerBound])
            let rest = String(message[close.upperBound...])
            let text: String
            if let colon = rest.range(of: ": ") {
                text = String(rest[..<colon.lowerBound])
            } else {
                text = rest
            }
            if let codeNumber = Int(code) {
                return "\(info.type)(\(codeNumber), \(ConvertPy.reprString(text)))"
            }
        }
        return info.message.isEmpty ? info.type : "\(info.type): \(info.message)"
    }

    /// raw_to_exr_personal.py:1074 promote: rename staged files into place
    /// with a backup of the earlier ones, undoing on failure.
    static func originalPromote(staging: String, target: String,
                                earlier: [String]) throws {
        let backup = try ConvertFS.makeTempDir(dir: target, prefix: ".previous-")
        var movedOut: [String] = []
        var movedIn: [String] = []
        do {
            for path in earlier {
                try ConvertFS.rename(path, ConvertPath.join(backup, ConvertPath.name(path)))
                movedOut.append(path)
            }
            let names: [String]
            do {
                names = try ConvertFS.listDir(staging)
            } catch {
                names = []
            }
            for name in ConversionDestination.pythonSorted(names) {
                let source = ConvertPath.join(staging, name)
                try ConvertFS.rename(source, ConvertPath.join(target, name))
                movedIn.append(source)
            }
        } catch {
            var undoFailed = false
            for path in movedIn.reversed() {
                do {
                    try ConvertFS.rename(ConvertPath.join(target, ConvertPath.name(path)), path)
                } catch {
                    undoFailed = true
                    break
                }
            }
            if !undoFailed {
                for path in movedOut.reversed() {
                    do {
                        try ConvertFS.rename(ConvertPath.join(backup, ConvertPath.name(path)), path)
                    } catch {
                        undoFailed = true
                        break
                    }
                }
            }
            if !undoFailed {
                do {
                    try ConvertFS.removeEmptyDirectory(backup)
                } catch {
                    undoFailed = true
                }
            }
            let whereText: String
            if undoFailed {
                whereText = "the earlier run is in \(backup), the new roll in \(staging), "
                    + "and the files already moved are in \(target)"
            } else {
                whereText = "the earlier run is back in place; the new roll stays in \(staging)"
            }
            throw ConvertPy.systemExit(
                "Replacing the earlier run failed (\(oserrorRepr(error))). Nothing was "
                + "deleted: \(whereText).")
        }
        ConvertFS.removeTree(backup)
        try ConvertFS.removeEmptyDirectory(staging)
    }

    static func rewriteNames(_ value: JSONValue, _ mapping: [String: String]) -> JSONValue {
        switch value {
        case .object(let object):
            var out = JSONObject()
            for (key, item) in object.pairs {
                out[key] = rewriteNames(item, mapping)
            }
            return .object(out)
        case .array(let items):
            return .array(items.map { rewriteNames($0, mapping) })
        case .string(let text):
            if let replacement = mapping[text] { return .string(replacement) }
            return value
        default:
            return value
        }
    }

    static func promote(staging: String, target: String, earlier: [String],
                        state: ExistingState, rollName: String, hasPlain: Bool,
                        writtenFiles: inout [String], ctx: JobContext) throws {
        let plainBase = ConversionConstants.plainName + ".exr"
        let stagingPath = ConvertPath.normalized(staging)
        let targetPath = ConvertPath.normalized(target)

        if state.action == "keep_both" {
            let suffix = state.suffix ?? ""
            let recordName = state.record ?? ""
            var entries: [String] = []
            if let names = try? ConvertFS.listDir(stagingPath) {
                entries = ConversionDestination.pythonSorted(names)
            }
            var rename: [(String, String)] = []
            var stagedRecord: String? = nil
            for name in entries {
                let suffixPart = ConvertPath.suffix(name)
                if suffixPart.lowercased() == ".exr" {
                    let newName = ConvertPath.stem(name) + suffix + suffixPart
                    rename.append((name, newName))
                } else if name.hasSuffix(".json") {
                    stagedRecord = name
                }
            }
            guard let recordEntry = stagedRecord else {
                ConvertFS.removeTree(stagingPath)
                throw ConvertPy.systemExit("The staged roll has no anchor record.")
            }
            for name in rename.map({ $0.1 }) + [recordName] {
                if ConvertFS.exists(ConvertPath.join(targetPath, name)) {
                    ConvertFS.removeTree(stagingPath)
                    throw ConvertPy.systemExit(conversionChangedMessage(name))
                }
            }
            var recordPath = ConvertPath.join(stagingPath, recordEntry)
            if recordEntry != recordName {
                let destination = ConvertPath.join(stagingPath, recordName)
                do {
                    try ConvertFS.rename(recordPath, destination)
                } catch {
                    ConvertFS.removeTree(stagingPath)
                    let info = error.serviceErrorInfo()
                    throw ConvertPy.systemExit(
                        "Cannot name the anchor record \(recordName): \(info.message)")
                }
                recordPath = destination
            }
            let recordValue: JSONValue
            do {
                let text = try ConvertFS.readText(recordPath)
                do {
                    recordValue = try JSONCodec.parse(text)
                } catch let error as JSONParseError {
                    ConvertFS.removeTree(stagingPath)
                    throw ConvertPy.systemExit("Cannot read the staged anchor record: \(error)")
                }
            } catch let error as ServiceError where error.type == "SystemExit" {
                throw error
            } catch {
                ConvertFS.removeTree(stagingPath)
                let info = error.serviceErrorInfo()
                throw ConvertPy.systemExit("Cannot read the staged anchor record: \(info.message)")
            }
            var mapping: [String: String] = [:]
            for (old, new) in rename { mapping[old] = new }
            let rewritten = rewriteNames(recordValue, mapping)
            do {
                try ConvertFS.writeText(recordPath, ConvertPy.jsonDumps(rewritten, indent: 1))
            } catch {
                ConvertFS.removeTree(stagingPath)
                let info = error.serviceErrorInfo()
                throw ConvertPy.systemExit("Cannot read the staged anchor record: \(info.message)")
            }
            var renamed: [(String, String)] = []
            for (old, new) in rename {
                do {
                    try ConvertFS.rename(ConvertPath.join(stagingPath, old),
                                         ConvertPath.join(stagingPath, new))
                } catch {
                    ConvertFS.removeTree(stagingPath)
                    let info = error.serviceErrorInfo()
                    throw ConvertPy.systemExit(
                        "Cannot rename staged \(old) to \(new): \(info.message)")
                }
                renamed.append((old, new))
            }
            let frames = orderFrames(renamed.filter { $0.0 != plainBase }.map { $0.1 })
            writtenFiles = frames
            try ctx.finishing {
                try originalPromote(staging: stagingPath, target: targetPath,
                                    earlier: [])
            }
            return
        }

        var stagedNames: [String] = []
        if let names = try? ConvertFS.listDir(stagingPath) {
            stagedNames = ConversionDestination.pythonSorted(names)
        }
        let frames = orderFrames(stagedNames.filter {
            $0.lowercased().hasSuffix(".exr") && $0 != plainBase
        })
        let cf = ConversionDestination.conflicts(targetPath, roll: rollName,
                                              frames: frames.count,
                                              plain: hasPlain || stagedNames.contains(plainBase))
        let approved = state.action == "replace" ? state.approved : []
        let extra = cf.remove.filter { !approved.contains($0) }
        if let first = extra.first {
            ConvertFS.removeTree(stagingPath)
            throw ConvertPy.systemExit(conversionChangedMessage(first))
        }
        let earlierNow = cf.remove.map { ConvertPath.join(targetPath, $0) }
        writtenFiles = frames
        try ctx.finishing {
            try originalPromote(staging: stagingPath, target: targetPath,
                                earlier: earlierNow)
        }
    }

    static func orderFrames(_ names: [String]) -> [String] {
        func key(_ name: String) -> (Int, String) {
            let stem = ConvertPath.stem(name)
            var digits = ""
            for scalar in stem.unicodeScalars {
                if scalar.value >= 0x30 && scalar.value <= 0x39 {
                    digits.append(Character(scalar))
                } else if scalar.properties.generalCategory == .decimalNumber {
                    digits.unicodeScalars.append(scalar)
                } else {
                    break
                }
            }
            if digits.isEmpty { return (1_000_000_000_000, name) }
            return (Int(digits) ?? 1_000_000_000_000, name)
        }
        return names.sorted { a, b in
            let ka = key(a)
            let kb = key(b)
            if ka.0 != kb.0 { return ka.0 < kb.0 }
            return ConversionDestination.pythonLess(ka.1, kb.1)
        }
    }

    static func fallbackWritten(_ outDir: String) -> [String] {
        let names: [String]
        if let entries = try? ConvertFS.listDir(outDir) {
            names = entries.filter {
                $0.hasSuffix(".exr") && ConvertFS.isFile(ConvertPath.join(outDir, $0))
            }
        } else {
            names = []
        }
        return orderFrames(names.filter { name in
            let stem = ConvertPath.stem(name)
            return !(stem == ConversionConstants.plainName
                     || stem.hasPrefix(ConversionConstants.plainName + "_"))
        })
    }

    /// Remove hidden folders this run made
    /// and an output folder the run created.
    static func cleanup(outDir: String, existed: Bool, beforeHidden: Set<String>) {
        guard ConvertFS.isDir(outDir) else { return }
        if let entries = try? ConvertFS.listDir(outDir) {
            for name in entries {
                guard name.hasPrefix(".anchor-") || name.hasPrefix(".export-") else {
                    continue
                }
                let path = ConvertPath.join(outDir, name)
                if ConvertFS.isDir(path) && !beforeHidden.contains(path) {
                    ConvertFS.removeTree(path)
                }
            }
        }
        if !existed {
            _ = try? ConvertFS.removeEmptyDirectory(outDir)
        }
    }
}
