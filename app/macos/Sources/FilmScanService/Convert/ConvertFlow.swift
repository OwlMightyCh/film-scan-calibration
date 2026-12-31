import CScanCore
import Foundation

/// One exposure-scan signature: folder, captures per frame and the files.
struct ExposureSignature: Equatable, Hashable {
    var folder: String
    var per: Int
    var files: [String]
}

/// One existing-file conflict question.
struct ConflictRequest {
    var conflicts: ConflictsResult
    var roll: String
    var frames: Int
    var plain: Bool
    var targetPath: String
    var targetSnapshot: DesiredOutputTarget
    var startGen: Int
}

/// The output target tuple.
struct DesiredOutputTarget: Equatable {
    var folderRaw: String
    var subfolder: String?
    var create: Bool
}

/// Conversion flow: Setup, plus the seams for the
/// Measure, Review, shutter and Done parts and the picture cache.
public final class ConvertFlow: ConvertFlowLink, ServiceFlow, @unchecked Sendable {
    let ctx: Context
    public let settings: Settings
    let app: AppFlowLink?
    public let pictures: ConvertPictures
    public let stages: ConvertStages

    // Setup state
    var folder: String?
    var alive = true
    var locked = false
    var paused = false
    var screenHidden = false
    var updating = false
    var state: String?

    var checkGen = 0
    var rollGen = 0
    var exifGen = 0
    var folderSerial = 0
    var startGen = 0
    var conflictGen = 0
    var outputGen = 0
    var outputPendingGen: Int?
    var outputTimer: TimerHandle?
    var outputTimerActive = false
    /// OUTPUT_DEBOUNCE; tests may shorten the wait.
    var outputDebounce = ConvertConstants.outputDebounce

    public let model: CaptureModel
    var orientation = Orientation()
    var flatPref: String?
    var flatPrefSet = false
    var flatsArg: FlatsArgument?
    var family: String?
    var rollText = ""
    var rollProblem: String?
    var rollChecking = false
    var preflight: Preflight?
    var checkError: String?
    var preflightLoading = false
    var keepRoles = false
    var exposureChecks: [Check]?
    var exposureFolder: String?
    var exposureKey: ExposureSignature?
    var exposurePending = false
    var selectedKey: String?
    var frameGroups: [[String]] = []
    var combinedChecks: [Check] = []
    var warningKeys: Set<String> = []
    var exifCache: [[String]: JSONValue] = [:]
    var exifPendingKeys: Set<[String]> = []
    var startEnabled = false
    var startWaiting = false
    var conflictsPending = false
    var conflictRequest: ConflictRequest?
    var lastRequest: JSONObject?
    var lastMessage: String?
    var footerNote: String?
    var footerNoteStatus: String?
    var cancelBanner: String?
    var jobRequest: JSONObject?
    var jobFrameCount = 0
    var jobPrepared = false

    // Done / job results shared with the stages seam.
    var result: JSONObject?
    var doneAvailable = false
    var elapsed: Double?
    var approvedValues: JSONValue?

    // Output state
    var outputFolder = ""
    var outputSubfolder = ""
    var outputUseSubfolder = true
    var folderCustomised = false
    var subfolderFollowsName = true
    var libraryDefaultDisplay = ""
    var outputFresh = false
    var outputResult: DestinationResult?
    var outputFolderErr = ""
    var outputSubErr = ""
    var outputBlocker = ""

    // Picture view state owned by the flow; the caches live in `pictures`.
    var selGen = 0
    var tileSide = ConvertConstants.tileMaxSide
    var tilePixels = 0
    var previewWidth = 0
    var dpr = 1.0
    var visibleFrames: [JSONValue]?
    var sheetVisible = true
    var zoomActual = false
    var zoomPercent: Int?

    /// Work closures (the flow
    /// hands them to loop.submit). Tests replace them to defer or count jobs.
    var workCheckFolder: (String, String, FlatsArgument, Bool) throws -> Preflight = {
        try PreflightCheck.checkFolder(folder: $0, mode: $1, flats: $2, longSet: $3)
    }
    var workCheckExposures: (Preflight) throws -> [Check] = {
        try PreflightCheck.checkExposures($0)
    }
    var workFrameExif: ([String]) throws -> [JSONObject] = {
        try PreflightCheck.frameExif(files: $0)
    }
    var workRollProblem: (String?) -> String? = {
        PreflightCheck.rollProblem($0)
    }
    var workDestination: (String?, String?, Bool) -> DestinationResult = {
        ConvertDestination.check(folder: $0, subfolder: $1, createFolder: $2)
    }
    var workConflicts: (String, String, Int, Bool) -> ConflictsResult = {
        ConvertDestination.conflicts(path: $0, roll: $1, frames: $2, plain: $3)
    }

    public init(ctx: Context, app: AppFlowLink? = nil,
                pictures: ConvertPictures = NothingDecodedConvertPictures(),
                stages: ConvertStages = ConvertStagesMeasure()) {
        self.ctx = ctx
        self.settings = ctx.settings
        self.app = app ?? (ctx.flow("app") as? AppFlowLink)
        self.pictures = pictures
        self.stages = stages
        let model = CaptureModel()
        self.model = model
        model.onChanged = { [weak self] in self?.onModelChanged() }
        stages.resetAll(flow: self)
        if let queue = pictures as? ConvertPictureQueue { queue.flow = self }
    }

    // MARK: - Small helpers

    func publish() {
        ctx.loop.publish("convert")
    }

    @discardableResult
    func requestState(_ state: String) -> String? {
        app?.requestState(state)
    }

    @discardableResult
    func answer(_ askID: JSONValue, _ value: JSONValue) -> Bool {
        app?.answer(askID, value) ?? false
    }

    public func frameCount() -> Int {
        model.frameCount()
    }

    func modeArg() -> String {
        model.mode == "superpixel" ? "superpixel" : "pixelshift"
    }

    func pictureMode() -> String {
        model.mode == "superpixel" ? "superpixel" : "pixelshift"
    }

    func fk(_ key: String) -> [String] {
        model.files(key)
    }

    // MARK: - Picture context and seams

    func picturesAllowed() -> Bool {
        alive && !paused && !screenHidden && !preflightLoading && !model.order.isEmpty
    }

    func tileMaxSide() -> Int {
        let pixels = tilePixels == 0 ? 0 : tilePixels
        let needed = max(ConvertConstants.tileMaxSide, pixels)
        for step in ConvertConstants.tileSteps where step >= needed {
            return min(ConvertConstants.tileMaxLimit, step)
        }
        return ConvertConstants.tileMaxLimit
    }

    func dprValue() -> Double {
        var value = dpr
        if value == 0 { value = 1.0 }
        if value.isNaN { value = 1.0 }
        return max(1.0, value)
    }

    func canvasMaxSide() -> Int {
        let width = max(1, previewWidth == 0 ? 0 : previewWidth)
        let product = Double(width) * dprValue()
        if !product.isFinite {
            return ConvertConstants.canvasMaxLimit
        }
        let needed = Int(product.rounded(.toNearestOrEven))
        return max(ConvertConstants.canvasMaxSide,
                   min(ConvertConstants.canvasMaxLimit, needed))
    }

    func pictureContext() -> ConvertPictureContext {
        ConvertPictureContext(
            mode: model.mode,
            pictureMode: pictureMode(),
            order: model.order,
            filesByKey: model.filesByKey,
            flat: model.flat,
            selectedKey: selectedKey,
            orientation: orientation,
            paused: paused,
            screenHidden: screenHidden,
            sheetVisible: sheetVisible,
            tilePixels: tilePixels,
            previewWidth: previewWidth,
            dpr: dpr,
            visibleFrames: visibleFrames,
            alive: alive,
            picturesAllowed: picturesAllowed(),
            tileMaxSide: tileMaxSide(),
            canvasMaxSide: canvasMaxSide(),
            tileSide: tileSide,
            zoomActual: zoomActual,
            zoomPercent: zoomPercent,
            selectionGeneration: selGen)
    }

    func updatePictureContext() {
        pictures.setContext(pictureContext())
    }

    func resetPictures() {
        selGen += 1
        tileSide = ConvertConstants.tileMaxSide
        updatePictureContext()
        pictures.reset()
    }

    func pumpPictures() {
        updatePictureContext()
        pictures.pump()
    }

    func onTilePixelsChanged() {
        if !alive { return }
        let wanted = tileMaxSide()
        if wanted <= tileSide { return }
        tileSide = wanted
        pumpPictures()
    }

    // MARK: - Reset and shutdown

    public func reset() {
        folder = nil
        folderSerial += 1
        checkGen += 1
        rollGen += 1
        exifGen += 1
        outputGen += 1
        startGen += 1
        conflictGen += 1
        model.clear()
        selectedKey = nil
        frameGroups = []
        combinedChecks = []
        warningKeys = []
        preflight = nil
        checkError = nil
        preflightLoading = false
        exposureChecks = nil
        exposurePending = false
        cancelBanner = nil
        conflictRequest = nil
        conflictsPending = false
        doneAvailable = false
        result = nil
        elapsed = nil
        jobRequest = nil
        jobFrameCount = 0
        jobPrepared = false
        stages.resetAll(flow: self)
        resetPictures()
        cancelOutputTimer()
        publish()
    }

    public func shutdown() {
        alive = false
        cancelOutputTimer()
        stages.cancelTimers()
    }

    // MARK: - Model changes, exposures, roll validation

    func onModelChanged() {
        if updating { return }
        if !model.filesByKey.isEmpty {
            flatPref = model.flat
            flatPrefSet = true
        }
        exifPendingKeys = []
        updateFooter()
        pumpPictures()
        publish()
    }

    func exposureSignature(_ pf: Preflight?) -> ExposureSignature? {
        guard let pf = pf else { return nil }
        var per = 3
        if let first = pf.frames.first, first.count == 6 { per = 6 }
        if model.longSet { per = 6 }
        return ExposureSignature(folder: folder ?? "", per: per, files: pf.files)
    }

    func exposuresReady() -> Bool {
        guard let preflight = preflight else { return false }
        if preflight.files.isEmpty { return true }
        guard let key = exposureKey else { return false }
        return key == exposureSignature(preflight)
    }

    func mergeChecks() -> [Check] {
        guard let preflight = preflight else { return [] }
        var base = preflight.checks
        if let checks = exposureChecks, exposuresReady() {
            base += ConvertText.rejudgeExposures(checks, longSet: model.longSet)
        }
        return base
    }

    func refreshAfterChecks() {
        combinedChecks = mergeChecks()
        updateWarningKeys()
        updateFooter()
        publish()
    }

    func updateWarningKeys() {
        var keys: Set<String> = []
        for check in combinedChecks {
            guard check.level == "warning" || check.level == "blocker",
                  let frame = check.frame else { continue }
            if let key = model.keyForFrame(frame) {
                keys.insert(key)
            }
        }
        warningKeys = keys
    }

    // MARK: - Link conformance, state changes and job end

    public func reloadRolls() {}

    public func onLog(_ text: String) {}
    public func onStep(_ k: Int, _ n: Int, _ text: String) {}
    public func onCount(_ k: Int, _ n: Int, _ text: String) {}

    public func onPhase(_ name: String) {
        stages.phase(name, flow: self)
    }

    public func onFrameStarted(_ frame: Int) {
        stages.frameStarted(frame, flow: self)
    }

    public func onAsk(_ askID: JSONValue, _ kind: String, _ ask: JSONObject) {
        stages.onAsk(askID.isNull ? nil : askID, kind: kind, payload: ask, flow: self)
    }

    public func onAsk(askID: JSONValue?, kind: String?, payload: JSONObject) {
        stages.onAsk(askID, kind: kind, payload: payload, flow: self)
    }

    public func jobEnded(_ outcome: String, _ payload: JSONObject?) {
        stages.jobEnded(outcome, payload, flow: self)
    }

    public func onStateChanged(_ old: State, _ new: State, _ event: Event?) {
        let newS = new.rawValue
        state = newS
        if newS == "CONVERT_MERGING_ANCHORS" {
            if !jobPrepared {
                if let appRequest = app?.jobRequest, !appRequest.isEmpty {
                    jobRequest = appRequest
                }
                if jobRequest == nil || jobRequest?.isEmpty == true {
                    jobRequest = lastRequest ?? JSONObject()
                }
                if jobFrameCount == 0 {
                    jobFrameCount = model.frameCount()
                }
                let request = jobRequest ?? JSONObject()
                let familyValue = request["film_family"]
                let modeValue: JSONValue?
                if request["long_set"]?.isTruthy ?? false {
                    modeValue = .string("pixelshift_long")
                } else {
                    modeValue = request["mode"]
                }
                if let familyValue = familyValue,
                   case .string(let familyText) = familyValue,
                   familyText == "negative" || familyText == "reversal" {
                    settings.lastFilmFamily = familyText
                }
                if let modeValue = modeValue,
                   case .string(let modeText) = modeValue,
                   ConvertConstants.validScanModes.contains(modeText) {
                    settings.lastScanMode = modeText
                }
                do {
                    try settings.save()
                } catch {}
                prepareForJob()
                jobPrepared = true
            }
            stages.stateChanged(newS, old: old, event: event, flow: self)
        } else if newS == "CONVERT_BAKING" {
            if let appValues = app?.approvedValues {
                approvedValues = ConvertText.jsonable(.object(appValues))
            }
            stages.stateChanged(newS, old: old, event: event, flow: self)
        } else if newS == "CONVERT_SETUP" {
            stages.stateChanged(newS, old: old, event: event, flow: self)
            jobPrepared = false
            if paused {
                paused = false
                pictures.resume()
                pumpPictures()
                submitOutputCheck()
            }
        } else if newS == "CONVERT_DONE" || newS == "CONVERT_FAILED" {
            jobPrepared = false
            stages.stateChanged(newS, old: old, event: event, flow: self)
        } else {
            stages.stateChanged(newS, old: old, event: event, flow: self)
        }
        publish()
    }

    func prepareForJob() {
        if let appRequest = app?.jobRequest, !appRequest.isEmpty,
           jobRequest == nil || jobRequest?.isEmpty == true {
            jobRequest = appRequest
        }
        if jobRequest == nil || jobRequest?.isEmpty == true {
            jobRequest = lastRequest ?? JSONObject()
        }
        if jobFrameCount == 0 {
            if let appCount = app?.jobFrameCount, appCount > 0 {
                jobFrameCount = appCount
            } else {
                jobFrameCount = model.frameCount()
            }
        }
        doneAvailable = false
        result = nil
        elapsed = nil
        approvedValues = nil
        stages.resetForJob(flow: self)
        pausePreviews()
    }

    public func clearCancelledBanner() {
        cancelBanner = nil
        publish()
    }

    public func showCancelledBanner(_ text: String?) {
        cancelBanner = text ?? "Conversion cancelled \u{00B7} Output unchanged"
        publish()
    }

    public func closeExposureDialog() {
        stages.closeExposureDialog(flow: self)
        publish()
    }

    // MARK: - Snapshot

    public func snapshot() -> JSONValue {
        let stage = stages.snapshot(self)
        var data = JSONObject()
        data["setup"] = setupSnapshot()
        data["measure"] = stage.measure
        data["review"] = stage.review
        data["ask"] = stage.ask
        data["done"] = stage.done
        return ConvertText.jsonable(.object(data))
    }
}
