import Foundation

/// The Measure stage of the Convert flow: the job's ROI question, remembered
/// boxes, the frame preview and measurement workers, the measure timer and
/// the verdict copy.
public final class ConvertStagesMeasure: ConvertStages {
    let rest: ConvertStagesReview

    // The pending ask; the Measure part owns "rois".
    private var pendingAskKind: String?
    private var pendingAskID: JSONValue?

    // Measure state.
    private var measureFrames: [JSONObject] = []
    private var measureNames: [String] = []
    private var measureAskID: JSONValue?
    private var measureAwaitingAsk = true
    private var measureAskError: JSONValue?
    private var currentIndex = 0
    var boxes = JSONObject()
    private var loaded: [Int: LoadedFrame] = [:]
    private var loading: Set<Int> = []
    private var loadErrors: [Int: String] = [:]
    private var visited: Set<Int> = []
    private var confirmed: Set<Int> = []
    private var verdicts: [Int: JSONObject] = [:]
    private var currentResult: JSONObject?
    private var verdictCurrent = false
    private var pendingBox: [Int]?
    private var pendingIndex: Int?
    private var measureInflight = false
    private var measureEpoch = 0
    private var measureTimer: TimerHandle?
    private var measureTimerActive = false
    private var lastMeasureStart = 0.0
    private var measureAnswered = false
    private var measureBanner: JSONObject = [
        "status": .string("info"),
        "title": .string("Measuring\u{2026}"),
        "detail": .string(""),
    ]
    private var histPending = false
    private var errorOutline = false
    private var roiGen = 0
    var roiFrames: [JSONObject] = []
    var roiAnswer: JSONObject?
    var roiBack = false
    var waitingApprove = false

    private struct LoadedFrame {
        var frame: RoiFrameLike
        var image: JSONValue?
        var previewSize: [Int]
        var step: Int
    }

    /// A decoded ROI frame from the pool.
    struct FrameLoad: @unchecked Sendable {
        let frame: RoiFrameLike
        let image: JSONValue?
        let previewSize: [Int]
        let step: Int
    }

    /// Test seams; nil runs the real ScanCore frame.
    var loadFrameWork: ((String) throws -> FrameLoad)?
    var measureWork: ((RoiFrameLike, [Int]) throws -> JSONObject)?

    public init() {
        let review = ConvertStagesReview()
        self.rest = review
        review.measure = self
    }

    // MARK: - ConversionStages hooks

    public func snapshot(_ flow: ConvertFlow) -> ConvertStagesSnapshot {
        let base = rest.snapshot(flow)
        var ask = base.ask
        if let kind = pendingAskKind {
            var pending = JSONObject()
            pending["kind"] = .string(kind)
            pending["id"] = pendingAskID ?? .null
            ask = .object(pending)
        }
        return ConvertStagesSnapshot(
            measure: measureSnapshot(flow), review: base.review, ask: ask,
            done: base.done)
    }

    public func onAsk(_ askID: JSONValue?, kind: String?, payload: JSONObject,
                      flow: ConvertFlow) {
        var payload = payload
        var resolvedID = Self.normalID(askID)
        var resolvedKind = kind
        if resolvedID == nil {
            if let value = payload["id"] {
                resolvedID = Self.normalID(value)
            }
        }
        if resolvedKind == nil {
            if let value = payload["kind"], !value.isNull {
                resolvedKind = value.stringValue ?? pythonString(value)
            }
        }
        if let id = resolvedID, !payload.contains("id") {
            payload["id"] = id
        }
        if let kindValue = resolvedKind, !payload.contains("kind") {
            payload["kind"] = .string(kindValue)
        }
        if resolvedKind == "rois" {
            if let framesValue = payload["frames"], framesValue.isTruthy {
                let items = Self.pythonList(framesValue)
                let objects = items.compactMap { $0.objectValue }
                if !objects.isEmpty {
                    roiFrames = objects
                }
            }
            if waitingApprove {
                // The follow-up after the ROI answer belongs to
                // Review; that branch is left empty for now.
                rest.onAsk(resolvedID, kind: resolvedKind, payload: payload, flow: flow)
                return
            }
            let hasPayloadID = payload.contains("id")
            let effectiveID: JSONValue? = hasPayloadID
                ? Self.normalID(payload["id"]) : resolvedID
            if measureNames.isEmpty {
                do {
                    try initializeMeasureAsk(
                        payload: payload, askID: resolvedID, flow: flow)
                } catch {
                    flow.ctx.loop.reportUncaught(tracebackText(error) + "\n")
                }
            } else if measureAskID == nil || measureAskID != effectiveID {
                do {
                    try setMeasureAsk(payload: payload, flow: flow)
                } catch {
                    flow.ctx.loop.reportUncaught(tracebackText(error) + "\n")
                }
            }
            rest.clearPendingAsk()
            pendingAskKind = "rois"
            pendingAskID = resolvedID
            flow.publish()
            return
        }
        rest.onAsk(resolvedID, kind: resolvedKind, payload: payload, flow: flow)
    }

    public func jobEnded(_ outcome: String, _ payload: JSONObject?,
                         flow: ConvertFlow) {
        rest.jobEnded(outcome, payload, flow: flow)
    }

    public func stateChanged(_ newState: String, old: State?, event: Event?,
                             flow: ConvertFlow) {
        switch newState {
        case "CONVERT_SETUP":
            pendingAskKind = nil
            pendingAskID = nil
            waitingApprove = false
            measureAnswered = false
            resetMeasureState(keepAnswer: false)
        case "CONVERT_BAKING", "CONVERT_DONE", "CONVERT_FAILED":
            pendingAskKind = nil
            pendingAskID = nil
            waitingApprove = false
        default:
            break
        }
        rest.stateChanged(newState, old: old, event: event, flow: flow)
    }

    public func phase(_ name: String, flow: ConvertFlow) {}
    public func frameStarted(_ frame: Int, flow: ConvertFlow) {}

    public func resetAll(flow: ConvertFlow) {
        pendingAskKind = nil
        pendingAskID = nil
        roiFrames = []
        roiAnswer = nil
        roiBack = false
        waitingApprove = false
        resetMeasureState(keepAnswer: false)
        rest.resetAll(flow: flow)
    }

    public func resetForFolder(flow: ConvertFlow) {
        pendingAskKind = nil
        pendingAskID = nil
        resetMeasureState(keepAnswer: false)
        roiBack = false
        waitingApprove = false
        roiFrames = []
        roiAnswer = nil
        rest.resetForFolder(flow: flow)
    }

    public func resetForJob(flow: ConvertFlow) {
        pendingAskKind = nil
        pendingAskID = nil
        waitingApprove = false
        resetMeasureState(keepAnswer: false)
        roiBack = false
        rest.resetForJob(flow: flow)
    }

    public func closeExposureDialog(flow: ConvertFlow) {
        if pendingAskKind == "shutter" {
            pendingAskKind = nil
            pendingAskID = nil
        }
        rest.closeExposureDialog(flow: flow)
    }

    public func cancelTimers() {
        cancelMeasureTimer()
    }

    public func registerOps(on ctx: Context, flow: ConvertFlow) {
        if JobBodies.body(for: "convert_worker") == nil {
            JobBodies.register("convert_worker") { request, context in
                try ConvertJob.run(.object(request), context)
            }
        }
        let stages = self
        func boolOp(
            _ name: String, params: [String] = [], required: Int = 0,
            errorName: String, _ body: @escaping (OpArgs) throws -> Bool
        ) {
            ctx.register(
                "convert." + name, params: params, required: required,
                onLoop: true, bound: true, errorName: errorName
            ) { args in
                .bool(try body(args))
            }
        }
        boolOp("go_to_index", params: ["index"], errorName: "ConvertFlow.go_to_index") { args in
            try stages.goToIndex(args.value("index"), flow: flow)
        }
        boolOp("apply_central", errorName: "ConvertFlow.apply_central") { _ in
            try stages.applyCentral(flow: flow)
        }
        boolOp("apply_reuse", errorName: "ConvertFlow.apply_reuse") { _ in
            try stages.applyReuse(flow: flow)
        }
        boolOp("set_box", params: ["box", "rect"], errorName: "ConvertFlow.set_box") { args in
            let chosen = args.value("box") ?? args.value("rect")
            return try stages.onBoxChanged(box: chosen, flow: flow)
        }
        boolOp("edit_finished", params: ["box"], errorName: "ConvertFlow.edit_finished") { _ in
            stages.editFinished(flow: flow)
        }
        boolOp("confirm_current", errorName: "ConvertFlow.confirm_current") { _ in
            try stages.confirmCurrent(flow: flow)
        }
        boolOp("back_anchor", errorName: "ConvertFlow.back_anchor") { _ in
            try stages.backAnchor(flow: flow)
        }
        rest.registerOps(on: ctx, flow: flow)
    }

    // MARK: - State reset

    private func cancelMeasureTimer() {
        let handle = measureTimer
        measureTimer = nil
        measureTimerActive = false
        handle?.cancel()
    }

    private func resetMeasureState(keepAnswer: Bool) {
        measureEpoch += 1
        cancelMeasureTimer()
        roiGen += 1
        measureFrames = []
        measureNames = []
        measureAskID = nil
        measureAwaitingAsk = true
        measureAskError = nil
        currentIndex = 0
        boxes = JSONObject()
        loaded.removeAll()
        loading.removeAll()
        loadErrors.removeAll()
        visited.removeAll()
        confirmed.removeAll()
        verdicts.removeAll()
        currentResult = nil
        verdictCurrent = false
        pendingBox = nil
        pendingIndex = nil
        measureInflight = false
        lastMeasureStart = 0.0
        measureAnswered = false
        measureBanner = [
            "status": .string("info"),
            "title": .string("Measuring\u{2026}"),
            "detail": .string(""),
        ]
        histPending = false
        errorOutline = false
        if !keepAnswer {
            roiAnswer = nil
        }
    }

    // MARK: - Small lookups

    private func currentName() -> String {
        guard !measureNames.isEmpty else { return "" }
        let index = currentIndex
        if index >= 0 && index < measureNames.count {
            return measureNames[index]
        }
        return ""
    }

    private func currentFrameInfo() -> JSONObject {
        if currentIndex >= 0 && currentIndex < measureFrames.count {
            return measureFrames[currentIndex]
        }
        return JSONObject()
    }

    private func currentLoaded() -> LoadedFrame? {
        loaded[currentIndex]
    }

    private func roleFor(_ name: String) -> String? {
        RoiModel.roleAliases[PyText.strip(name).lowercased()]
    }

    private func rememberedBox(role: String? = nil, flow: ConvertFlow) -> [Double]? {
        let roles = flow.settings.lastRois
        let selected = role ?? roleFor(currentName())
        guard let selected = selected, let raw = roles[selected] else { return nil }
        let values = raw.map { Double($0) }
        if values.count != 4 || !values.allSatisfy({ $0.isFinite }) {
            return nil
        }
        func clamp01(_ value: Double) -> Double {
            min(1.0, max(0.0, value))
        }
        let xa = clamp01(values[0])
        let xb = clamp01(values[2])
        let ya = clamp01(values[1])
        let yb = clamp01(values[3])
        let x0 = min(xa, xb)
        let x1 = max(xa, xb)
        let y0 = min(ya, yb)
        let y1 = max(ya, yb)
        if x1 <= x0 || y1 <= y0 { return nil }
        return [x0, y0, x1, y1]
    }

    private func canReuse(flow: ConvertFlow) -> Bool {
        if measureNames.isEmpty { return false }
        if currentIndex > 0 { return true }
        return rememberedBox(flow: flow) != nil
    }

    private func frameSize(loadedFrame: LoadedFrame?, index: Int,
                           flow: ConvertFlow) -> (Int, Int) {
        if let frame = loadedFrame?.frame {
            return (frame.width, frame.height)
        }
        let info: JSONObject
        if index >= 0 && index < measureFrames.count {
            info = measureFrames[index]
        } else {
            info = JSONObject()
        }
        func part(_ value: JSONValue?) -> Int? {
            let truthy: JSONValue
            if let value = value, value.isTruthy {
                truthy = value
            } else {
                truthy = .int(0)
            }
            return ConvertText.int(truthy)
        }
        guard let width = part(info["width"]), let height = part(info["height"]) else {
            return (0, 0)
        }
        return (width, height)
    }

    private func rememberCurrentBox(flow: ConvertFlow) {
        let name = currentName()
        guard let role = roleFor(name), RoiModel.roiRoles.contains(role) else {
            return
        }
        guard let boxValue = boxes[name], let box = Self.intArray(boxValue) else {
            return
        }
        let (width, height) = frameSize(
            loadedFrame: currentLoaded(), index: currentIndex, flow: flow)
        if width <= 0 || height <= 0 { return }
        let corners = RoiModel.rectCorners(box)
        let x0 = Double(corners[0])
        let y0 = Double(corners[1])
        let x1 = Double(corners[2])
        let y1 = Double(corners[3])
        func norm(_ value: Double, _ extent: Int) -> Double {
            min(1.0, max(0.0, value / Double(extent)))
        }
        let values = [norm(x0, width), norm(y0, height),
                      norm(x1, width), norm(y1, height)]
        flow.settings.lastRois[role] = values
        try? flow.settings.save()
    }

    private func allowedIndices() -> Set<Int> {
        if measureNames.isEmpty { return [] }
        var allowed: Set<Int> = [currentIndex]
        if currentIndex + 1 < measureNames.count {
            allowed.insert(currentIndex + 1)
        }
        return allowed
    }

    private func pruneLoaded() {
        let allowed = allowedIndices()
        for index in Array(loaded.keys) where !allowed.contains(index) {
            loaded.removeValue(forKey: index)
        }
    }

    // MARK: - Frame loading

    private func loadForIndex(flow: ConvertFlow) {
        if measureNames.isEmpty { return }
        requestLoad(currentIndex, flow: flow)
        if currentIndex + 1 < measureNames.count {
            requestLoad(currentIndex + 1, flow: flow)
        }
    }

    private func requestLoad(_ index: Int, flow: ConvertFlow) {
        if index < 0 || index >= measureFrames.count { return }
        if loaded[index] != nil || loading.contains(index) { return }
        if !allowedIndices().contains(index) { return }
        guard let pathValue = measureFrames[index]["path"], pathValue.isTruthy else {
            return
        }
        let path = ConvertPy.str(pathValue)
        loading.insert(index)
        loadErrors.removeValue(forKey: index)
        let gen = roiGen
        let loader = loadFrameWork
        flow.ctx.loop.submit({
            if let loader = loader {
                let loaded = try loader(path)
                return FrameLoad(
                    frame: loaded.frame, image: loaded.image,
                    previewSize: loaded.previewSize, step: loaded.step)
            }
            let frame = try RoiFrame(path: path)
            let preview = try frame.previewRGB()
            let ref = try Images.imageRef(
                rgb: preview.pixels, width: preview.width,
                height: preview.height, nameHint: "roi")
            return FrameLoad(
                frame: frame, image: .object(ref.jsonObject),
                previewSize: [preview.width, preview.height],
                step: preview.step)
        }, onDone: { [weak self, weak flow] result in
            guard let self else { return }
            if gen != self.roiGen {
                self.loading.remove(index)
                return
            }
            guard let flow = flow else { return }
            self.onFrameLoaded(index: index, result: result, flow: flow)
        }, onError: { [weak self, weak flow] message in
            guard let self else { return }
            if gen != self.roiGen {
                self.loading.remove(index)
                return
            }
            guard let flow = flow else { return }
            self.onFrameFailed(index: index, message: message, flow: flow)
        })
    }

    private func onFrameLoaded(index: Int, result: FrameLoad,
                               flow: ConvertFlow) {
        loading.remove(index)
        if !flow.alive { return }
        if !allowedIndices().contains(index) { return }
        let previewSize = result.previewSize.isEmpty ? [1, 1] : result.previewSize
        loaded[index] = LoadedFrame(
            frame: result.frame, image: result.image,
            previewSize: previewSize, step: result.step)
        if index == currentIndex {
            do {
                try showCurrentFrame(flow: flow)
            } catch {
                flow.ctx.loop.reportUncaught(tracebackText(error) + "\n")
            }
        }
        flow.publish()
    }

    private func onFrameFailed(index: Int, message: String, flow: ConvertFlow) {
        loading.remove(index)
        if !flow.alive { return }
        loadErrors[index] = message
        if index == currentIndex {
            measureBanner = [
                "status": .string("error"),
                "title": .string("Cannot decode anchor frame"),
                "detail": .string(message),
            ]
            verdictCurrent = false
            errorOutline = false
            histPending = false
            flow.publish()
        }
    }

    private func frameLabel(_ index: Int) -> String {
        if index < 0 || index >= measureFrames.count { return "" }
        let frame = measureFrames[index]
        let pathValue = frame["path"]
        let path = (pathValue?.isTruthy ?? false) ? ConvertPy.str(pathValue!) : ""
        let filename = ConvertText.pathName(path)
        let rawName = index < measureNames.count ? measureNames[index] : ""
        let name = ConvertText.anchorDisplayName(rawName)
        return "\(name) \u{00B7} \(filename)"
    }

    private func showCurrentFrame(flow: ConvertFlow) throws {
        guard let loadedFrame = loaded[currentIndex] else { return }
        let frame = loadedFrame.frame
        let name = currentName()
        let box: [Int]
        if let existing = boxes[name], let existingBox = Self.intArray(existing) {
            box = try RoiModel.safeClampBox(frame: frame, raw: existingBox)
        } else {
            box = try RoiModel.centralRect(frame: frame)
        }
        setBox(box, named: name)
        if let stored = verdicts[currentIndex], !stored.isEmpty,
           let storedBox = Self.intArray(stored["box"] ?? .null),
           storedBox == box {
            currentResult = stored
            verdictCurrent = true
            applyVerdictUI(stored)
            flow.publish()
        } else {
            lastMeasureStart = 0.0
            pendingBox = box
            pendingIndex = currentIndex
            verdictCurrent = false
            currentResult = nil
            markPending()
            maybeStartMeasure(flow: flow)
            flow.publish()
        }
    }

    private func setCurrentIndex(_ rawIndex: Int, flow: ConvertFlow) throws {
        if measureNames.isEmpty { return }
        let index = max(0, min(measureNames.count - 1, rawIndex))
        let changed = index != currentIndex
        if changed || loaded.isEmpty {
            measureEpoch += 1
            cancelMeasureTimer()
            pendingBox = nil
            pendingIndex = nil
            verdictCurrent = false
            currentResult = nil
            histPending = false
        }
        currentIndex = index
        visited.insert(index)
        pruneLoaded()
        loadForIndex(flow: flow)
        if loaded[index] != nil {
            try showCurrentFrame(flow: flow)
        } else {
            measureBanner = [
                "status": .string("info"),
                "title": .string("Decoding\u{2026}"),
                "detail": .string("Decoding anchor frame\u{2026}"),
            ]
            verdictCurrent = false
            errorOutline = false
            histPending = false
        }
        if index + 1 < measureNames.count {
            requestLoad(index + 1, flow: flow)
        }
        flow.publish()
    }

    private func markPending() {
        verdictCurrent = false
        measureBanner = [
            "status": .string("info"),
            "title": .string("Measuring\u{2026}"),
            "detail": .string(""),
        ]
        histPending = true
        errorOutline = false
    }

    // MARK: - Measuring

    private func maybeStartMeasure(flow: ConvertFlow) {
        if !flow.alive || measureInflight { return }
        guard let pending = pendingBox else { return }
        guard let loadedFrame = loaded[currentIndex] else { return }
        let now = monotonicSeconds()
        let wait = RoiModel.measureInterval - (now - lastMeasureStart)
        if wait > 0.001 {
            if !measureTimerActive {
                measureTimerActive = true
                measureTimer = flow.ctx.loop.callLater(wait) { [weak self, weak flow] in
                    guard let self, let flow = flow else { return }
                    self.onMeasureTimer(flow: flow)
                }
            }
            return
        }
        let box = pending
        let index = currentIndex
        let frame = loadedFrame.frame
        pendingBox = nil
        pendingIndex = nil
        measureInflight = true
        measureEpoch += 1
        let epoch = measureEpoch
        lastMeasureStart = now
        let corners = RoiModel.rectCorners(box)
        let measureFn = measureWork
        flow.ctx.loop.submit({
            if let measureFn = measureFn {
                return try measureFn(frame, corners)
            }
            return try frame.measure(corners)
        }, onDone: { [weak self, weak flow] result in
            guard let self, let flow = flow else { return }
            self.onMeasureDone(
                epoch: epoch, index: index, box: box, result: result, flow: flow)
        }, onError: { [weak self, weak flow] message in
            guard let self, let flow = flow else { return }
            self.onMeasureFailed(
                epoch: epoch, index: index, box: box, message: message, flow: flow)
        })
    }

    private func onMeasureTimer(flow: ConvertFlow) {
        measureTimer = nil
        measureTimerActive = false
        maybeStartMeasure(flow: flow)
    }

    private func normalizeMeasureResult(_ result: JSONObject,
                                        box: [Int]) -> JSONObject {
        var out = result
        if let boxValue = out["box"], !boxValue.isNull {
            if let rect = try? RoiModel.cornersToRect(corners: boxValue) {
                out["box"] = .array(rect.map { .int($0) })
            } else {
                out["box"] = .array(box.map { .int($0) })
            }
        } else {
            out["box"] = .array(box.map { .int($0) })
        }
        return out
    }

    private func onMeasureDone(epoch: Int, index: Int, box: [Int],
                               result: JSONObject, flow: ConvertFlow) {
        measureInflight = false
        if !flow.alive { return }
        let name: String? = (index >= 0 && index < measureNames.count)
            ? measureNames[index] : nil
        var currentBox: [Int]?
        if let name = name, let stored = boxes[name] {
            currentBox = Self.intArray(stored)
        }
        let normalized = normalizeMeasureResult(result, box: box)
        let fresh = epoch == measureEpoch && index == currentIndex
            && currentBox != nil && currentBox == box
        if fresh {
            if let pending = pendingBox, pending == box {
                pendingBox = nil
            }
            currentResult = normalized
            verdicts[index] = normalized
            verdictCurrent = true
            applyVerdictUI(normalized)
            flow.publish()
        }
        if pendingBox != nil {
            maybeStartMeasure(flow: flow)
        }
    }

    private func onMeasureFailed(epoch: Int, index: Int, box: [Int],
                                 message: String, flow: ConvertFlow) {
        measureInflight = false
        if !flow.alive { return }
        var result = JSONObject()
        result["histograms"] = .object(JSONObject())
        result["bins"] = .array([])
        result["verdict"] = .string(message)
        result["state"] = .string("invalid")
        result["box"] = .array(box.map { .int($0) })
        let normalized = normalizeMeasureResult(result, box: box)
        let name = currentName()
        if epoch == measureEpoch && index == currentIndex,
           let stored = boxes[name], let storedBox = Self.intArray(stored),
           storedBox == box {
            currentResult = normalized
            verdicts[index] = normalized
            verdictCurrent = true
            applyVerdictUI(normalized)
            flow.publish()
        }
        if pendingBox != nil {
            maybeStartMeasure(flow: flow)
        }
    }

    private func applyVerdictUI(_ result: JSONObject) {
        let ui = RoiModel.verdictUI(result)
        var banner = JSONObject()
        banner["status"] = ui["status"] ?? .null
        banner["title"] = ui["title"] ?? .null
        banner["detail"] = ui["detail"] ?? .null
        measureBanner = banner
        histPending = false
        errorOutline = (ui["error"]?.isTruthy ?? false)
    }

    // MARK: - Operations

    private func canConfirm(flow: ConvertFlow) -> Bool {
        if !flow.alive || measureAnswered || measureNames.isEmpty {
            return false
        }
        if currentLoaded() == nil { return false }
        if !verdictCurrent { return false }
        if pendingBox != nil || measureInflight { return false }
        guard let result = currentResult else { return false }
        let state = result["state"]?.stringValue
        return state == "clean" || state == "bimodal"
    }

    private func geometryText(_ box: [Int]?) -> JSONObject {
        guard let box = box, box.count == 4 else {
            var out = JSONObject()
            out["size_text"] = .string("-")
            out["origin_text"] = .string("-")
            return out
        }
        let corners = RoiModel.rectCorners(box)
        let w = corners[2] - corners[0]
        let h = corners[3] - corners[1]
        let usable = max(0, w * h)
        var out = JSONObject()
        out["size_text"] = .string(
            "\(ConvertText.commaInt(w)) \u{00D7} \(ConvertText.commaInt(h)) px \u{00B7} "
                + "\(ConvertText.commaInt(usable)) usable")
        out["origin_text"] = .string(
            "Origin \(ConvertText.commaInt(corners[0])), \(ConvertText.commaInt(corners[1]))")
        return out
    }

    private func anchorStatus(index: Int) -> (String, String) {
        if index == currentIndex {
            if loaded[index] == nil {
                return ("Decoding\u{2026}", "text_muted")
            }
            if pendingBox != nil || measureInflight {
                return ("Measuring", "accent_text")
            }
            guard let result = currentResult else {
                return ("Measuring", "accent_text")
            }
            let ui = RoiModel.verdictUI(result)
            let status = ui["status"]?.stringValue
            if status == "pass" { return ("Unimodal", "status_pass_text") }
            if status == "warn" { return ("Bimodal", "status_warn_text") }
            return ("Too few", "status_error_text")
        }
        if let result = verdicts[index], !result.isEmpty {
            let ui = RoiModel.verdictUI(result)
            let status = ui["status"]?.stringValue
            if status == "pass" { return ("Unimodal", "status_pass_text") }
            if status == "warn" { return ("Bimodal", "status_warn_text") }
            return ("Too few", "status_error_text")
        }
        if confirmed.contains(index) {
            return ("Confirmed", "status_pass_text")
        }
        return ("Pending", "text_muted")
    }

    private func measureSettled() -> Bool {
        if !loading.isEmpty || measureInflight || pendingBox != nil {
            return false
        }
        if measureTimerActive && pendingBox != nil { return false }
        if loadErrors[currentIndex] != nil { return true }
        if loaded[currentIndex] == nil { return false }
        if !verdictCurrent || currentResult == nil { return false }
        return true
    }

    @discardableResult
    func goToIndex(_ raw: JSONValue?, flow: ConvertFlow) throws -> Bool {
        if !flow.alive || measureAnswered || measureNames.isEmpty {
            return false
        }
        guard let raw = raw, !raw.isNull, let index = ConvertText.int(raw) else {
            return false
        }
        if index < 0 || index >= measureNames.count { return false }
        if index == currentIndex { return false }
        try setCurrentIndex(index, flow: flow)
        return true
    }

    @discardableResult
    func backAnchor(flow: ConvertFlow) throws -> Bool {
        if currentIndex <= 0 { return false }
        return try goToIndex(.int(currentIndex - 1), flow: flow)
    }

    @discardableResult
    func applyCentral(flow: ConvertFlow) throws -> Bool {
        if !flow.alive || measureAnswered { return false }
        guard let loadedFrame = currentLoaded() else { return false }
        let centralBox = try RoiModel.centralRect(frame: loadedFrame.frame)
        let box = try RoiModel.safeClampBox(frame: loadedFrame.frame, raw: centralBox)
        setBox(box, named: currentName())
        return try onBoxChanged(
            box: .array(box.map { .int($0) }), flow: flow)
    }

    @discardableResult
    func applyReuse(flow: ConvertFlow) throws -> Bool {
        if !flow.alive || measureAnswered { return false }
        guard let loadedFrame = currentLoaded() else { return false }
        let box: [Int]
        if currentIndex > 0 {
            let previousName = measureNames[currentIndex - 1]
            if let stored = boxes[previousName], let storedBox = Self.intArray(stored) {
                box = try RoiModel.safeClampBox(frame: loadedFrame.frame, raw: storedBox)
            } else {
                let previous = currentIndex - 1 < measureFrames.count
                    ? measureFrames[currentIndex - 1] : JSONObject()
                func part(_ value: JSONValue?) -> JSONValue {
                    if let value = value, value.isTruthy { return value }
                    return .int(0)
                }
                guard let height = ConvertText.int(part(previous["height"])),
                      let width = ConvertText.int(part(previous["width"])) else {
                    return false
                }
                let central = RoiModel.clampedCentralBox(height: height, width: width)
                box = try RoiModel.safeClampBox(frame: loadedFrame.frame, raw: central)
            }
        } else {
            guard let norm = rememberedBox(flow: flow) else { return false }
            let (width, height) = frameSize(
                loadedFrame: loadedFrame, index: currentIndex, flow: flow)
            if width <= 0 || height <= 0 { return false }
            let raw = [
                try RoiPy.roundToInt(norm[0] * Double(width)),
                try RoiPy.roundToInt(norm[1] * Double(height)),
                try RoiPy.roundToInt(norm[2] * Double(width)),
                try RoiPy.roundToInt(norm[3] * Double(height)),
            ]
            let rect = try RoiModel.cornersToRect(corners: raw)
            box = try RoiModel.safeClampBox(frame: loadedFrame.frame, raw: rect)
        }
        setBox(box, named: currentName())
        return try onBoxChanged(box: .array(box.map { .int($0) }), flow: flow)
    }

    @discardableResult
    func confirmCurrent(flow: ConvertFlow) throws -> Bool {
        if !canConfirm(flow: flow) { return false }
        rememberCurrentBox(flow: flow)
        let index = currentIndex
        confirmed.insert(index)
        visited.insert(index)
        if index < measureNames.count - 1 {
            try setCurrentIndex(index + 1, flow: flow)
            flow.app?.roiProgressed()
            flow.publish()
            return true
        }
        if measureAnswered { return false }
        var answerRects = JSONObject()
        var answer = JSONObject()
        for name in measureNames {
            let box: [Int]
            if let stored = boxes[name], let storedBox = Self.intArray(stored) {
                box = storedBox
            } else {
                guard let first = measureNames.firstIndex(of: name) else { continue }
                let info = first < measureFrames.count
                    ? measureFrames[first] : JSONObject()
                func part(_ value: JSONValue?) -> JSONValue {
                    if let value = value, value.isTruthy { return value }
                    return .int(0)
                }
                guard let height = ConvertText.int(part(info["height"])),
                      let width = ConvertText.int(part(info["width"])) else {
                    throw ConvertPy.valueError("invalid literal for int()")
                }
                box = RoiModel.clampedCentralBox(height: height, width: width)
            }
            let rect = box.map { $0 }
            answerRects[name] = .array(rect.map { .int($0) })
            let corners = RoiModel.rectCorners(rect)
            answer[name] = .array(corners.map { .int($0) })
        }
        roiAnswer = answerRects
        measureAnswered = true
        cancelMeasureTimer()
        pendingBox = nil
        pendingIndex = nil
        clearPendingAsk()
        rest.clearPendingAsk()
        waitingApprove = true
        roiBack = false
        flow.publish()
        if let app = flow.app {
            app.roiConfirmed(answer)
        } else {
            if let askID = measureAskID {
                _ = flow.answer(askID, .object(answer))
            }
            _ = flow.requestState("CONVERT_APPROVE")
        }
        return true
    }

    @discardableResult
    func editFinished(flow: ConvertFlow) -> Bool {
        if flow.alive && pendingBox != nil {
            if !measureInflight && !measureTimerActive {
                maybeStartMeasure(flow: flow)
            }
        }
        return true
    }

    @discardableResult
    func onBoxChanged(box: JSONValue?, flow: ConvertFlow) throws -> Bool {
        if !flow.alive || measureAnswered { return false }
        if loaded[currentIndex] == nil { return false }
        guard let box = box else { return false }
        let raw: [Int]
        do {
            let items = try RoiPy.iterableValues(box)
            var doubles: [Double] = []
            for item in items {
                doubles.append(try RoiPy.pythonFloat(item))
            }
            if doubles.count != 4 { return false }
            var ints: [Int] = []
            for value in doubles {
                ints.append(try RoiPy.roundToInt(value))
            }
            raw = ints
        } catch let error as ServiceError
            where error.type == "ValueError" || error.type == "TypeError" {
            _ = error
            return false
        }
        guard let loadedFrame = loaded[currentIndex] else { return false }
        let clamped = try RoiModel.safeClampBox(frame: loadedFrame.frame, raw: raw)
        let name = currentName()
        setBox(clamped, named: name)
        verdictCurrent = false
        pendingBox = clamped
        pendingIndex = currentIndex
        markPending()
        maybeStartMeasure(flow: flow)
        flow.publish()
        return true
    }

    // MARK: - Initial and re-sent asks

    private func setBox(_ box: [Int], named name: String) {
        boxes[name] = .array(box.map { .int($0) })
    }

    private func initializeMeasureAsk(payload: JSONObject, askID: JSONValue?,
                                      flow: ConvertFlow) throws {
        var frames = Self.pythonList(payload["frames"])
        if frames.isEmpty {
            frames = roiFrames.map { .object($0) }
        }
        if !frames.isEmpty {
            let objects = frames.compactMap { $0.objectValue }
            if objects.count == frames.count {
                roiFrames = objects
            }
        }
        resetMeasureState(keepAnswer: false)
        let source: [JSONValue]
        if !frames.isEmpty {
            source = frames
        } else {
            source = roiFrames.map { .object($0) }
        }
        measureFrames = source.compactMap { $0.objectValue }
        measureNames = measureFrames.map { frame in
            guard let value = frame["name"] else { return "None" }
            return ConvertPy.str(value)
        }
        if payload.contains("id") {
            measureAskID = Self.normalID(payload["id"])
        } else {
            measureAskID = Self.normalID(askID)
        }
        measureAwaitingAsk = measureAskID == nil
        measureAskError = Self.normalID(payload["error"])
        var startMap = JSONObject()
        if let roisValue = payload["rois"], roisValue.isTruthy,
           let object = roisValue.objectValue {
            startMap = object
        }
        for name in measureNames {
            guard let raw = startMap[name], !raw.isNull else { continue }
            do {
                let items = try RoiPy.iterableValues(raw).map {
                    try RoiPy.roundedJSON($0)
                }
                let rect = try RoiModel.cornersToRect(corners: items)
                setBox(rect, named: name)
            } catch {
                continue
            }
        }
        roiBack = false
        if !measureNames.isEmpty {
            currentIndex = 0
            try setCurrentIndex(0, flow: flow)
        }
    }

    private func setMeasureAsk(payload: JSONObject, flow: ConvertFlow) throws {
        measureAskID = Self.normalID(payload["id"])
        measureAwaitingAsk = false
        measureAskError = Self.normalID(payload["error"])
        measureEpoch += 1
        cancelMeasureTimer()
        pendingBox = nil
        pendingIndex = nil
        verdictCurrent = false
        currentResult = nil
        verdicts.removeAll()
        measureAnswered = false
        histPending = false
        errorOutline = false
        var startMap = JSONObject()
        if let roisValue = payload["rois"], roisValue.isTruthy,
           let object = roisValue.objectValue {
            startMap = object
        }
        if !startMap.isEmpty {
            let loadedFrame = loaded[currentIndex]
            for name in measureNames {
                guard let boxValue = startMap[name], !boxValue.isNull else {
                    continue
                }
                let raw: [Int]
                do {
                    let items = try RoiPy.iterableValues(boxValue).map {
                        try RoiPy.roundedJSON($0)
                    }
                    raw = try RoiModel.cornersToRect(corners: items)
                } catch {
                    continue
                }
                var rect = raw
                if let loadedFrame = loadedFrame, name == currentName() {
                    rect = try RoiModel.safeClampBox(
                        frame: loadedFrame.frame, raw: rect)
                }
                setBox(rect, named: name)
            }
        }
        if currentLoaded() != nil {
            try showCurrentFrame(flow: flow)
        }
    }

    /// The half of the pending ask this stage owns.
    func clearPendingAsk() {
        pendingAskKind = nil
        pendingAskID = nil
    }

    func enterRoiBack(payload: JSONObject?, errorAsk: Bool, flow: ConvertFlow) {
        var frames: [JSONValue] = []
        if let payload = payload, let value = payload["frames"], value.isTruthy {
            frames = ConvertStagesMeasure.pythonList(value)
        }
        if frames.isEmpty {
            frames = roiFrames.map { .object($0) }
        }
        if frames.isEmpty {
            frames = measureFrames.map { .object($0) }
        }
        if !frames.isEmpty {
            let objects = frames.compactMap { $0.objectValue }
            if objects.count == frames.count {
                roiFrames = objects
            } else {
                roiFrames = objects
            }
        }
        let savedAnswer: JSONObject? = roiAnswer
        resetMeasureState(keepAnswer: true)
        measureFrames = frames.compactMap { $0.objectValue }
        measureNames = measureFrames.map { frame in
            guard let value = frame["name"] else { return "None" }
            return ConvertPy.str(value)
        }
        if errorAsk, let payload = payload {
            measureAskID = Self.normalID(payload["id"])
            measureAwaitingAsk = measureAskID == nil
            measureAskError = Self.normalID(payload["error"])
        } else {
            measureAskID = nil
            measureAwaitingAsk = true
            measureAskError = nil
        }
        var startMap = JSONObject()
        var useAnswer = false
        if let saved = savedAnswer, !saved.isEmpty {
            startMap = saved
            useAnswer = true
        } else if let payload = payload, let roisValue = payload["rois"],
                  roisValue.isTruthy {
            startMap = roisValue.objectValue ?? JSONObject()
        }
        for name in measureNames {
            guard let raw = startMap[name], !raw.isNull else { continue }
            do {
                let items = try RoiPy.iterableValues(raw).map {
                    try RoiPy.roundedJSON($0)
                }
                let rect: [Int]
                if useAnswer {
                    rect = items
                } else {
                    rect = try RoiModel.cornersToRect(
                        corners: .array(items.map { .int($0) }))
                }
                boxes[name] = .array(rect.map { .int($0) })
            } catch {
                continue
            }
        }
        roiBack = true
        if !measureNames.isEmpty {
            currentIndex = measureNames.count - 1
            try? setCurrentIndex(currentIndex, flow: flow)
        }
    }

    // MARK: - Snapshot

    private func measureTopBar(_ flow: ConvertFlow) -> JSONObject {
        let request: JSONObject
        if let job = flow.jobRequest, !job.isEmpty {
            request = job
        } else if let last = flow.lastRequest, !last.isEmpty {
            request = last
        } else {
            request = JSONObject()
        }
        var roll = ""
        if let value = request["roll"], value.isTruthy {
            roll = ConvertPy.str(value)
        }
        let name = currentName()
        let title = name.isEmpty ? "" : ConvertText.anchorDisplayName(name)
        let info = currentFrameInfo()
        var path = ""
        if let value = info["path"], value.isTruthy {
            path = ConvertPy.str(value)
        }
        let filename = ConvertText.pathName(path)
        let pieces = [title, filename].filter { !$0.isEmpty }
        var out = JSONObject()
        out["title"] = .string(roll)
        out["subtitle"] = .string(pieces.joined(separator: " \u{00B7} "))
        return out
    }

    private func measureSnapshot(_ flow: ConvertFlow) -> JSONValue {
        let names = measureNames
        var frames: [JSONValue] = []
        for frame in measureFrames {
            let nameValue = frame["name"]
            let name = (nameValue?.isTruthy ?? false) ? ConvertPy.str(nameValue!) : ""
            let pathValue = frame["path"]
            let path = (pathValue?.isTruthy ?? false) ? ConvertPy.str(pathValue!) : ""
            func number(_ value: JSONValue?) -> Int {
                let truthy: JSONValue
                if let value = value, value.isTruthy {
                    truthy = value
                } else {
                    truthy = .int(0)
                }
                return ConvertText.int(truthy) ?? 0
            }
            var entry = JSONObject()
            entry["name"] = .string(name)
            entry["path"] = .string(path)
            entry["width"] = .int(number(frame["width"]))
            entry["height"] = .int(number(frame["height"]))
            entry["filename"] = .string(ConvertText.pathName(path))
            entry["display_name"] = .string(ConvertText.anchorDisplayName(name))
            frames.append(.object(entry))
        }
        let name = currentName()
        let loadedFrame = currentLoaded()
        let info = currentFrameInfo()
        var width = 0
        var height = 0
        if let frame = loadedFrame?.frame {
            width = frame.width
            height = frame.height
        } else {
            let widthValue = info["width"]
            let heightValue = info["height"]
            let truthyW: JSONValue = (widthValue?.isTruthy ?? false)
                ? widthValue! : .int(0)
            let truthyH: JSONValue = (heightValue?.isTruthy ?? false)
                ? heightValue! : .int(0)
            if let w = ConvertText.int(truthyW), let h = ConvertText.int(truthyH) {
                width = w
                height = h
            }
        }
        var path = ""
        if let value = info["path"], value.isTruthy {
            path = ConvertPy.str(value)
        }
        let currentBox: [Int]?
        if !name.isEmpty, let stored = boxes[name] {
            currentBox = Self.intArray(stored)
        } else {
            currentBox = nil
        }
        var current = JSONObject()
        current["name"] = .string(name)
        current["display_name"] = .string(
            name.isEmpty ? "" : ConvertText.anchorDisplayName(name))
        current["path"] = .string(path)
        current["filename"] = .string(ConvertText.pathName(path))
        var frameObject = JSONObject()
        frameObject["name"] = .string(name)
        frameObject["path"] = .string(path)
        frameObject["width"] = .int(width)
        frameObject["height"] = .int(height)
        current["frame"] = .object(frameObject)
        current["box"] = currentBox.map { Self.boxJSON($0) } ?? .null
        if let loadedFrame = loadedFrame {
            current["image"] = loadedFrame.image ?? .null
            current["preview_size"] = .array(
                loadedFrame.previewSize.map { .int($0) })
            current["step"] = .int(loadedFrame.step)
        } else {
            current["image"] = .null
            current["preview_size"] = .null
            current["step"] = .null
        }
        current["frame_label"] = .string(frameLabel(currentIndex))
        current["loaded"] = .bool(loadedFrame != nil)
        if let error = loadErrors[currentIndex] {
            current["error"] = .string(error)
        } else {
            current["error"] = .null
        }
        let geometry = geometryText(currentBox)
        current["box_text"] = .object(geometry)

        var anchors: [JSONValue] = []
        for (index, anchorName) in names.enumerated() {
            let frame = index < measureFrames.count
                ? measureFrames[index] : JSONObject()
            let pathValue = frame["path"]
            let pathText = (pathValue?.isTruthy ?? false)
                ? ConvertPy.str(pathValue!) : ""
            let filename = ConvertText.pathName(pathText)
            let state: String
            if index == currentIndex {
                state = "now"
            } else if confirmed.contains(index) || visited.contains(index) {
                state = "done"
            } else {
                state = "next"
            }
            let (status, color) = anchorStatus(index: index)
            var entry = JSONObject()
            entry["index"] = .int(index)
            entry["name"] = .string(anchorName)
            entry["display_name"] = .string(
                ConvertText.anchorDisplayName(anchorName))
            entry["filename"] = .string(filename)
            entry["state"] = .string(state)
            entry["status"] = .string(status)
            entry["status_color"] = .string(color)
            entry["editable"] = .bool(state == "done")
            entry["edit_accessible_name"] = .string("Edit anchor \(index + 1)")
            anchors.append(.object(entry))
        }
        var breadcrumbs: [JSONValue] = []
        for (index, anchorName) in names.enumerated() {
            let display = ConvertText.anchorDisplayName(anchorName)
            var entry = JSONObject()
            entry["index"] = .int(index)
            entry["label"] = .string("\(index + 1). \(display)")
            entry["accessible"] = .string("\(index + 1). \(display) anchor")
            breadcrumbs.append(.object(entry))
        }
        let primaryEnabled = canConfirm(flow: flow)
        let nameDisplay = names.isEmpty ? "ROI" : ConvertText.anchorDisplayName(name)
        var note: JSONValue = .null
        var noteStatus: JSONValue = .null
        if !primaryEnabled, verdictCurrent, let result = currentResult,
           result["state"]?.stringValue == "invalid" {
            note = .string(RoiModel.tooFewBlocker)
            noteStatus = .string("error")
        }
        var secondary: [JSONValue] = []
        if currentIndex > 0 {
            var entry = JSONObject()
            entry["label"] = .string("Back")
            entry["variant"] = .string("default")
            secondary.append(.object(entry))
        }
        var cancelEntry = JSONObject()
        cancelEntry["label"] = .string("Cancel")
        cancelEntry["variant"] = .string("default")
        secondary.append(.object(cancelEntry))
        let reuse = canReuse(flow: flow)
        var verdictsOut = JSONObject()
        for index in verdicts.keys.sorted() {
            if let result = verdicts[index] {
                verdictsOut[String(index)] = ConvertText.jsonable(.object(result))
            }
        }
        let currentResultValue: JSONValue = currentResult.map {
            ConvertText.jsonable(.object($0))
        } ?? .null
        let verdictUIValue: JSONValue = currentResult.map {
            ConvertText.jsonable(.object(RoiModel.verdictUI($0)))
        } ?? .null
        var histogram = JSONObject()
        histogram["result"] = currentResultValue
        histogram["pending"] = .bool(histPending)
        var footer = JSONObject()
        footer["primary_label"] = .string("Confirm \(nameDisplay)")
        footer["primary_enabled"] = .bool(primaryEnabled)
        footer["note"] = note
        footer["note_status"] = noteStatus
        footer["secondary"] = .array(secondary)
        footer["reuse_visible"] = .bool(reuse)
        footer["reuse_enabled"] = .bool(reuse)
        footer["central_label"] = .string("Central 50%")
        footer["reuse_label"] = .string("Reuse previous")
        footer["back_visible"] = .bool(currentIndex > 0)
        footer["cancel_label"] = .string("Cancel")
        let pending = pendingBox != nil || measureInflight
        var out = JSONObject()
        out["active"] = .bool(!names.isEmpty)
        out["ask_id"] = measureAskID ?? .null
        out["ask_error"] = measureAskError ?? .null
        out["awaiting_ask"] = .bool(measureAwaitingAsk)
        out["names"] = .array(names.map { .string($0) })
        out["frames"] = .array(frames)
        out["current_index"] = .int(currentIndex)
        out["current_name"] = .string(name)
        out["current"] = .object(current)
        out["boxes"] = .object(boxes)
        out["verdicts"] = .object(verdictsOut)
        out["current_result"] = currentResultValue
        out["verdict_current"] = .bool(verdictCurrent)
        out["verdict_ui"] = verdictUIValue
        out["banner"] = .object(measureBanner)
        out["histogram"] = .object(histogram)
        out["geometry"] = .object(geometry)
        out["anchors"] = .array(anchors)
        out["anchor_rows"] = .array(anchors)
        out["breadcrumbs"] = .array(breadcrumbs)
        out["footer"] = .object(footer)
        out["can_confirm"] = .bool(primaryEnabled)
        out["primary_enabled"] = .bool(primaryEnabled)
        out["can_reuse"] = .bool(reuse)
        out["answered"] = .bool(measureAnswered)
        out["back_mode"] = .bool(roiBack)
        out["pending"] = .bool(pending)
        out["measure_inflight"] = .bool(measureInflight)
        out["pending_box"] = pendingBox.map { Self.boxJSON($0) } ?? .null
        out["error_outline"] = .bool(errorOutline)
        if let error = loadErrors[currentIndex] {
            out["load_error"] = .string(error)
        } else {
            out["load_error"] = .null
        }
        out["settled"] = .bool(measureSettled())
        out["top_bar"] = .object(measureTopBar(flow))
        out["role"] = .stringOrNull(roleFor(name))
        if let answer = roiAnswer {
            out["answer"] = .object(answer)
        } else {
            out["answer"] = .null
        }
        out["shutter"] = rest.shutterSnapshotValue()
        return ConvertText.jsonable(.object(out))
    }

    // MARK: - Small shared helpers

    private static func normalID(_ value: JSONValue?) -> JSONValue? {
        guard let value = value, !value.isNull else { return nil }
        return value
    }

    static func pythonList(_ value: JSONValue?) -> [JSONValue] {
        guard let value = value else { return [] }
        switch value {
        case .array(let items):
            return items
        case .object(let object):
            return object.keys.map { .string($0) }
        case .string(let text):
            return text.unicodeScalars.map { .string(String($0)) }
        default:
            return []
        }
    }

    private static func intArray(_ value: JSONValue) -> [Int]? {
        guard case .array(let items) = value else { return nil }
        var out: [Int] = []
        for item in items {
            guard let number = ConvertText.int(item) else { return nil }
            out.append(number)
        }
        return out
    }

    private static func boxJSON(_ box: [Int]) -> JSONValue {
        .array(box.map { .int($0) })
    }

}

extension RoiModel {
    /// rect_to_corners over an int rectangle, without throwing.
    static func rectCorners(_ box: [Int]) -> [Int] {
        guard box.count == 4 else { return box }
        return [box[0], box[1], box[0] + box[2], box[1] + box[3]]
    }
}
