import Foundation

/// Which function owns the running job.
public enum JobKind: String, Equatable, Sendable {
    case conversion
    case calibration
}

/// How a job finished.
public enum JobOutcome: String, Equatable, Sendable {
    case done
    case failed
    case cancelled
}

/// Progress shown on the Dock tile and used to keep the Mac awake.
public enum JobProgress: Equatable, Sendable {
    case indeterminate
    case determinate(completed: Int, total: Int)
}

/// Values the system notifications need for their copy.
public struct JobFacts: Equatable, Sendable {
    public let rollName: String
    public let frameCount: Int?
    public let stockName: String?
    public let failedStep: Int?

    public init(
        rollName: String = "",
        frameCount: Int? = nil,
        stockName: String? = nil,
        failedStep: Int? = nil
    ) {
        self.rollName = rollName
        self.frameCount = frameCount
        self.stockName = stockName
        self.failedStep = failedStep
    }
}

public enum JobLifecycleEvent: Equatable, Sendable {
    case started(JobKind)
    case progress(JobKind, JobProgress)
    case ended(JobKind, JobOutcome, JobFacts)
}

/// Pure state machine over service snapshots: turns the running-job fields of
/// the app snapshot into started, progress and ended lifecycle events.
public struct JobObserver: Sendable {
    public private(set) var activeKind: JobKind?

    public var isRunning: Bool { activeKind != nil }

    private static let conversionStates: Set<String> = [
        "CONVERT_MERGING_ANCHORS",
        "CONVERT_EXPOSURE_PROMPT",
        "CONVERT_ROI",
        "CONVERT_APPROVE",
        "CONVERT_BAKING",
    ]

    private static let calibrationStates: Set<String> = ["CALIBRATE_RUNNING"]

    private static let terminalDone: Set<String> = [
        "CONVERT_DONE", "CALIBRATE_RESULTS",
    ]

    private static let terminalFailed: Set<String> = [
        "CONVERT_FAILED", "CALIBRATE_FAILED",
    ]

    private var lastProgress: JobProgress?

    public init() {}

    public mutating func reset() {
        activeKind = nil
        lastProgress = nil
    }

    /// Feed the latest snapshots and return the lifecycle events they imply.
    public mutating func feed(
        app: JSONValue,
        convert: JSONValue = .null,
        calibrate: JSONValue = .null
    ) -> [JobLifecycleEvent] {
        guard let state = app["state"]?.string else { return [] }
        let job = app["job"] ?? .null
        let running = job["running"]?.bool ?? false
        let kindFromSnapshot = jobKind(job, state: state)

        if let active = activeKind {
            let otherKind = kindFromSnapshot != nil && kindFromSnapshot != active
            if !otherKind, isActive(state, kind: active) {
                if !running, let last = job["last_outcome"]?.string,
                   let value = JobOutcome(rawValue: last) {
                    return end(active, outcome: value, state: state,
                               app: app, convert: convert, calibrate: calibrate)
                }
                var events: [JobLifecycleEvent] = []
                if let progress = progress(kind: active, state: state, job: job),
                   progress != lastProgress {
                    lastProgress = progress
                    events.append(.progress(active, progress))
                }
                return events
            }
            return end(active, outcome: outcome(state: state, job: job),
                       state: state, app: app, convert: convert, calibrate: calibrate)
        }

        guard running, let kind = kindFromSnapshot, isActive(state, kind: kind) else {
            return []
        }
        activeKind = kind
        lastProgress = nil
        var events: [JobLifecycleEvent] = [.started(kind)]
        if let progress = progress(kind: kind, state: state, job: job) {
            lastProgress = progress
            events.append(.progress(kind, progress))
        }
        return events
    }

    // MARK: - Helpers

    private func isActive(_ state: String, kind: JobKind) -> Bool {
        switch kind {
        case .conversion:
            return Self.conversionStates.contains(state)
        case .calibration:
            return Self.calibrationStates.contains(state)
        }
    }

    private func jobKind(_ job: JSONValue, state: String) -> JobKind? {
        if let raw = job["kind"]?.string, let kind = JobKind(rawValue: raw) {
            return kind
        }
        if state.hasPrefix("CALIBRATE") { return .calibration }
        if state.hasPrefix("CONVERT") { return .conversion }
        return nil
    }

    private func outcome(state: String, job: JSONValue) -> JobOutcome {
        if Self.terminalDone.contains(state) { return .done }
        if Self.terminalFailed.contains(state) { return .failed }
        if let last = job["last_outcome"]?.string, let value = JobOutcome(rawValue: last) {
            return value
        }
        return .cancelled
    }

    private mutating func end(
        _ kind: JobKind,
        outcome: JobOutcome,
        state: String,
        app: JSONValue,
        convert: JSONValue,
        calibrate: JSONValue
    ) -> [JobLifecycleEvent] {
        let facts = Self.facts(
            kind: kind,
            outcome: outcome,
            state: state,
            app: app,
            convert: convert,
            calibrate: calibrate
        )
        activeKind = nil
        lastProgress = nil
        return [.ended(kind, outcome, facts)]
    }

    private func progress(kind: JobKind, state: String, job: JSONValue) -> JobProgress? {
        switch kind {
        case .conversion:
            switch state {
            case "CONVERT_MERGING_ANCHORS":
                return .indeterminate
            case "CONVERT_BAKING":
                let counts = job["progress"]?["bake_counts"]?.array ?? []
                let completed = counts.indices.contains(0) ? (counts[0].int ?? 0) : 0
                let total = counts.indices.contains(1) ? (counts[1].int ?? 0) : 0
                guard total > 0 else { return .indeterminate }
                return .determinate(
                    completed: max(0, min(completed, total)),
                    total: total
                )
            default:
                return nil
            }
        case .calibration:
            guard state == "CALIBRATE_RUNNING" else { return nil }
            let step = job["step"]
            let rawTotal = step?["n"]?.int ?? 7
            let total = rawTotal > 0 ? rawTotal : 7
            let current = step?["k"]?.int ?? 1
            let completed = max(0, min(current - 1, total))
            return .determinate(completed: completed, total: total)
        }
    }

    private static func facts(
        kind: JobKind,
        outcome: JobOutcome,
        state: String,
        app: JSONValue,
        convert: JSONValue,
        calibrate: JSONValue
    ) -> JobFacts {
        switch kind {
        case .conversion:
            var roll = ""
            if outcome == .done {
                roll = app["done"]?["roll_name"]?.string
                    ?? convert["done"]?["roll_name"]?.string
                    ?? ""
            }
            if roll.isEmpty {
                roll = app["job"]?["request"]?["roll"]?.string
                    ?? convert["setup"]?["roll"]?.string
                    ?? ""
            }
            var frames: Int?
            if outcome == .done {
                frames = app["done"]?["frame_count"]?.int
                    ?? convert["done"]?["frame_count"]?.int
                    ?? app["job"]?["request"]?["_frames"]?.int
            }
            return JobFacts(rollName: roll, frameCount: frames)

        case .calibration:
            let summary = calibrate["run_summary"]
            let roll = summary?["roll_name"]?.string
                ?? calibrate["top_title"]?.string
                ?? calibrate["failure"]?["roll_name"]?.string
                ?? ""
            var stock: String?
            if outcome == .done {
                let text = summary?["stock_text"]?.string ?? ""
                stock = text.isEmpty ? nil : text
            }
            var step: Int?
            if outcome == .failed {
                let runStep = calibrate["run_step"]?.array
                let fromRunStep: Int? = {
                    guard let runStep, runStep.indices.contains(0) else { return nil }
                    return runStep[0].int
                }()
                step = calibrate["failure"]?["k"]?.int ?? fromRunStep
            }
            return JobFacts(rollName: roll, stockName: stock, failedStep: step)
        }
    }
}
