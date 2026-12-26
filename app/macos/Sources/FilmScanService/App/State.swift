import Foundation

/// Explicit state machine: the states and transitions of the window.
/// Screens emit intents; the machine decides which state comes next.
public enum State: String, Sendable, CaseIterable, Equatable {
    case START
    case FIRST_RUN
    case CONVERT_EMPTY
    case CONVERT_SETUP
    case CONVERT_MERGING_ANCHORS
    case CONVERT_EXPOSURE_PROMPT
    case CONVERT_ROI
    case CONVERT_APPROVE
    case CONVERT_BAKING
    case CONVERT_DONE
    case CONVERT_FAILED
    case CALIBRATE_EMPTY
    case CALIBRATE_SETUP
    case CALIBRATE_RUNNING
    case CALIBRATE_RESULTS
    case CALIBRATE_FAILED
}

public enum Event: String, Sendable, CaseIterable, Equatable {
    case open_scan_folder
    case open_roll_folder
    case start_conversion
    case missing_exposure
    case submit_exposure
    case cancel
    case anchors_ready
    case error
    case confirm_roi
    case back_roi
    case back_to_rectangles
    case bake
    case all_frames_ok
    case frame_error
    case calibrate_this_roll
    case convert_another
    case retry
    case return_to_setup
    case run_calibration
    case done
    case run_again
    case complete_first_run
}

public let CONVERT_STEPS: [String] = ["Setup", "Measure", "Review", "Convert", "Done"]
public let CALIBRATE_STEPS: [String] = ["Setup", "Run", "Results"]

public let CONVERT_STATES: Set<State> = [
    .CONVERT_EMPTY, .CONVERT_SETUP, .CONVERT_MERGING_ANCHORS,
    .CONVERT_EXPOSURE_PROMPT, .CONVERT_ROI, .CONVERT_APPROVE,
    .CONVERT_BAKING, .CONVERT_DONE, .CONVERT_FAILED,
]
public let CALIBRATE_STATES: Set<State> = [
    .CALIBRATE_EMPTY, .CALIBRATE_SETUP, .CALIBRATE_RUNNING,
    .CALIBRATE_RESULTS, .CALIBRATE_FAILED,
]

/// States in which a job owns the window (plus the modal exposure pause).
public let ACTIVE_STATES: Set<State> = [
    .CONVERT_MERGING_ANCHORS, .CONVERT_EXPOSURE_PROMPT,
    .CONVERT_ROI, .CONVERT_APPROVE, .CONVERT_BAKING,
    .CALIBRATE_RUNNING,
]
public let LOCKED_STATES: Set<State> = ACTIVE_STATES

public struct Transition: Equatable, Sendable {
    public let source: State
    public let event: Event
    public let target: State
    public let `guard`: String?
    public let effect: String
}

private func transition(_ source: State, _ event: Event, _ target: State,
                        guard: String? = nil, effect: String = "") -> Transition {
    Transition(source: source, event: event, target: target, guard: `guard`, effect: effect)
}

/// Transitions, in table order.
public let TRANSITIONS: [Transition] = [
    // FIRST_RUN
    transition(.FIRST_RUN, .complete_first_run, .START,
               effect: "Save setup choices; show Start"),

    // START
    transition(.START, .open_scan_folder, .CONVERT_SETUP,
               effect: "Scan files, run pre-flight checks, start preview decode"),
    transition(.START, .open_roll_folder, .CALIBRATE_SETUP,
               effect: "Load EXR previews, open saved chart frame else choose-frame sheet, guess stock"),

    // CONVERT_EMPTY
    transition(.CONVERT_EMPTY, .open_scan_folder, .CONVERT_SETUP,
               effect: "Scan files, run pre-flight checks, start preview decode"),
    transition(.CONVERT_EMPTY, .open_roll_folder, .CALIBRATE_SETUP,
               effect: "Load EXR previews, open saved chart frame else choose-frame sheet, guess stock"),

    // CALIBRATE_EMPTY
    transition(.CALIBRATE_EMPTY, .open_scan_folder, .CONVERT_SETUP,
               effect: "Scan files, run pre-flight checks, start preview decode"),
    transition(.CALIBRATE_EMPTY, .open_roll_folder, .CALIBRATE_SETUP,
               effect: "Load EXR previews, open saved chart frame else choose-frame sheet, guess stock"),

    // CONVERT_SETUP
    transition(.CONVERT_SETUP, .start_conversion, .CONVERT_MERGING_ANCHORS,
               effect: "Lock mode switcher; spawn anchor merge worker"),

    // CONVERT_MERGING_ANCHORS
    transition(.CONVERT_MERGING_ANCHORS, .missing_exposure, .CONVERT_EXPOSURE_PROMPT,
               effect: "Open modal exposure dialog"),
    transition(.CONVERT_MERGING_ANCHORS, .anchors_ready, .CONVERT_ROI,
               effect: "Display first anchor (roi_idx = 0)"),
    transition(.CONVERT_MERGING_ANCHORS, .cancel, .CONVERT_SETUP,
               effect: "Stop worker; show cancelled banner"),
    transition(.CONVERT_MERGING_ANCHORS, .error, .CONVERT_FAILED,
               effect: "Show failure screen"),

    // CONVERT_EXPOSURE_PROMPT
    transition(.CONVERT_EXPOSURE_PROMPT, .submit_exposure, .CONVERT_MERGING_ANCHORS,
               effect: "Pass shutter speeds to worker and resume"),
    transition(.CONVERT_EXPOSURE_PROMPT, .cancel, .CONVERT_SETUP,
               effect: "Stop anchor worker; unlock mode switcher"),

    // CONVERT_ROI
    transition(.CONVERT_ROI, .confirm_roi, .CONVERT_ROI, guard: "more_anchors",
               effect: "Record ROI; advance roi_idx"),
    transition(.CONVERT_ROI, .confirm_roi, .CONVERT_APPROVE, guard: "last_anchor",
               effect: "Record ROI; after last anchor run extraction and compute warnings"),
    transition(.CONVERT_ROI, .back_roi, .CONVERT_ROI, guard: "roi_idx_positive",
               effect: "Restore earlier anchor frame and its saved ROI"),
    transition(.CONVERT_ROI, .cancel, .CONVERT_SETUP,
               effect: "Discard temporary merged anchors; unlock"),

    // CONVERT_APPROVE
    transition(.CONVERT_APPROVE, .back_to_rectangles, .CONVERT_ROI,
               effect: "Return to last ROI rectangle with saved coordinates"),
    transition(.CONVERT_APPROVE, .bake, .CONVERT_BAKING,
               guard: "warnings_acknowledged_or_none",
               effect: "Create staging dir; start parallel bake workers"),
    transition(.CONVERT_APPROVE, .cancel, .CONVERT_SETUP,
               effect: "Discard temporary anchors; unlock"),

    // CONVERT_BAKING
    transition(.CONVERT_BAKING, .all_frames_ok, .CONVERT_DONE,
               effect: "Atomically replace output folder; refresh Recent rolls; unlock"),
    transition(.CONVERT_BAKING, .cancel, .CONVERT_SETUP, guard: "confirmed",
               effect: "Stop workers; delete staging; show unchanged banner; unlock"),
    transition(.CONVERT_BAKING, .frame_error, .CONVERT_FAILED,
               effect: "Stop remaining workers; delete staging; preserve log; unlock"),

    // CONVERT_DONE
    transition(.CONVERT_DONE, .calibrate_this_roll, .CALIBRATE_SETUP,
               effect: "Load newly created roll folder"),
    transition(.CONVERT_DONE, .convert_another, .CONVERT_EMPTY,
               effect: "Reset convert state"),
    transition(.CONVERT_DONE, .convert_another, .CONVERT_SETUP, guard: "to_setup",
               effect: "Reset convert state; keep the folder loaded"),

    // CONVERT_FAILED
    transition(.CONVERT_FAILED, .retry, .CONVERT_MERGING_ANCHORS,
               effect: "Keep all setup inputs; retry"),
    transition(.CONVERT_FAILED, .return_to_setup, .CONVERT_SETUP,
               effect: "Keep all setup inputs"),

    // CALIBRATE_SETUP
    transition(.CALIBRATE_SETUP, .run_calibration, .CALIBRATE_RUNNING,
               effect: "Lock mode switcher; spawn calibration process"),

    // CALIBRATE_RUNNING
    transition(.CALIBRATE_RUNNING, .done, .CALIBRATE_RESULTS,
               effect: "Load results & HTML report path; mark roll Calibrated; unlock"),
    transition(.CALIBRATE_RUNNING, .cancel, .CALIBRATE_SETUP,
               effect: "Stop calibration process; show cancelled banner; unlock"),
    transition(.CALIBRATE_RUNNING, .error, .CALIBRATE_FAILED,
               effect: "Preserve log and setup inputs; unlock"),

    // CALIBRATE_RESULTS
    transition(.CALIBRATE_RESULTS, .run_again, .CALIBRATE_SETUP,
               effect: "Return with previous chart frame, grid, exclusions, stock and light intact"),

    // CALIBRATE_FAILED
    transition(.CALIBRATE_FAILED, .retry, .CALIBRATE_RUNNING,
               effect: "Preserve inputs; retry"),
    transition(.CALIBRATE_FAILED, .return_to_setup, .CALIBRATE_SETUP,
               effect: "Preserve inputs"),
]

private let transitionMap: [String: [Transition]] = {
    var map: [String: [Transition]] = [:]
    for item in TRANSITIONS {
        let key = item.source.rawValue + "\u{0}" + item.event.rawValue
        map[key, default: []].append(item)
    }
    return map
}()

private func candidates(_ state: State, _ event: Event) -> [Transition] {
    transitionMap[state.rawValue + "\u{0}" + event.rawValue] ?? []
}

/// Raised when an event has no transition from the current state.
public struct InvalidTransition: Error, Equatable, Sendable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

/// One explicit state machine; fire() validates and calls the listener.
public final class StateMachine {
    public private(set) var state: State
    public var listener: ((State, State, Event?) -> Void)?

    public init(initial: State = .START,
                listener: ((State, State, Event?) -> Void)? = nil) {
        self.state = initial
        self.listener = listener
    }

    private func emit(_ old: State, _ new: State, _ event: Event?) {
        listener?(old, new, event)
    }

    public func transitions(for state: State? = nil, event: Event? = nil) -> [Transition] {
        let source = state ?? self.state
        if let event = event {
            return candidates(source, event)
        }
        return TRANSITIONS.filter { $0.source == source }
    }

    public func can(_ event: Event, guard guardName: String? = nil) -> Bool {
        let list = candidates(state, event)
        if let guardName = guardName {
            return list.contains { $0.guard == guardName }
        }
        if list.contains(where: { $0.guard == nil }) {
            return true
        }
        return list.count == 1
    }

    public func can(_ raw: String, guard guardName: String? = nil) -> Bool {
        guard let event = Event(rawValue: raw) else { return false }
        return can(event, guard: guardName)
    }

    @discardableResult
    public func fire(_ event: Event, guard guardName: String? = nil) throws -> State {
        let list = candidates(state, event)
        var matches: [Transition]
        if let guardName = guardName {
            matches = list.filter { $0.guard == guardName }
        } else {
            matches = list.filter { $0.guard == nil }
            if matches.isEmpty && list.count == 1 {
                matches = list
            }
        }
        guard let chosen = matches.first else {
            if !list.isEmpty {
                let guards = list.map { item -> String in
                    if let guardName = item.guard {
                        return "'\(guardName)'"
                    }
                    return "None"
                }
                throw InvalidTransition(
                    "\(event.rawValue) from \(state.rawValue) needs one of the guards: "
                        + guards.joined(separator: ", "))
            }
            throw InvalidTransition(
                "\(event.rawValue) is not allowed from \(state.rawValue)")
        }
        let old = state
        state = chosen.target
        emit(old, state, event)
        return state
    }

    @discardableResult
    public func fire(_ raw: String, guard guardName: String? = nil) throws -> State {
        guard let event = Event(rawValue: raw) else {
            throw ServiceError.value("'\(raw)' is not a valid Event")
        }
        return try fire(event, guard: guardName)
    }

    /// Idle navigation used by the window (mode switch, other folder). Moves
    /// between idle screens and calls the listener when the state changes.
    @discardableResult
    public func enter(_ state: State, event: Event? = nil) -> State {
        let old = self.state
        if old == state {
            return state
        }
        self.state = state
        emit(old, state, event)
        return state
    }

    @discardableResult
    public func enter(_ raw: String, event: Event? = nil) throws -> State {
        guard let target = State(rawValue: raw) else {
            throw ServiceError.value("'\(raw)' is not a valid State")
        }
        return enter(target, event: event)
    }

    public static func mode(for state: State) -> String? {
        if state == .START || state == .FIRST_RUN {
            return nil
        }
        return CALIBRATE_STATES.contains(state) ? "calibrate" : "convert"
    }

    /// Step for a state: (steps, current_index, failed_index).
    public static func step(for state: State) -> (steps: [String], current: Int, failed: Int?) {
        switch state {
        case .CONVERT_SETUP: return (CONVERT_STEPS, 0, nil)
        case .CONVERT_MERGING_ANCHORS: return (CONVERT_STEPS, 1, nil)
        case .CONVERT_EXPOSURE_PROMPT: return (CONVERT_STEPS, 1, nil)
        case .CONVERT_ROI: return (CONVERT_STEPS, 1, nil)
        case .CONVERT_APPROVE: return (CONVERT_STEPS, 2, nil)
        case .CONVERT_BAKING: return (CONVERT_STEPS, 3, nil)
        case .CONVERT_DONE: return (CONVERT_STEPS, 4, nil)
        case .CONVERT_FAILED: return (CONVERT_STEPS, 3, 3)
        case .CALIBRATE_SETUP: return (CALIBRATE_STEPS, 0, nil)
        case .CALIBRATE_RUNNING: return (CALIBRATE_STEPS, 1, nil)
        case .CALIBRATE_RESULTS: return (CALIBRATE_STEPS, 2, nil)
        case .CALIBRATE_FAILED: return (CALIBRATE_STEPS, 1, 1)
        default: return (CONVERT_STEPS, 0, nil)
        }
    }
}
