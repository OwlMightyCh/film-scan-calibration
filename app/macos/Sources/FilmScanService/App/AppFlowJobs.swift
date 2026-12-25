import Darwin
import Foundation

/// Job end, failure output state and cleanup, quit and shutdown.
extension AppFlow {
    // MARK: - Job end (JobListener.onEnded)

    public func onEnded(_ outcome: JobOutcome, _ payload: JSONObject?) {
        handleEnded(outcome: outcome.rawValue, payload: payload)
    }

    func handleEnded(outcome: String, payload: JSONObject?) {
        if closing { return }
        job = nil
        lastOutcome = outcome
        lastResult = payload.map { .object($0) }
        if outcome == "failed", let payload = payload {
            if let message = payload["message"], message.isTruthy {
                appendLog(pythonString(message), flowName: logOwner())
            }
        }
        if jobKind == "conversion" {
            jobElapsed = elapsed()
        }
        if (outcome == "failed" || outcome == "cancelled") && jobKind == "conversion" {
            cleanupFailedOutput()
        }
        if quitAfterCancel {
            routeJobEnded("calibrate", outcome, payload)
            if jobKind == "conversion" {
                routeJobEnded("convert", outcome, payload)
            }
            finishQuit()
            return
        }
        if let next = pendingStart {
            pendingStart = nil
            startPending(next, after: outcome, payload: payload)
            return
        }
        let state = machine.state
        let convertJob = jobKind == "conversion"
        if outcome == "failed" {
            closeExposureDialog()
            if convertJob {
                var message = ""
                var tracebackText: JSONValue?
                if let payload = payload {
                    if let raw = payload["message"], raw.isTruthy {
                        message = pythonString(raw)
                    }
                    tracebackText = nonNull(payload["traceback"])
                }
                var failedLabel = parseFailedFrame(message, lines: lines)
                if failedLabel == nil, let bakeFailed = progress.bakeFailed,
                   !bakeFailed.isEmpty {
                    failedLabel = "\(bakeFailed).exr"
                }
                let output = failureOutputState(jobOutputFolder)
                var base = JSONObject()
                base["message"] = .string(message)
                base["traceback"] = tracebackText ?? .null
                base["failed_label"] = .stringOrNull(failedLabel)
                base["failed_state"] = .string(state.rawValue)
                base["previous_dir"] = .stringOrNull(previousDir)
                base["out_dir"] = .stringOrNull(jobOutputFolder)
                base["out_dir_existed"] = .bool(jobOutputExisted)
                base["staged_count"] = .int(progress.stagedCount())
                base["output_statement"] = output["statement"] ?? .string("")
                base["output_status"] = output["status"] ?? .string("")
                base["elapsed"] = .doubleOrNull(jobElapsed)
                failure = enrichFailure(base, failedState: state.rawValue)
                approveAsk = nil
                currentAsk = nil
                currentAskId = nil
                if state == .CONVERT_BAKING {
                    do {
                        try machine.fire(.frame_error)
                    } catch {
                        machine.enter(.CONVERT_FAILED)
                    }
                } else if state == .CONVERT_MERGING_ANCHORS {
                    do {
                        try machine.fire(.error)
                    } catch {
                        machine.enter(.CONVERT_FAILED)
                    }
                } else {
                    machine.enter(.CONVERT_FAILED)
                }
                routeJobEnded("calibrate", outcome, payload)
                routeJobEnded("convert", outcome, payload)
                publish()
                return
            }
            if ACTIVE_STATES.contains(state) {
                if state == .CALIBRATE_RUNNING {
                    do {
                        try machine.fire(.error)
                    } catch {
                        machine.enter(.CALIBRATE_FAILED)
                    }
                } else {
                    machine.enter(.CALIBRATE_FAILED)
                }
            }
            routeJobEnded("calibrate", outcome, payload)
            publish()
            return
        }
        if outcome == "done" {
            if convertJob {
                result = payload ?? JSONObject()
                if let out = jobOutputFolder {
                    activeRollFolder = out
                    rollFolder = out
                }
            }
            if state == .CONVERT_BAKING {
                _ = try? machine.fire(.all_frames_ok)
                recordFinishedConversion()
                invalidateRolls()
            } else if state == .CONVERT_MERGING_ANCHORS {
                _ = try? machine.fire(.anchors_ready)
            } else if convertJob && !ACTIVE_STATES.contains(state) {
                recordFinishedConversion()
                invalidateRolls()
                showCancelledBanner("Too late to cancel \u{00B7} Roll written")
            } else if state == .CALIBRATE_RUNNING {
                _ = try? machine.fire(.done)
                recordFinishedCalibration()
                invalidateRolls()
            }
            routeJobEnded("calibrate", outcome, payload)
            if convertJob {
                routeJobEnded("convert", outcome, payload)
            }
            publish()
            return
        }
        if outcome == "cancelled" {
            if ACTIVE_STATES.contains(state) {
                closeExposureDialog()
                cancelCurrentJobToSetup()
            }
            if convertJob && (convertLoaded || machine.state == .CONVERT_SETUP) {
                var detail: String?
                if previousDir != nil {
                    detail = failureOutputState(jobOutputFolder)["statement"]?.stringValue
                } else if let out = jobOutputFolder {
                    if PyFile.isDirectory(out) {
                        detail = "Nothing in \(ConvertText.displayPath(out)) was changed."
                    } else if !jobOutputExisted {
                        detail = "The output folder \(ConvertText.displayPath(out)) was not "
                            + "created. Nothing was written."
                    } else {
                        detail = "Nothing in \(ConvertText.displayPath(out)) was changed."
                    }
                }
                if let detail = detail {
                    showCancelledBanner(previousDir != nil ? detail : nil)
                }
            }
            routeJobEnded("calibrate", outcome, payload)
            if convertJob {
                routeJobEnded("convert", outcome, payload)
            }
            publish()
        }
    }

    /// Runs the start that waited for a cancelled job. The other flow still learns that
    /// its job ended; the starting flow has already moved on to the new job.
    private func startPending(_ next: PendingStart, after outcome: String,
                              payload: JSONObject?) {
        let endedConversion = jobKind == "conversion"
        if outcome == "done" && endedConversion {
            result = payload ?? JSONObject()
            recordFinishedConversion()
            invalidateRolls()
        }
        let startsConversion = AppFlow.isConversion(next.flowName)
        if endedConversion != startsConversion {
            routeJobEnded(endedConversion ? "convert" : "calibrate", outcome, payload)
        }
        do {
            _ = try startJobValue(flowName: next.flowName, module: next.module,
                                  request: next.request)
        } catch {
            jobKind = startsConversion ? "conversion" : "calibration"
            handleEnded(outcome: "failed", payload: ["message": .string(errorMessage(error))])
        }
    }

    // MARK: - Failure output state and cleanup

    func removeTree(_ path: String) {
        var info = stat()
        let status = path.withCString { lstat($0, &info) }
        guard status == 0 else { return }
        let mode = info.st_mode & S_IFMT
        if mode == S_IFDIR {
            for name in PyFile.entries(path) ?? [] {
                removeTree(PyFile.join(path, name))
            }
            _ = path.withCString { rmdir($0) }
        } else {
            _ = path.withCString { unlink($0) }
        }
    }

    func cleanupFailedOutput() {
        let out = jobOutputFolder
        previousDir = nil
        guard let out = out else { return }
        guard PyFile.isDirectory(out) else { return }
        guard let names = PyFile.entries(out) else { return }
        let previousNames = PyFile.sorted(names.filter { name in
            name.hasPrefix(".previous-") && PyFile.isDirectory(PyFile.join(out, name))
        })
        if let first = previousNames.first {
            previousDir = PyFile.join(out, first)
            return
        }
        for name in names {
            let path = PyFile.join(out, name)
            if PyFile.isDirectory(path)
                && (name.hasPrefix(".anchor-") || name.hasPrefix(".export-"))
                && !jobOutputHiddenBefore.contains(name) {
                removeTree(path)
            }
        }
        if !jobOutputExisted {
            _ = out.withCString { rmdir($0) }
        }
    }

    func failureOutputState(_ out: String?) -> JSONObject {
        func make(_ statement: String, _ status: String) -> JSONObject {
            var object = JSONObject()
            object["statement"] = .string(statement)
            object["status"] = .string(status)
            return object
        }
        let staged = progress.stagedCount()
        if let previousDir = previousDir {
            let sentence = "The previous files are in \(ConvertText.displayPath(previousDir)). "
                + "The new roll was interrupted while it replaced them."
            return make(sentence, "Interrupted")
        }
        guard let out = out else { return make("", "") }
        let shown = ConvertText.displayPath(out)
        let existed = jobOutputExisted
        if PyFile.exists(out) && !PyFile.isDirectory(out) {
            return make("\(shown) exists and is not a folder; no output files "
                + "were written.", "Not a folder")
        }
        if PyFile.isDirectory(out) {
            let entries = PyFile.sorted(PyFile.entries(out) ?? [])
            let hidden = entries.filter {
                $0.hasPrefix(".anchor-") || $0.hasPrefix(".export-")
            }
            if existed && hidden.isEmpty {
                let sentence: String
                if staged > 0 {
                    if staged == 1 {
                        sentence = "Nothing in \(shown) was changed. The 1 staged "
                            + "frame was discarded and any previous files remain as "
                            + "they were."
                    } else {
                        sentence = "Nothing in \(shown) was changed. All \(staged) "
                            + "staged frames were discarded and any previous files "
                            + "remain as they were."
                    }
                } else {
                    sentence = "Nothing in \(shown) was changed. No frames were "
                        + "staged and any previous files remain as they were."
                }
                return make(sentence, "Unchanged")
            }
            if !entries.isEmpty {
                return make("The output folder \(shown) still exists and holds: "
                    + entries.joined(separator: ", ") + ".", "Contains files")
            }
            return make("The output folder \(shown) exists and is empty.", "Not created")
        }
        if existed {
            return make("The output folder \(shown) no longer exists.", "Removed")
        }
        let sentence: String
        if staged > 0 {
            if staged == 1 {
                sentence = "The output folder \(shown) was not created; no output "
                    + "files were written. The 1 staged frame was discarded."
            } else {
                sentence = "The output folder \(shown) was not created; no output "
                    + "files were written. All \(staged) staged frames were discarded."
            }
        } else {
            sentence = "The output folder \(shown) was not created; no output files "
                + "were written."
        }
        return make(sentence, "Not created")
    }

    func enrichFailure(_ failure: JSONObject, failedState: String) -> JSONObject {
        var result = failure
        let rawMessage: String
        if let message = result["message"], message.isTruthy {
            rawMessage = pythonString(message)
        } else {
            rawMessage = ""
        }
        var failedLabel: String? = result["failed_label"]?.stringValue
        if failedLabel == nil || failedLabel!.isEmpty {
            failedLabel = parseFailedFrame(rawMessage, lines: lines)
        }
        result["failed_label"] = .stringOrNull(failedLabel)
        let stripped = AppFlow.stripFailedFrameLine(rawMessage)
        let (folderChanged, foundFile) = AppFlow.folderChangedFile(rawMessage, lines: lines)
        let changedFile = foundFile ?? "A file"
        let heading: String
        let detail: String
        if folderChanged {
            heading = "The output folder changed during the conversion"
            detail = "\(changedFile) appeared in the folder after you pressed "
                + "Start. No existing file was changed."
        } else if let failedLabel = failedLabel, !failedLabel.isEmpty {
            heading = "\(failedLabel) failed"
            detail = stripped
        } else {
            heading = "Conversion failed"
            detail = stripped
        }
        let doneFrames = progress.bakeFramesDone()
        var failedFrame: Int?
        if let failedLabel = failedLabel, failedLabel.hasSuffix(".exr") {
            let stem = String(failedLabel.dropLast(4))
            if !stem.isEmpty, stem.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }) {
                failedFrame = Int(stem)
            }
        }
        var total = max(conversionFrameCount, doneFrames.max() ?? 0, failedFrame ?? 0)
        if total == 0 {
            total = max(0, progress.bakeCounts.1)
        }
        let bakeStage: Bool
        if !failedState.isEmpty {
            bakeStage = failedState == "CONVERT_BAKING"
        } else {
            bakeStage = progress.phase == "bake" || !progress.bakeOrder.isEmpty
                || progress.bakeCounts.0 != 0
        }
        let approveStage = failedState == "CONVERT_APPROVE"
        let finalBakeStage = folderChanged && !bakeStage && doneFrames.isEmpty
            ? true : bakeStage
        let step = finalBakeStage ? 3 : (approveStage ? 2 : 1)
        let outputValue: String
        if folderChanged {
            outputValue = "Unchanged"
        } else if let status = result["output_status"]?.stringValue, !status.isEmpty {
            outputValue = status
        } else {
            outputValue = "Unchanged"
        }
        result["display_message"] = .string(stripped)
        result["folder_changed"] = .bool(folderChanged)
        result["changed_file"] = .string(changedFile)
        result["heading"] = .string(heading)
        result["detail"] = .string(detail)
        result["bake_stage"] = .bool(finalBakeStage)
        result["approve_stage"] = .bool(approveStage)
        result["failed_step"] = .int(step)
        result["done_frames"] = .array(doneFrames.sorted().map { .int($0) })
        result["failed_frame"] = .intOrNull(failedFrame)
        result["total"] = .int(total)
        result["output_value"] = .string(outputValue)
        return result
    }

    static let frameLineRegex: NSRegularExpression = {
        try! NSRegularExpression(pattern: #"\n+Failed frame: \d+\.exr\s*\z"#)
    }()

    static let fileInMessageRegex: NSRegularExpression = {
        try! NSRegularExpression(pattern: #"([A-Za-z0-9_.\-]+\.(?:exr|json))"#,
                                 options: [.caseInsensitive])
    }()

    static func stripFailedFrameLine(_ message: String) -> String {
        let ns = message as NSString
        guard let match = frameLineRegex.firstMatch(
            in: message, options: [], range: NSRange(location: 0, length: ns.length))
        else { return message }
        return ns.replacingCharacters(in: match.range, with: "")
    }

    static func folderChangedFile(_ message: String, lines: [String]) -> (Bool, String?) {
        var texts = [message]
        texts.append(contentsOf: lines)
        for text in texts {
            let low = text.lowercased()
            if folderChangedWords.contains(where: { low.contains($0) }) {
                let ns = text as NSString
                if let match = fileInMessageRegex.firstMatch(
                    in: text, options: [],
                    range: NSRange(location: 0, length: ns.length)),
                   match.numberOfRanges > 1 {
                    return (true, ns.substring(with: match.range(at: 1)))
                }
                return (true, nil)
            }
        }
        return (false, nil)
    }

    // MARK: - Quit

    public func cancelJobAndQuit() {
        quitAfterCancel = true
        closeExposureDialog()
        if job != nil {
            cancelJob()
        } else {
            finishQuit()
        }
    }

    func finishQuit() {
        if finishedQuit { return }
        finishedQuit = true
        quitAfterCancel = false
        emit("quit")
        publish()
    }

    public func shutdown() {
        closing = true
        let activeJob = job
        job = nil
        if let activeJob = activeJob {
            activeJob.cancel()
            let deadline = monotonicSeconds() + 15.0
            while activeJob.isRunning && monotonicSeconds() < deadline {
                usleep(50_000)
            }
        }
        calibrateLink?.shutdown()
        convertLink?.shutdown()
    }
}
