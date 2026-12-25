import Foundation

/// Native job bodies keyed by the job module name passed to `startJob`
/// (`convert_worker`, `calibrate_worker`). The Convert and Calibrate flows
/// register their body here; AppFlow starts it on a JobGroup.
public enum JobBodies {
    public typealias Body = (JSONObject, JobContext) throws -> JSONObject
    private static let lock = NSLock()
    private static var bodies: [String: Body] = [:]

    public static func register(_ module: String, _ body: @escaping Body) {
        lock.lock()
        defer { lock.unlock() }
        bodies[module] = body
    }

    public static func body(for module: String) -> Body? {
        lock.lock()
        defer { lock.unlock() }
        return bodies[module]
    }

}

/// What the Convert and Calibrate flows reach on the App flow:
///
/// - `requestState(_:)`: returns the machine state value.
/// - `requestMode(_:)`: the requested mode.
/// - `startJob(_:_:_:)`, `answer(_:_:)`, `requestCancel()`, `cancelJob()`:
///   job control. `cancelJob()` takes any arguments and ignores them.
/// - `roiConfirmed(_:)`, `roiProgressed()`, `approveAnswer(_:)`,
///   `clearCancelledBanner()`: flow progress notifications.
/// - `jobRequest`, `approvedValues`, `jobFrameCount`, `jobElapsed`, `result`,
///   `convertRequest`: values read from the running job.
/// - `logText(_:)`, `logLines(_:)`: the job log.
public protocol AppFlowLink: AnyObject {
    @discardableResult
    func requestState(_ state: String) -> String
    func requestMode(_ mode: String)
    @discardableResult
    func startJob(_ flowName: String, _ module: String, _ request: JSONObject) throws -> Job?
    @discardableResult
    func answer(_ askID: JSONValue, _ value: JSONValue) -> Bool
    func requestCancel()
    func cancelJob()
    func roiConfirmed(_ answer: JSONObject)
    func roiProgressed()
    func approveAnswer(_ action: String)
    func clearCancelledBanner()
    var jobRequest: JSONObject? { get }
    var approvedValues: JSONObject? { get }
    var jobFrameCount: Int? { get }
    var jobElapsed: Double? { get }
    var result: JSONObject? { get }
    var convertRequest: JSONObject? { get }
    func logText(_ flowName: String?) -> String
    func logLines(_ flowName: String?) -> [String]
}

/// What the App flow reaches on the Convert flow:
///
/// - `snapshot()`, `frameCount()`, `reset()`, `openFolder(_:)`,
///   `reloadRolls()`, `refreshSettings()`: flow state, folders and settings.
/// - `onStateChanged(_:_:_:)`, `onAsk(_:_:_:)`, `onLog(_:)`,
///   `onStep(_:_:_:)`, `onCount(_:_:_:)`, `onPhase(_:)`,
///   `onFrameStarted(_:)`, `jobEnded(_:_:)`: events from a running job.
/// - `clearCancelledBanner()`, `showCancelledBanner(_:)`,
///   `closeExposureDialog()`, `shutdown()`: banner, dialog and shutdown.
public protocol ConvertFlowLink: AnyObject {
    func snapshot() -> JSONValue
    func frameCount() -> Int
    func reset()
    func openFolder(_ folder: String)
    func reloadRolls()
    func refreshSettings()
    func onStateChanged(_ old: State, _ new: State, _ event: Event?)
    func onAsk(_ askID: JSONValue, _ kind: String, _ ask: JSONObject)
    func onLog(_ text: String)
    func onStep(_ k: Int, _ n: Int, _ text: String)
    func onCount(_ k: Int, _ n: Int, _ text: String)
    func onPhase(_ name: String)
    func onFrameStarted(_ frame: Int)
    func jobEnded(_ outcome: String, _ payload: JSONObject?)
    func clearCancelledBanner()
    func showCancelledBanner(_ text: String?)
    func closeExposureDialog()
    func shutdown()
}

public extension ConvertFlowLink {
    func showCancelledBanner() { showCancelledBanner(nil) }
}

/// What the App flow reaches on the Calibrate flow:
///
/// - `snapshot()`, `openRoll(_:record:)`, `reloadRolls()`,
///   `refreshSettings()`, `retry()`, `shutdown()`: flow state, roll and
///   lifecycle actions.
/// - `onStateChanged(_:_:_:)`, `onLog(_:)`, `onPhase(_:)`,
///   `onFrameStarted(_:)`, `jobEnded(_:_:)`: events from a running job.
public protocol CalibrateFlowLink: AnyObject {
    func snapshot() -> JSONValue
    func openRoll(_ folder: String, record: String?)
    func refreshSettings()
    func reloadRolls()
    func onStateChanged(_ old: State, _ new: State, _ event: Event?)
    func onLog(_ text: String)
    func onPhase(_ name: String)
    func onFrameStarted(_ frame: Int)
    func onStep(_ k: Int, _ n: Int, _ text: String)
    func onCount(_ k: Int, _ n: Int, _ text: String)
    func jobEnded(_ outcome: String, _ payload: JSONObject?)
    func retry()
    func shutdown()
}

public extension CalibrateFlowLink {
    func openRoll(_ folder: String) { openRoll(folder, record: nil) }
    func onStep(_ k: Int, _ n: Int, _ text: String) {}
    func onCount(_ k: Int, _ n: Int, _ text: String) {}
}

/// Test doubles that record every cross-flow call. Later flow tests use them
/// to check the App, Convert and Calibrate flows against each other without
/// running the real neighbours.
public final class FakeAppFlow: AppFlowLink {
    public var calls: [String] = []
    public var stateRequests: [String] = []
    public var modeRequests: [String] = []
    public var startedJobs: [(flowName: String, module: String, request: JSONObject)] = []
    public var answers: [(askID: JSONValue, value: JSONValue)] = []
    public var cancelled = 0
    public var requestCancelled = 0
    public var roiConfirmations: [JSONObject] = []
    public var approveActions: [String] = []
    public var currentState: String = "START"
    public var answerResult = true
    public var startJobError: Error?
    public var jobRequest: JSONObject?
    public var approvedValues: JSONObject?
    public var jobFrameCount: Int?
    public var jobElapsed: Double?
    public var result: JSONObject?
    public var convertRequest: JSONObject?
    public var logTextValue: String = ""
    public var logLinesValue: [String] = []

    public init() {}

    @discardableResult
    public func requestState(_ state: String) -> String {
        calls.append("requestState")
        stateRequests.append(state)
        currentState = state
        return state
    }

    public func requestMode(_ mode: String) {
        calls.append("requestMode")
        modeRequests.append(mode)
    }

    @discardableResult
    public func startJob(_ flowName: String, _ module: String, _ request: JSONObject) throws -> Job? {
        calls.append("startJob")
        if let error = startJobError { throw error }
        startedJobs.append((flowName, module, request))
        return nil
    }

    @discardableResult
    public func answer(_ askID: JSONValue, _ value: JSONValue) -> Bool {
        calls.append("answer")
        answers.append((askID, value))
        return answerResult
    }

    public func requestCancel() {
        calls.append("requestCancel")
        requestCancelled += 1
    }

    public func cancelJob() {
        calls.append("cancelJob")
        cancelled += 1
    }

    public func roiConfirmed(_ answer: JSONObject) {
        calls.append("roiConfirmed")
        roiConfirmations.append(answer)
    }

    public func roiProgressed() {
        calls.append("roiProgressed")
    }

    public func approveAnswer(_ action: String) {
        calls.append("approveAnswer")
        approveActions.append(action)
    }

    public func clearCancelledBanner() {
        calls.append("clearCancelledBanner")
    }

    public func logText(_ flowName: String?) -> String {
        calls.append("logText")
        return logTextValue
    }

    public func logLines(_ flowName: String?) -> [String] {
        calls.append("logLines")
        return logLinesValue
    }
}

public final class FakeConvertFlow: ConvertFlowLink, ServiceFlow {
    public var calls: [String] = []
    public var openFolders: [String] = []
    public var asks: [(askID: JSONValue, kind: String, ask: JSONObject)] = []
    public var jobEndings: [(outcome: String, payload: JSONObject?)] = []
    public var bannerTexts: [String?] = []
    public var stateChanges: [(State, State, Event?)] = []
    public var snapshotValue: JSONValue = .object(JSONObject())
    public var frameCountValue: Int = 0
    public var shutDown = false

    public init() {}

    public func snapshot() -> JSONValue {
        calls.append("snapshot")
        return snapshotValue
    }

    public func frameCount() -> Int {
        calls.append("frameCount")
        return frameCountValue
    }

    public func reset() { calls.append("reset") }
    public func openFolder(_ folder: String) {
        calls.append("openFolder")
        openFolders.append(folder)
    }
    public func reloadRolls() { calls.append("reloadRolls") }
    public func refreshSettings() { calls.append("refreshSettings") }
    public func onStateChanged(_ old: State, _ new: State, _ event: Event?) {
        calls.append("onStateChanged")
        stateChanges.append((old, new, event))
    }
    public func onAsk(_ askID: JSONValue, _ kind: String, _ ask: JSONObject) {
        calls.append("onAsk")
        asks.append((askID, kind, ask))
    }
    public func onLog(_ text: String) { calls.append("onLog") }
    public func onStep(_ k: Int, _ n: Int, _ text: String) { calls.append("onStep") }
    public func onCount(_ k: Int, _ n: Int, _ text: String) { calls.append("onCount") }
    public func onPhase(_ name: String) { calls.append("onPhase") }
    public func onFrameStarted(_ frame: Int) { calls.append("onFrameStarted") }
    public func jobEnded(_ outcome: String, _ payload: JSONObject?) {
        calls.append("jobEnded")
        jobEndings.append((outcome, payload))
    }
    public func clearCancelledBanner() { calls.append("clearCancelledBanner") }
    public func showCancelledBanner(_ text: String?) {
        calls.append("showCancelledBanner")
        bannerTexts.append(text)
    }
    public func closeExposureDialog() { calls.append("closeExposureDialog") }
    public func shutdown() {
        calls.append("shutdown")
        shutDown = true
    }
}

public final class FakeCalibrateFlow: CalibrateFlowLink, ServiceFlow {
    public var calls: [String] = []
    public var openedRolls: [(folder: String, record: String?)] = []
    public var jobEndings: [(outcome: String, payload: JSONObject?)] = []
    public var stateChanges: [(State, State, Event?)] = []
    public var snapshotValue: JSONValue = .object(JSONObject())
    public var shutDown = false

    public init() {}

    public func snapshot() -> JSONValue {
        calls.append("snapshot")
        return snapshotValue
    }

    public func openRoll(_ folder: String, record: String?) {
        calls.append("openRoll")
        openedRolls.append((folder, record))
    }

    public func refreshSettings() { calls.append("refreshSettings") }
    public func reloadRolls() { calls.append("reloadRolls") }
    public func onStateChanged(_ old: State, _ new: State, _ event: Event?) {
        calls.append("onStateChanged")
        stateChanges.append((old, new, event))
    }
    public func onLog(_ text: String) { calls.append("onLog") }
    public func onPhase(_ name: String) { calls.append("onPhase") }
    public func onFrameStarted(_ frame: Int) { calls.append("onFrameStarted") }
    public func jobEnded(_ outcome: String, _ payload: JSONObject?) {
        calls.append("jobEnded")
        jobEndings.append((outcome, payload))
    }
    public func retry() { calls.append("retry") }
    public func shutdown() {
        calls.append("shutdown")
        shutDown = true
    }
}

/// The three fake flows wired together and registrable in a Context.
public final class FakeFlows {
    public let app = FakeAppFlow()
    public let convert = FakeConvertFlow()
    public let calibrate = FakeCalibrateFlow()

    public init() {}

    public func register(in ctx: Context) {
        ctx.registerFlow("app", FakeAppServiceFlow(app: app))
        ctx.registerFlow("convert", convert)
        ctx.registerFlow("calibrate", calibrate)
    }
}

/// Adapts a FakeAppFlow (which is not a snapshot flow when used alone) to
/// the ServiceFlow slot, returning an optional configured snapshot.
public final class FakeAppServiceFlow: ServiceFlow {
    public let app: FakeAppFlow
    public var snapshotValue: JSONValue = .object(JSONObject())
    public var shutDown = false

    public init(app: FakeAppFlow) {
        self.app = app
    }

    public func snapshot() -> JSONValue { snapshotValue }
    public func shutdown() { shutDown = true }
}
