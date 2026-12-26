import Foundation

/// The screens of the application, named by the service's state values.
public enum AppScreen: String, CaseIterable, Equatable, Sendable {
    case firstRun = "FIRST_RUN"
    case start = "START"
    case convertEmpty = "CONVERT_EMPTY"
    case convertSetup = "CONVERT_SETUP"
    case convertMergingAnchors = "CONVERT_MERGING_ANCHORS"
    case convertExposurePrompt = "CONVERT_EXPOSURE_PROMPT"
    case convertROI = "CONVERT_ROI"
    case convertApprove = "CONVERT_APPROVE"
    case convertBaking = "CONVERT_BAKING"
    case convertDone = "CONVERT_DONE"
    case convertFailed = "CONVERT_FAILED"
    case calibrateEmpty = "CALIBRATE_EMPTY"
    case calibrateSetup = "CALIBRATE_SETUP"
    case calibrateRunning = "CALIBRATE_RUNNING"
    case calibrateResults = "CALIBRATE_RESULTS"
    case calibrateFailed = "CALIBRATE_FAILED"
}

/// Which workspace and inspector a screen belongs to.
public enum WorkspaceKind: String, Equatable, Sendable {
    case firstRun
    case start
    case convertEmpty
    case calibrateEmpty
    case conversion
    case calibration
}

public extension AppScreen {
    var workspaceKind: WorkspaceKind {
        switch self {
        case .firstRun: return .firstRun
        case .start: return .start
        case .convertEmpty: return .convertEmpty
        case .convertSetup, .convertMergingAnchors, .convertExposurePrompt,
             .convertROI, .convertApprove, .convertBaking, .convertDone,
             .convertFailed:
            return .conversion
        case .calibrateEmpty: return .calibrateEmpty
        case .calibrateSetup, .calibrateRunning, .calibrateResults, .calibrateFailed:
            return .calibration
        }
    }

    var showsInspector: Bool { self != .firstRun }

    var showsWorkflowRail: Bool { workspaceKind == .conversion || workspaceKind == .calibration }

    var isResults: Bool { self == .calibrateResults }

    var isConversion: Bool { workspaceKind == .conversion }

    var isCalibration: Bool { workspaceKind == .calibration }
}

public enum AppMode: String, Equatable, Sendable {
    case convert
    case calibrate
}

public struct TitleHeader: Equatable, Sendable {
    public let title: String
    public let subtitle: String
    /// Shorter form drawn when the full subtitle does not fit (Results elides paper first).
    public let compactSubtitle: String?

    public init(title: String, subtitle: String, compactSubtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.compactSubtitle = compactSubtitle
    }
}

public struct AppSteps: Equatable, Sendable {
    public let visible: Bool
    public let titles: [String]
    public let current: Int
    public let failed: Int?

    public init(visible: Bool = false, titles: [String] = [], current: Int = 0, failed: Int? = nil) {
        self.visible = visible
        self.titles = titles
        self.current = current
        self.failed = failed
    }

    public var currentTitle: String? {
        guard titles.indices.contains(current) else { return nil }
        return titles[current]
    }
}

public struct ScanLightOption: Equatable, Sendable {
    public let label: String
    public let value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

public struct FirstRunModel: Equatable, Sendable {
    public let title: String
    public let heading: String
    public let scope: String
    public let camera: String?
    public let cameraLabel: String?
    public let scanLight: String?
    public let cameras: [String]
    public let cameraLabels: [String: String]
    public let cameraPlaceholder: String
    public let lightPlaceholder: String
    public let lights: [ScanLightOption]
    public let scanLightTooltip: String
    public let lightNote: String
    public let lightNoteVisible: Bool
    public let blocker: String
    public let continueEnabled: Bool
    public let skipLabel: String
    public let continueLabel: String
    public let footer: String

    init(json: JSONValue) {
        title = json["title"]?.string ?? "Film Scan"
        heading = json["heading"]?.string ?? "Scanning setup"
        scope = json["scope"]?.string ?? ""
        camera = json["camera"]?.string
        cameraLabel = json["camera_label"]?.string
        scanLight = json["scan_light"]?.string
        cameras = json["cameras"]?.array?.compactMap { $0.string } ?? []
        cameraLabels = json["camera_labels"]?.object?.compactMapValues { $0.string } ?? [:]
        cameraPlaceholder = json["camera_placeholder"]?.string ?? "Choose a camera\u{2026}"
        lightPlaceholder = json["light_placeholder"]?.string ?? "Choose light source\u{2026}"
        lights = json["lights"]?.array?.compactMap { item in
            guard let label = item["label"]?.string, let value = item["value"]?.string else {
                return nil
            }
            return ScanLightOption(label: label, value: value)
        } ?? []
        scanLightTooltip = json["scan_light_tooltip"]?.string ?? ""
        lightNote = json["light_note"]?.string ?? ""
        lightNoteVisible = json["light_note_visible"]?.bool ?? false
        blocker = json["blocker"]?.string ?? ""
        continueEnabled = json["continue_enabled"]?.bool ?? false
        skipLabel = json["skip_label"]?.string ?? "Skip for now"
        continueLabel = json["continue_label"]?.string ?? "Continue"
        footer = json["footer"]?.string ?? ""
    }
}

public struct StartCard: Equatable, Sendable {
    public let key: String
    public let icon: String
    public let title: String
    public let tag: String
    public let inText: String
    public let outText: String
    public let buttonLabel: String
    public let accessibleName: String
    public let tooltip: String
    public let primary: Bool
    public let action: String

    init(json: JSONValue) {
        key = json["key"]?.string ?? ""
        icon = json["icon"]?.string ?? ""
        title = json["title"]?.string ?? ""
        tag = json["tag"]?.string ?? ""
        inText = json["in"]?.string ?? ""
        outText = json["out"]?.string ?? ""
        buttonLabel = json["button_label"]?.string ?? ""
        accessibleName = json["accessible_name"]?.string ?? ""
        tooltip = json["tooltip"]?.string ?? ""
        primary = json["primary"]?.bool ?? false
        action = json["action"]?.string ?? ""
    }
}

public struct RecentRollRow: Equatable, Sendable, Identifiable {
    public let name: String
    public let meta: String
    public let state: String
    public let path: String
    public let filmFamily: String?
    public let frames: Int
    public let measured: String?
    public let calibrated: Bool
    public let stock: String?
    public let chartFrame: String?

    public var id: String { path + "|" + name }
    public var isReversal: Bool { filmFamily == "reversal" }

    init(json: JSONValue) {
        name = json["name"]?.string ?? ""
        meta = json["meta"]?.string ?? ""
        state = json["state"]?.string ?? ""
        path = json["path"]?.string ?? ""
        filmFamily = json["film_family"]?.string
        frames = json["frames"]?.int ?? 0
        measured = json["measured"]?.string
        calibrated = json["calibrated"]?.bool ?? false
        stock = json["stock"]?.string
        chartFrame = json["chart_frame"]?.string
    }
}

public struct RecentRows: Equatable, Sendable {
    public let rows: [RecentRollRow]
    public let emptyText: String
    public let historyEnabled: Bool
    public let clearVisible: Bool

    init(json: JSONValue) {
        rows = json["rows"]?.array?.map { RecentRollRow(json: $0) } ?? []
        emptyText = json["empty_text"]?.string ?? ""
        historyEnabled = json["history_enabled"]?.bool ?? true
        clearVisible = json["clear_visible"]?.bool ?? false
    }
}

public struct StartModel: Equatable, Sendable {
    public let title: String
    public let cards: [StartCard]
    public let recent: RecentRows
    public let library: String
    public let settingsLabel: String
    public let hint: String

    init(json: JSONValue) {
        title = json["title"]?.string ?? "Film Scan"
        cards = json["cards"]?.array?.map { StartCard(json: $0) } ?? []
        recent = RecentRows(json: json["recent"] ?? .null)
        library = json["footer"]?["library"]?.string ?? ""
        settingsLabel = json["footer"]?["settings_label"]?.string ?? "Settings\u{2026}"
        hint = json["hint"]?.string ?? ""
    }
}

public struct LastRawModel: Equatable, Sendable {
    public let visible: Bool
    public let path: String
    public let canOpen: Bool

    init(json: JSONValue) {
        visible = json["visible"]?.bool ?? false
        path = json["path"]?.string ?? ""
        canOpen = json["can_open"]?.bool ?? false
    }
}

public struct EmptyFunctionModel: Equatable, Sendable {
    public let mode: String
    public let title: String
    public let heading: String
    public let body: String
    public let buttonLabel: String
    public let buttonName: String
    public let buttonTooltip: String
    public let hint: String
    public let recentTitle: String
    public let recent: RecentRows
    public let lastRaw: LastRawModel?
    public let footerWorkers: String?
    public let footerText: String?
    public let footerColor: String?
    public let settingsLabel: String

    init(json: JSONValue) {
        mode = json["mode"]?.string ?? ""
        title = json["title"]?.string ?? "Film Scan"
        heading = json["heading"]?.string ?? ""
        body = json["body"]?.string ?? ""
        buttonLabel = json["button_label"]?.string ?? ""
        buttonName = json["button_name"]?.string ?? ""
        buttonTooltip = json["button_tooltip"]?.string ?? ""
        hint = json["hint"]?.string ?? ""
        recentTitle = json["recent_title"]?.string ?? ""
        recent = RecentRows(json: json["recent"] ?? .null)
        lastRaw = json["last_raw"].map { LastRawModel(json: $0) }
        footerWorkers = json["footer"]?["workers"]?.string
        footerText = json["footer"]?["text"]?.string
        footerColor = json["footer"]?["color"]?.string
        settingsLabel = json["footer"]?["settings_label"]?.string ?? "Settings\u{2026}"
    }
}

public struct EmptyModels: Equatable, Sendable {
    public let convert: EmptyFunctionModel
    public let calibrate: EmptyFunctionModel

    init(json: JSONValue) {
        convert = EmptyFunctionModel(json: json["convert"] ?? .null)
        calibrate = EmptyFunctionModel(json: json["calibrate"] ?? .null)
    }
}

public struct JobModel: Equatable, Sendable {
    public let running: Bool
    public let flow: String?
    public let kind: String?
    public let elapsed: Double?
    public let log: [String]
    public let lastOutcome: String?

    init(json: JSONValue) {
        running = json["running"]?.bool ?? false
        flow = json["flow"]?.string
        kind = json["kind"]?.string
        elapsed = json["elapsed"]?.double
        log = json["log"]?.array?.compactMap { $0.string } ?? []
        lastOutcome = json["last_outcome"]?.string
    }
}

public struct DoneModel: Equatable, Sendable {
    public let title: String
    public let rollName: String
    public let subtitle: String
    public let outDir: String
    public let frameCount: Int
    public let filmFamily: String?
    public let isReversal: Bool
    public let headerTitle: String
    public let primaryLabel: String
    public let primaryEnabled: Bool
    public let secondaryLabel: String?
    public let secondaryEnabled: Bool

    init(json: JSONValue) {
        title = json["title"]?.string ?? ""
        rollName = json["roll_name"]?.string ?? ""
        subtitle = json["subtitle"]?.string ?? ""
        outDir = json["out_dir"]?.string ?? ""
        frameCount = json["frame_count"]?.int ?? 0
        filmFamily = json["film_family"]?.string
        isReversal = json["is_reversal"]?.bool ?? false
        headerTitle = json["header_title"]?.string ?? ""
        primaryLabel = json["footer"]?["primary"]?.string ?? "Convert another"
        primaryEnabled = json["footer"]?["primary_enabled"]?.bool ?? true
        secondaryLabel = json["footer"]?["secondary"]?.string
        secondaryEnabled = json["footer"]?["secondary_enabled"]?.bool ?? false
    }
}

public struct FailureModel: Equatable, Sendable {
    public let message: String?
    public let displayMessage: String?
    public let failedLabel: String?
    public let heading: String?
    public let detail: String?
    public let folderChanged: Bool
    public let failedStep: Int?
    public let doneFrames: [Int]
    public let total: Int?
    public let outputValue: String?

    init(json: JSONValue) {
        message = json["message"]?.string
        displayMessage = json["display_message"]?.string
        failedLabel = json["failed_label"]?.string
        heading = json["heading"]?.string
        detail = json["detail"]?.string
        folderChanged = json["folder_changed"]?.bool ?? false
        failedStep = json["failed_step"]?.int
        doneFrames = json["done_frames"]?.array?.compactMap { $0.int } ?? []
        total = json["total"]?.int
        outputValue = json["output_value"]?.string
    }
}

public struct RecentMenuItem: Equatable, Sendable {
    public let kind: String
    public let label: String
    public let action: String?
    public let path: String?

    init(json: JSONValue) {
        kind = json["kind"]?.string ?? ""
        label = json["label"]?.string ?? ""
        action = json["action"]?.string
        path = json["path"]?.string
    }
}

public struct AppActions: Equatable, Sendable {
    public let openScan: Bool
    public let openRoll: Bool
    public let recentMenu: Bool
    public let revealActiveRoll: Bool
    public let startContinue: Bool
    public let cancelJob: Bool
    public let startScreen: Bool
    public let switchConvert: Bool
    public let switchCalibrate: Bool
    public let mode: String?
    public let appearance: Bool
    public let resolveValues: Bool?
    public let diagnostics: Bool?
    public let zoomIn: Bool?
    public let zoomOut: Bool?
    public let zoomFit: Bool?
    public let zoomActual: Bool?
    public let toggleJobLog: Bool?
    public let openHTMLReport: Bool?

    init(json: JSONValue) {
        openScan = json["open_scan"]?.bool ?? false
        openRoll = json["open_roll"]?.bool ?? false
        recentMenu = json["recent_menu"]?.bool ?? false
        revealActiveRoll = json["reveal_active_roll"]?.bool ?? false
        startContinue = json["start_continue"]?.bool ?? false
        cancelJob = json["cancel_job"]?.bool ?? false
        startScreen = json["start_screen"]?.bool ?? false
        switchConvert = json["switch_convert"]?.bool ?? false
        switchCalibrate = json["switch_calibrate"]?.bool ?? false
        mode = json["mode"]?.string
        appearance = json["appearance"]?.bool ?? true
        resolveValues = json["resolve_values"]?.bool
        diagnostics = json["diagnostics"]?.bool
        zoomIn = json["zoom_in"]?.bool
        zoomOut = json["zoom_out"]?.bool
        zoomFit = json["zoom_fit"]?.bool
        zoomActual = json["zoom_actual"]?.bool
        toggleJobLog = json["toggle_job_log"]?.bool
        openHTMLReport = json["open_html_report"]?.bool
    }
}

public struct QuitInfo: Equatable, Sendable {
    public let active: Bool
    public let kind: String
    public let destination: String
    public let completed: Int?
    public let total: Int?

    init(json: JSONValue) {
        active = json["active"]?.bool ?? false
        kind = json["kind"]?.string ?? "conversion"
        destination = json["destination"]?.string ?? ""
        completed = json["completed"]?.int
        total = json["total"]?.int
    }

    public var verb: String { kind == "calibration" ? "calibration" : "conversion" }

    public var alertTitle: String {
        "Cancel running \(verb) and quit?"
    }

    public var alertBody: String {
        if let completed, let total {
            if total == 1 {
                return "\(completed) of 1 frame is staged. Cancelling stops the worker "
                    + "and leaves \(destination) unchanged."
            }
            return "\(completed) of \(total) frames are staged. Cancelling stops the "
                + "workers and leaves \(destination) unchanged."
        }
        return "The \(verb) is still running. Cancelling stops the worker and "
            + "leaves \(destination) unchanged."
    }
}

public struct FoldersModel: Equatable, Sendable {
    public let convert: String?
    public let roll: String?
    public let activeRoll: String?

    init(json: JSONValue) {
        convert = json["convert"]?.string
        roll = json["roll"]?.string
        activeRoll = json["active_roll"]?.string
    }
}

/// Enabled and checked states of the menu bar items, derived from the app snapshot.
public struct MenuAvailability: Equatable, Sendable {
    public let openScan: Bool
    public let openRoll: Bool
    public let recentMenu: Bool
    public let revealActiveRoll: Bool
    public let startContinue: Bool
    public let cancelJob: Bool
    public let startScreen: Bool
    public let switchToConversion: Bool
    public let switchToCalibration: Bool
    public let conversionChecked: Bool
    public let calibrationChecked: Bool
    public let appearanceEnabled: Bool
    public let resolveValues: Bool
    public let diagnostics: Bool
    public let zoom: Bool
    public let zoomIn: Bool
    public let zoomOut: Bool
    public let zoomFit: Bool
    public let zoomActual: Bool
    public let toggleJobLog: Bool
    public let openHTMLReport: Bool
}

/// Typed, read-only view of the app flow's snapshot (`store.snapshots["app"]`).
public struct AppState: Equatable, Sendable {
    public let raw: JSONValue

    public init(snapshot: JSONValue) {
        self.raw = snapshot
    }

    @MainActor
    public init(store: AppStore) {
        self.raw = store.appSnapshot
    }

    public var stateValue: String? { raw["state"]?.string }
    public var screen: AppScreen? { stateValue.flatMap(AppScreen.init(rawValue:)) }
    public var function: String? { raw["function"]?.string }
    public var activeMode: AppMode? { function.flatMap(AppMode.init(rawValue:)) }
    public var switchLocked: Bool { raw["switch_locked"]?.bool ?? false }
    public var isJobRunning: Bool { switchLocked }
    public var steps: AppSteps {
        let json = raw["steps"] ?? .null
        return AppSteps(
            visible: json["visible"]?.bool ?? false,
            titles: json["titles"]?.array?.compactMap { $0.string } ?? [],
            current: json["current"]?.int ?? 0,
            failed: json["failed"]?.int
        )
    }

    public var firstRun: FirstRunModel { FirstRunModel(json: raw["first_run"] ?? .null) }
    public var start: StartModel { StartModel(json: raw["start"] ?? .null) }
    public var empty: EmptyModels { EmptyModels(json: raw["empty"] ?? .null) }
    public var job: JobModel { JobModel(json: raw["job"] ?? .null) }
    public var done: DoneModel? {
        guard let json = raw["done"], json != .null else { return nil }
        return DoneModel(json: json)
    }

    public var failure: FailureModel? {
        guard let json = raw["failure"], json != .null else { return nil }
        return FailureModel(json: json)
    }

    public var recentMenu: [RecentMenuItem] {
        raw["recent_menu"]?.array?.map { RecentMenuItem(json: $0) } ?? []
    }

    public var actions: AppActions { AppActions(json: raw["actions"] ?? .null) }
    public var quit: QuitInfo { QuitInfo(json: raw["quit"] ?? .null) }
    public var message: String? { raw["message"]?.string }
    public var cancelledBanner: String? { raw["cancelled_banner"]?.string }
    public var canQuit: Bool { raw["can_quit"]?.bool ?? true }
    public var folders: FoldersModel { FoldersModel(json: raw["folders"] ?? .null) }

    public var menu: MenuAvailability { menu(calibrate: .null) }

    public func menu(calibrate: JSONValue) -> MenuAvailability {
        let actions = self.actions
        let isResults = screen?.isResults ?? false
        let isWorking = switchLocked
        let copyBlocked = isResults && Self.resultsCopyBlocked(in: calibrate)
        let legacy = isResults && Self.resultsLegacy(in: calibrate)
        let zoomAvailable: Bool
        switch screen {
        case .convertSetup, .convertROI, .calibrateSetup:
            zoomAvailable = !isWorking || screen == .convertROI
        default:
            zoomAvailable = false
        }
        let resolveDerived = isResults && !isWorking
        let zoomIn = actions.zoomIn ?? zoomAvailable
        let zoomOut = actions.zoomOut ?? zoomAvailable
        let zoomFit = actions.zoomFit ?? zoomAvailable
        let zoomActual = actions.zoomActual ?? zoomAvailable
        return MenuAvailability(
            openScan: actions.openScan,
            openRoll: actions.openRoll,
            recentMenu: actions.recentMenu,
            revealActiveRoll: actions.revealActiveRoll,
            startContinue: actions.startContinue && !copyBlocked,
            cancelJob: actions.cancelJob,
            startScreen: actions.startScreen,
            switchToConversion: actions.switchConvert,
            switchToCalibration: actions.switchCalibrate,
            conversionChecked: actions.mode == "convert",
            calibrationChecked: actions.mode == "calibrate",
            appearanceEnabled: actions.appearance,
            resolveValues: legacy ? false : (actions.resolveValues ?? resolveDerived),
            diagnostics: legacy ? false : (actions.diagnostics ?? resolveDerived),
            zoom: zoomIn,
            zoomIn: zoomIn,
            zoomOut: zoomOut,
            zoomFit: zoomFit,
            zoomActual: zoomActual,
            toggleJobLog: actions.toggleJobLog ?? true,
            openHTMLReport: legacy ? false : (actions.openHTMLReport ?? resolveDerived)
        )
    }

    /// Whether the loaded report blocks entering its values (the `SLOPE_LIMIT` flag).
    public static func resultsCopyBlocked(in calibrate: JSONValue) -> Bool {
        guard let results = calibrate["results"], results != .null else { return false }
        guard let blocked = results["copy_blocked"]?.string else { return false }
        return !blocked.isEmpty
    }

    /// Whether the loaded report is a saved film-model result: it shows only
    /// the legacy note and Run again, with no tabs, reports or copy paths.
    public static func resultsLegacy(in calibrate: JSONValue) -> Bool {
        guard let results = calibrate["results"], results != .null else { return false }
        return results["legacy"]?.bool ?? false
    }

    /// Title block text, combining the conversion and calibration snapshots when present.
    public func header(convert: JSONValue = .null, calibrate: JSONValue = .null) -> TitleHeader {
        let appTitle = TitleHeader(title: "Film Scan", subtitle: "")
        switch screen {
        case .none, .firstRun, .start, .convertEmpty, .calibrateEmpty:
            return appTitle
        case .convertSetup, .convertFailed:
            return Self.title(from: convert["setup"]?["top_bar"]) ?? appTitle
        case .convertMergingAnchors, .convertExposurePrompt, .convertROI:
            return Self.title(from: convert["measure"]?["top_bar"])
                ?? Self.title(from: convert["setup"]?["top_bar"])
                ?? appTitle
        case .convertApprove:
            return Self.title(from: convert["review"]?["top_bar"])
                ?? Self.title(from: convert["setup"]?["top_bar"])
                ?? appTitle
        case .convertBaking, .convertDone:
            if let done = Self.title(from: convert["done"]?["top_bar"]) { return done }
            if let done = self.done {
                return TitleHeader(title: done.title, subtitle: done.subtitle)
            }
            return appTitle
        case .calibrateSetup, .calibrateRunning, .calibrateFailed:
            let title = calibrate["top_title"]?.string ?? ""
            let subtitle = calibrate["top_line"]?.string ?? ""
            if title.isEmpty { return TitleHeader(title: "Film Scan", subtitle: subtitle) }
            return TitleHeader(title: title, subtitle: subtitle)
        case .calibrateResults:
            let resultTitle = calibrate["results"]?["top_bar"]?["title"]?.string ?? ""
            let title = resultTitle.isEmpty
                ? (calibrate["top_title"]?.string ?? "")
                : resultTitle
            let subtitle = Self.resultsSubtitle(from: calibrate)
            if title.isEmpty {
                return TitleHeader(
                    title: "Film Scan",
                    subtitle: subtitle.text,
                    compactSubtitle: subtitle.compact
                )
            }
            return TitleHeader(title: title, subtitle: subtitle.text, compactSubtitle: subtitle.compact)
        }
    }

    /// Results subtitle: `<stock> · <paper> · <light>` for C-41 (paper omitted for
    /// ECN-2) from the loaded report or the run summary, `top_line` only while loading.
    /// The compact form drops the paper on narrow windows.
    private static func resultsSubtitle(from calibrate: JSONValue) -> (text: String, compact: String?) {
        if let results = calibrate["results"], results != .null {
            if let subtitle = results["top_bar"]?["subtitle"]?.string, !subtitle.isEmpty {
                let summary = results["summary"] ?? calibrate["run_summary"] ?? .null
                return (subtitle, compactResultsSubtitle(from: summary))
            }
        }
        if let summary = calibrate["run_summary"], summary != .null, summary.object != nil {
            let full = summarySubtitle(from: summary)
            if !full.isEmpty { return (full, compactResultsSubtitle(from: summary)) }
        }
        return (calibrate["top_line"]?.string ?? "", nil)
    }

    private static func summarySubtitle(from summary: JSONValue) -> String {
        var parts: [String] = []
        if let stock = summary["stock_text"]?.string, !stock.isEmpty {
            parts.append(stock)
        }
        let isEcn2 = summary["is_ecn2"]?.bool ?? false
        if !isEcn2, let paper = summary["paper_text"]?.string, !paper.isEmpty {
            parts.append(paper)
        }
        if let light = summary["light_text"]?.string, !light.isEmpty {
            parts.append(light)
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    /// The compact C-41 subtitle drops the paper first; ECN-2 has none to drop.
    private static func compactResultsSubtitle(from summary: JSONValue) -> String? {
        guard summary.object != nil else { return nil }
        let isEcn2 = summary["is_ecn2"]?.bool ?? false
        guard !isEcn2,
              let paper = summary["paper_text"]?.string, !paper.isEmpty else { return nil }
        var parts: [String] = []
        if let stock = summary["stock_text"]?.string, !stock.isEmpty {
            parts.append(stock)
        }
        if let light = summary["light_text"]?.string, !light.isEmpty {
            parts.append(light)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    private static func title(from json: JSONValue?) -> TitleHeader? {
        guard let json, json != .null else { return nil }
        let title = json["title"]?.string ?? ""
        guard !title.isEmpty else { return nil }
        return TitleHeader(title: title, subtitle: json["subtitle"]?.string ?? "")
    }
}

/// Camera display names: the flow's label map when present, else the folder key with spaces.
public enum CameraLabels {
    public static func label(for key: String, labels: [String: String] = [:]) -> String {
        if let label = labels[key], !label.isEmpty { return label }
        return key.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
    }

    public static func catalog(
        keys: [String],
        labels: [String: String] = [:],
        include: [String] = []
    ) -> [CameraOption] {
        var ordered = keys
        for key in include where !key.isEmpty && !ordered.contains(key) {
            ordered.append(key)
        }
        return ordered.map { CameraOption(key: $0, label: label(for: $0, labels: labels)) }
    }
}

public struct CameraOption: Equatable, Sendable, Identifiable {
    public let key: String
    public let label: String

    public var id: String { key }

    public init(key: String, label: String) {
        self.key = key
        self.label = label
    }
}

/// Display-path helpers matching the service's `~` abbreviation.
public enum PathDisplay {
    public static func abbreviate(
        _ path: String,
        home: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    public static func expand(
        _ path: String,
        home: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + path.dropFirst() }
        return path
    }
}
