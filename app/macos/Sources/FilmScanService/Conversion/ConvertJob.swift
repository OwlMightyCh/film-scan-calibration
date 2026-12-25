import CScanCore
import Foundation

/// One native conversion job: the converter's
/// raw_to_exr_personal.main() over ScanCore.
public enum ConvertJob {
    /// Test seam: runs before each baked frame merges.
    static var testingBeforeFrame: ((Int, JobContext) throws -> Void)?
    static let flatBlockers: Set<String> = [
        "bad_flats", "flat_missing", "flat_not_a_set", "flats_too_few",
        "flat_unreadable", "flat_is_anchor",
    ]

    private final class StartedMarkers {
        private let lock = NSLock()
        private var pending = Set<Int>()
        private var seen = Set<Int>()

        func add(_ frame: Int) {
            lock.lock()
            if seen.insert(frame).inserted { pending.insert(frame) }
            lock.unlock()
        }

        func flush(_ emit: (Int) -> Void) {
            lock.lock()
            let numbers = pending.sorted()
            pending.removeAll()
            lock.unlock()
            for number in numbers { emit(number) }
        }
    }

    private struct ScanPreflight {
        var framesCount: Int
        var flatBlockerTexts: [String]
        var sets: [(files: [String], flat: Bool, frame: Int?)]
    }

    private static func jsonStringArray(_ value: JSONValue?) -> [String] {
        guard let value = value, case .array(let items) = value else { return [] }
        return items.compactMap { item in
            guard case .string(let text) = item else { return nil }
            return text
        }
    }

    private static func scanPreflight(_ request: JSONObject) -> ScanPreflight? {
        guard let inDirValue = request["in_dir"] else { return nil }
        let inDir = ConvertPath.expanded(ConvertPy.str(inDirValue))
        let modeValue = request["mode"] ?? .null
        let mode = ConvertPy.str(modeValue)
        let flatsValue = request["flats"] ?? .null
        let flatsJSON = ConvertPy.jsonDumps(flatsValue)
        let longSet = request["long_set"]?.isTruthy ?? false
        let dmin = ConvertRequest.frameNumber(request, "dmin") ?? 0
        let dmax = ConvertRequest.frameNumber(request, "dmax") ?? 0
        var out: UnsafeMutablePointer<CChar>?
        let code = inDir.withCString { folder in
            mode.withCString { modeText in
                flatsJSON.withCString { flatsText in
                    sc_roll_check_folder(folder, modeText, flatsText,
                                         longSet ? 1 : 0,
                                         dmin > 0 ? Int32(dmin) : 0,
                                         dmax > 0 ? Int32(dmax) : 0, &out)
                }
            }
        }
        defer { if let out = out { sc_free(UnsafeMutableRawPointer(out)) } }
        guard code == Int32(SC_OK), let pointer = out,
              let value = try? JSONCodec.parse(String(cString: pointer)),
              case .object(let root) = value else { return nil }
        var blockers: [String] = []
        if case .array(let checks)? = root["checks"] {
            for check in checks {
                guard case .object(let object) = check else { continue }
                let level = object["level"]?.stringValue ?? ""
                let code = object["code"]?.stringValue ?? ""
                let text = object["text"]?.stringValue ?? ""
                if level == "blocker" && flatBlockers.contains(code) {
                    blockers.append(text)
                }
            }
        }
        var framesCount = 0
        if case .array(let frames)? = root["frames"] { framesCount = frames.count }
        var sets: [(files: [String], flat: Bool, frame: Int?)] = []
        if case .array(let setItems)? = root["sets"] {
            for item in setItems {
                guard case .object(let object) = item else { continue }
                let files = jsonStringArray(object["files"])
                let flat = object["flat"]?.boolValue ?? false
                let frame = object["frame"]?.intValue
                sets.append((files, flat, frame))
            }
        }
        return ScanPreflight(framesCount: framesCount, flatBlockerTexts: blockers, sets: sets)
    }

    private static func frameDimensions(_ path: String) throws -> (Int, Int) {
        var height: Int32 = 0
        var width: Int32 = 0
        let code = path.withCString { sc_convert_frame_dimensions($0, &height, &width) }
        if code != Int32(SC_OK) {
            let message = ScanCore.lastError()
            if code == Int32(SC_ERR_IO) {
                throw ServiceError.os(message)
            }
            throw ServiceError.runtime(message)
        }
        return (Int(height), Int(width))
    }

    private static func splitLines(_ text: String) -> [String] {
        var lines: [String] = []
        var current = ""
        for ch in text {
            if ch == "\n" {
                lines.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        lines.append(current)
        return lines
    }

    /// Runs one batch of frames in parallel with Python's completion-order
    /// count lines (main's run()).
    private static func runBatch(tasks: [MergeTask], destDir: String,
                                 anchor: JSONValue?, setup: ConvertSetup,
                                 exifs: [String: ExifEntry], flatModels: FlatModels?,
                                 counts: MergeCounts, ctx: JobContext,
                                 started: StartedMarkers, log: @escaping (String) -> Void,
                                 checkCancel: () throws -> Void) throws {
        if tasks.isEmpty { return }
        let exrThreads = ConvertPlan.cpuCount()
        let context = MergeContext(
            setup: setup, exifs: exifs, flatModels: flatModels, counts: counts,
            ctx: ctx, outputDirName: ConvertPath.name(destDir),
            onFrameStarted: { frame in started.add(frame) }, exrThreads: exrThreads)
        let total = tasks.count
        let workers = max(1, min(setup.workers, total))
        let lock = NSLock()
        var nextIndex = 0
        var done = 0
        var firstError: Error? = nil
        var abort = false
        let group = DispatchGroup()
        for _ in 0..<workers {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                while true {
                    var index = -1
                    lock.lock()
                    if !abort && nextIndex < total {
                        index = nextIndex
                        nextIndex += 1
                    }
                    lock.unlock()
                    if index < 0 { break }
                    if ctx.isStopped { break }
                    let task = tasks[index]
                    do {
                        if anchor != nil && !(anchor?.isNull ?? true),
                           let hook = ConvertJob.testingBeforeFrame {
                            try hook(task.index + 1, ctx)
                            try ctx.checkCancelled()
                        }
                        let line: String
                        if setup.engineLongSet && task.role == nil {
                            line = try ConvertMerge.longFrame(task, destDir: destDir,
                                                              anchor: anchor, context)
                        } else {
                            line = try ConvertMerge.shortTriplet(task, destDir: destDir,
                                                                 anchor: anchor, context)
                        }
                        lock.lock()
                        if abort {
                            lock.unlock()
                            break
                        }
                        done += 1
                        let countLine = "(\(done)/\(total)) \(line)"
                        // The pool starts the next queued frame before the
                        // parent prints a completion line; its marker reaches
                        // the stream with the same ordering.
                        if anchor != nil && !(anchor?.isNull ?? true),
                           nextIndex < total, tasks[nextIndex].role == nil {
                            context.onFrameStarted(tasks[nextIndex].index + 1)
                        }
                        log(countLine)
                        lock.unlock()
                    } catch {
                        lock.lock()
                        if firstError == nil {
                            firstError = error
                            // The worker pool hands the queued frames to the
                            // remaining workers before the failure stops it:
                            // every baked frame of the batch reports a start
                            // marker. A cancellation stops the pool at once.
                            let cancelled = error is JobCancelled || ctx.isStopped
                            if !cancelled && anchor != nil && !(anchor?.isNull ?? true) {
                                for task in tasks where task.role == nil {
                                    context.onFrameStarted(task.index + 1)
                                }
                            }
                        }
                        abort = true
                        lock.unlock()
                        break
                    }
                }
                group.leave()
            }
        }
        group.wait()
        if let error = firstError { throw error }
        if ctx.isStopped { throw JobCancelled() }
        try checkCancel()
    }

    public static func run(_ requestValue: JSONValue, _ ctx: JobContext) throws -> JSONObject {
        guard case .object(let request) = requestValue else {
            throw ConvertPy.systemExit("worker request is not a JSON object")
        }
        // Start-up order up to the conversion call.
        let orientation = try Orientation.fromRequest(requestValue)
        let workers = ConvertPlan.framesFor(request)
        let outDir = try ConvertRequest.resolveOutDir(request)
        _ = request["mode"]
        let rollName = try ConvertRequest.requireRoll(request)
        let flatsValue = request["flats"]
        let state = try ConvertRequest.parseExisting(request)
        let preflight = scanPreflight(request)
        if let preflight = preflight {
            for text in preflight.flatBlockerTexts {
                throw ConvertPy.systemExit(text)
            }
        }
        let framesCount = preflight?.framesCount ?? 0
        let hasPlain = ConvertRequest.hasPlain(flatsValue)
        if let problem = conversionConflictProblem(outDir: outDir, roll: rollName,
                                                   frames: framesCount, plain: hasPlain,
                                                   state: state) {
            throw ConvertPy.systemExit(conversionChangedMessage(problem))
        }
        let existed = ConvertFS.exists(outDir)
        var beforeHidden = Set<String>()
        if ConvertFS.isDir(outDir), let entries = try? ConvertFS.listDir(outDir) {
            for name in entries {
                if name.hasPrefix(".anchor-") || name.hasPrefix(".export-") {
                    let path = ConvertPath.join(outDir, name)
                    if ConvertFS.isDir(path) { beforeHidden.insert(path) }
                }
            }
        }

        let started = StartedMarkers()
        let counts = MergeCounts()
        var phaseSeen = Set<String>()
        var markerPhase = false
        var logEmit: ((String) -> Void)!

        func emitPhase(_ name: String) {
            if phaseSeen.insert(name).inserted {
                ctx.phase(name)
            }
        }

        func flushMarkers() {
            started.flush { frame in ctx.frameStarted(frame) }
        }

        func processLine(_ line: String) {
            if markerPhase { flushMarkers() }
            ctx.log(line)
            if line.hasPrefix("Anchor frames (unanchored, for measurement only):") {
                emitPhase("anchor")
            } else if line.hasPrefix("Baking the anchor into every frame:") {
                emitPhase("bake")
                markerPhase = true
            }
        }

        func log(_ text: String) {
            for line in splitLines(text) { processLine(line) }
        }
        logEmit = { line in log(line) }

        var engineDone = false
        var writtenFiles: [String] = []
        let failureFrameSets: [(files: [String], flat: Bool, frame: Int?)] = preflight?.sets ?? []

        func failureFrame(_ text: String) -> Int? {
            if !markerPhase { return nil }
            var found = Set<Int>()
            for entry in failureFrameSets {
                if entry.flat || entry.frame == nil { continue }
                for item in entry.files {
                    let name = ConvertPath.name(item)
                    if !name.isEmpty && text.contains(name) {
                        found.insert(entry.frame!)
                    }
                }
            }
            if found.count == 1 { return found.first }
            return nil
        }

        func cleanup() {
            ConvertPromote.cleanup(outDir: outDir, existed: existed,
                                   beforeHidden: beforeHidden)
        }

        do {
            // The plan line is printed before the converter parses its argv.
            log(ConvertRequest.planLine(frames: workers))

            guard let modeValue = request["mode"] else {
                throw ServiceError("KeyError", "'mode'")
            }
            let modeArg = ConvertPy.str(modeValue)
            guard let inDirValue = request["in_dir"] else {
                throw ServiceError("KeyError", "'in_dir'")
            }
            let inDirArg = ConvertPath.expanded(ConvertPy.str(inDirValue))
            let engineRoll = try ConvertRequest.engineRoll(request)
            let longSetRequested = request["long_set"]?.isTruthy ?? false
            let filmFamilyValue = request["film_family"]
            let filmFamilyArg = filmFamilyValue.map { ConvertPy.str($0) }
            let dminFrame = ConvertRequest.frameNumber(request, "dmin")
            let dmaxFrame = ConvertRequest.frameNumber(request, "dmax")

            // argparse choices
            if modeArg != "pixelshift" && modeArg != "superpixel" {
                throw ServiceError("SystemExit", "2")
            }
            if let family = filmFamilyArg {
                if !(family == "negative" || family == "reversal") {
                    throw ServiceError("SystemExit", "2")
                }
            }
            let isPixelShift = modeArg == "pixelshift"
            let rotateFlag = isPixelShift && orientation.mirror && orientation.turns == 2
            let engineLongSet = isPixelShift && longSetRequested

            let resolved = try ConvertPromote.resolveRoll(
                engineRoll: engineRoll, outDir: outDir, rollName: rollName,
                framesCount: framesCount, hasPlain: hasPlain, state: state)
            _ = resolved.target
            let rollId = resolved.rollId
            let earlier = resolved.earlier
            let jsonName = "\(rollId).json"
            let rotate = isPixelShift && rotateFlag
            let longSet = engineLongSet

            let exts = isPixelShift ? ConvertChecks.rawExts + ConvertChecks.tiffExts
                                    : ConvertChecks.rawExts
            let inDirResolved = ConvertPath.resolved(inDirArg)
            var allFiles: [String]
            do {
                allFiles = try ConvertChecks.listScanFrames(inDirResolved, exts: exts)
            } catch let error as ServiceError {
                throw error
            }
            if allFiles.count < 3 {
                var countsByExt: [(String, Int)] = []
                if let entries = try? ConvertFS.listDir(inDirResolved) {
                    for name in entries {
                        if name.hasPrefix(".") { continue }
                        let path = ConvertPath.join(inDirResolved, name)
                        if !ConvertFS.isFile(path) { continue }
                        let suffix = ConvertPath.suffix(path).lowercased()
                        if let index = countsByExt.firstIndex(where: { $0.0 == suffix }) {
                            countsByExt[index].1 += 1
                        } else {
                            countsByExt.append((suffix, 1))
                        }
                    }
                }
                var dict = JSONObject()
                for (key, value) in countsByExt { dict[key] = .int(value) }
                let foundText = countsByExt.isEmpty ? "empty" : ConvertPy.repr(.object(dict))
                throw ConvertPy.systemExit(
                    "Need at least 3 scan frames (\(exts.joined(separator: "/"))) in "
                    + "\(inDirResolved).\nFolder contents by extension: \(foundText)")
            }

            // resolve_flats (argv flags)
            var files = allFiles
            var flatsPaths: [String]? = nil
            if case .string("last")? = flatsValue {
                let split = try ConvertChecks.lastThreeAsFlats(allFiles)
                files = split.0
                flatsPaths = split.1
            } else if flatsValue?.isTruthy == true {
                var values: [String] = []
                if case .array(let items)? = flatsValue {
                    for item in items {
                        values.append(ConvertPath.expanded(ConvertPy.str(item)))
                    }
                } else if let value = flatsValue {
                    for ch in ConvertPy.str(value) {
                        values.append(ConvertPath.expanded(String(ch)))
                    }
                }
                var kept: [String] = []
                for path in allFiles {
                    if try !ConvertChecks.isFlatFrame(path, flats: values) {
                        kept.append(path)
                    }
                }
                files = kept
                flatsPaths = values
            }
            if let flatsPaths = flatsPaths, !flatsPaths.isEmpty {
                log("  Excluded from the scan sequence (flat frames): "
                    + flatsPaths.map { ConvertPath.name($0) }.joined(separator: ", "))
            }
            if files.count < 3 {
                throw ConvertPy.systemExit(
                    "Only \(files.count) scan frame(s) left after removing the flats; "
                    + "need at least 3. Nothing written.")
            }
            if longSet {
                try ConvertChecks.checkLongTiffs(files)
                _ = try ConvertChecks.checkLongCount(files)
            }

            let flatModels: FlatModels?
            if let flatsPaths = flatsPaths, !flatsPaths.isEmpty {
                flatModels = try FlatModels.build(flats: flatsPaths, mode: modeArg,
                                                  log: logEmit)
            } else {
                flatModels = nil
            }

            var exifPaths = files
            if let flatsPaths = flatsPaths { exifPaths += flatsPaths }
            let exifs = ExifTable.read(exifPaths)
            if longSet {
                try ConvertChecks.checkLongExposures(files, exifs, printLog: logEmit)
            } else {
                ConvertChecks.checkExposuresBatch(files, exifs, printLog: logEmit)
            }

            var groups = try ConvertChecks.checkSequence(files, printLog: logEmit)
            if longSet {
                groups /= 2
                ConvertChecks.printLongFrames(files, frames: groups,
                                              flats: flatsPaths, printLog: logEmit)
            } else {
                ConvertChecks.printTriplets(files, groups: groups,
                                            flats: flatsPaths, printLog: logEmit)
            }
            if rotate {
                log("  Rotation: 180 degrees after the horizontal flip.\n")
            }

            // resolve_anchor
            if let dmin = dminFrame, !(1 <= dmin && dmin <= groups) {
                throw ConvertPy.systemExit(
                    "--dmin-frame \(dmin): the roll's frames are 1 to \(groups).")
            }
            if let dmax = dmaxFrame, !(0 <= dmax && dmax <= groups) {
                throw ConvertPy.systemExit(
                    "--dmax-frame \(dmax): the roll's frames are 1 to \(groups) (0 = none).")
            }
            let asks = dminFrame == nil || dmaxFrame == nil
            if asks && !files.isEmpty && !exifPaths.isEmpty {
                // The contact sheet needs a display; the job runs headless.
                log("  (no display for the contact sheet; the frame listing above "
                    + "names the frames)")
            }
            let family: String
            if let familyArg = filmFamilyArg, filmFamilyValue != nil {
                family = familyArg
            } else {
                throw ConvertPy.runtimeError(
                    "unexpected converter prompt: "
                    + "'Film family — [n]egative or [r]eversal? '")
            }
            let patches = familyPatchLabels(family)
            guard let dminValue = dminFrame else {
                throw ConvertPy.runtimeError(
                    "unexpected converter prompt: "
                    + "\(ConvertPy.reprString("Dmin (\(patches.0)) — frame number (Enter = 0001): "))")
            }
            guard let dmaxValue = dmaxFrame else {
                throw ConvertPy.runtimeError(
                    "unexpected converter prompt: "
                    + "\(ConvertPy.reprString("Dmax (\(patches.1), optional) — frame number (Enter = none): "))")
            }
            log("")
            let dminIdx = dminValue - 1
            let dmaxIdx = dmaxValue != 0 ? dmaxValue - 1 : nil

            let per = longSet ? 6 : 3
            var tasks: [MergeTask] = []
            for i in 0..<groups {
                let start = i * per
                let groupFiles = Array(files[start..<min(start + per, files.count)])
                tasks.append(MergeTask(index: i, files: groupFiles, role: nil))
            }
            if let flatsPaths = flatsPaths, !flatsPaths.isEmpty {
                tasks.append(MergeTask(index: groups, files: flatsPaths, role: "plain"))
            }

            try ConvertFS.makeDirectories(outDir)

            var scratchDir: String? = nil
            var record = JSONObject()
            var anchor = JSONObject()
            do {
                // Stage 1: anchor frames unanchored into a scratch folder.
                let scratch = try ConvertFS.makeTempDir(dir: outDir, prefix: ".anchor-")
                scratchDir = scratch
                log("Anchor frames (unanchored, for measurement only):")
                let wanted = Set([dminIdx, dmaxIdx].compactMap { $0 })
                let stage1 = tasks.filter { task in
                    task.role == "plain" || (task.role == nil && wanted.contains(task.index))
                }
                try runBatch(tasks: stage1, destDir: scratch, anchor: nil,
                             setup: setupFor(setup: request, orientation: orientation,
                                             workers: workers, outDir: outDir,
                                             rollName: rollName, engineRoll: engineRoll,
                                             modeArg: modeArg, inDir: inDirArg,
                                             flats: flatsValue, longSetRequested: longSetRequested,
                                             filmFamily: filmFamilyValue, dmin: dminFrame,
                                             dmax: dmaxFrame, state: state,
                                             rawArgvEmpty: true),
                             exifs: exifs, flatModels: flatModels, counts: counts,
                             ctx: ctx, started: started, log: logEmit,
                             checkCancel: { try ctx.checkCancelled() })
                log("")
                emitPhase("measure")
                let measured = try measureAnchor(scratchDir: scratch, jsonName: jsonName,
                                                 rollId: rollId, family: family,
                                                 dminIdx: dminIdx, dmaxIdx: dmaxIdx,
                                                 hasPlain: flatsPaths != nil && !(flatsPaths ?? []).isEmpty,
                                                 ctx: ctx, log: logEmit)
                record = measured
                try ConvertFS.removeTreeThrowing(scratch)
                scratchDir = nil
                switch AnchorMeasure.anchorFromRecord(record, jsonName: jsonName) {
                case .ok(let value):
                    anchor = value
                case .blocked(let message):
                    throw ConvertPy.systemExit(message)
                }
            } catch {
                if let scratch = scratchDir { ConvertFS.removeTree(scratch) }
                cleanup()
                if let system = error as? ServiceError, system.type == "SystemExit" {
                    if let frame = failureFrame(system.message) {
                        throw ConvertPy.systemExit(
                            system.message + "\n" + String(format: "Failed frame: %04d.exr", frame))
                    }
                }
                throw error
            }

            var baked = JSONObject()
            for (key, value) in anchor.pairs { baked[key] = value }
            baked["note"] = .string(ConversionConstants.bakedBlockNote)
            record["baked_into_exrs"] = .object(baked)

            var expected = Set<String>()
            for task in tasks {
                let label = task.role ?? String(format: "%04d", task.index + 1)
                expected.insert("\(label).exr")
            }
            expected.insert(jsonName)

            let staging = try ConvertFS.makeTempDir(dir: outDir, prefix: ".export-")
            do {
                let gains = ["R", "G", "B"].map { ch -> String in
                    let gain = anchor["gain"]?[ch]?.doubleValue ?? 0
                    return "\(ch) \(ConvertPy.fixed(gain, 4))"
                }.joined(separator: "  ")
                log("\nBaking the anchor into every frame: x10^dmin_exr_scale = \(gains)\n")
                try runBatch(tasks: tasks, destDir: staging, anchor: .object(anchor),
                             setup: setupFor(setup: request, orientation: orientation,
                                             workers: workers, outDir: outDir,
                                             rollName: rollName, engineRoll: engineRoll,
                                             modeArg: modeArg, inDir: inDirArg,
                                             flats: flatsValue, longSetRequested: longSetRequested,
                                             filmFamily: filmFamilyValue, dmin: dminFrame,
                                             dmax: dmaxFrame, state: state,
                                             rawArgvEmpty: true),
                             exifs: exifs, flatModels: flatModels, counts: counts,
                             ctx: ctx, started: started, log: logEmit,
                             checkCancel: { try ctx.checkCancelled() })
                try ConvertFS.writeText(ConvertPath.join(staging, jsonName),
                                        ConvertPy.jsonDumps(.object(record), indent: 1))
                let stagedNames = try ConvertFS.listDir(staging)
                let staged = Set(stagedNames)
                if staged != expected {
                    let missing = ConversionDestination.pythonSorted(
                        Array(expected.subtracting(staged)))
                    let unexpected = ConversionDestination.pythonSorted(
                        Array(staged.subtracting(expected)))
                    throw ConvertPy.systemExit(
                        "Staged roll is incomplete: missing "
                        + "\(ConvertPy.repr(.array(missing.map { .string($0) }))), unexpected "
                        + "\(ConvertPy.repr(.array(unexpected.map { .string($0) }))).")
                }
            } catch {
                ConvertFS.removeTree(staging)
                log("\nThe roll did not complete; \(outDir) is unchanged.")
                throw error
            }

            let dropped = ConversionDestination.pythonSorted(
                earlier.map { ConvertPath.name($0) }.filter { !expected.contains($0) })
            try ConvertPromote.promote(staging: staging, target: outDir, earlier: earlier,
                                       state: state, rollName: rollName, hasPlain: hasPlain,
                                       writtenFiles: &writtenFiles, ctx: ctx)
            if !dropped.isEmpty {
                log("\nRemoved \(dropped.count) file(s) of the earlier run that this run "
                    + "did not write: \(dropped.joined(separator: ", "))")
            }
            log("\nwrote \(ConvertPath.join(outDir, jsonName))")
            log("Every EXR in this roll is anchored: the film base reads 1.0.")
            engineDone = true

            if engineDone {
                let snapshot = counts.snapshot()
                let line = ConvertRequest.pathLine(native: snapshot.native,
                                                   engine: snapshot.engine,
                                                   reasons: snapshot.reasons)
                log(line)
            }
        } catch {
            cleanup()
            if let system = error as? ServiceError, system.type == "SystemExit" {
                if let frame = failureFrame(system.message) {
                    throw ConvertPy.systemExit(
                        system.message + "\n" + String(format: "Failed frame: %04d.exr", frame))
                }
            }
            throw error
        }

        // Result facts.
        let recordName: String
        if state.action == "keep_both", let record = state.record, !record.isEmpty {
            recordName = record
        } else {
            recordName = "\(rollName).json"
        }
        let jsonPath = ConvertPath.join(outDir, recordName)
        let recordText = try ConvertFS.readText(jsonPath)
        let recordValue: JSONValue
        do {
            recordValue = try JSONCodec.parse(recordText)
        } catch {
            throw ConvertPy.valueError("\(error)")
        }
        let recordObject: JSONObject
        if case .object(let object) = recordValue { recordObject = object }
        else { throw ConvertPy.typeError("record is not an object") }
        let files = !writtenFiles.isEmpty ? writtenFiles
                                          : ConvertPromote.fallbackWritten(outDir)
        var result = JSONObject()
        result["out_dir"] = .string(outDir)
        result["frames"] = .int(files.count)
        result["files"] = .array(files.map { .string($0) })
        result["anchor_json"] = .string(jsonPath)
        result["dmin_exr_scale"] = recordObject["dmin_exr_scale"] ?? .null
        var gain: JSONValue = .null
        if case .object(let baked)? = recordObject["baked_into_exrs"],
           let value = baked["gain"] {
            gain = value
        }
        result["gain"] = gain
        return result
    }

    private static func familyPatchLabels(_ family: String) -> (String, String) {
        if family == "negative" {
            return ("unexposed rebate / frame gap, orange mask", "light-struck leader tip")
        }
        return ("light-struck clear leader", "unexposed rebate / frame gap")
    }

    // MARK: - measure_anchor

    private static func setupFor(setup request: JSONObject, orientation: Orientation,
                                 workers: Int, outDir: String, rollName: String,
                                 engineRoll: String, modeArg: String, inDir: String,
                                 flats: JSONValue?, longSetRequested: Bool,
                                 filmFamily: JSONValue?, dmin: Int?, dmax: Int?,
                                 state: ExistingState,
                                 rawArgvEmpty: Bool) -> ConvertSetup {
        ConvertSetup(request: request, orientation: orientation, workers: workers,
                     outDir: outDir, rollName: rollName, engineRoll: engineRoll,
                     modeValue: request["mode"], modeArg: modeArg, inDir: inDir,
                     flats: flats, longSetRequested: longSetRequested,
                     filmFamily: filmFamily, dminFrame: dmin, dmaxFrame: dmax,
                     state: state, rawArgs: [])
    }

    private static func askShutter(_ ctx: JobContext) -> (String) throws -> String {
        return { label in
            var message: String? = nil
            while true {
                var fields = JSONObject()
                fields["label"] = .string(label)
                if let current = message { fields["error"] = .string(current) }
                let answer = try ctx.ask("shutter", fields)
                guard case .string(let text) = answer else {
                    message = "a shutter speed is required"
                    continue
                }
                do {
                    _ = try ShutterInput.parseShutter(text)
                    return text
                } catch let failure as ServiceError where failure.type == "SystemExit" {
                    message = failure.message
                } catch {
                    message = "shutter entry \(ConvertPy.reprString(text)) is not a time"
                }
            }
        }
    }

    private static func measureAnchor(scratchDir: String, jsonName: String,
                                      rollId: String, family: String, dminIdx: Int,
                                      dmaxIdx: Int?, hasPlain: Bool, ctx: JobContext,
                                      log: (String) -> Void) throws -> JSONObject {
        var sets: [String: [String]?] = [
            "plain": hasPlain ? [ConvertPath.join(scratchDir, "plain.exr")] : nil,
            "dmin": [ConvertPath.join(scratchDir, String(format: "%04d.exr", dminIdx + 1))],
            "dmax": dmaxIdx.map {
                [ConvertPath.join(scratchDir, String(format: "%04d.exr", $0 + 1))]
            },
        ]
        let ask = askShutter(ctx)
        for name in ["plain", "dmin", "dmax"] {
            sets[name] = try AnchorMeasure.ensureExposures(name, sets[name] ?? nil, ask: ask)
        }
        var frames: [JSONValue] = []
        var sizes: [(String, Int, Int)] = []
        for name in ["plain", "dmin", "dmax"] {
            guard let outer = sets[name], let frameArgs = outer, let first = frameArgs.first else { continue }
            let parsed = try FrameArgument.parse(first)
            let framePath = ConvertPath.normalized(parsed.path)
            let (height, width) = try frameDimensions(framePath)
            sizes.append((name, height, width))
            var entry = JSONObject()
            entry["name"] = .string(name)
            entry["path"] = .string(framePath)
            entry["height"] = .int(height)
            entry["width"] = .int(width)
            frames.append(.object(entry))
        }
        let jsonPath = ConvertPath.join(scratchDir, jsonName)
        var lastROIs: JSONObject? = nil
        while true {
            var errorMessage: String? = nil
            var rois = JSONObject()
            while true {
                var fields = JSONObject()
                fields["frames"] = .array(frames)
                if let last = lastROIs {
                    fields["rois"] = .object(last)
                } else {
                    fields["rois"] = .null
                }
                if let error = errorMessage { fields["error"] = .string(error) }
                let answer = try ctx.ask("rois", fields)
                do {
                    rois = try AnchorMeasure.validateROIs(answer, sizes: sizes)
                    break
                } catch let failure as ServiceError where failure.type == "ValueError" {
                    errorMessage = failure.message
                }
            }
            lastROIs = rois
            let plainArgs = sets["plain"] ?? nil
            let dminArgs = (sets["dmin"] ?? nil) ?? []
            let dmaxArgs = sets["dmax"] ?? nil
            let output = try AnchorMeasure.runExtraction(
                plain: plainArgs, dmin: dminArgs, dmax: dmaxArgs,
                rollID: rollId, jsonPath: jsonPath, rois: rois, filmFamily: family)
            for line in output.logLines { log(line) }
            let record = output.record
            var anchor: JSONObject? = nil
            var blocked: String? = nil
            switch AnchorMeasure.anchorFromRecord(record, jsonName: jsonName) {
            case .ok(let value): anchor = value
            case .blocked(let message): blocked = message
            }
            let dminValue = record["dmin_exr_scale"] ?? .null
            let dmaxValue = record["dmax_above_base"] ?? .null
            let warningsValue = record["warnings"] ?? .array([])
            var approveError: String? = nil
            var choice = ""
            while true {
                var fields = JSONObject()
                fields["dmin"] = dminValue
                fields["gain"] = anchor?["gain"] ?? .null
                fields["dmax_above_base"] = dmaxValue
                fields["warnings"] = warningsValue
                fields["record"] = .object(record)
                if let blocked = blocked { fields["blocked"] = .string(blocked) }
                if let error = approveError { fields["error"] = .string(error) }
                let answer = try ctx.ask("approve", fields)
                let text: String? = answer.stringValue
                if blocked != nil {
                    if text == "back" || text == "cancel" {
                        choice = text!
                        break
                    }
                    approveError = "the anchor is blocked: answer 'back' or 'cancel'"
                } else {
                    if text == "bake" || text == "back" || text == "cancel" {
                        choice = text!
                        break
                    }
                    approveError = "answer 'bake', 'back' or 'cancel'"
                }
            }
            if choice == "cancel" { throw JobCancelled() }
            if choice == "back" { continue }
            return record
        }
    }
}
