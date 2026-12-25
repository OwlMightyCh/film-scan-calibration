import Darwin
import Foundation

/// The run stages of CalibrateFlow (run_clicked through
/// retry, cancel, job_ended, progress rows, promotion, Results, clipboard and
/// the open replies). The setup half lives in CalibrateFlow.
public final class LiveCalibrateRunStages: CalibrateRunStages {
    public weak var flow: CalibrateFlow?

    private struct ExistingInfo {
        let newPath: String
        let sourceKey: CalibrateOutputKey
        let gen: Int
    }

    private struct RunOutput {
        let folder: String
        let subfolder: String?
        let target: String
    }

    private struct StagedRun {
        let stagedDir: String
        let target: String
    }

    private var cancelledBanner = false
    private var cancelledStep: (k: Int, n: Int)?
    private var runAsking = false
    private var existingInfo: ExistingInfo?
    private var existingDialogOpen = false
    private var jobRunning = false
    private var jobStarted: Double?
    private var storedRunChoices: JSONObject?
    private var runOutDir: String?
    private var runOutput: RunOutput?
    private var runStaged: StagedRun?
    private var runSteps: [JSONObject] = []
    private var runSession: JSONObject?
    private var lastStep: (k: Int, n: Int, text: String)?
    private var lastCount: (k: Int, n: Int, text: String)?
    private var lastElapsed = 0.0
    private var failureMessage: String?
    private var result: CalibrationResult?
    private var resultExitCode: Int?
    private var resultError: String?
    private var rollImages: [CalibrationRollImageKey: JSONValue] = [:]
    private var missingImages: [CalibrationRollImageKey] = []
    private var pendingRetryRequest: JSONObject?

    private let defaultSubfolder = "colorchecker_calibration"

    public init() {}

    // MARK: - Existing-results question

    public func afterFreshOutput(_ dest: Destination) {
        guard let flow = flow, flow.runPending else { return }
        flow.runPending = false
        if dest.problem != nil {
            flow.applySetup()
            return
        }
        if dest.report {
            askExistingResults()
        } else {
            startRunAfterConfirm(replace: false)
        }
    }

    public func askExistingResults() {
        guard let flow = flow else { return }
        let spec = flow.outputSpec()
        let key = CalibrateOutputKey(folder: spec.folder, subfolder: spec.subfolder)
        flow.nextGen += 1
        let gen = flow.nextGen
        runAsking = true
        flow.applySetup()
        flow.submit({
            CalibrateWork.workNextFreeOutput(folder: spec.folder, subfolder: spec.subfolder)
        }, onDone: { [weak self] newPath in
            guard let self = self, let flow = self.flow, flow.alive,
                  gen == flow.nextGen else { return }
            guard flow.sourceKey() == key else { return }
            self.runAsking = false
            self.showExistingDialog(newPath, sourceKey: key, gen: gen)
        }, onError: { [weak self] _ in
            guard let self = self, let flow = self.flow, flow.alive,
                  gen == flow.nextGen else { return }
            self.runAsking = false
            flow.setupError = "could not check the output folder"
            flow.applySetup()
        })
    }

    private func showExistingDialog(
        _ newPath: String, sourceKey: CalibrateOutputKey, gen: Int
    ) {
        existingInfo = ExistingInfo(newPath: newPath, sourceKey: sourceKey, gen: gen)
        existingDialogOpen = true
        flow?.applySetup()
    }

    public func existingDialog() -> JSONValue? {
        guard let flow = flow, existingDialogOpen, let info = existingInfo else {
            return nil
        }
        let target = flow.outputTarget()
        var out = JSONObject()
        out["title"] = .string("This folder has calibration results")
        out["target"] = .string(
            CalibrateFlow.displayPath(target, home: flow.homeDirectory))
        out["keep_text"] = .string(
            "New results go to \(PyFile.name(info.newPath)).")
        out["replace_text"] = .string(
            "The earlier report and previews are replaced when the new ones are complete.")
        return .object(out)
    }

    public func existingFinished(_ answer: JSONValue?) {
        guard let flow = flow, flow.alive else { return }
        guard existingDialogOpen else { return }
        existingDialogOpen = false
        let info = existingInfo
        existingInfo = nil
        flow.applySetup()
        guard let info = info else { return }
        if info.gen != flow.nextGen || flow.sourceKey() != info.sourceKey {
            return
        }
        if answer == .string("replace") {
            startRunAfterConfirm(replace: true)
        } else if answer == .string("keep_both") {
            applyKeepBoth(info.newPath)
        } else {
            flow.runPending = false
        }
    }

    private func applyKeepBoth(_ newPath: String) {
        guard let flow = flow else { return }
        flow.outputUseSubfolder = true
        flow.outputSubfolder = PyFile.name(newPath)
        flow.invalidateOutput(abortRun: false)
        flow.applySetup()
        flow.runPending = true
        flow.requestOutputCheck(force: true)
    }

    // MARK: - Start

    public func runClicked() {
        guard let flow = flow else { return }
        if flow.pendingRunBuild || jobRunning || flow.runPending || runAsking
            || existingDialogOpen {
            return
        }
        if flow.roll == nil || flow.grid == nil { return }
        flow.runPending = true
        flow.setupError = nil
        flow.reportError = nil
        flow.applySetup()
        flow.requestOutputCheck(force: true)
    }

    private func launchJob(_ request: JSONObject) {
        guard let flow = flow else { return }
        guard let app = flow.appFlow else {
            var payload = JSONObject()
            payload["message"] = .string("no application flow to start the job")
            payload["traceback"] = .null
            jobEnded("failed", .object(payload))
            return
        }
        jobRunning = true
        jobStarted = monotonicSeconds()
        flow.requestState("CALIBRATE_RUNNING")
        do {
            _ = try app.startJob("calibrate", "calibrate_worker", request)
        } catch {
            let message: String
            if let service = error as? ServiceError {
                message = service.message
            } else {
                let info = error.serviceErrorInfo()
                message = info.message.isEmpty ? info.type : info.message
            }
            var payload = JSONObject()
            payload["message"] = .string(message)
            payload["traceback"] = .null
            jobEnded("failed", .object(payload))
        }
    }

    public func startRunAfterConfirm(replace: Bool) {
        guard let flow = flow else { return }
        if flow.pendingRunBuild || jobRunning { return }
        let check = flow.blockerHint()
        if check.blocker != nil || check.hint != nil || flow.grid == nil
            || flow.roll == nil {
            return
        }
        rememberLastStock()
        let choices = flow.currentChoices()
        let spec = flow.outputSpec()
        let target = flow.outputTarget()
        runOutput = RunOutput(
            folder: spec.folder.map { PyFile.pathString($0) } ?? "None",
            subfolder: spec.subfolder, target: target)
        flow.pendingRunBuild = true
        flow.setupError = nil
        flow.reportError = nil
        flow.runGen += 1
        let gen = flow.runGen
        flow.applySetup()
        let rollText = flow.roll ?? ""
        let home = flow.homeDirectory
        flow.submit({
            if replace {
                return try CalibrateWork.workBuildReplaceRun(
                    roll: rollText, data: choices, outDir: target, home: home)
            }
            return try CalibrateWork.workBuildRun(
                roll: rollText, data: choices, outDir: target, runDir: nil, home: home)
        }, onDone: { [weak self] request in
            guard let self = self, let flow = self.flow, flow.alive,
                  gen == flow.runGen else { return }
            flow.pendingRunBuild = false
            self.prepareRunState()
            flow.lastRequest = request
            self.storedRunChoices = dict(request["choices"])
            self.runOutDir = request["out_dir"]?.stringValue
            if let outDir = self.runOutDir, !outDir.isEmpty {
                let outPath = PyFile.pathString(outDir)
                if replace {
                    self.runStaged = StagedRun(
                        stagedDir: CalibrateWork.stagedPath(outPath), target: outPath)
                } else {
                    self.runStaged = nil
                }
            } else {
                self.runStaged = nil
            }
            if let session = request["session"], !session.isNull {
                self.runSession = dict(session)
            } else {
                self.runSession = nil
            }
            self.launchJob(request)
        }, onError: { [weak self] message in
            guard let self = self, let flow = self.flow, flow.alive,
                  gen == flow.runGen else { return }
            flow.pendingRunBuild = false
            flow.setupError = message
            flow.applySetup()
        })
    }

    private func dict(_ value: JSONValue?) -> JSONObject {
        if let object = value?.objectValue { return object }
        return JSONObject()
    }

    // MARK: - Running and outcome

    private func prepareRunState() {
        runSteps = (flow?.stepTitles() ?? []).map { title in
            JSONObject([
                ("title", .string(title)), ("status", .string("pending")),
                ("detail", .string("")), ("frac", .null),
            ])
        }
        lastStep = nil
        lastCount = nil
        lastElapsed = 0.0
        failureMessage = nil
        result = nil
        resultExitCode = nil
        resultError = nil
        rollImages = [:]
        missingImages = []
        cancelledBanner = false
        cancelledStep = nil
    }

    private func ensureRunRows(_ n: Int) {
        let titles = flow?.stepTitles() ?? []
        while runSteps.count < max(7, n) {
            let index = runSteps.count
            let title = index < titles.count ? titles[index] : ""
            runSteps.append(JSONObject([
                ("title", .string(title)), ("status", .string("pending")),
                ("detail", .string("")), ("frac", .null),
            ]))
        }
    }

    private func stepDoneDetail(_ index: Int) -> String {
        guard let flow = flow else { return "" }
        switch index {
        case 0:
            return flow.chartPath.map { PyFile.name($0) } ?? ""
        case 1:
            let left = flow.excluded.count
            let used = max(0, 24 - left)
            return left != 0 ? "\(used) used \u{00B7} \(left) left out" : "\(used) used"
        case 2:
            return flow.light == "P:3200" ? "Tungsten (3200 K)" : "Daylight"
        case 3:
            if flow.isEcn2 {
                return flow.crosstalk ? "S0 to S8" : "S0 to S2"
            }
            let method: String
            if let choices = runChoices(), let raw = choices["method"] {
                method = pythonString(raw)
            } else {
                method = flow.activeMethod()
            }
            return method == "greys" || method == "minilab" ? "S0 to G1" : "S0 to S7"
        default:
            return ""
        }
    }

    public func onStep(_ k: Int, _ n: Int, _ text: String) {
        guard let flow = flow, flow.alive, jobRunning else { return }
        lastStep = (k, n, text)
        lastCount = nil
        ensureRunRows(n)
        let clamped = max(1, min(k, runSteps.count))
        let titles = flow.stepTitles()
        for index in 0..<(clamped - 1) {
            if runSteps[index]["status"] != .string("failed") {
                runSteps[index]["status"] = .string("done")
                if !(runSteps[index]["detail"]?.isTruthy ?? false) {
                    runSteps[index]["detail"] = .string(stepDoneDetail(index))
                }
            }
        }
        runSteps[clamped - 1]["title"] = .string(
            clamped - 1 < titles.count ? titles[clamped - 1] : text)
        runSteps[clamped - 1]["status"] = .string("active")
        runSteps[clamped - 1]["detail"] = .string("")
        runSteps[clamped - 1]["frac"] = .null
        if clamped < runSteps.count {
            for index in clamped..<runSteps.count {
                if runSteps[index]["status"] != .string("failed") {
                    runSteps[index]["status"] = .string("pending")
                    runSteps[index]["detail"] = .string("")
                    runSteps[index]["frac"] = .null
                }
            }
        }
        lastElapsed = sessionElapsed()
        flow.applySetup()
    }

    public func onCount(_ k: Int, _ n: Int, _ text: String) {
        guard let flow = flow, flow.alive, jobRunning else { return }
        lastCount = (k, n, text)
        if let activeIndex = runSteps.firstIndex(where: {
            $0["status"] == .string("active")
        }) {
            if !text.isEmpty {
                runSteps[activeIndex]["detail"] = .string("\(k) of \(n) \u{00B7} \(text)")
            } else {
                runSteps[activeIndex]["detail"] = .string("\(k) of \(n)")
            }
            runSteps[activeIndex]["frac"] = n != 0
                ? .double(Double(k) / Double(n)) : .null
        }
        lastElapsed = sessionElapsed()
        flow.applySetup()
    }

    private func sessionElapsed() -> Double {
        if let started = jobStarted {
            return max(0.0, monotonicSeconds() - started)
        }
        return lastElapsed
    }

    private func discardStagedAsync(_ staged: String) {
        guard let flow = flow else { return }
        flow.pendingStageOps += 1
        let finished: () -> Void = { [weak self] in
            guard let self = self, let flow = self.flow else { return }
            flow.pendingStageOps = max(0, flow.pendingStageOps - 1)
            if self.pendingRetryRequest != nil && flow.pendingStageOps <= 0 {
                self.emitPendingRetry()
            }
        }
        flow.submit({
            CalibrateWork.workDiscardStaging(staged)
        }, onDone: { _ in finished() }, onError: { _ in finished() })
    }

    public func jobEnded(_ outcome: String, _ payload: JSONValue?) {
        guard let flow = flow, flow.alive, jobRunning else { return }
        lastElapsed = sessionElapsed()
        jobStarted = nil
        jobRunning = false
        if outcome == "done" {
            var exitCode = 0
            if let object = payload?.objectValue, let raw = object["exit_code"],
               let parsed = try? PythonValue.int(raw) {
                exitCode = parsed
            }
            var outDir = runOutDir
            if outDir == nil || outDir == "" {
                if let roll = flow.roll {
                    outDir = PyFile.join(roll, defaultSubfolder)
                }
            }
            let target = PyFile.pathString(outDir ?? "None")
            rememberOutput()
            flow.hasReport = true
            result = nil
            resultExitCode = exitCode
            resultError = nil
            if let staged = runStaged {
                flow.stageGen += 1
                let gen = flow.stageGen
                flow.pendingPromote = true
                let session = runSession
                flow.submit({
                    try CalibrateWork.workPromoteStaged(
                        staged: staged.stagedDir, target: staged.target, session: session)
                }, onDone: { [weak self] _ in
                    guard let self = self, let flow = self.flow, flow.alive,
                          gen == flow.stageGen else { return }
                    flow.pendingPromote = false
                    self.runStaged = nil
                    self.runSession = nil
                    self.startReadResult(staged.target, exitCode: exitCode)
                }, onError: { [weak self] message in
                    guard let self = self, let flow = self.flow, flow.alive,
                          gen == flow.stageGen else { return }
                    flow.pendingPromote = false
                    self.resultError = message
                    flow.applySetup()
                })
            } else {
                startReadResult(target, exitCode: exitCode)
            }
            flow.requestState("CALIBRATE_RESULTS")
        } else if outcome == "failed" {
            var message = ""
            if let object = payload?.objectValue {
                if let raw = object["message"], raw.isTruthy {
                    message = pythonString(raw)
                }
            } else if let payload = payload, payload.isTruthy {
                message = pythonString(payload)
            }
            failureMessage = message
            markFailedStep(message)
            result = nil
            if let staged = runStaged {
                discardStagedAsync(staged.stagedDir)
            }
            flow.requestState("CALIBRATE_FAILED")
        } else if outcome == "cancelled" {
            cancelledBanner = true
            if let step = lastStep {
                cancelledStep = (step.k, step.n)
            } else {
                cancelledStep = (1, max(7, runSteps.count))
            }
            if let staged = runStaged {
                discardStagedAsync(staged.stagedDir)
                runStaged = nil
            }
            flow.applySetup()
            flow.requestState("CALIBRATE_SETUP")
        }
    }

    private func rememberLastStock() {
        guard let flow = flow, let key = flow.stockKey else { return }
        flow.settings.lastStock = key
        try? flow.settings.save()
    }

    private func rememberOutput() {
        guard let flow = flow, flow.roll != nil, let output = runOutput else { return }
        guard let roll = flow.roll else { return }
        flow.settings.setCalibrationOutput(
            roll, folder: output.folder, subfolder: output.subfolder)
        try? flow.settings.save()
    }

    private func markFailedStep(_ message: String) {
        let k: Int
        let n: Int
        if let step = lastStep {
            k = step.k
            n = step.n
        } else {
            k = 1
            n = max(7, runSteps.count)
        }
        ensureRunRows(n)
        let clamped = max(1, min(k, runSteps.count))
        for index in 0..<(clamped - 1) {
            if runSteps[index]["status"] != .string("failed") {
                runSteps[index]["status"] = .string("done")
                if !(runSteps[index]["detail"]?.isTruthy ?? false) {
                    runSteps[index]["detail"] = .string(stepDoneDetail(index))
                }
            }
        }
        runSteps[clamped - 1]["status"] = .string("failed")
        if !message.isEmpty {
            runSteps[clamped - 1]["detail"] = .string(message)
        }
        runSteps[clamped - 1]["frac"] = .null
        if clamped < runSteps.count {
            for index in clamped..<runSteps.count {
                if runSteps[index]["status"] != .string("failed") {
                    runSteps[index]["status"] = .string("pending")
                    runSteps[index]["detail"] = .string("")
                    runSteps[index]["frac"] = .null
                }
            }
        }
    }

    // MARK: - Results, retry, cancel, clipboard

    public func showLastResults() {
        guard let flow = flow else { return }
        if flow.roll == nil || flow.pendingRead > 0 { return }
        if !flow.hasReport { return }
        flow.setupError = nil
        flow.reportError = nil
        let outDir = flow.outputTarget()
        readResultAsync(outDir, exitCode: nil, emitResults: true)
    }

    public func retry() {
        guard let flow = flow else { return }
        guard let request = flow.lastRequest else { return }
        prepareRunState()
        pendingRetryRequest = request
        flow.applySetup()
        if flow.pendingStageOps <= 0 {
            emitPendingRetry()
        }
    }

    private func emitPendingRetry() {
        guard let flow = flow, flow.alive, let request = pendingRetryRequest else {
            return
        }
        pendingRetryRequest = nil
        launchJob(request)
    }

    public func cancel() {
        guard let flow = flow, flow.alive else { return }
        if let app = flow.appFlow {
            app.cancelJob()
        }
        flow.requestState("CALIBRATE_SETUP")
    }

    public func runAgain() {
        guard let flow = flow, flow.alive else { return }
        flow.requestState("CALIBRATE_SETUP")
    }

    public func returnToSetup() {
        guard let flow = flow, flow.alive else { return }
        flow.requestState("CALIBRATE_SETUP")
    }

    private func startReadResult(_ outDir: String, exitCode: Int?) {
        readResultAsync(outDir, exitCode: exitCode, emitResults: false)
    }

    private func readResultAsync(
        _ outDir: String, exitCode: Int?, emitResults: Bool
    ) {
        guard let flow = flow else { return }
        flow.resultGen += 1
        let gen = flow.resultGen
        flow.pendingRead = 1
        rollImages = [:]
        missingImages = []
        let link = flow.resultLink
        flow.submit({
            try link.readResult(outDir: outDir)
        }, onDone: { [weak self] value in
            guard let self = self, let flow = self.flow, flow.alive,
                  gen == flow.resultGen else { return }
            flow.pendingRead = 0
            self.result = value
            self.resultExitCode = exitCode
            self.resultError = nil
            flow.reportError = nil
            flow.hasReport = true
            if emitResults {
                flow.requestState("CALIBRATE_RESULTS")
            }
            self.startImageLoads(value)
            flow.applyResults()
        }, onError: { [weak self] message in
            guard let self = self, let flow = self.flow, flow.alive,
                  gen == flow.resultGen else { return }
            flow.pendingRead = 0
            self.result = nil
            self.resultError = message
            if emitResults {
                flow.reportError = message
                flow.applySetup()
            } else {
                flow.applyResults()
            }
        })
    }

    private func startImageLoads(_ value: CalibrationResult) {
        guard let flow = flow else { return }
        flow.imgGen += 1
        let gen = flow.imgGen
        rollImages = [:]
        missingImages = []
        flow.pendingImages = 0
        let pairs = value.rollFrames
        if pairs.isEmpty {
            flow.pendingImages = 0
            return
        }
        let imageFolder = flow.imageFolder
        for (idx, entry) in pairs.enumerated() {
            for (side, path) in [("before", entry.before), ("after", entry.after)] {
                flow.pendingImages += 1
                let key = CalibrationRollImageKey(index: idx, side: side)
                let hint = "roll_\(gen)_\(idx)_\(side)"
                flow.submit({
                    try CalibrateWork.workLoadImage(path: path)
                }, onDone: { [weak self] image in
                    guard let self = self, let flow = self.flow, flow.alive,
                          gen == flow.imgGen else { return }
                    flow.pendingImages = max(0, flow.pendingImages - 1)
                    var ref: ImageRef?
                    do {
                        ref = try Images.imageRef(
                            rgb: image.pixels, width: image.width,
                            height: image.height, nameHint: hint, folder: imageFolder)
                    } catch {
                        ref = nil
                    }
                    if let ref = ref {
                        self.rollImages[key] = .object(ref.jsonObject)
                    } else {
                        self.rollImages[key] = .null
                        self.missingImages.append(key)
                    }
                    flow.applyResults()
                }, onError: { [weak self] _ in
                    guard let self = self, let flow = self.flow, flow.alive,
                          gen == flow.imgGen else { return }
                    flow.pendingImages = max(0, flow.pendingImages - 1)
                    self.rollImages[key] = .null
                    self.missingImages.append(key)
                    flow.applyResults()
                })
            }
        }
    }

    private func emitClipboard(_ text: String) -> JSONObject {
        var payload = JSONObject()
        payload["flow"] = .string("calibrate")
        payload["text"] = .string(text)
        flow?.loop.emit("clipboard", payload)
        var out = JSONObject()
        out["text"] = .string(text)
        return out
    }

    /// The result whose values may be copied: calibrate_flow._nothing_to_copy.
    private var copyableResult: CalibrationResult? {
        guard let value = result else { return nil }
        let blocked = value.flags.contains { flag in
            if case .object(let object) = flag {
                return object["flag"] == .string("SLOPE_LIMIT")
            }
            return false
        }
        return blocked ? nil : value
    }

    public func copyValues() -> JSONObject {
        guard let flow = flow, let value = copyableResult else {
            var out = JSONObject()
            out["text"] = .null
            return out
        }
        return emitClipboard(flow.resultLink.settingsText(result: value, defaults: false))
    }

    public func copyDefaults() -> JSONObject {
        guard let flow = flow, let value = copyableResult else {
            var out = JSONObject()
            out["text"] = .null
            return out
        }
        return emitClipboard(flow.resultLink.settingsText(result: value, defaults: true))
    }

    public func copyFromShortcut() -> JSONObject {
        guard let value = copyableResult else {
            var out = JSONObject()
            out["text"] = .null
            return out
        }
        if value.noImprovement {
            return copyDefaults()
        }
        return copyValues()
    }

    public func openReport() -> JSONObject {
        guard let value = result else {
            var out = JSONObject()
            out["opened"] = .bool(false)
            return out
        }
        return openPath(value.reportPath)
    }

    private func openPath(_ path: String) -> JSONObject {
        do {
            try CalibrateOpen.perform(["open", path])
            var out = JSONObject()
            out["opened"] = .bool(true)
            out["path"] = .string(path)
            return out
        } catch {
            return failureReply("opened", error)
        }
    }

    private func revealPath(_ path: String) -> JSONObject {
        do {
            try CalibrateOpen.perform(["open", "-R", path])
            var out = JSONObject()
            out["revealed"] = .bool(true)
            out["path"] = .string(path)
            return out
        } catch {
            return failureReply("revealed", error)
        }
    }

    private func failureReply(_ key: String, _ error: Error) -> JSONObject {
        let message: String
        if let service = error as? ServiceError {
            message = service.message
        } else {
            let info = error.serviceErrorInfo()
            message = info.message.isEmpty ? info.type : info.message
        }
        var out = JSONObject()
        out[key] = .bool(false)
        out["error"] = .string(message)
        return out
    }

    public func revealReport() -> JSONObject {
        guard let value = result else {
            var out = JSONObject()
            out["revealed"] = .bool(false)
            return out
        }
        let path = value.reportPath
        let target = PyFile.exists(path) ? path : PyPath.parent(path)
        return revealPath(target)
    }

    public func revealRoll() -> JSONObject {
        guard let flow = flow, let folder = flow.roll, !folder.isEmpty else {
            var out = JSONObject()
            out["revealed"] = .bool(false)
            return out
        }
        return revealPath(folder)
    }

    public func copyLog() -> JSONObject {
        let text = flow?.appFlow?.logText("calibrate") ?? ""
        return emitClipboard(text)
    }

    // MARK: - Snapshot and lifecycle queries

    public func runRows() -> [JSONValue] {
        runSteps.map { row in
            .object(JSONObject(row.pairs))
        }
    }

    public func runStep() -> JSONValue? {
        guard let step = lastStep else { return nil }
        return .array([.int(step.k), .int(step.n), .string(step.text)])
    }

    public func runCount() -> JSONValue? {
        guard let count = lastCount else { return nil }
        return .array([.int(count.k), .int(count.n), .string(count.text)])
    }

    public func elapsed() -> Double {
        lastElapsed
    }

    public func jobActive() -> Bool {
        jobRunning
    }

    public func failureInfo(
        summary: JSONObject, rollName: String, folder: String?, chartFrame: String
    ) -> JSONObject {
        let k: Int
        let n: Int
        let stepText: String
        if let step = lastStep {
            k = step.k
            n = step.n
            stepText = step.text
        } else {
            k = 1
            n = max(7, runSteps.count)
            stepText = ""
        }
        let rows: JSONValue = runSteps.isEmpty
            ? .null
            : .array(runSteps.map { .object(JSONObject($0.pairs)) })
        var out = JSONObject()
        out["roll_name"] = .string(rollName)
        out["stock_text"] = summary["stock_text"] ?? .string("")
        out["folder"] = folder.map { .string($0) } ?? .null
        out["chart_frame"] = .string(chartFrame)
        out["k"] = .int(k)
        out["n"] = .int(n)
        out["step_text"] = .string(stepText)
        out["failure_message"] = .string(failureMessage ?? "")
        out["rows"] = rows
        out["elapsed"] = .double(lastElapsed)
        return out
    }

    public func resultsDict(summary: JSONObject, reportError: String?) throws -> JSONObject {
        guard let flow = flow else { return JSONObject() }
        if let value = result {
            return try flow.resultLink.resultsModel(
                result: value, exitCode: resultExitCode, summary: summary,
                rollImages: rollImages)
        }
        var data = try flow.resultLink.loadingResults(summary: summary, error: resultError)
        data["report_error"] = reportError.map { .string($0) } ?? .null
        return data
    }

    public func cancelled() -> Bool {
        cancelledBanner
    }

    public func cancelStep() -> JSONValue? {
        guard let step = cancelledStep else { return nil }
        return .array([.int(step.k), .int(step.n)])
    }

    public func outputLocked() -> Bool {
        guard let flow = flow else { return false }
        return flow.pendingRunBuild || runAsking || existingDialogOpen || jobRunning
            || flow.pendingPromote
    }

    public func refreshBlocked() -> Bool {
        guard let flow = flow else { return false }
        return jobRunning || flow.pendingRunBuild || flow.runPending || runAsking
            || existingDialogOpen
    }

    public func isBusy() -> Bool {
        guard let flow = flow else { return false }
        return flow.pendingRunBuild || flow.pendingRead > 0 || flow.pendingImages > 0
            || flow.pendingPromote || flow.pendingStageOps > 0 || runAsking
            || existingDialogOpen
    }

    public func runChoices() -> JSONObject? {
        guard let flow = flow else { return nil }
        var choices: JSONObject
        if let stored = storedRunChoices, !stored.isEmpty {
            choices = stored
        } else {
            choices = flow.currentChoices()
        }
        if let token = result?.lightToken, !token.isEmpty {
            choices["light"] = .string(token)
        }
        return choices
    }

    public func runOutputTarget() -> String? {
        runOutput?.target
    }

    public func resultMethod() -> String? {
        result?.method
    }

    public func currentResult() -> CalibrationResult? {
        result
    }

    public func updateResult(_ value: CalibrationResult) {
        result = value
    }

    public func abortPendingRun() {
        flow?.runPending = false
    }

    public func resetRollState() {
        guard let flow = flow else { return }
        flow.pendingRead = 0
        flow.pendingImages = 0
        flow.pendingRunBuild = false
        flow.pendingPromote = false
        pendingRetryRequest = nil
        cancelledBanner = false
        cancelledStep = nil
        runAsking = false
        existingInfo = nil
        existingDialogOpen = false
        jobRunning = false
        jobStarted = nil
        flow.lastRequest = nil
        storedRunChoices = nil
        runOutDir = nil
        runOutput = nil
        runStaged = nil
        runSteps = []
        lastStep = nil
        lastCount = nil
        lastElapsed = 0.0
        failureMessage = nil
        result = nil
        resultExitCode = nil
        resultError = nil
        rollImages = [:]
        missingImages = []
        flow.runPending = false
    }

    public func shutdown() {
        existingDialogOpen = false
        existingInfo = nil
        rollImages = [:]
        result = nil
    }
}

/// The program the Calibration flow starts through `open` (open_report,
/// reveal_report, reveal_roll). The default looks `open` up in PATH; tests
/// replace `runner` so no Finder window opens.
public enum CalibrateOpen {
    public static var runner: ([String]) throws -> Void = { arguments in
        try launch(arguments)
    }

    public static func perform(_ arguments: [String]) throws {
        try runner(arguments)
    }

    /// Resolves the program through PATH like execvp.
    public static func resolve(
        _ name: String,
        path: String? = ProcessInfo.processInfo.environment["PATH"]
    ) -> String? {
        guard let path = path else { return nil }
        for folder in path.split(separator: ":", omittingEmptySubsequences: false) {
            let base = folder.isEmpty ? "." : String(folder)
            let candidate = base.hasSuffix("/") ? base + name : base + "/" + name
            if access(candidate, X_OK) == 0 {
                var info = stat()
                if candidate.withCString({ stat($0, &info) }) == 0,
                   (info.st_mode & S_IFMT) != S_IFDIR {
                    return candidate
                }
            }
        }
        return nil
    }

    private static func launch(_ arguments: [String]) throws {
        guard let program = resolve(arguments.first ?? "open") else {
            throw ServiceError.os(
                "[Errno 2] No such file or directory: \(PyText.pythonReprString(arguments.first ?? "open"))")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = Array(arguments.dropFirst())
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw ServiceError.os("\(error)")
        }
    }
}
