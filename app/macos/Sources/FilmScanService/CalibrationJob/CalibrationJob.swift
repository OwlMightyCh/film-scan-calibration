import CScanCore
import Foundation

/// The calibration job: parses the request's argv as analysis_main's
/// argparse does, runs sc_calibrate, writes chart_check.png, the roll
/// frames, report.json and report.html, and reports the job's lines and
/// steps in order as they run.
public enum CalibrationJob {
    /// Registers the job body under its module name.
    public static func install() {
        JobBodies.register("calibrate_worker") { request, context in
            try run(request: request, context: context)
        }
    }

    private static let writingLine = "  writing report.json and report.html"

    /// State shared with the C callbacks: live lines, the deferred report
    /// block, and the chart-check picture written at the engine's signal.
    private final class JobBox {
        let context: JobContext
        var writeChartCheck: (() throws -> Void)?
        var chartCheckDone = false
        var chartCheckError: Error?
        var buffering = false
        var pending: [String] = []

        init(context: JobContext) { self.context = context }

        /// A say line: logged at once, except the block from the writing line
        /// on, which waits for the roll pass and the report files.
        func say(_ line: String) {
            if line == writingLine { buffering = true }
            if buffering {
                pending.append(line)
            } else {
                context.log(line)
            }
        }

        /// A progress line: its log event, then its step or count event.
        func progress(k: Int, n: Int, text: String, step: Int) {
            let line = step == 1 ? "[\(k)/\(n)] \(text)" : "  (\(k)/\(n)) \(text)"
            context.log(line)
            if step == 1 {
                context.step(k, n, text)
            } else {
                context.count(k, n, text)
            }
        }

        func flushPending() {
            for line in pending { context.log(line) }
            pending.removeAll()
        }
    }

    private static let progressTrampoline: sc_calibrate_progress_fn = { k, n, text, kind, context in
        guard let context = context else { return }
        let box = Unmanaged<JobBox>.fromOpaque(context).takeUnretainedValue()
        let message = text.map { String(cString: $0) } ?? ""
        switch kind {
        case 2:
            box.say(message)
        case 3:
            box.chartCheckDone = true
            do {
                try box.writeChartCheck?()
            } catch {
                box.chartCheckError = error
            }
        default:
            box.progress(k: Int(k), n: Int(n), text: message, step: Int(kind))
        }
    }

    private static let cancelTrampoline: sc_calibrate_cancel_fn = { context in
        guard let context = context else { return 0 }
        return StopFlag.cCallback(context)
    }

    // MARK: - Worker request

    /// The out_dir, or the SystemExit
    /// "calibration request names no roll folder".
    private static func workerOutDir(argv: [String], request: JSONObject) throws -> String {
        var rollDir = CalibrationEnv.argValue(argv, "--roll-dir")
        if rollDir == nil, let roll = request["roll"], !roll.isNull {
            rollDir = pythonString(roll)
        }
        let outArg = CalibrationEnv.argValue(argv, "--out")
        if let outArg = outArg, !outArg.isEmpty {
            return PyPath.posixPathString(outArg)
        }
        if let rollDir = rollDir {
            return PyFile.join(PyPath.posixPathString(rollDir), "colorchecker_calibration")
        }
        throw ServiceError("SystemExit", "calibration request names no roll folder")
    }

    /// The sc_calibrate request JSON (Full.cpp parse_request). The greys
    /// method alone names `method`; gamma is always the resolved value.
    static func calibrateRequest(
        args: CalibrationWorkerArgs, gamma: Double, rollPath: String, chartArgPath: String,
        outArg: String, jobsLine: String, root: String, base: String, packRoot: String
    ) -> JSONObject {
        var request = JSONObject()
        request["roll_dir"] = .string(rollPath)
        request["chart"] = .string(chartArgPath)
        request["stock"] = .string(args.stock)
        request["sensor"] = .string(args.sensor)
        request["paper"] = args.paper.map { .string($0) } ?? .null
        request["corners"] = .array(args.corners.map { .string($0) })
        request["window"] = .double(args.window)
        request["exclude"] = .array(args.exclude.map { .int($0) })
        request["light"] = .string(args.light)
        request["gamma"] = .double(gamma)
        request["gain"] = .double(args.gain)
        request["exposure"] = args.exposure.map { .double($0) } ?? .null
        request["grey_lift"] = args.greyLift.map { .string("GL_" + $0.uppercased()) } ?? .null
        request["no_locus"] = .bool(args.noLocus)
        request["crosstalk"] = .bool(args.crosstalk)
        request["out"] = .string(outArg)
        request["no_roll_pass"] = .bool(args.noRollPass)
        request["jobs"] = args.jobs.map { .int($0) } ?? .null
        request["no_batch_jac"] = .bool(args.noBatchJac)
        request["preview_only"] = .bool(args.previewOnly)
        request["pack"] = .string(packRoot)
        request["project"] = .string(root)
        request["base"] = .string(base)
        request["jobs_line"] = .string(jobsLine)
        return request
    }

    // MARK: - Job body

    static func run(request: JSONObject, context: JobContext) throws -> JSONObject {
        try run(request: request, context: context,
                environment: ProcessInfo.processInfo.environment)
    }

    static func run(
        request: JSONObject, context: JobContext, environment: [String: String]
    ) throws -> JSONObject {
        let argv = CalibrationEnv.requestArgv(request)
        let outDir = try workerOutDir(argv: argv, request: request)

        let root = try Paths.projectRoot(environment: environment)
        let base = CalibrationEnv.workerBase(root: root)
        let packRoot = CalibrationEnv.packRoot(environment: environment)
        let planLine = "plan: native available"

        let args: CalibrationWorkerArgs
        do {
            args = try CalibrationArgparse.parse(argv, environment: environment)
        } catch let exit as CalibrationArgparseExit {
            context.log(planLine)
            for line in exit.lines { context.log(line) }
            throw ServiceError("SystemExit", exit.code)
        }
        let jobsLine = CalibrationEnv.jobsLine(args.jobs)

        // Paths as Path() texts them, resolved against the
        // working folder for the file system.
        let rollPath = PyPath.posixPathString(args.rollDir)
        let chartArgPath = PyPath.posixPathString(args.chart)
        let outArg = args.out.map { PyPath.posixPathString($0) } ?? ""
        let chartPath: String
        if PyFile.isFile(CalibrationEnv.accessPath(chartArgPath, base: base)) {
            chartPath = chartArgPath
        } else {
            let leaf = args.chart.hasSuffix(".exr") ? args.chart : args.chart + ".exr"
            chartPath = PyFile.join(rollPath, PyPath.posixPathString(leaf))
        }
        let outPath = outArg.isEmpty ? PyFile.join(rollPath, "colorchecker_calibration") : outArg
        let outAccess = CalibrationEnv.accessPath(outPath, base: base)
        let chartAccess = CalibrationEnv.accessPath(chartPath, base: base)
        let route = CalibrationEnv.ecn2Stocks.contains(args.stock) ? "ecn2" : "c41"
        let gamma = args.resolvedGamma(route: route)
        let calibRequest = calibrateRequest(
            args: args, gamma: gamma, rollPath: rollPath, chartArgPath: chartArgPath,
            outArg: outArg, jobsLine: jobsLine, root: root, base: base, packRoot: packRoot)

        let beforeSpec = CalibrationRenderSpec(
            route: route, stock: args.stock, sensor: args.sensor, paper: args.paper,
            before: true, values: nil, basis: "off", gamma: gamma, gain: args.gain,
            exposure: args.exposure,
            greyLift: args.greyLift.map { "GL_" + $0.uppercased() },
            locus: !args.noLocus, crosstalk: args.crosstalk,
            project: root, pack: packRoot)
        let chartCheckPath = PyFile.join(outPath, "chart_check.png")
        let chartCheckAccess = CalibrationEnv.accessPath(chartCheckPath, base: base)

        // chart_check.png (colorchecker_calibration.py:805 write_chart_check):
        // the engine signals the point where the file is written, before
        // the Neutral 5 and light checks, so a failed run leaves it as Python does.
        let writeChartCheck: () throws -> Void = {
            let chartImage = try CalibrationEXR.read(chartAccess)
            let cornerPairs = try parseCornerPairs(args.corners)
            let homography = CalibrationHomography.gridHomography(cornerPairs)
            let geometry = try Imaging.chartCheckGeometry(
                H: homography, width: chartImage.width, height: chartImage.height)
            let subpixels = try Imaging.chartCheckSubpixels(
                pixels: chartImage.pixels, height: chartImage.height, width: chartImage.width,
                geometry: geometry)
            let chartRendered = try CalibrationRender.render(
                beforeSpec, pixels: subpixels.pixels,
                height: subpixels.height, width: subpixels.width)
            let rects = try gridWindows(
                pixels: chartImage.pixels, height: chartImage.height, width: chartImage.width,
                corners: cornerPairs, window: args.window)
            try ensureDirectory(outAccess)
            try Imaging.writeChartCheck(
                path: chartCheckAccess, rendered: chartRendered, width: subpixels.width,
                height: subpixels.height, geometry: geometry, rects: rects)
        }

        context.log(planLine)
        let requestText = encodeRequest(.object(calibRequest))
        let box = JobBox(context: context)
        box.writeChartCheck = writeChartCheck
        var outPointer: UnsafeMutablePointer<CChar>?
        let code = requestText.withCString { requestC in
            withExtendedLifetime(box) {
                sc_calibrate(
                    requestC,
                    progressTrampoline, Unmanaged.passUnretained(box).toOpaque(),
                    cancelTrampoline, context.cContext,
                    &outPointer)
            }
        }
        defer {
            if let pointer = outPointer { sc_free(UnsafeMutableRawPointer(pointer)) }
        }
        if let error = box.chartCheckError {
            box.flushPending()
            throw error
        }
        if code == Int32(SC_ERR_CALIB_CANCELLED) {
            box.flushPending()
            throw JobCancelled()
        }
        if code == Int32(SC_ERR_CALIB_EXCEPTION) {
            box.flushPending()
            let text = ScanCore.lastError()
            if let newline = text.firstIndex(of: "\n") {
                let type = String(text[..<newline])
                let message = String(text[text.index(after: newline)...])
                throw ServiceError(type, message)
            }
            throw ServiceError("RuntimeError", text)
        }
        if code == Int32(SC_ERR_CALIB_VERDICT) {
            box.flushPending()
            throw ServiceError("SystemExit", ScanCore.lastError())
        }
        if code != Int32(SC_OK) {
            box.flushPending()
            throw ScanCore.error(forStatus: code, what: "sc_calibrate")
        }
        guard let pointer = outPointer,
              let value = try? JSONCodec.parse(String(cString: pointer)),
              let output = value.objectValue else {
            box.flushPending()
            throw ServiceError.runtime("sc_calibrate returned no result")
        }

        try context.checkCancelled()
        if !box.chartCheckDone {
            try writeChartCheck()
        }

        if args.previewOnly {
            context.log(nativePathLine(argv: argv, request: request))
            return [
                "out_dir": .string(outDir),
                "exit_code": .int(output["exit_code"]?.intValue ?? 0),
            ]
        }

        // The colour matrices of a C-41 run are fitted by the engine before
        // the report is written; write the files it returned and drop stale
        // matrix and old minilab files.
        var matrixEntries: [(key: String, file: String, data: JSONObject)] = []
        var writtenMatrixFiles = Set<String>()
        if route == "c41" {
            for item in output["matrices"]?.arrayValue ?? [] {
                guard let entry = item.objectValue,
                      let key = entry["key"]?.stringValue,
                      let file = entry["file"]?.stringValue,
                      let text = entry["result_json"]?.stringValue,
                      let parsed = try? JSONCodec.parse(text) else { continue }
                let fitted = try CalibrationColourMatrix.fitResult(
                    parsed, generated: CalibrationEnv.generatedTimestamp())
                let matrixText = JSONCodec.encode(
                    .object(fitted), pretty: true, indent: 1, ensureASCII: true) + "\n"
                try writeFile(bytes: Array(matrixText.utf8),
                              path: PyFile.join(outPath, file), base: base)
                matrixEntries.append((key: key, file: file, data: fitted))
                writtenMatrixFiles.insert(file)
            }
        }

        // roll pass (colorchecker_calibration.py:870)
        var frames: [CalibrationRollFrame] = []
        var mismatches: [JSONObject] = []
        if !args.noRollPass {
            try context.checkCancelled()
            var skip = CalibrationRolls.rollSkip(rollPath: rollPath, base: base)
            let chartArg = CalibrationEnv.argValue(argv, "--chart")
            skip.formUnion(CalibrationRolls.multiRollSkip(
                rollPath: rollPath, chartArg: chartArg, base: base))
            let afterSpec = try rollAfterSpec(
                args: args, route: route, output: output, project: root, packRoot: packRoot,
                base: base, projectSpec: beforeSpec)
            let chartMetaText = try ExrFile.captureMetadata(chartAccess)
            let chartMeta = try CalibrationEXR.metadataValue(chartMetaText)?.objectValue
            let result = try CalibrationRolls.rollPass(
                rollPath: rollPath, outPath: outPath, base: base, skip: skip,
                chartMeta: chartMeta,
                renderBefore: { pixels, height, width in
                    try context.checkCancelled()
                    return try CalibrationRender.render(
                        beforeSpec, pixels: pixels, height: height, width: width)
                },
                renderAfter: { pixels, height, width in
                    try context.checkCancelled()
                    return try CalibrationRender.render(
                        afterSpec, pixels: pixels, height: height, width: width)
                },
                onFrame: { k, n, name in
                    context.log("  (\(k)/\(n)) \(name)")
                    context.count(k, n, name)
                })
            frames = result.frames
            mismatches = result.mismatches
        }

        // The writing block: the "writing" line, report.json,
        // report.html, then the engine's summary and closing lines.
        if !box.pending.isEmpty {
            context.log(box.pending.removeFirst())
        } else {
            context.log(writingLine)
        }
        // The report tables are built after printing this line; a
        // cancel that arrives with the line stops before report.json.
        Thread.sleep(forTimeInterval: 0.01)
        try context.checkCancelled()
        let jobsCount = args.jobs.map { max(1, $0) } ?? CalibrationEnv.defaultJobs().jobs
        let fittedGamma: Double
        if let raw = output["gamma"], raw != .null {
            fittedGamma = (try? PythonValue.float(raw)) ?? args.resolvedGamma(route: route)
        } else {
            fittedGamma = args.resolvedGamma(route: route)
        }
        let targetGamma: Double
        if let raw = output["target_gamma"], raw != .null {
            targetGamma = (try? PythonValue.float(raw)) ?? fittedGamma
        } else {
            targetGamma = fittedGamma
        }
        let matrixFiles = matrixEntries.map { $0.file }
        let reportInputs = CalibrationReportInputs(
            route: route, args: args, output: output, rollPath: rollPath,
            chartPath: chartPath, outPath: outPath, jobs: jobsCount, base: base,
            project: root, packRoot: packRoot, rollMismatch: mismatches,
            rollFrames: frames.map { (name: $0.name, before: $0.before, after: $0.after) },
            fittedGamma: fittedGamma, targetGamma: targetGamma,
            matrixFiles: matrixFiles, environment: environment)
        let reportJSON = try CalibrationReportBuilder.reportJSONObject(reportInputs)
        let reportText = CalibrationReportBuilder.reportJSONText(reportJSON)
        try ensureDirectory(outAccess)
        try writeFile(bytes: Array(reportText.utf8),
                      path: PyFile.join(outPath, "report.json"), base: base)
        try context.checkCancelled()
        let report = CalibrationReport(
            route: route, outDir: outPath, reportJSON: reportJSON, engineOutput: output,
            chartCheckPath: chartCheckAccess,
            rollFrames: frames.map {
                (name: $0.name,
                 before: CalibrationEnv.accessPath($0.before, base: base),
                 after: CalibrationEnv.accessPath($0.after, base: base))
            },
            matrices: matrixEntries.map { entry in
                var wrapper = JSONObject()
                wrapper["key"] = .string(entry.key)
                wrapper["table"] = .string(
                    output["matrices"]?.arrayValue?.first(where: {
                        $0.objectValue?["file"] == .string(entry.file)
                    })?.objectValue?["table"]?.stringValue ?? "")
                wrapper["file"] = .string(entry.file)
                wrapper["result"] = .object(entry.data)
                return .object(wrapper)
            },
            project: root, base: base)
        let html = try reportHTML(report)
        try writeFile(bytes: Array(html.utf8),
                      path: PyFile.join(outPath, "report.html"), base: base)
        try context.checkCancelled()
        for line in box.pending {
            context.log(line)
            try context.checkCancelled()
        }
        box.pending.removeAll()
        context.log("native path: yes")
        let allMatrixFiles = CalibrationColourMatrix.scanners.compactMap {
            CalibrationColourMatrix.files[$0]
        }
        if route == "c41" {
            for name in allMatrixFiles where !writtenMatrixFiles.contains(name) {
                removeStale(outAccess: outAccess, name: name)
            }
        } else {
            for name in allMatrixFiles {
                removeStale(outAccess: outAccess, name: name)
            }
        }
        for name in CalibrationColourMatrix.scanners.compactMap({
            CalibrationColourMatrix.oldFiles[$0]
        }) {
            removeStale(outAccess: outAccess, name: name)
        }
        return [
            "out_dir": .string(outDir),
            "exit_code": .int(output["exit_code"]?.intValue ?? 0),
        ]
    }

    // MARK: - Request encoding

    /// The sc_calibrate request text: JSON with Python's NaN / Infinity tokens
    /// for non-finite option values (argparse accepts nan and inf).
    static func encodeRequest(_ value: JSONValue) -> String {
        switch value {
        case .null: return "null"
        case .bool(let flag): return flag ? "true" : "false"
        case .int(let number): return String(number)
        case .double(let number):
            if number.isNaN { return "NaN" }
            if number.isInfinite { return number > 0 ? "Infinity" : "-Infinity" }
            return JSONCodec.encode(.double(number))
        case .string(let text): return JSONCodec.encode(.string(text))
        case .array(let items):
            return "[" + items.map { encodeRequest($0) }.joined(separator: ",") + "]"
        case .object(let object):
            return "{" + object.pairs.map {
                JSONCodec.encode(.string($0.0)) + ":" + encodeRequest($0.1)
            }.joined(separator: ",") + "}"
        }
    }

    // MARK: - Helpers

    /// colorchecker_calibration.py:1056 parse_corners for the float pairs.
    static func parseCornerPairs(_ tokens: [String]) throws -> [(Double, Double)] {
        var out: [(Double, Double)] = []
        for token in tokens {
            let parts = token.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  let x = PyText.parseFloatString(String(parts[0])),
                  let y = PyText.parseFloatString(String(parts[1])) else {
                throw ServiceError(
                    "SystemExit",
                    "ABORT: corner \(PyText.pythonReprString(token)) is not X,Y")
            }
            out.append((x, y))
        }
        return out
    }

    /// The render_after parameters: the recommended stage's values and its
    /// layer basis (route_c41 stages from the setup pack manifest; route_ecn2
    /// from the stage's basis_label when crosstalk is on).
    private static func rollAfterSpec(
        args: CalibrationWorkerArgs, route: String, output: JSONObject, project: String,
        packRoot: String, base: String, projectSpec beforeSpec: CalibrationRenderSpec
    ) throws -> CalibrationRenderSpec {
        let recommended = output["recommended"]?.objectValue
        let name = recommended?["name"]?.stringValue ?? ""
        let stages = output["stages"]?.arrayValue ?? []
        let values = stages.first(where: { $0["name"]?.stringValue == name })?["values"]
        var basis = "off"
        if route == "ecn2" {
            if args.crosstalk {
                basis = recommended?["basis_label"]?.stringValue == "Layer Basis on" ? "stock" : "off"
            }
        } else {
            let rel = args.sensor + "/" + args.stock + "/setup"
            let folder = CalibrationEnv.findPackDir(
                packRoot, [rel], format: "filmscan.calib.setup", base: base)
            let manifestPath = CalibrationEnv.accessPath(
                PyFile.join(folder, "manifest.json"), base: base)
            guard let manifest = PyFile.readJSONObject(manifestPath),
                  let manifestStages = manifest["stages"]?.arrayValue else {
                throw ServiceError.runtime("setup pack manifest has no stages: \(folder)")
            }
            for stage in manifestStages where stage["name"]?.stringValue == name {
                if let found = stage["basis"]?.stringValue { basis = found }
                break
            }
        }
        var afterGamma = beforeSpec.gamma
        if let raw = output["gamma"], raw != .null,
           let fitted = try? PythonValue.float(raw) {
            afterGamma = fitted
        }
        return CalibrationRenderSpec(
            route: beforeSpec.route, stock: beforeSpec.stock, sensor: beforeSpec.sensor,
            paper: beforeSpec.paper, before: false, values: values, basis: basis,
            gamma: afterGamma, gain: beforeSpec.gain, exposure: beforeSpec.exposure,
            greyLift: beforeSpec.greyLift,
            locus: beforeSpec.locus, crosstalk: beforeSpec.crosstalk,
            project: project, pack: packRoot)
    }

    private static func rectFromJSON(_ value: JSONValue) -> ChartRect {
        let numbers = (value.arrayValue ?? []).map { $0.doubleValue ?? 0 }
        return ChartRect(
            x0: numbers.count > 0 ? numbers[0] : 0,
            y0: numbers.count > 1 ? numbers[1] : 0,
            x1: numbers.count > 2 ? numbers[2] : 0,
            y1: numbers.count > 3 ? numbers[3] : 0)
    }

    /// The grid's 24 patch windows from ScanCore's Grid.
    private static func gridWindows(
        pixels: [Float], height: Int, width: Int, corners: [(Double, Double)], window: Double
    ) throws -> [ChartRect] {
        let flat = corners.flatMap { [$0.0, $0.1] }
        var grid: OpaquePointer?
        let code = flat.withUnsafeBufferPointer { cornerBuffer in
            pixels.withUnsafeBufferPointer { pixelBuffer in
                sc_chart_grid_from_pixels(
                    pixelBuffer.baseAddress, Int32(height), Int32(width),
                    cornerBuffer.baseAddress, window, &grid)
            }
        }
        try ScanCore.check(code, what: "sc_chart_grid_from_pixels")
        defer { if let grid = grid { sc_chart_grid_close(grid) } }
        var statePointer: UnsafeMutablePointer<CChar>?
        let stateCode = sc_chart_grid_state(grid, &statePointer)
        defer {
            if let pointer = statePointer { sc_free(UnsafeMutableRawPointer(pointer)) }
        }
        try ScanCore.check(stateCode, what: "sc_chart_grid_state")
        guard let pointer = statePointer,
              let value = try? JSONCodec.parse(String(cString: pointer)),
              let windows = value["windows"]?.arrayValue else {
            throw ServiceError.runtime("chart grid state has no windows")
        }
        return windows.map(rectFromJSON)
    }

    private static func ensureDirectory(_ path: String) throws {
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        } catch {
            throw ServiceError.os("cannot create directory \(PyText.pythonReprString(path)): \(error)")
        }
    }

    private static func writeFile(bytes: [UInt8], path: String, base: String) throws {
        let access = CalibrationEnv.accessPath(path, base: base)
        do {
            try Data(bytes).write(to: URL(fileURLWithPath: access))
        } catch {
            throw ServiceError.os("cannot write \(PyText.pythonReprString(access)): \(error)")
        }
    }

    /// calibrate_worker._path_line for a run that returned before the fits
    /// (preview_only): no fast-path call was made, so the line is yes only when
    /// the run would not have expected residuals (choices.paper None, or no
    /// --paper argument).
    private static func nativePathLine(argv: [String], request: JSONObject) -> String {
        let expectsResiduals: Bool
        if let choices = request["choices"]?.objectValue, choices["paper"] != nil {
            expectsResiduals = choices["paper"] == .null
        } else {
            expectsResiduals = !argvHasFlag(argv, "--paper")
        }
        return expectsResiduals ? "native path: no" : "native path: yes"
    }

    private static func argvHasFlag(_ argv: [String], _ flag: String) -> Bool {
        argv.contains(flag) || argv.contains(where: { $0.hasPrefix(flag + "=") })
    }

    private static func removeStale(outAccess: String, name: String) {
        let path = PyFile.join(outAccess, name)
        if PyFile.isFile(path) {
            _ = unlink(path)
        }
    }
}
