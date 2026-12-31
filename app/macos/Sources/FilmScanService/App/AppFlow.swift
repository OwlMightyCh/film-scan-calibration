import Foundation

/// A job as the App flow owns it: the native Job or a test double.
public protocol AppJob: AnyObject {
    var isRunning: Bool { get }
    func answer(_ askId: JSONValue, _ value: JSONValue)
    func cancel()
}

extension Job: AppJob {}

/// A job start that waits for a cancelled job to end.
struct PendingStart {
    let flowName: String?
    let module: String
    let request: JSONObject
}

/// Starts one job for a module and request; returns the running job.
public typealias AppJobStarter = (_ module: String, _ request: JSONObject,
                                  _ listener: JobListener) throws -> AppJob

/// The application flow of the service: state machine,
/// navigation, first run, job ownership, hand-offs, failures and quit.
public final class AppFlow: ServiceFlow, JobListener, AppFlowLink {
    public static let appName = "Film Scan"
    static let logLimit = 20000
    static let logTail = 200

    static let folderChangedWords = [
        "output folder changed", "changed during the conversion",
        "appeared in the folder", "appeared in the output folder",
        "was not there at the start", "is in the output folder",
    ]
    static let scanLightTooltip = "Calibration uses the measured spectrum of "
        + "the CuteNew RGB Pro Light Source. Named for reproducibility only; "
        + "no affiliation."

    // MARK: - Stored state

    let ctx: Context
    let settings: Settings
    public let machine: StateMachine
    public let progress: ConvertProgress

    var convertFolder: String?
    public var convertRequest: JSONObject?
    var rollFolder: String?
    var activeRollFolder: String?
    var convertLoaded = false
    var rollOpenedFolder: String?
    var inShowState = false

    var job: AppJob?
    /// The running job was cancelled and is still finishing.
    var jobCancelled = false
    /// A start pressed while a cancelled job finishes; it runs when that job has ended.
    var pendingStart: PendingStart?
    var jobKind: String?
    var jobFlow: String?
    var jobModule: String?
    public var jobRequest: JSONObject?
    var jobOutputFolder: String?
    var jobOutputExisted = false
    var jobOutputHiddenBefore = Set<String>()
    var conversionFrameCount = 0
    public var jobFrameCount: Int? { conversionFrameCount }
    public var jobElapsed: Double?
    var previousDir: String?
    var currentAsk: JSONObject?
    var currentAskId: JSONValue?
    var roiFrames: [JSONValue]?
    var roiAnswer: JSONObject?
    var roiBack = false
    var approveAsk: JSONObject?
    public var approvedValues: JSONObject?
    public var result: JSONObject?
    var failure: JSONObject?
    var jobStep: JSONObject?
    var lastAsk: JSONObject?
    public var lines: [String] = []
    var jobStartedAt: Double?
    var jobStartTime: Double?
    var lastOutcome: String?
    var lastResult: JSONValue?
    public var lastMessage: String?
    var cancelledBanner: String?
    var recentRolls: [RollSummary] = []
    var recentKey: RecentKey?
    var quitAfterCancel = false
    var finishedQuit = false
    var closing = false
    var dropGen = 0

    struct RecentKey: Equatable {
        let paths: [String]
        let outputs: String
        let historyOn: Bool
    }

    /// Test seam: when nil, jobs start from `JobBodies` on a JobGroup.
    var jobStarter: AppJobStarter?
    private var jobGroup: JobGroup?

    // MARK: - Init

    public init(ctx: Context, jobStarter: AppJobStarter? = nil) {
        self.ctx = ctx
        self.settings = ctx.settings
        self.jobStarter = jobStarter
        try? settings.seedRecentRollsIfNeeded()
        var initial = State.START
        if !settings.setupCompleted && settings.camera == nil && settings.scanLight == nil {
            initial = .FIRST_RUN
        }
        self.machine = StateMachine(initial: initial)
        self.progress = ConvertProgress()
        self.machine.listener = { [weak self] old, new, event in
            self?.onStateChanged(old, new, event)
        }
    }

    // MARK: - Cross-flow links

    var convertLink: ConvertFlowLink? { ctx.flow("convert") as? ConvertFlowLink }
    var calibrateLink: CalibrateFlowLink? { ctx.flow("calibrate") as? CalibrateFlowLink }

    func publish() {
        ctx.loop.publish("app")
    }

    func emit(_ event: String, _ payload: JSONObject = JSONObject()) {
        ctx.loop.emit(event, payload)
    }

    func notifyConvertOpen(_ folder: String, changed: Bool) {
        convertLink?.openFolder(folder)
        convertLoaded = true
    }

    func routeOnLog(_ owner: String, _ text: String) {
        if owner == "convert" { convertLink?.onLog(text) }
        else if owner == "calibrate" { calibrateLink?.onLog(text) }
    }

    func routeOnStep(_ owner: String, _ k: Int, _ n: Int, _ text: String) {
        if owner == "convert" { convertLink?.onStep(k, n, text) }
        else if owner == "calibrate" { calibrateLink?.onStep(k, n, text) }
    }

    func routeOnCount(_ owner: String, _ k: Int, _ n: Int, _ text: String) {
        if owner == "convert" { convertLink?.onCount(k, n, text) }
        else if owner == "calibrate" { calibrateLink?.onCount(k, n, text) }
    }

    func routeOnPhase(_ owner: String, _ name: String) {
        if owner == "convert" { convertLink?.onPhase(name) }
        else if owner == "calibrate" { calibrateLink?.onPhase(name) }
    }

    func routeOnFrameStarted(_ owner: String, _ frame: Int) {
        if owner == "convert" { convertLink?.onFrameStarted(frame) }
        else if owner == "calibrate" { calibrateLink?.onFrameStarted(frame) }
    }

    func routeOnAsk(_ owner: String, _ askId: JSONValue?, _ kind: String,
                    _ ask: JSONObject) {
        if owner == "convert" {
            convertLink?.onAsk(askId ?? .null, kind, ask)
        }
    }

    func routeJobEnded(_ owner: String, _ outcome: String, _ payload: JSONObject?) {
        if owner == "convert" { convertLink?.jobEnded(outcome, payload) }
        else if owner == "calibrate" { calibrateLink?.jobEnded(outcome, payload) }
    }

    func routeStateChanged(_ owner: String, _ old: State, _ new: State, _ event: Event?) {
        if owner == "convert" { convertLink?.onStateChanged(old, new, event) }
        else if owner == "calibrate" { calibrateLink?.onStateChanged(old, new, event) }
    }

    // MARK: - State machine listener

    func onStateChanged(_ old: State, _ new: State, _ event: Event?) {
        if old == new {
            routeStateChanged("convert", old, new, event)
            routeStateChanged("calibrate", old, new, event)
            publish()
            return
        }
        showState(new)
        routeStateChanged("convert", old, new, event)
        routeStateChanged("calibrate", old, new, event)
        publish()
    }

    func showState(_ state: State) {
        inShowState = true
        defer { inShowState = false }
        if state == .CALIBRATE_SETUP && rollFolder == nil {
            machine.enter(.CALIBRATE_EMPTY)
            return
        }
        if state == .START || state == .CONVERT_EMPTY {
            resetConvert()
        }
        if state == .CONVERT_SETUP && convertFolder != nil {
            convertLoaded = true
        }
        if state == .CALIBRATE_SETUP && rollFolder != nil {
            if rollOpenedFolder != rollFolder, let folder = rollFolder {
                rollOpenedFolder = folder
                calibrateLink?.openRoll(folder, record: nil)
            }
        }
    }

    func resetConvert() {
        convertFolder = nil
        convertRequest = nil
        convertLoaded = false
        cancelledBanner = nil
        convertLink?.reset()
    }

    /// Ask for a state change the way the window's state machine fires events.
    public func requestState(_ state: String) -> String {
        requestStateValue(.string(state))
    }

    @discardableResult
    func requestStateValue(_ stateValue: JSONValue?) -> String {
        let text = PythonNone.stringOrNone(stateValue) ?? "None"
        guard let target = State(rawValue: text) else {
            return machine.state.rawValue
        }
        let current = machine.state
        if target == current {
            publish()
            return current.rawValue
        }
        let candidates = machine.transitions().filter { $0.target == target }
        var moved = false
        if !candidates.isEmpty {
            let unguarded = candidates.filter { $0.guard == nil }
            var chosen: Transition? = unguarded.first
            var guardName: String? = nil
            if chosen == nil {
                if candidates.count == 1 {
                    chosen = candidates[0]
                } else {
                    let preferred: [String: (Event, String)] = [
                        "\(current.rawValue)>\(target.rawValue)@ROI":
                            (.confirm_roi, "more_anchors"),
                        "\(current.rawValue)>\(target.rawValue)@APPROVE":
                            (.confirm_roi, "last_anchor"),
                        "\(current.rawValue)>\(target.rawValue)@DONE":
                            (.convert_another, "to_setup"),
                    ]
                    var pick: (Event, String)?
                    if current == .CONVERT_ROI && target == .CONVERT_ROI {
                        pick = preferred["\(current.rawValue)>\(target.rawValue)@ROI"]
                    } else if current == .CONVERT_ROI && target == .CONVERT_APPROVE {
                        pick = preferred["\(current.rawValue)>\(target.rawValue)@APPROVE"]
                    } else if current == .CONVERT_DONE && target == .CONVERT_SETUP {
                        pick = preferred["\(current.rawValue)>\(target.rawValue)@DONE"]
                    }
                    if let pick = pick {
                        chosen = candidates.first {
                            $0.event == pick.0 && $0.guard == pick.1
                        }
                    }
                    if chosen == nil { chosen = candidates[0] }
                }
                guardName = chosen?.guard
            }
            if target == .CONVERT_BAKING && approveAsk != nil {
                let askId: JSONValue? = currentAskId ?? approveAsk?["id"].flatMap(nonNull)
                if let askId = askId {
                    _ = answer(askId, .string("bake"))
                }
                rememberApprovedValues()
                currentAsk = nil
                currentAskId = nil
            }
            if current == .CONVERT_APPROVE && target == .CONVERT_ROI {
                let ask = pickTruthyObject(approveAsk) ?? pickTruthyObject(currentAsk) ?? JSONObject()
                let askId: JSONValue? = currentAskId ?? ask["id"].flatMap(nonNull)
                if let askId = askId {
                    _ = answer(askId, .string("back"))
                }
                backToRectanglesState()
                currentAsk = nil
                currentAskId = nil
            }
            if current == .CONVERT_APPROVE && target == .CONVERT_SETUP {
                let ask = pickTruthyObject(approveAsk) ?? pickTruthyObject(currentAsk) ?? JSONObject()
                let askId: JSONValue? = currentAskId ?? ask["id"].flatMap(nonNull)
                if let askId = askId {
                    _ = answer(askId, .string("cancel"))
                }
                approveAsk = nil
                currentAsk = nil
                currentAskId = nil
            }
            if current == .CONVERT_EXPOSURE_PROMPT && target == .CONVERT_MERGING_ANCHORS {
                currentAsk = nil
                currentAskId = nil
            }
            if let chosen = chosen {
                do {
                    if let guardName = guardName {
                        try machine.fire(chosen.event, guard: guardName)
                    } else {
                        try machine.fire(chosen.event)
                    }
                    moved = true
                } catch {
                    moved = false
                }
            }
        }
        if !moved && target != machine.state {
            machine.enter(target)
            publish()
        }
        if ACTIVE_STATES.contains(current)
            && (target == .CONVERT_SETUP || target == .CALIBRATE_SETUP) {
            if target == .CONVERT_SETUP && (convertLoaded || convertFolder != nil) {
                showCancelledBanner(nil)
            }
            cancelJob()
        }
        return machine.state.rawValue
    }

    // MARK: - Queries

    public func elapsed() -> Double {
        guard let start = jobStartTime else { return 0.0 }
        return max(0.0, monotonicSeconds() - start)
    }

    public var isRunning: Bool { job != nil }

    func isLocked() -> Bool {
        LOCKED_STATES.contains(machine.state)
    }

    func isFirstRun() -> Bool {
        machine.state == .FIRST_RUN
    }

    func jobActiveForClose() -> Bool {
        job != nil || ACTIVE_STATES.contains(machine.state)
    }

    public func canQuit() -> Bool {
        !jobActiveForClose()
    }

    // MARK: - Record history

    static func pathKey(_ path: String) -> String {
        PyFile.resolve(PyFile.expand(path))
    }

    func invalidateRolls() {
        recentKey = nil
    }

    // MARK: - Navigation and intents

    public func requestMode(_ mode: String) {
        requestModeValue(.string(mode))
    }

    func requestModeValue(_ modeValue: JSONValue?) {
        guard let mode = modeValue?.stringValue, mode == "convert" || mode == "calibrate"
        else { return }
        if isLocked() || isFirstRun() { return }
        let current = StateMachine.mode(for: machine.state)
        if current == mode { return }
        if mode == "convert" {
            if convertLoaded && convertFolder != nil {
                machine.enter(.CONVERT_SETUP)
            } else {
                machine.enter(.CONVERT_EMPTY)
            }
        } else {
            if rollFolder != nil {
                machine.enter(.CALIBRATE_SETUP)
            } else {
                machine.enter(.CALIBRATE_EMPTY)
            }
        }
        publish()
    }

    public func requestStart() {
        if isLocked() || machine.state == .START || machine.state == .FIRST_RUN {
            return
        }
        machine.enter(.START)
        publish()
    }

    public func openScanFolder(_ path: JSONValue?) {
        if isLocked() || isFirstRun() { return }
        let folder = PyFile.expand(PyFile.pyStr(path))
        let changed = convertFolder != folder || !convertLoaded
        convertFolder = folder
        try? settings.recordScanFolder(folder)
        invalidateRolls()
        let state = machine.state
        if state == .START || state == .CONVERT_EMPTY || state == .CALIBRATE_EMPTY {
            _ = try? machine.fire(.open_scan_folder)
        } else if state == .CONVERT_SETUP {
            if changed { convertLoaded = false }
        } else {
            machine.enter(.CONVERT_SETUP)
        }
        if machine.state == .CONVERT_SETUP {
            if changed { cancelledBanner = nil }
            notifyConvertOpen(folder, changed: changed)
        }
        publish()
    }

    public func openRollFolder(_ path: JSONValue?) {
        if isLocked() || isFirstRun() { return }
        let folder = PyFile.expand(PyFile.pyStr(path))
        rollFolder = folder
        activeRollFolder = folder
        recordRoll(folder, meta: JSONObject())
        rollOpenedFolder = folder
        calibrateLink?.openRoll(folder, record: nil)
        let state = machine.state
        if state == .START || state == .CONVERT_EMPTY || state == .CALIBRATE_EMPTY {
            _ = try? machine.fire(.open_roll_folder)
        } else if state == .CALIBRATE_SETUP {
            calibrateLink?.refreshSettings()
        } else {
            machine.enter(.CALIBRATE_SETUP)
        }
        invalidateRolls()
        publish()
    }

    func openRollWithRecord(_ folder: String, record: String?) {
        recordRoll(folder, meta: JSONObject())
        if let record = record, !record.isEmpty, let calibrate = calibrateLink {
            calibrate.openRoll(folder, record: record)
        } else {
            calibrateLink?.openRoll(folder, record: nil)
        }
        rollOpenedFolder = folder
        invalidateRolls()
        publish()
    }

    public func openLastScanFolder() {
        guard let path = settings.lastScanFolder, !path.isEmpty else { return }
        let expanded = PyFile.expand(path)
        if PyFile.isDirectory(expanded) {
            openScanFolder(.string(path))
        }
    }

    public func clearHistory() throws {
        try settings.clearHistory()
        invalidateRolls()
        convertLink?.reloadRolls()
        calibrateLink?.reloadRolls()
        publish()
    }

    public func clearMessage() {
        lastMessage = nil
        publish()
    }

    public func setAppearance(_ pref: JSONValue?) {
        guard let text = pref?.stringValue,
              text == "system" || text == "light" || text == "dark" else { return }
        settings.appearance = text
        try? settings.save()
        publish()
    }

    // MARK: - First run

    func finishFirstRun() {
        if machine.state != .FIRST_RUN { return }
        _ = try? machine.fire(.complete_first_run)
        convertLink?.refreshSettings()
        calibrateLink?.refreshSettings()
        publish()
    }

    public func submitFirstRun(camera: JSONValue?, scanLight: JSONValue?) {
        guard let camera = nonNull(camera), let scanLight = nonNull(scanLight) else { return }
        let lightText = pythonString(scanLight)
        if lightText != "cutenew_rgb_pro" && lightText != "other" { return }
        settings.camera = PyFile.pyStr(camera)
        settings.scanLight = lightText
        settings.setupCompleted = true
        try? settings.save()
        finishFirstRun()
    }

    public func skipFirstRun() {
        settings.setupCompleted = true
        try? settings.save()
        finishFirstRun()
    }

    // MARK: - Conversion job

    func convertFrameCount(_ request: JSONObject) -> Int? {
        if let flow = convertLink {
            return flow.frameCount()
        }
        if let raw = request["_frames"], case .int(let number) = raw {
            return number
        }
        return nil
    }

    func prepareJobTracking(_ request: JSONObject) {
        jobRequest = request
        jobKind = "conversion"
        if let out = nonNull(request["out_dir"]) {
            jobOutputFolder = PyFile.expand(PyFile.pyStr(out))
        } else {
            jobOutputFolder = nil
        }
        jobOutputExisted = false
        jobOutputHiddenBefore = []
        if let out = jobOutputFolder {
            jobOutputExisted = PyFile.isDirectory(out)
            if jobOutputExisted {
                var hidden = Set<String>()
                for name in PyFile.entries(out) ?? [] {
                    let path = PyFile.join(out, name)
                    if PyFile.isDirectory(path)
                        && (name.hasPrefix(".anchor-") || name.hasPrefix(".export-")) {
                        hidden.insert(name)
                    }
                }
                jobOutputHiddenBefore = hidden
            }
        }
        progress.reset()
        currentAsk = nil
        currentAskId = nil
        roiFrames = nil
        roiAnswer = nil
        roiBack = false
        approveAsk = nil
        approvedValues = nil
        result = nil
        failure = nil
        jobElapsed = nil
        previousDir = nil
        jobStep = nil
        if let count = convertFrameCount(request) {
            conversionFrameCount = count
        }
    }

    @discardableResult
    public func startJob(_ flowName: String, _ module: String, _ request: JSONObject) throws -> Job? {
        do {
            return try startJobValue(flowName: flowName, module: module, request: request) as? Job
        } catch {
            if AppFlow.isConversion(flowName) {
                failure = startFailure(errorMessage(error))
            }
            throw error
        }
    }

    @discardableResult
    func startJobValue(flowName: String?, module: String, request: JSONObject) throws -> AppJob {
        if let job = job {
            guard startWaits else {
                throw ServiceError.runtime("a job is already running")
            }
            pendingStart = PendingStart(flowName: flowName, module: module, request: request)
            jobStartedAt = Date().timeIntervalSince1970
            jobStartTime = monotonicSeconds()
            jobStep = nil
            progress.reset()
            publish()
            return job
        }
        let isConversion = AppFlow.isConversion(flowName)
        let kind = isConversion ? "conversion" : "calibration"
        let flow = isConversion ? "convert" : "calibrate"
        if kind == "conversion" {
            prepareJobTracking(request)
        } else {
            jobRequest = request
        }
        jobKind = kind
        jobFlow = flow
        jobModule = module
        job = nil
        jobCancelled = false
        jobStartedAt = Date().timeIntervalSince1970
        jobStartTime = monotonicSeconds()
        lastOutcome = nil
        lastResult = nil
        lastAsk = nil
        jobStep = nil
        let started: AppJob
        if let starter = jobStarter {
            started = try starter(module, request, self)
        } else {
            guard let body = JobBodies.body(for: module) else {
                throw ServiceError.runtime("no job body registered for \(module)")
            }
            let group: JobGroup
            if let existing = jobGroup {
                group = existing
            } else {
                let created = JobGroup(loop: ctx.loop)
                jobGroup = created
                group = created
            }
            started = group.start(work: { context in
                try body(request, context)
            }, listener: self)
        }
        job = started
        publish()
        return started
    }

    /// True while a start has to wait for a cancelled job.
    var startWaits: Bool { job != nil && jobCancelled && pendingStart == nil }

    static func isConversion(_ flowName: String?) -> Bool {
        PythonNone.pythonStr(flowName).hasPrefix("convert")
            || flowName == "conversion"
    }

    /// The failure page of a conversion that could not start.
    func startFailure(_ text: String) -> JSONObject {
        var base = JSONObject()
        base["message"] = .string(text)
        base["failed_label"] = .null
        base["previous_dir"] = .null
        base["out_dir"] = .stringOrNull(jobOutputFolder)
        base["staged_count"] = .int(0)
        base["output_statement"] = .string("")
        base["output_status"] = .string("")
        base["elapsed"] = .null
        return enrichFailure(base, failedState: "")
    }

    public func startConversion(_ request: JSONValue?) {
        if machine.state != .CONVERT_SETUP || isLocked() { return }
        let body: JSONObject
        if let request = request, !request.isNull, request.isTruthy {
            guard let object = request.objectValue else {
                lastMessage = "start_conversion request must be an object"
                publish()
                return
            }
            body = object
        } else {
            body = JSONObject()
        }
        convertRequest = body
        if !startWaits { prepareJobTracking(body) }
        clearCancelledBannerInternal()
        _ = try? machine.fire(.start_conversion)
        do {
            _ = try startJobValue(flowName: "convert", module: "convert_worker",
                                  request: body)
        } catch {
            let text = errorMessage(error)
            failure = startFailure(text)
            if machine.state == .CONVERT_MERGING_ANCHORS {
                do {
                    try machine.fire(.error)
                } catch {
                    machine.enter(.CONVERT_FAILED)
                }
            }
            showMessage(text)
        }
        publish()
    }

    func clearCancelledBannerInternal() {
        cancelledBanner = nil
        convertLink?.clearCancelledBanner()
    }

    public func clearCancelledBanner() {
        clearCancelledBannerInternal()
    }

    func showCancelledBanner(_ text: String?) {
        let title = text ?? "Conversion cancelled \u{00B7} Output unchanged"
        cancelledBanner = title
        convertLink?.showCancelledBanner(text)
    }

    func closeExposureDialog() {
        convertLink?.closeExposureDialog()
    }

    func skipApproveAsk(_ ask: JSONObject?) -> Bool {
        guard settings.skipCleanReview else { return false }
        guard let ask = ask else { return false }
        let warnings = ask["warnings"]
        let blocked = ask["blocked"]
        let error = ask["error"]
        return !(warnings?.isTruthy ?? false)
            && !(blocked?.isTruthy ?? false)
            && !(error?.isTruthy ?? false)
    }

    func rememberApprovedValues() {
        guard let ask = approveAsk else { return }
        let gain = ask["gain"]
        var remembered = JSONObject()
        remembered["dmin"] = .object(dictCopy(ask["dmin"]))
        remembered["gain"] = gain.flatMap { $0.objectValue }.map { .object($0) } ?? .null
        remembered["dmax_above_base"] = ask["dmax_above_base"] ?? .null
        remembered["warnings"] = .array(ask["warnings"].flatMap(pythonListOf) ?? [])
        approvedValues = remembered
    }

    func backToRectanglesState() {
        if roiAnswer == nil || (roiAnswer?.isEmpty ?? true) {
            let record = pickTruthyObject(approveAsk?["record"]) ?? JSONObject()
            var boxes = JSONObject()
            if let frames = record["frames"]?.objectValue {
                for (name, frameValue) in frames.pairs {
                    guard let frame = frameValue.objectValue,
                          let channel = frame["R"]?.objectValue,
                          let roiPx = channel["roi_px"], roiPx.isTruthy,
                          let items = pythonListOf(roiPx) else { continue }
                    var box: [JSONValue] = []
                    for item in items {
                        if let number = ConvertText.int(item) {
                            box.append(.int(number))
                        }
                    }
                    boxes[name] = .array(box)
                }
            }
            roiAnswer = boxes.isEmpty ? nil : boxes
        }
        approveAsk = nil
        roiBack = true
    }

    func onApproveAnswer(_ action: JSONValue) {
        let ask = pickTruthyObject(approveAsk) ?? pickTruthyObject(currentAsk) ?? JSONObject()
        let askId: JSONValue? = currentAskId ?? ask["id"].flatMap(nonNull)
        if let askId = askId {
            _ = answer(askId, action)
        }
        currentAsk = nil
        currentAskId = nil
        if action == .string("bake") {
            if approveAsk != nil {
                rememberApprovedValues()
            }
            _ = try? machine.fire(.bake)
        } else if action == .string("back") {
            backToRectanglesState()
            _ = try? machine.fire(.back_to_rectangles)
        } else if action == .string("cancel") {
            approveAsk = nil
            cancelCurrentJobToSetup()
        }
        publish()
    }

    public func approveAnswer(_ action: String) {
        onApproveAnswer(.string(action))
    }

    func onAskFlow(askId: JSONValue?, kind: String?, payload: JSONObject?) {
        if closing { return }
        var ask = payload ?? JSONObject()
        var askIdValue: JSONValue? = askId
        var kindOpt: String? = kind
        if kindOpt == nil {
            if let raw = ask["kind"], !raw.isNull {
                kindOpt = raw.stringValue ?? pythonString(raw)
            }
        }
        if askIdValue == nil {
            if let raw = ask["id"], !raw.isNull { askIdValue = raw }
        }
        if let idValue = askIdValue, !ask.contains("id") {
            ask["id"] = idValue
        }
        if let kindValue = kindOpt, !ask.contains("kind") {
            ask["kind"] = .string(kindValue)
        }
        var finalKind: String? = kindOpt
        if let raw = ask["kind"], !raw.isNull, raw.isTruthy {
            finalKind = raw.stringValue ?? pythonString(raw)
        }
        if ask.contains("id") {
            askIdValue = nonNull(ask["id"])
        }
        lastAsk = ask
        currentAsk = ask
        currentAskId = askIdValue
        let kindName = finalKind ?? ""
        if kindName == "shutter" {
            if machine.state == .CONVERT_MERGING_ANCHORS {
                _ = try? machine.fire(.missing_exposure)
            }
            if machine.state != .CONVERT_EXPOSURE_PROMPT { return }
            routeOnAsk("convert", askIdValue, kindName, ask)
            publish()
            return
        }
        if kindName == "rois" {
            let frames = pythonListOf(ask["frames"]) ?? []
            if !frames.isEmpty { roiFrames = frames }
            let state = machine.state
            var forward = true
            if state == .CONVERT_MERGING_ANCHORS {
                do {
                    try machine.fire(.anchors_ready)
                } catch {
                    machine.enter(.CONVERT_ROI)
                }
            } else if state == .CONVERT_ROI {
                // stays in CONVERT_ROI
            } else if state == .CONVERT_APPROVE
                        && !(roiAnswer?.isEmpty ?? true)
                        && nonNull(ask["id"]) != nil {
                if ask["error"]?.isTruthy ?? false {
                    approveAsk = nil
                    roiBack = true
                    do {
                        try machine.fire(.back_to_rectangles)
                    } catch {
                        machine.enter(.CONVERT_ROI)
                    }
                } else {
                    if let idValue = nonNull(ask["id"]) {
                        _ = answer(idValue, .object(roiAnswer ?? JSONObject()))
                    }
                    currentAsk = nil
                    currentAskId = nil
                    forward = false
                }
            }
            if forward {
                routeOnAsk("convert", askIdValue, kindName, ask)
            }
            publish()
            return
        }
        if kindName == "approve" {
            approveAsk = ask
            let skip = skipApproveAsk(approveAsk)
            let state = machine.state
            if state == .CONVERT_ROI {
                do {
                    try machine.fire(.confirm_roi, guard: "last_anchor")
                } catch {
                    machine.enter(.CONVERT_APPROVE)
                }
            }
            if skip {
                onApproveAnswer(.string("bake"))
                return
            }
            routeOnAsk("convert", askIdValue, kindName, ask)
            publish()
            return
        }
        routeOnAsk("convert", askIdValue, kindName, ask)
        publish()
    }

    public func onAsk(_ askId: JSONValue, _ kind: String, _ fields: JSONObject) {
        if closing || pendingStart != nil { return }
        let idValue: JSONValue? = askId.isNull ? nil : askId
        onAskFlow(askId: idValue, kind: kind, payload: fields)
    }

    func onRoiConfirmedValue(_ raw: JSONValue?) throws {
        let original: JSONValue = raw ?? .null
        let normalized: JSONValue
        if raw == nil || raw!.isNull || !raw!.isTruthy {
            normalized = .object(JSONObject())
        } else {
            normalized = raw!
        }
        guard let answer = normalized.objectValue else {
            let typeName: String
            switch normalized {
            case .array: typeName = "list"
            case .string: typeName = "str"
            case .bool: typeName = "bool"
            case .int: typeName = "int"
            case .double: typeName = "float"
            default: typeName = "object"
            }
            throw ServiceError("AttributeError",
                               "'\(typeName)' object has no attribute 'items'")
        }
        var askId = currentAskId
        if askId == nil {
            if let ask = pickTruthyObject(currentAsk) {
                askId = nonNull(ask["id"])
            }
        }
        if let askId = askId {
            _ = self.answer(askId, original)
        }
        var boxes = JSONObject()
        for (name, boxValue) in answer.pairs {
            guard let items = boxValue.arrayValue else { continue }
            var out: [JSONValue] = []
            for item in items {
                if let number = PyConvert.roundedInt(item) {
                    out.append(.int(number))
                }
            }
            boxes[name] = .array(out)
        }
        roiAnswer = boxes
        currentAsk = nil
        currentAskId = nil
        if machine.state == .CONVERT_ROI {
            _ = try? machine.fire(.confirm_roi, guard: "last_anchor")
        }
        publish()
    }

    public func roiConfirmed(_ answer: JSONObject) {
        try? onRoiConfirmedValue(.object(answer))
    }

    func onRoiProgressed() {
        if machine.state == .CONVERT_ROI {
            _ = try? machine.fire(.confirm_roi, guard: "more_anchors")
        }
        publish()
    }

    public func roiProgressed() {
        onRoiProgressed()
    }

    // MARK: - Cancel, retry, hand-offs

    func cancelCurrentJobToSetup() {
        let state = machine.state
        approveAsk = nil
        if state == .CALIBRATE_RUNNING {
            do {
                try machine.fire(.cancel)
            } catch {
                machine.enter(.CALIBRATE_SETUP)
            }
        } else if CONVERT_STATES.contains(state) && state != .CONVERT_SETUP {
            do {
                try machine.fire(.cancel)
            } catch {
                machine.enter(.CONVERT_SETUP)
            }
            if convertLoaded || machine.state == .CONVERT_SETUP {
                showCancelledBanner(nil)
            }
        }
        cancelJob()
        publish()
    }

    public func requestCancel() {
        requestCancelValue()
    }

    func requestCancelValue() {
        let state = machine.state
        if state == .CONVERT_EXPOSURE_PROMPT {
            closeExposureDialog()
            currentAsk = nil
            currentAskId = nil
            cancelCurrentJobToSetup()
            return
        }
        if state == .CONVERT_APPROVE && approveAsk != nil {
            closeExposureDialog()
            onApproveAnswer(.string("cancel"))
            return
        }
        if ACTIVE_STATES.contains(state) {
            closeExposureDialog()
            cancelCurrentJobToSetup()
        }
    }

    public func cancelJob() {
        pendingStart = nil
        if let job = job {
            jobCancelled = true
            job.cancel()
        }
    }

    func retryValue() {
        let state = machine.state
        if state == .CONVERT_FAILED {
            let request = pickTruthyObject(jobRequest) ?? pickTruthyObject(convertRequest)
                ?? JSONObject()
            if request.isEmpty { return }
            prepareJobTracking(request)
            clearCancelledBannerInternal()
            do {
                try machine.fire(.retry)
            } catch {
                return
            }
            do {
                _ = try startJobValue(flowName: "convert", module: "convert_worker",
                                      request: request)
            } catch {
                let text = errorMessage(error)
                failure = startFailure(text)
                machine.enter(.CONVERT_FAILED)
                showMessage(text)
            }
            publish()
            return
        }
        if state == .CALIBRATE_FAILED {
            if let calibrate = calibrateLink {
                calibrate.retry()
            } else {
                _ = try? machine.fire(.retry)
            }
            publish()
        }
    }

    public func retry() {
        retryValue()
    }

    public func returnToSetup() {
        if isLocked() { return }
        if machine.state == .CONVERT_FAILED || machine.state == .CALIBRATE_FAILED {
            _ = try? machine.fire(.return_to_setup)
            publish()
        }
    }

    public func convertAnother() {
        if machine.state == .CONVERT_DONE {
            _ = try? machine.fire(.convert_another)
            publish()
        }
    }

    public func calibrateThisRoll() {
        if machine.state != .CONVERT_DONE { return }
        let currentResult = result ?? JSONObject()
        var out = jobOutputFolder
        if let outDir = currentResult["out_dir"], outDir.isTruthy {
            out = PyFile.expand(PyFile.pyStr(outDir))
        }
        let anchorJson = currentResult["anchor_json"]
        let record: String? = {
            guard let anchor = anchorJson, anchor.isTruthy else { return nil }
            return PyFile.name(PyFile.pyStr(anchor))
        }()
        if let out = out {
            rollFolder = out
            activeRollFolder = out
            openRollWithRecord(out, record: record)
        }
        _ = try? machine.fire(.calibrate_this_roll)
        publish()
    }

    // MARK: - Drag and drop, reveal, messages

    func showMessage(_ text: String) {
        lastMessage = text
        publish()
    }

    public func handleDrop(_ paths: JSONValue?) throws {
        if isLocked() || isFirstRun() { return }
        var list: [JSONValue] = []
        if let paths = paths, !paths.isNull, paths.isTruthy {
            switch paths {
            case .array(let items): list = items
            case .string(let text):
                list = text.unicodeScalars.map { .string(String($0)) }
            case .object(let object):
                list = object.keys.map { .string($0) }
            case .int:
                throw ServiceError.typeError("'int' object is not iterable")
            case .double:
                throw ServiceError.typeError("'float' object is not iterable")
            case .bool:
                throw ServiceError.typeError("'bool' object is not iterable")
            case .null:
                break
            }
        }
        let pathList = list.map { PyFile.pathString(PyFile.pyStr($0)) }
        if pathList.count != 1 {
            showMessage("Drop one folder at a time.")
            return
        }
        let path = pathList[0]
        dropGen += 1
        let gen = dropGen
        let kind = AppFlow.classifyFolder(path)
        if gen != dropGen { return }
        if kind == "scan" {
            openScanFolder(.string(path))
        } else if kind == "roll" {
            openRollFolder(.string(path))
        } else if kind == "file" {
            showMessage("A dropped file cannot be opened. Drop a folder of raw "
                + "captures or an EXR roll folder.")
        } else {
            showMessage("The dropped folder is not a scan folder or an EXR roll folder.")
        }
    }

    public func revealInFinder(_ path: JSONValue?) {
        guard let path = path, !path.isNull, path.isTruthy else { return }
        let target = PyFile.expand(PyFile.pyStr(path))
        var payload = JSONObject()
        payload["path"] = .string(target)
        emit("reveal", payload)
    }

    public func revealActiveRoll() {
        guard let path = activeRollFolder else { return }
        var payload = JSONObject()
        payload["path"] = .string(path)
        emit("reveal", payload)
    }

    public func copyLog() -> String {
        lines.joined(separator: "\n")
    }

    public func logText(_ flowName: String?) -> String {
        lines.joined(separator: "\n")
    }

    public func logLines(_ flowName: String?) -> [String] {
        lines
    }

    // MARK: - Job listener

    public func appendLog(_ text: String, flowName: String? = nil) {
        lines.append(contentsOf: text.split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init))
        if lines.count > AppFlow.logLimit {
            lines.removeFirst(lines.count - AppFlow.logLimit)
        }
        var owner = flowName ?? ""
        if owner.isEmpty { owner = jobFlow ?? "" }
        if owner.isEmpty { owner = "app" }
        var payload = JSONObject()
        payload["flow"] = .string(owner)
        payload["text"] = .string(text)
        emit("log", payload)
    }

    func logOwner() -> String {
        if let flow = jobFlow, !flow.isEmpty { return flow }
        return jobKind == "conversion" ? "convert" : "calibrate"
    }

    public func onLog(_ text: String) {
        if closing || pendingStart != nil { return }
        let owner = logOwner()
        appendLog(text, flowName: owner)
        progress.onLog(text)
        routeOnLog(owner, text)
        publish()
    }

    public func onStep(_ k: Int, _ n: Int, _ text: String) {
        if closing || pendingStart != nil { return }
        var step = JSONObject()
        step["k"] = .int(k)
        step["n"] = .int(n)
        step["text"] = .string(text)
        jobStep = step
        routeOnStep(logOwner(), k, n, text)
        publish()
    }

    public func onCount(_ k: Int, _ n: Int, _ text: String) {
        if closing || pendingStart != nil { return }
        progress.onCount(k, n, text)
        routeOnCount(logOwner(), k, n, text)
        publish()
    }

    public func onPhase(_ name: String) {
        if closing || pendingStart != nil { return }
        progress.onPhase(name)
        routeOnPhase(logOwner(), name)
        publish()
    }

    public func onFrameStarted(_ frame: Int) {
        if closing || pendingStart != nil { return }
        progress.onFrameStarted(frame)
        routeOnFrameStarted(logOwner(), frame)
        publish()
    }

    public func answer(_ askID: JSONValue, _ value: JSONValue) -> Bool {
        guard let job = job else { return false }
        job.answer(askID, value)
        return true
    }

    // MARK: - Ops registration

    public static func register(_ ctx: Context, jobStarter: AppJobStarter? = nil) -> AppFlow {
        let flow = AppFlow(ctx: ctx, jobStarter: jobStarter)
        ctx.registerFlow("app", flow)
        registerOps(ctx, flow: flow)
        return flow
    }

    static func registerOps(_ ctx: Context, flow: AppFlow) {
        func op(_ name: String, params: [String] = [], required: Int? = nil,
                errorName: String? = nil, _ body: @escaping (OpArgs) throws -> JSONValue) {
            ctx.register("app." + name, params: params, required: required, onLoop: true,
                         bound: true, errorName: errorName ?? "AppFlow." + name, body)
        }
        op("open_scan_folder", params: ["path"], errorName: "AppFlow.open_scan_folder") { args in
            flow.openScanFolder(try args.required("path"))
            return .null
        }
        op("open_roll_folder", params: ["path"], errorName: "AppFlow.open_roll_folder") { args in
            flow.openRollFolder(try args.required("path"))
            return .null
        }
        op("open_last_scan_folder", errorName: "AppFlow.open_last_scan_folder") { _ in
            flow.openLastScanFolder()
            return .null
        }
        op("request_mode", params: ["mode"], errorName: "AppFlow.request_mode") { args in
            flow.requestModeValue(try args.required("mode"))
            return .null
        }
        op("request_start", errorName: "AppFlow.request_start") { _ in
            flow.requestStart()
            return .null
        }
        op("request_cancel", errorName: "AppFlow.request_cancel") { _ in
            flow.requestCancelValue()
            return .null
        }
        op("start_conversion", params: ["request"], errorName: "AppFlow.start_conversion") { args in
            flow.startConversion(try args.required("request"))
            return .null
        }
        op("retry", errorName: "AppFlow.retry") { _ in
            flow.retryValue()
            return .null
        }
        op("return_to_setup", errorName: "AppFlow.return_to_setup") { _ in
            flow.returnToSetup()
            return .null
        }
        op("convert_another", errorName: "AppFlow.convert_another") { _ in
            flow.convertAnother()
            return .null
        }
        op("calibrate_this_roll", errorName: "AppFlow.calibrate_this_roll") { _ in
            flow.calibrateThisRoll()
            return .null
        }
        op("handle_drop", params: ["paths"], errorName: "AppFlow.handle_drop") { args in
            try flow.handleDrop(try args.required("paths"))
            return .null
        }
        op("clear_history", errorName: "AppFlow.clear_history") { _ in
            try flow.clearHistory()
            return .null
        }
        op("clear_message", errorName: "AppFlow.clear_message") { _ in
            flow.clearMessage()
            return .null
        }
        op("set_appearance", params: ["pref"], errorName: "AppFlow.set_appearance") { args in
            flow.setAppearance(try args.required("pref"))
            return .null
        }
        op("submit_first_run", params: ["camera", "scan_light"], required: 0,
           errorName: "AppFlow.submit_first_run") { args in
            flow.submitFirstRun(camera: args.value("camera"),
                                scanLight: args.value("scan_light"))
            return .null
        }
        op("skip_first_run", errorName: "AppFlow.skip_first_run") { _ in
            flow.skipFirstRun()
            return .null
        }
        op("answer", params: ["ask_id", "value"], errorName: "AppFlow.answer") { args in
            let askId = try args.required("ask_id")
            let value = try args.required("value")
            return .bool(flow.answer(askId, value))
        }
        op("cancel_job", params: ["_arg0", "_arg1", "_arg2", "_arg3"], required: 0,
           errorName: "AppFlow.cancel_job") { _ in
            flow.cancelJob()
            return .null
        }
        op("roi_confirmed", params: ["answer"], errorName: "AppFlow.roi_confirmed") { args in
            let answer = try args.required("answer")
            try flow.onRoiConfirmedValue(answer)
            return .null
        }
        op("roi_progressed", errorName: "AppFlow.roi_progressed") { _ in
            flow.onRoiProgressed()
            return .null
        }
        op("approve_answer", params: ["action"], errorName: "AppFlow.approve_answer") { args in
            flow.onApproveAnswer(try args.required("action"))
            return .null
        }
        op("reveal_in_finder", params: ["path"], errorName: "AppFlow.reveal_in_finder") { args in
            flow.revealInFinder(try args.required("path"))
            return .null
        }
        op("reveal_active_roll", errorName: "AppFlow.reveal_active_roll") { _ in
            flow.revealActiveRoll()
            return .null
        }
        op("copy_log", errorName: "AppFlow.copy_log") { _ in
            .string(flow.copyLog())
        }
        op("cancel_job_and_quit", errorName: "AppFlow.cancel_job_and_quit") { _ in
            flow.cancelJobAndQuit()
            return .null
        }
    }
}

/// Small Python-value helpers shared by the flow files.
func nonNull(_ value: JSONValue?) -> JSONValue? {
    guard let value = value, !value.isNull else { return nil }
    return value
}

func pickTruthyObject(_ value: JSONValue?) -> JSONObject? {
    guard let value = value, case .object(let object) = value, !object.isEmpty else {
        return nil
    }
    return object
}

func pickTruthyObject(_ value: JSONObject?) -> JSONObject? {
    guard let value = value, !value.isEmpty else { return nil }
    return value
}

func dictCopy(_ value: JSONValue?) -> JSONObject {
    guard let value = value, case .object(let object) = value else { return JSONObject() }
    return object
}

func pythonListOf(_ value: JSONValue?) -> [JSONValue]? {
    guard let value = value, !value.isNull else { return [] }
    if !value.isTruthy { return [] }
    switch value {
    case .array(let items): return items
    case .string(let text): return text.unicodeScalars.map { .string(String($0)) }
    case .object(let object): return object.keys.map { .string($0) }
    default: return nil
    }
}

func errorMessage(_ error: Error) -> String {
    let info = error.serviceErrorInfo()
    return info.message
}

enum PythonNone {
    /// Python str(x) when x may be None.
    static func pythonStr(_ text: String?) -> String {
        guard let text = text else { return "None" }
        return text
    }

    /// The JSON value as a string or nil when absent or null.
    static func stringOrNone(_ value: JSONValue?) -> String? {
        guard let value = value, !value.isNull else { return nil }
        if case .string(let text) = value { return text }
        return pythonString(value)
    }
}
