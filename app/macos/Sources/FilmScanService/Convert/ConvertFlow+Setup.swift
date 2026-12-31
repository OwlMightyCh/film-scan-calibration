import CScanCore
import Foundation

extension ConvertFlow {
    // MARK: - Folder load, preflight, exposures, roll validation

    public func openFolder(_ folder: String) {
        loadFolderRaw(.string(folder))
    }

    func loadFolderRaw(_ value: JSONValue?) {
        let text = value.map { pythonString($0) } ?? "None"
        folder = PyPath.posixPathString(PyPath.expandUser(text))
        folderSerial += 1
        checkGen += 1
        rollGen += 1
        exifGen += 1
        outputGen += 1
        startGen += 1
        conflictGen += 1
        cancelOutputTimer()
        outputPendingGen = nil

        preflight = nil
        checkError = nil
        preflightLoading = false
        keepRoles = false
        exposureChecks = nil
        exposureFolder = nil
        exposureKey = nil
        exposurePending = false
        let rememberedFamily = settings.lastFilmFamily
        family = (rememberedFamily == "negative" || rememberedFamily == "reversal")
            ? rememberedFamily : nil
        rollText = ConvertText.pathName(folder ?? "")
        rollProblem = nil
        rollChecking = false
        selectedKey = nil
        frameGroups = []
        combinedChecks = []
        warningKeys = []
        exifPendingKeys = []
        startEnabled = false
        startWaiting = false
        conflictsPending = false
        conflictRequest = nil
        orientation = Orientation()
        flatPref = nil
        flatPrefSet = false
        flatsArg = nil
        outputFresh = false
        outputResult = nil
        outputFolderErr = ""
        outputSubErr = ""
        outputBlocker = ""
        folderCustomised = false
        subfolderFollowsName = true
        cancelBanner = nil

        if let rememberedMode = settings.lastScanMode,
           ConvertConstants.validScanModes.contains(rememberedMode) {
            model.mode = rememberedMode
        } else {
            model.mode = "pixelshift"
        }
        model.clear()
        resetPictures()
        stages.resetForFolder(flow: self)

        let libDisplay = ConvertText.displayPath(settings.library)
        libraryDefaultDisplay = libDisplay
        outputFolder = libDisplay
        outputSubfolder = ConvertText.pathName(folder ?? "")
        outputUseSubfolder = true
        updateFooter()
        submitCheckFolder(flatsArg: nil, modeArg: modeArg(), longSet: model.longSet)
        submitRollValidation()
        submitOutputCheck()
        publish()
    }

    private func submitCheckFolder(
        flatsArg: FlatsArgument?, modeArg: String, longSet: Bool
    ) {
        checkGen += 1
        let gen = checkGen
        let sent = flatsArg ?? .none
        self.flatsArg = sent
        preflightLoading = true
        checkError = nil
        updateFooter()
        publish()
        let folderValue = folder ?? "None"
        ctx.loop.submit({
            try self.workCheckFolder(folderValue, modeArg, sent, longSet)
        }, onDone: { [weak self] result in
            guard let self = self, self.alive, gen == self.checkGen else { return }
            self.preflight = result
            self.checkError = nil
            self.preflightLoading = false
            self.onPreflightResult()
        }, onError: { [weak self] message in
            guard let self = self, self.alive, gen == self.checkGen else { return }
            self.preflight = nil
            self.checkError = message
            self.preflightLoading = false
            self.onPreflightResult()
        })
    }

    func onPreflightResult() {
        let keep = keepRoles
        keepRoles = true
        var pf = preflight
        if let current = pf, current.sets.isEmpty,
           let sent = flatsArg, case .last = sent {
            let codes = Set(current.checks.map(\.code))
            if codes.contains("flats_too_few") && current.files.count >= 3 {
                let lastThree = Array(current.files.suffix(3))
                pf = Preflight(
                    files: current.files, frames: current.frames, flats: nil,
                    checks: current.checks,
                    sets: [CaptureSet(files: lastThree, flat: true, frame: nil)])
            }
        }
        if let pf = pf {
            model.applyPreflight(pf, keepRoles: keep)
        } else {
            model.clear()
        }
        if !model.filesByKey.isEmpty {
            flatPref = model.flat
            flatPrefSet = true
        }
        if selectedKey == nil || model.filesByKey[selectedKey!] == nil {
            var first = model.keyForFrame(1)
            if first == nil && !model.order.isEmpty {
                first = model.order[0]
            }
            selectedKey = first
        }
        frameGroups = model.frameKeys().map { model.files($0) }
        combinedChecks = mergeChecks()
        updateWarningKeys()
        requestExifForSelected()
        updateFooter()
        publish()

        if let current = preflight, !exposurePending, !current.files.isEmpty,
           exposureKey != exposureSignature(current) {
            submitExposures(current)
        }
        pumpPictures()
    }

    func submitExposures(_ pf: Preflight) {
        let serial = folderSerial
        guard let signature = exposureSignature(pf) else { return }
        exposurePending = true
        updateFooter()
        publish()
        let settle: ([Check]) -> Void = { [weak self] checks in
            guard let self = self else { return }
            self.exposurePending = false
            self.exposureFolder = self.folder
            self.exposureKey = signature
            self.exposureChecks = checks
            if let current = self.preflight, !current.files.isEmpty,
               !self.preflightLoading,
               self.exposureSignature(current) != signature {
                self.submitExposures(current)
                return
            }
            self.refreshAfterChecks()
        }
        ctx.loop.submit({
            try self.workCheckExposures(pf)
        }, onDone: { [weak self] result in
            guard let self = self, self.alive, serial == self.folderSerial else { return }
            settle(result)
        }, onError: { [weak self] message in
            guard let self = self, self.alive, serial == self.folderSerial else { return }
            settle([Check(level: "warning", code: "exposures_error", text: message)])
        })
    }

    func submitRollValidation() {
        rollGen += 1
        let gen = rollGen
        let name = rollText
        rollChecking = true
        rollProblem = nil
        updateFooter()
        publish()
        ctx.loop.submit({
            self.workRollProblem(name)
        }, onDone: { [weak self] problem in
            guard let self = self, self.alive, gen == self.rollGen else { return }
            self.rollChecking = false
            self.rollProblem = problem
            self.updateFooter()
            self.publish()
        }, onError: { [weak self] message in
            guard let self = self, self.alive, gen == self.rollGen else { return }
            self.rollChecking = false
            self.rollProblem = message
            self.updateFooter()
            self.publish()
        })
    }

    func requestExifForSelected() {
        guard let selected = selectedKey, model.filesByKey[selected] != nil else {
            return
        }
        let files = model.files(selected)
        let key = files
        if exifCache[key] != nil { return }
        if exifPendingKeys.contains(key) { return }
        exifPendingKeys.insert(key)
        ctx.loop.submit({
            try self.workFrameExif(files)
        }, onDone: { [weak self] records in
            guard let self = self, self.alive else { return }
            self.exifPendingKeys.remove(key)
            self.exifCache[key] = .array(records.map { .object($0) })
            self.publish()
        }, onError: { [weak self] _ in
            guard let self = self, self.alive else { return }
            self.exifPendingKeys.remove(key)
            self.exifCache[key] = .array([])
            self.publish()
        })
    }

    // MARK: - Setup actions

    public func setFamily(_ raw: JSONValue?) -> Bool {
        var result: String?
        if let raw = raw {
            switch raw {
            case .int(let number):
                result = number == 0 ? "negative" : "reversal"
            case .string(let text):
                if text == "negative" || text == "reversal" { result = text }
            default:
                result = nil
            }
        }
        guard let family = result else { return false }
        self.family = family
        updateFooter()
        publish()
        return true
    }

    public func setRoll(_ raw: JSONValue?) -> Bool {
        let text = raw.map { pythonString($0) } ?? ""
        rollText = text
        if subfolderFollowsName {
            outputSubfolder = text
            onOutputChanged(immediate: false)
        }
        submitRollValidation()
        publish()
        return true
    }

    public func setScanMode(_ raw: JSONValue?) -> Bool {
        guard let raw = raw, case .string(let mode) = raw,
              ConvertConstants.validScanModes.contains(mode),
              mode != model.mode else {
            return false
        }
        changeMode(mode)
        return true
    }

    func changeMode(_ newMode: String) {
        let newLong = newMode == "pixelshift_long"
        let pref = flatPrefSet ? flatPref : nil
        var flats: FlatsArgument? = nil
        if let pref = pref {
            let files = model.filesByKey[pref] != nil ? model.files(pref) : []
            if files.count == 3 && (!newLong || model.isLast(pref)) {
                flats = .paths(files)
            } else {
                flats = nil
            }
        }
        model.mode = newMode
        keepRoles = true
        resetPictures()
        updateFooter()
        submitCheckFolder(flatsArg: flats, modeArg: modeArg(), longSet: newLong)
        publish()
    }

    public func setOrientation(_ mirror: JSONValue?, _ turns: JSONValue?) -> Bool {
        var mirrorValue = mirror
        var turnsValue = turns
        if let raw = mirrorValue, case .object(let data) = raw {
            mirrorValue = normalizedNone(data["mirror"])
            turnsValue = normalizedNone(data["turns"])
        } else if mirrorValue?.isNull == true {
            mirrorValue = nil
        }
        if turnsValue?.isNull == true { turnsValue = nil }
        if mirrorValue == nil && turnsValue == nil { return false }
        let mirrorBool: Bool
        if let value = mirrorValue {
            mirrorBool = value.isTruthy
        } else {
            mirrorBool = orientation.mirror
        }
        let turnsInt: Int
        if let value = turnsValue {
            guard let modulo = ConvertText.intModulo4(value) else { return false }
            turnsInt = modulo
        } else {
            turnsInt = orientation.turns
        }
        let value = Orientation(mirror: mirrorBool, turns: turnsInt)
        if value == orientation { return false }
        orientation = value
        updatePictureContext()
        publish()
        pumpPictures()
        return true
    }

    private func normalizedNone(_ value: JSONValue?) -> JSONValue? {
        guard let value = value, !value.isNull else { return nil }
        return value
    }

    private func onOrientationButton(_ key: String) -> Bool {
        let ori: Orientation
        switch key {
        case "left": ori = orientation.rotateLeft()
        case "right": ori = orientation.rotateRight()
        case "flip_h": ori = orientation.flipH()
        case "flip_v": ori = orientation.flipV()
        default: return false
        }
        return setOrientation(.bool(ori.mirror), .int(ori.turns))
    }

    public func rotateLeft() -> Bool { onOrientationButton("left") }
    public func rotateRight() -> Bool { onOrientationButton("right") }
    public func flipH() -> Bool { onOrientationButton("flip_h") }
    public func flipV() -> Bool { onOrientationButton("flip_v") }
    public func resetOrientation() -> Bool {
        setOrientation(.bool(true), .int(0))
    }

    func keyForId(_ raw: JSONValue?) -> String? {
        guard let index = ConvertText.int(raw) else { return nil }
        guard index >= 0 && index < model.order.count else { return nil }
        return model.order[index]
    }

    func idForKey(_ key: String?) -> Int? {
        guard let key = key else { return nil }
        return model.order.firstIndex(of: key)
    }

    public func selectKey(_ raw: JSONValue?) throws -> Bool {
        let key = KeyArg(raw)
        guard let stored = try key.storedKey(), model.filesByKey[stored] != nil else {
            return false
        }
        let old = selectedKey
        selectedKey = stored
        if old != stored {
            selGen += 1
        }
        requestExifForSelected()
        pumpPictures()
        publish()
        return true
    }

    public func selectFrame(_ raw: JSONValue?) -> Bool {
        guard let key = model.keyForFrame(raw) else { return false }
        return (try? selectKey(.string(key))) ?? false
    }

    public func selectTile(_ raw: JSONValue?) -> Bool {
        guard let key = keyForId(raw) else { return false }
        return (try? selectKey(.string(key))) ?? false
    }

    public func previousFrame() -> Bool {
        guard let selected = selectedKey, model.order.contains(selected) else {
            return false
        }
        guard let index = model.order.firstIndex(of: selected), index > 0 else {
            return false
        }
        return (try? selectKey(.string(model.order[index - 1]))) ?? false
    }

    public func nextFrame() -> Bool {
        guard let selected = selectedKey, model.order.contains(selected) else {
            return false
        }
        guard let index = model.order.firstIndex(of: selected),
              index < model.order.count - 1 else {
            return false
        }
        return (try? selectKey(.string(model.order[index + 1]))) ?? false
    }

    public func jumpToFrame(_ raw: JSONValue?) -> Bool {
        selectFrame(raw)
    }

    func afterFlatChanged() {
        keepRoles = true
        let flats: FlatsArgument? = model.flatsValue().map { .paths($0) }
        submitCheckFolder(flatsArg: flats, modeArg: modeArg(), longSet: model.longSet)
        publish()
    }

    public func setFlat(_ raw: JSONValue?) throws -> Bool {
        var newKey: JSONValue? = raw
        if let raw = raw {
            if case .string(let text) = raw,
               text == ConvertConstants.noFlat || text.isEmpty {
                newKey = nil
            }
        } else {
            newKey = nil
        }
        let keyArg = KeyArg(newKey)
        if keyArg.equals(model.flat) { return false }
        let oldFlat = model.flat
        guard try model.setFlat(keyArg) else { return false }
        if model.flat != oldFlat {
            afterFlatChanged()
        }
        return true
    }

    public func setDmin(_ raw: JSONValue?) throws -> Bool {
        guard let raw = raw, !raw.isNull else { return false }
        return try model.setDmin(KeyArg(raw))
    }

    public func setDmax(_ raw: JSONValue?) throws -> Bool {
        let key: KeyArg
        if let raw = raw, raw.isTruthy {
            key = KeyArg(raw)
        } else {
            key = .none
        }
        return try model.setDmax(key)
    }

    public func useAsDmin(_ raw: JSONValue?) throws -> Bool {
        if let raw = raw, !raw.isNull {
            return try model.setDmin(KeyArg(raw))
        }
        guard let selected = selectedKey else { return false }
        return try model.setDmin(.string(selected))
    }

    public func useAsDmax(_ raw: JSONValue?) throws -> Bool {
        if let raw = raw, !raw.isNull {
            return try model.toggleDmax(KeyArg(raw))
        }
        guard let selected = selectedKey else { return false }
        return try model.toggleDmax(.string(selected))
    }

    public func useAsFlat(_ raw: JSONValue?) throws -> Bool {
        let key: KeyArg
        if let raw = raw, !raw.isNull {
            key = KeyArg(raw)
        } else if let selected = selectedKey {
            key = .string(selected)
        } else {
            return false
        }
        let oldFlat = model.flat
        let changed = try model.toggleFlat(key)
        if changed && model.flat != oldFlat {
            afterFlatChanged()
        }
        return changed
    }

    public func menuSpec(_ raw: JSONValue?) throws -> JSONValue {
        let key: KeyArg
        if let raw = raw, !raw.isNull {
            key = KeyArg(raw)
        } else if let selected = selectedKey {
            key = .string(selected)
        } else {
            key = .none
        }
        let entries = try model.menuSpec(key)
        return .array(entries.map { .object($0.toJSON()) })
    }

    public func applyContextChoice(
        _ keyRaw: JSONValue?, action: JSONValue?
    ) throws -> Bool {
        let key: KeyArg
        if let keyRaw = keyRaw, !keyRaw.isNull {
            key = KeyArg(keyRaw)
        } else if let selected = selectedKey {
            key = .string(selected)
        } else {
            key = .none
        }
        guard let actionRaw = action, case .string(let action) = actionRaw else {
            return false
        }
        if action == "flat" {
            let oldFlat = model.flat
            let changed = try model.toggleFlat(key)
            if changed && model.flat != oldFlat {
                afterFlatChanged()
            }
            return changed
        }
        if action == "dmin" {
            return try model.setDmin(key)
        }
        if action == "dmax" {
            return try model.toggleDmax(key)
        }
        return false
    }

    // MARK: - Output section

    func outputFolderRaw() -> String {
        PyPath.posixPathString(PyPath.expandUser(outputFolder))
    }

    func outputSubfolderValue() -> String? {
        outputUseSubfolder ? outputSubfolder : nil
    }

    func targetPath() -> String {
        let folder = outputFolderRaw()
        if let sub = outputSubfolderValue(), !sub.isEmpty {
            return PyPath.join(folder, sub)
        }
        return PyPath.posixPathString(folder)
    }

    func outputCreateFolder() -> Bool {
        ConvertText.samePath(outputFolderRaw(), settings.library)
    }

    func desiredOutputTarget() -> DesiredOutputTarget {
        DesiredOutputTarget(
            folderRaw: outputFolderRaw(), subfolder: outputSubfolderValue(),
            create: outputCreateFolder())
    }

    public func setOutputFolder(_ raw: JSONValue?) -> Bool {
        guard !locked, let raw = raw, !raw.isNull else { return false }
        let chosen = PyPath.posixPathString(
            PyPath.expandUser(pythonString(raw)))
        let use = outputUseSubfolder
        let rawSub = outputSubfolder
        outputFolder = ConvertText.displayPath(chosen)
        outputSubfolder = rawSub
        outputUseSubfolder = use
        folderCustomised = !ConvertText.samePath(chosen, settings.library)
        libraryDefaultDisplay = ConvertText.displayPath(settings.library)
        onOutputChanged(immediate: true)
        return true
    }

    public func chooseOutputFolder(_ raw: JSONValue?) -> Bool {
        setOutputFolder(raw)
    }

    public func resetOutputFolder() -> Bool {
        guard !locked else { return false }
        let use = outputUseSubfolder
        let rawSub = outputSubfolder
        let libDisplay = ConvertText.displayPath(settings.library)
        libraryDefaultDisplay = libDisplay
        outputFolder = libDisplay
        outputSubfolder = rawSub
        outputUseSubfolder = use
        folderCustomised = false
        onOutputChanged(immediate: true)
        return true
    }

    public func setSubfolder(_ name: JSONValue?, immediate: Bool) -> Bool {
        guard !locked else { return false }
        outputSubfolder = name.map { pythonString($0) } ?? ""
        subfolderFollowsName = false
        onOutputChanged(immediate: immediate)
        return true
    }

    public func setUseSubfolder(_ raw: JSONValue?) -> Bool {
        guard !locked else { return false }
        outputUseSubfolder = raw?.isTruthy ?? false
        onOutputChanged(immediate: false)
        return true
    }

    func cancelOutputTimer() {
        let handle = outputTimer
        outputTimer = nil
        outputTimerActive = false
        handle?.cancel()
    }

    func onOutputChanged(immediate: Bool) {
        startWaiting = false
        startGen += 1
        outputFresh = false
        outputBlocker = ""
        outputFolderErr = ""
        outputSubErr = ""
        outputPendingGen = nil
        cancelOutputTimer()
        updateFooter()
        publish()
        if immediate {
            submitOutputCheck()
        } else {
            outputTimerActive = true
            outputTimer = ctx.loop.callLater(outputDebounce) { [weak self] in
                self?.outputTimerFired()
            }
        }
    }

    func outputTimerFired() {
        outputTimer = nil
        outputTimerActive = false
        submitOutputCheck()
    }

    func submitOutputCheck() {
        guard alive, folder != nil else { return }
        cancelOutputTimer()
        outputGen += 1
        let gen = outputGen
        let target = desiredOutputTarget()
        let startGenAtSubmit = startGen
        outputPendingGen = gen
        updateFooter()
        publish()
        let folderRaw = target.folderRaw
        let subfolder = target.subfolder
        let create = target.create
        ctx.loop.submit({
            self.workDestination(folderRaw, subfolder, create)
        }, onDone: { [weak self] result in
            guard let self = self, self.alive, gen == self.outputGen else { return }
            if self.desiredOutputTarget() != target { return }
            self.outputPendingGen = nil
            self.applyOutputResult(result, subfolder: subfolder)
            if self.startWaiting && startGenAtSubmit == self.startGen {
                self.startWaiting = false
                if self.outputBlocker.isEmpty {
                    self.submitConflicts(startGen: startGenAtSubmit)
                } else {
                    self.updateFooter()
                }
            } else {
                self.updateFooter()
            }
            self.publish()
        }, onError: { [weak self] message in
            guard let self = self, self.alive, gen == self.outputGen else { return }
            if self.desiredOutputTarget() != target { return }
            self.outputPendingGen = nil
            self.outputFresh = true
            self.outputResult = nil
            self.outputFolderErr = message
            self.outputSubErr = ""
            self.outputBlocker = message
            if self.startWaiting && startGenAtSubmit == self.startGen {
                self.startWaiting = false
            }
            self.updateFooter()
            self.publish()
        })
    }

    func applyOutputResult(_ result: DestinationResult, subfolder: String?) {
        outputFresh = true
        outputResult = result
        let texts = ConvertText.outputProblemTexts(
            problem: result.problem, volume: result.volume, subfolderName: subfolder)
        outputFolderErr = texts.folder
        outputSubErr = texts.sub
        outputBlocker = texts.blocker
    }

    public func onWindowActive() {
        if alive && folder != nil {
            submitOutputCheck()
        }
    }

    public func refreshSettings() {
        if !alive { return }
        let libDisplay = ConvertText.displayPath(settings.library)
        if folder == nil {
            libraryDefaultDisplay = libDisplay
            publish()
            return
        }
        let moved = !folderCustomised
        let use = outputUseSubfolder
        let rawSub = outputSubfolder
        if moved {
            outputFolder = libDisplay
            outputSubfolder = rawSub
            outputUseSubfolder = use
        }
        libraryDefaultDisplay = libDisplay
        if moved {
            onOutputChanged(immediate: true)
        } else {
            publish()
        }
    }

    // MARK: - Blockers, footer, checks and top bar

    func preflightBlockerReasons() -> [String] {
        guard let preflight = preflight else { return [] }
        let blockers = preflight.checks.filter { $0.level == "blocker" }
        let codes = Set(blockers.map(\.code))
        let filesCount = preflight.files.count
        var reasons: [String] = []
        if codes.contains("triplet_count") {
            reasons.append("\(filesCount) files: not a multiple of 3.")
        }
        if codes.contains("long_set_count") {
            reasons.append("\(filesCount) files: not a multiple of 6.")
        }
        let flatCodes: Set<String> = [
            "bad_flats", "flat_missing", "flats_too_few", "too_few_after_flats",
            "flat_unreadable",
        ]
        if !codes.isDisjoint(with: flatCodes) {
            reasons.append(
                "Choose 3 flat frames in R, G, B order, or select another "
                    + "flat-frame option.")
        }
        let handled = flatCodes.union(["triplet_count", "long_set_count"])
        for check in blockers where !handled.contains(check.code) {
            reasons.append(check.text)
        }
        return reasons
    }

    func blockerReasons() -> [String] {
        var reasons: [String] = []
        if let checkError = checkError {
            reasons.append(checkError)
        }
        if family == nil {
            reasons.append("Choose a film family to continue.")
        }
        if let problem = rollProblem, !problem.isEmpty {
            reasons.append("Fix the roll name to continue.")
        }
        if outputFresh && !outputBlocker.isEmpty {
            reasons.append(outputBlocker)
        }
        reasons.append(contentsOf: preflightBlockerReasons())
        return reasons
    }

    func loadingPhase() -> String? {
        if preflightLoading { return "Checking scan folder\u{2026}" }
        if rollChecking { return "Checking roll name\u{2026}" }
        if exposurePending && !exposuresReady() {
            return "Reading exposures\u{2026}"
        }
        return nil
    }

    func updateFooter() {
        let phase = loadingPhase()
        let reasons = blockerReasons()
        var enabled = false
        if let phase = phase {
            footerNote = phase
            footerNoteStatus = "hint"
        } else if preflight == nil || !exposuresReady() {
            if let first = reasons.first {
                footerNote = first
                footerNoteStatus = "error"
            } else if exposurePending {
                footerNote = "Reading exposures\u{2026}"
                footerNoteStatus = "hint"
            } else {
                footerNote = "Choose a scan folder to continue."
                footerNoteStatus = "hint"
            }
        } else if let first = reasons.first {
            footerNote = first
            footerNoteStatus = "error"
        } else if !outputFresh {
            footerNote = "Checking output folder\u{2026}"
            footerNoteStatus = "hint"
        } else {
            enabled = true
            footerNote = nil
            footerNoteStatus = nil
        }
        startEnabled = enabled
    }

    public func canStart() -> Bool {
        startEnabled
    }

    public func primaryEnabled() -> Bool {
        startEnabled
    }

    func topBarText() -> (name: String, parts: String) {
        let folderName = folder.map { ConvertText.pathName($0) } ?? ""
        let stripped = PyText.strip(rollText)
        let name = stripped.isEmpty ? folderName : stripped
        var parts: [String] = []
        if preflight != nil && !preflightLoading {
            let frames = model.frameCount()
            parts.append("\(frames) frame" + (frames == 1 ? "" : "s"))
        } else if preflightLoading {
            parts.append("Reading scan folder\u{2026}")
        }
        if let family = family {
            parts.append(family == "negative" ? "Negative" : "Reversal")
        }
        if !orientation.isDefault {
            parts.append(orientation.label)
        }
        return (name, parts.joined(separator: " \u{00B7} "))
    }

    func checksRows() -> JSONObject {
        if let checkError = checkError {
            var row = JSONObject()
            row["status"] = .string("blocker")
            row["text"] = .string(checkError)
            row["frame"] = .null
            row["action_text"] = .null
            var out = JSONObject()
            out["rows"] = .array([.object(row)])
            out["status_text"] = .string("1 blocker")
            out["status_kind"] = .string("error")
            out["loading"] = .bool(false)
            return out
        }
        let checks = combinedChecks
        var displayChecks: [Check] = []
        let seenOK: Set<String> = ["sequence_ok", "exposures_ok"]
        for check in checks {
            if seenOK.contains(check.code) { continue }
            if check.level == "ok" { continue }
            displayChecks.append(check)
        }
        let blockers = displayChecks.filter { $0.level == "blocker" }.count
        let warnings = displayChecks.filter { $0.level == "warning" }.count
        var rows: [JSONValue] = []
        let loading = preflightLoading
        if !loading && preflight != nil && blockers == 0 {
            let frames = model.frameCount()
            let text = "\(frames) frame" + (frames == 1 ? "" : "s")
                + (model.flat != nil ? " and a flat" : ", no flat")
            var row = JSONObject()
            row["status"] = .string("pass")
            row["text"] = .string(text)
            row["frame"] = .null
            row["action_text"] = .null
            rows.append(.object(row))
        }
        let statusMap = ["ok": "pass", "warning": "warn", "blocker": "blocker"]
        for check in displayChecks {
            let status = statusMap[check.level] ?? "pass"
            var row = JSONObject()
            row["status"] = .string(status)
            row["text"] = .string(check.text)
            row["frame"] = check.frame.map { JSONValue.int($0) } ?? .null
            row["action_text"] = check.frame != nil ? .string("Show") : .null
            rows.append(.object(row))
        }
        let statusText: String
        let kind: String
        if loading {
            statusText = "Checking\u{2026}"
            kind = "info"
        } else if blockers > 0 {
            statusText = "\(blockers) \(blockers == 1 ? "blocker" : "blockers")"
            kind = "error"
        } else if warnings > 0 {
            statusText = "\(warnings) \(warnings == 1 ? "warning" : "warnings")"
            kind = "warn"
        } else if displayChecks.isEmpty && checks.isEmpty {
            statusText = "No checks yet"
            kind = "info"
        } else {
            statusText = "All checks passed"
            kind = "pass"
        }
        var out = JSONObject()
        out["rows"] = .array(rows)
        out["status_text"] = .string(statusText)
        out["status_kind"] = .string(kind)
        out["loading"] = .bool(loading)
        return out
    }

    // MARK: - Exif captions

    private func firstParenGroup(_ text: String) -> String? {
        let scalars = Array(text.unicodeScalars)
        guard let open = scalars.firstIndex(of: "(") else { return nil }
        var index = open + 1
        while index < scalars.count && scalars[index] != ")" {
            index += 1
        }
        guard index < scalars.count, index > open + 1 else { return nil }
        return String(String.UnicodeScalarView(scalars[(open + 1)..<index]))
    }

    private func round2(_ value: Double) -> Double {
        let text = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
        return Double(text) ?? value
    }

    func captionRight(key: String?, names: [String], exifData: JSONValue?) -> String {
        guard let exifData = exifData, case .array(let entries) = exifData,
              !entries.isEmpty else {
            return ""
        }
        let frameNum = model.frameNumber(key)
        var mismatch = Set<String>()
        for check in combinedChecks {
            guard check.frame == frameNum, check.code == "shutter_deviation" else {
                continue
            }
            if let group = firstParenGroup(check.text) {
                mismatch.insert(group)
            }
        }
        var parts: [String] = []
        for (index, entry) in entries.enumerated() {
            guard case .object(let record) = entry else { continue }
            let name = index < names.count ? names[index] : String(index + 1)
            guard let seconds = record["exposure_s"], !seconds.isNull else {
                continue
            }
            var text = "\(name) \(ConvertText.formatShutter(seconds))"
            if mismatch.contains(name) {
                text += " (mismatch)"
            }
            parts.append(text)
        }
        if parts.isEmpty { return "" }
        var right = parts.joined(separator: " \u{00B7} ")
        var fNumbers: [Double] = []
        for entry in entries {
            guard case .object(let record) = entry,
                  let value = record["f_number"], !value.isNull,
                  let number = PyText.float(value) else { continue }
            fNumbers.append(round2(number))
        }
        if !fNumbers.isEmpty {
            let values = Array(Set(fNumbers)).sorted()
            right += " \u{00B7} f/" + values.map {
                ConvertText.formatNumber(double: $0)
            }.joined(separator: "/")
        }
        var isos: [Double] = []
        for entry in entries {
            guard case .object(let record) = entry,
                  let value = record["iso"], !value.isNull,
                  let number = PyText.float(value) else { continue }
            isos.append(number)
        }
        if !isos.isEmpty {
            let values = Array(Set(isos)).sorted()
            right += " \u{00B7} ISO " + values.map {
                ConvertText.formatNumber(double: $0)
            }.joined(separator: "/")
        }
        return right
    }

    func captionFor(key: String) -> (left: String, right: String, warn: Bool) {
        let files = model.files(key)
        let n = model.frameNumber(key)
        let left: String
        if let n = n {
            var parts = ["Frame \(n)"]
            if model.dmin == key { parts.append("D-min") }
            if model.dmax == key { parts.append("D-max") }
            parts.append(ConvertText.span(files))
            left = parts.joined(separator: " \u{00B7} ")
        } else {
            left = "Flat \u{00B7} " + ConvertText.span(files)
        }
        let per = files.count
        let names: [String]
        if per == 6 {
            names = ConvertConstants.channelNames6
        } else if per == 3 {
            names = ConvertConstants.channelNames3
        } else {
            names = (0..<per).map { String($0 + 1) }
        }
        let right = captionRight(key: key, names: names, exifData: exifCache[files])
        return (left, right, right.contains("(mismatch)"))
    }

    // MARK: - Start conversion and conflicts

    public func buildRequest(existing: JSONObject? = nil) -> JSONObject {
        let target = targetPath()
        let dmin: Int
        if let key = model.dmin, !key.isEmpty,
           let number = model.frameNumber(key) {
            dmin = number == 0 ? 1 : number
        } else {
            dmin = 1
        }
        let dmax: Int
        if let key = model.dmax, !key.isEmpty,
           let number = model.frameNumber(key) {
            dmax = number
        } else {
            dmax = 0
        }
        var out = JSONObject()
        out["in_dir"] = .string(folder ?? "")
        out["roll"] = .string(rollText)
        out["out_dir"] = .string(target)
        out["mode"] = .string(modeArg())
        if let flats = model.flatFiles() {
            out["flats"] = .array(flats.map { .string($0) })
        } else {
            out["flats"] = .null
        }
        out["long_set"] = .bool(model.longSet)
        out["film_family"] = family.map { .string($0) } ?? .null
        out["dmin_frame"] = .int(dmin)
        out["dmax_frame"] = .int(dmax)
        out["workers"] = settings.workers.map { .int($0) } ?? .null
        out["orientation"] = .object(orientation.toRequest())
        out["existing"] = existing.map { .object($0) } ?? .null
        return out
    }

    public func startConversion() -> Bool {
        if !canStart() || startWaiting { return false }
        if !outputFresh || !outputBlocker.isEmpty { return false }
        startGen += 1
        startWaiting = true
        submitOutputCheck()
        return true
    }

    func submitConflicts(startGen submitStartGen: Int) {
        conflictGen += 1
        let gen = conflictGen
        let targetPathValue = targetPath()
        let targetSnapshot = desiredOutputTarget()
        let roll = rollText
        let frames = model.frameCount()
        let plain = model.flat != nil
        conflictsPending = true
        publish()
        ctx.loop.submit({
            self.workConflicts(targetPathValue, roll, frames, plain)
        }, onDone: { [weak self] result in
            guard let self = self else { return }
            self.conflictsPending = false
            guard self.alive, gen == self.conflictGen else { return }
            if submitStartGen != self.startGen ||
                self.desiredOutputTarget() != targetSnapshot {
                return
            }
            if result.names.isEmpty {
                try? self.emitStart(self.buildRequest(existing: nil))
                return
            }
            self.askExistingFiles(
                result, roll: roll, frames: frames, plain: plain,
                targetPath: targetPathValue, targetSnapshot: targetSnapshot,
                startGen: submitStartGen)
            self.publish()
        }, onError: { [weak self] message in
            guard let self = self else { return }
            self.conflictsPending = false
            guard self.alive, gen == self.conflictGen else { return }
            if submitStartGen != self.startGen ||
                self.desiredOutputTarget() != targetSnapshot {
                return
            }
            self.lastMessage = message
            self.updateFooter()
            self.publish()
        })
    }

    static func existingTitle(_ conflicts: ConflictsResult, roll: String,
                              frames: Int, plain: Bool) -> String {
        let names = conflicts.names
        let n = names.count
        if n == 1 {
            return "1 file with the same name exists"
        }
        return "\(n) files with the same names exist"
    }

    static func joinNames(_ names: [String]) -> String {
        if names.count == 1 { return names[0] }
        if names.count == 2 { return "\(names[0]) and \(names[1])" }
        return names.dropLast().joined(separator: ", ") + " and " + names.last!
    }

    func keepText(_ conflicts: ConflictsResult, frames: Int, plain: Bool) -> String {
        let suffix = conflicts.suffix
        let first = "0001\(suffix).exr"
        let last = String(format: "%04d", frames) + "\(suffix).exr"
        return "New files get the suffix \(suffix): \(first) to \(last)."
    }

    func replaceText(_ conflicts: ConflictsResult, roll: String, frames: Int,
                     plain: Bool) -> String {
        let names = conflicts.names
        let recordName = roll + ".json"
        let sameRoll = names.contains(recordName)
        let otherRecords = conflicts.removeRecords.filter { $0 != recordName }
        let remove = conflicts.remove
        if sameRoll {
            var text = "The earlier export of this roll is replaced when the new one is complete."
            let extra = remove.filter {
                $0.lowercased().hasSuffix(".exr") && !names.contains($0)
            }
            let k = extra.count
            if k > 0 {
                let shown = Array(extra.prefix(3))
                let namesText: String
                if k > 3 {
                    namesText = shown.joined(separator: ", ") + " and \(k - 3) others"
                } else {
                    namesText = ConvertFlow.joinNames(shown)
                }
                let unit = k == 1 ? "frame" : "frames"
                let verb = k == 1 ? "is" : "are"
                text += " \(k) more \(unit) of it, \(namesText), \(verb) deleted."
            }
            return text
        }
        if let rec = otherRecords.first {
            let otherRoll = PyPath.stem(rec)
            let n = conflicts.removeExrs
            let unit = n == 1 ? "frame" : "frames"
            var text = "\(n) \(unit) of the roll \(otherRoll) and its record \(rec) "
                + "are replaced when the new roll is complete."
            let k = conflicts.keepExrs
            if k > 0 {
                text += " \(k) other EXR file" + (k == 1 ? "" : "s") + " stay."
            }
            return text
        }
        let n = conflicts.removeExrs
        var text = "\(n) EXR file" + (n == 1 ? "" : "s")
            + " are replaced when the new roll is complete."
        let k = conflicts.keepExrs
        if k > 0 {
            text += " \(k) other EXR file" + (k == 1 ? "" : "s") + " stay."
        }
        return text
    }

    func askExistingFiles(
        _ conflicts: ConflictsResult, roll: String, frames: Int, plain: Bool,
        targetPath: String, targetSnapshot: DesiredOutputTarget, startGen: Int
    ) {
        conflictRequest = ConflictRequest(
            conflicts: conflicts, roll: roll, frames: frames, plain: plain,
            targetPath: targetPath, targetSnapshot: targetSnapshot,
            startGen: startGen)
    }

    func conflictSnapshot() -> JSONValue? {
        guard let data = conflictRequest else { return nil }
        let conflicts = data.conflicts
        var out = JSONObject()
        out["title"] = .string(ConvertFlow.existingTitle(
            conflicts, roll: data.roll, frames: data.frames, plain: data.plain))
        out["path"] = .string(ConvertText.displayPath(data.targetPath))
        out["keep_text"] = .string(keepText(
            conflicts, frames: data.frames, plain: data.plain))
        out["replace_text"] = .string(replaceText(
            conflicts, roll: data.roll, frames: data.frames, plain: data.plain))
        out["keep_label"] = .string("Keep both")
        out["replace_label"] = .string("Replace")
        out["cancel_label"] = .string("Cancel")
        out["names"] = .array(conflicts.names.map { .string($0) })
        out["suffix"] = .string(conflicts.suffix)
        out["record"] = .string(conflicts.record)
        return .object(out)
    }

    public func resolveConflicts(_ action: JSONValue?) throws -> Bool {
        guard let data = conflictRequest else { return false }
        let conflicts = data.conflicts
        if data.startGen != startGen ||
            desiredOutputTarget() != data.targetSnapshot {
            conflictRequest = nil
            publish()
            return false
        }
        conflictRequest = nil
        var existing: JSONObject?
        if let action = action, !action.isNull {
            if case .string(let text) = action {
                if text == "replace" {
                    var out = JSONObject()
                    out["action"] = .string("replace")
                    out["remove"] = .array(conflicts.remove.map { .string($0) })
                    existing = out
                } else if text == "keep_both" {
                    var out = JSONObject()
                    out["action"] = .string("keep_both")
                    out["suffix"] = .string(conflicts.suffix)
                    out["record"] = .string(conflicts.record)
                    existing = out
                } else if text == "" || text == "cancel" || text == "dismiss" {
                    publish()
                    return true
                } else {
                    publish()
                    return false
                }
            } else {
                publish()
                return false
            }
        } else {
            publish()
            return true
        }
        try emitStart(buildRequest(existing: existing))
        return true
    }

    func emitStart(_ request: JSONObject) throws {
        settings.lastFilmFamily = family
        settings.lastScanMode = model.mode
        do {
            try settings.save()
        } catch {}
        lastRequest = request
        jobRequest = request
        jobFrameCount = model.frameCount()
        jobPrepared = false
        prepareForJob()
        jobPrepared = true
        cancelBanner = nil
        app?.clearCancelledBanner()
        _ = requestState("CONVERT_MERGING_ANCHORS")
        if let starter = app {
            do {
                _ = try starter.startJob("convert", "convert_worker", request)
            } catch {
                let info = error.serviceErrorInfo()
                lastMessage = info.message.isEmpty ? info.type : info.message
                _ = requestState("CONVERT_FAILED")
                publish()
                throw error
            }
        }
        publish()
    }

    // MARK: - Picture ops

    public func pausePreviews() {
        paused = true
        cancelOutputTimer()
        updatePictureContext()
        pictures.pause()
    }

    public func resumePreviews() {
        paused = false
        screenHidden = false
        updatePictureContext()
        pictures.resume()
        if alive {
            pumpPictures()
            submitOutputCheck()
            publish()
        }
    }

    public func setZoom(_ mode: JSONValue?, actual: JSONValue?, percent: JSONValue?) -> Bool {
        var modeValue = mode
        var actualValue = actual
        var percentValue = percent
        if let raw = modeValue, case .object(let data) = raw {
            if let a = data["actual"] { actualValue = a }
            if let p = data["percent"] { percentValue = p }
            if let m = data["mode"] {
                modeValue = m
            } else {
                modeValue = data["zoom"]
            }
        }
        if modeValue == nil || modeValue == .null
            || (modeValue.map { $0 == .string("fit") } ?? false) {
            zoomActual = false
            zoomPercent = nil
        } else if modeValue == .string("actual") {
            zoomActual = true
            zoomPercent = 100
        } else if let value = modeValue, let number = ConvertText.int(value),
                  modeValueIsNumber(value) {
            zoomActual = false
            zoomPercent = max(10, min(800, number))
        } else {
            if let value = actualValue, !value.isNull {
                zoomActual = value.isTruthy
            }
            if let value = percentValue, !value.isNull {
                if let number = ConvertText.int(value) {
                    zoomPercent = number
                }
            }
        }
        updatePictureContext()
        pictures.setZoom(actual: zoomActual, percent: zoomPercent)
        pumpPictures()
        publish()
        return true
    }

    private func modeValueIsNumber(_ value: JSONValue) -> Bool {
        switch value {
        case .int, .double: return true
        default: return false
        }
    }

    public func setViewMetrics(
        _ tilePixelsRaw: JSONValue?, previewWidthRaw: JSONValue?, dprRaw: JSONValue?,
        visibleFramesRaw: JSONValue?, sheetVisibleRaw: JSONValue?,
        screenHiddenRaw: JSONValue?
    ) throws -> Bool {
        var tilePixelsValue = tilePixelsRaw
        var previewWidthValue = previewWidthRaw
        var dprValue = dprRaw
        var visibleValue = visibleFramesRaw
        var sheetValue = sheetVisibleRaw
        var hiddenValue = screenHiddenRaw
        if let raw = tilePixelsRaw, case .object(let data) = raw {
            tilePixelsValue = data["tile_pixels"]
            if let p = data["preview_width"] { previewWidthValue = p }
            if let d = data["dpr"] { dprValue = d }
            if let v = data["visible_frames"] { visibleValue = v }
            if let s = data["sheet_visible"] { sheetValue = s }
            if let h = data["screen_hidden"] { hiddenValue = h }
        }
        if let value = tilePixelsValue, !value.isNull {
            if let number = ConvertText.int(value) { tilePixels = number }
        }
        if let value = previewWidthValue, !value.isNull {
            if let number = ConvertText.int(value) { previewWidth = number }
        }
        if let value = dprValue, !value.isNull {
            if let number = PyText.float(value) { dpr = number }
        }
        if let value = visibleValue, !value.isNull {
            visibleFrames = try listValue(value)
        }
        if let value = sheetValue, !value.isNull {
            sheetVisible = value.isTruthy
        }
        if let value = hiddenValue, !value.isNull {
            screenHidden = value.isTruthy
        }
        updatePictureContext()
        pictures.setViewMetrics(
            tilePixels: tilePixels, previewWidth: previewWidth, dpr: dpr,
            visibleFrames: visibleFrames, sheetVisible: sheetVisible,
            screenHidden: screenHidden)
        onTilePixelsChanged()
        publish()
        return true
    }

    private func listValue(_ value: JSONValue) throws -> [JSONValue] {
        switch value {
        case .array(let items):
            return items
        case .string(let text):
            return text.unicodeScalars.map { .string(String($0)) }
        case .object(let object):
            return object.keys.map { .string($0) }
        default:
            throw ServiceError.typeError(
                "'\(pythonTypeName(value))' object is not iterable")
        }
    }

    private func pythonTypeName(_ value: JSONValue) -> String {
        switch value {
        case .null: return "NoneType"
        case .bool: return "bool"
        case .int: return "int"
        case .double: return "float"
        case .string: return "str"
        case .array: return "list"
        case .object: return "dict"
        }
    }

    public func setLocked(_ raw: JSONValue?) -> Bool {
        locked = raw?.isTruthy ?? false
        publish()
        return true
    }

    public func resetConvert() {
        reset()
    }

    func isSettled() -> Bool {
        if preflightLoading || rollChecking || exposurePending { return false }
        if !(exposuresReady() || checkError != nil || preflight == nil) {
            return false
        }
        if !outputFresh { return false }
        if outputTimerActive { return false }
        if let pending = outputPendingGen, pending == outputGen { return false }
        if pictures.inflight != 0 { return false }
        if !exifPendingKeys.isEmpty { return false }
        if !pictures.nextWantedJobs().isEmpty { return false }
        return true
    }
}
