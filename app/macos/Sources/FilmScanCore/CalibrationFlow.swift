import CoreGraphics
import Foundation

/// A 24-patch ColorChecker grid as published by the calibration service.
public struct CalibrationGrid: Equatable, Sendable {
    public let corners: [CGPoint]
    public let rects: [CGRect]
    public let inside: [Bool]
    public let blocker: String?
    public let status: String
    public let greyOk: Bool
    public let degenerate: Bool
    public let window: Double

    public init(
        corners: [CGPoint],
        rects: [CGRect],
        inside: [Bool],
        blocker: String?,
        status: String,
        greyOk: Bool,
        degenerate: Bool,
        window: Double
    ) {
        self.corners = corners
        self.rects = rects
        self.inside = inside
        self.blocker = blocker
        self.status = status
        self.greyOk = greyOk
        self.degenerate = degenerate
        self.window = window
    }

    init(json: JSONValue) {
        corners = (json["corners"]?.array ?? []).compactMap { pair in
            guard let x = pair[0]?.double, let y = pair[1]?.double else { return nil }
            return CGPoint(x: x, y: y)
        }
        rects = (json["rects"]?.array ?? []).compactMap { rect in
            guard let x0 = rect[0]?.double, let y0 = rect[1]?.double,
                  let x1 = rect[2]?.double, let y1 = rect[3]?.double else { return nil }
            return CGRect(
                x: x0,
                y: y0,
                width: max(0, x1 - x0),
                height: max(0, y1 - y0)
            )
        }
        inside = (json["inside"]?.array ?? []).compactMap { $0.bool }
        blocker = json["blocker"]?.string
        status = json["status"]?.string ?? ""
        greyOk = json["grey_ok"]?.bool ?? false
        degenerate = json["degenerate"]?.bool ?? false
        window = json["window"]?.double ?? ChartCanvasSpec.defaultWindow
    }
}

/// Status shown at the right of the inspector `Chart grid` header.
public struct ChartGridState: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case pass
        case warn
        case error
        case info
        case muted
    }

    public let text: String
    public let kind: Kind
    public let tooltip: String

    public init(text: String, kind: Kind, tooltip: String) {
        self.text = text
        self.kind = kind
        self.tooltip = tooltip
    }

    init(json: JSONValue) {
        text = json["text"]?.string ?? "No frame"
        kind = Kind(rawValue: json["kind"]?.string ?? "") ?? .muted
        tooltip = json["tooltip"]?.string ?? ""
    }
}

public struct CalibrationStock: Equatable, Sendable, Identifiable {
    public let key: String
    public let name: String
    public let available: Bool
    public let reason: String

    public var id: String { key }

    public init(key: String, name: String, available: Bool, reason: String) {
        self.key = key
        self.name = name
        self.available = available
        self.reason = reason
    }

    /// The picker row text: `C-41: Gold 200`, with a reason appended when unavailable.
    public func menuText(groupLabel: String) -> String {
        var text = "\(groupLabel): \(name)"
        if !available {
            text += " (\(reason))"
        }
        return text
    }
}

public struct CalibrationStockGroup: Equatable, Sendable, Identifiable {
    public let key: String
    public let label: String
    public let stocks: [CalibrationStock]

    public var id: String { key }

    public init(key: String, label: String, stocks: [CalibrationStock]) {
        self.key = key
        self.label = label
        self.stocks = stocks
    }
}

public struct CalibrationLightOption: Equatable, Sendable, Identifiable {
    public let label: String
    public let token: String

    public var id: String { token }

    public init(label: String, token: String) {
        self.label = label
        self.token = token
    }
}

/// One segment of the C-41 `C-41 fit` picker: a display label and its wire token.
public struct CalibrationMethodOption: Equatable, Sendable, Identifiable {
    public let label: String
    public let token: String

    public var id: String { token }

    public init(label: String, token: String) {
        self.label = label
        self.token = token
    }
}

public struct CalibrationChartOption: Equatable, Sendable, Identifiable {
    public let title: String
    public let key: Int?

    public var id: String { key.map(String.init) ?? "none" }

    public init(title: String, key: Int?) {
        self.title = title
        self.key = key
    }
}

public struct CalibrationCameraOption: Equatable, Sendable, Identifiable {
    public let label: String
    public let key: String?
    public let enabled: Bool

    public var id: String { key ?? "none" }

    public init(label: String, key: String?, enabled: Bool) {
        self.label = label
        self.key = key
        self.enabled = enabled
    }
}

/// Typed, read-only view of the calibration flow's setup snapshot
/// (`store.snapshots["calibrate"]`).
public struct CalibrationFlow: Equatable, Sendable {
    public let raw: JSONValue

    public let folder: String?
    public let rollError: String?
    public let rollBlocker: String?
    public let reversalBlocked: Bool
    public let loadingRoll: Bool
    public let decodeError: String?
    public let keys: [Int]
    public let frameLabels: [String]
    public let thumbs: [Int: ImageRef]
    public let labelFormat: String
    public let chartKey: Int?
    public let chartName: String?
    public let badgeName: String
    public let grid: CalibrationGrid?
    public let gridState: ChartGridState
    public let gridWidth: Int
    public let gridHeight: Int
    public let preview: ImageRef?
    public let previewStep: Int
    public let cropRect: CGRect?
    public let cropImage: ImageRef?
    public let excluded: [Int]
    public let exclusionNote: String?
    public let reportError: String?
    public let stockGroups: [CalibrationStockGroup]
    public let stockKey: String?
    public let stockNote: String?
    public let paper: String
    public let cameras: [String]
    public let cameraLabels: [String: String]
    public let camera: String?
    public let camerasLoading: Bool
    public let lights: [CalibrationLightOption]
    public let light: String?
    public let lightAuto: Bool
    public let methods: [CalibrationMethodOption]
    public let method: String
    public let crosstalk: Bool
    public let isEcn2: Bool
    public let hasReport: Bool
    public let cancelled: Bool
    public let cancelStep: [Int]?
    public let stepTitles: [String]
    public let blocker: String?
    public let hint: String?
    public let canRun: Bool
    public let topTitle: String
    public let topLine: String
    public let outputFolder: String?
    public let outputFolderDisplay: String
    public let outputDefaultDisplay: String
    public let outputSubfolder: String
    public let outputUseSubfolder: Bool
    public let outputFolderError: String
    public let outputSubfolderError: String
    public let outputLocked: Bool
    public let gridHint: Bool
    public let scanLightText: String
    public let scanLightWarning: Bool
    public let scanLightBlocker: String?

    public init(snapshot: JSONValue) {
        self.raw = snapshot

        let folderValue = snapshot["folder"]?.string
        folder = (folderValue?.isEmpty ?? true) ? nil : folderValue
        rollError = snapshot["roll_error"]?.string
        rollBlocker = snapshot["roll_blocker"]?.string
        reversalBlocked = snapshot["reversal_blocked"]?.bool ?? false
        loadingRoll = snapshot["loading_roll"]?.bool ?? false
        decodeError = snapshot["decode_error"]?.string
        keys = Self.intArray(snapshot["keys"])
        frameLabels = Self.stringArray(snapshot["frame_labels"])

        var parsedThumbs: [Int: ImageRef] = [:]
        if let dict = snapshot["thumbs"]?.object {
            for (key, value) in dict {
                guard let id = Int(key), let ref = ImageRef(json: value) else { continue }
                parsedThumbs[id] = ref
            }
        }
        thumbs = parsedThumbs

        labelFormat = snapshot["label_fmt"]?.string ?? "{:04d}.exr"
        chartKey = snapshot["chart_key"]?.int
        chartName = snapshot["chart_name"]?.string
        badgeName = snapshot["badge_name"]?.string ?? "Chart"

        if let gridJSON = snapshot["grid"], gridJSON != .null {
            grid = CalibrationGrid(json: gridJSON)
        } else {
            grid = nil
        }
        gridState = ChartGridState(json: snapshot["grid_state"] ?? .null)
        gridWidth = snapshot["grid_w"]?.int ?? 1
        gridHeight = snapshot["grid_h"]?.int ?? 1
        if let previewJSON = snapshot["preview"], previewJSON != .null {
            preview = ImageRef(json: previewJSON)
        } else {
            preview = nil
        }
        previewStep = snapshot["preview_step"]?.int ?? 1
        cropRect = Self.rect(from: snapshot["crop_rect"])
        if let cropJSON = snapshot["crop_image"], cropJSON != .null {
            cropImage = ImageRef(json: cropJSON)
        } else {
            cropImage = nil
        }
        excluded = Self.intArray(snapshot["excluded"]).sorted()
        exclusionNote = snapshot["exclusion_note"]?.string
        reportError = snapshot["report_error"]?.string

        stockGroups = (snapshot["stocks"]?.array ?? []).map { group in
            CalibrationStockGroup(
                key: group["key"]?.string ?? "",
                label: group["label"]?.string ?? "",
                stocks: (group["stocks"]?.array ?? []).map { stock in
                    CalibrationStock(
                        key: stock["key"]?.string ?? "",
                        name: stock["name"]?.string ?? "",
                        available: stock["available"]?.bool ?? true,
                        reason: stock["reason"]?.string ?? ""
                    )
                }
            )
        }
        stockKey = snapshot["stock_key"]?.string
        stockNote = snapshot["stock_note"]?.string
        paper = snapshot["paper"]?.string ?? "-"
        cameras = Self.stringArray(snapshot["cameras"])
        cameraLabels = snapshot["camera_labels"]?.object?.compactMapValues { $0.string } ?? [:]
        let cameraValue = snapshot["camera"]?.string
        camera = (cameraValue?.isEmpty ?? true) ? nil : cameraValue
        camerasLoading = snapshot["cameras_loading"]?.bool ?? false

        let parsedLights: [CalibrationLightOption] = (snapshot["lights"]?.array ?? []).compactMap { item in
            guard let label = item[0]?.string, let token = item[1]?.string else { return nil }
            return CalibrationLightOption(label: label, token: token)
        }
        lights = parsedLights.isEmpty ? Self.defaultLights : parsedLights
        light = snapshot["light"]?.string
        lightAuto = snapshot["light_auto"]?.bool ?? false
        let parsedMethods: [CalibrationMethodOption] = (snapshot["methods"]?.array ?? []).compactMap { item in
            guard let label = item[0]?.string, let token = item[1]?.string else { return nil }
            return CalibrationMethodOption(label: label, token: token)
        }
        methods = parsedMethods.isEmpty ? Self.defaultMethods : parsedMethods
        let rawMethod = snapshot["method"]?.string
        if rawMethod == CalibrationFlow.methodMinilab,
           methods.contains(where: { $0.token == CalibrationFlow.methodMinilab }) {
            method = CalibrationFlow.methodMinilab
        } else if rawMethod == CalibrationFlow.methodGreys || rawMethod == CalibrationFlow.methodMinilab {
            method = CalibrationFlow.methodGreys
        } else {
            method = CalibrationFlow.methodChart
        }
        crosstalk = snapshot["crosstalk"]?.bool ?? false
        isEcn2 = snapshot["is_ecn2"]?.bool ?? false
        hasReport = snapshot["has_report"]?.bool ?? false
        cancelled = snapshot["cancelled"]?.bool ?? false
        cancelStep = snapshot["cancel_step"]?.array?.compactMap { $0.int }
        stepTitles = Self.stringArray(snapshot["step_titles"])
        blocker = snapshot["blocker"]?.string
        hint = snapshot["hint"]?.string
        canRun = snapshot["can_run"]?.bool ?? false
        topTitle = snapshot["top_title"]?.string ?? ""
        topLine = snapshot["top_line"]?.string ?? ""
        outputFolder = snapshot["output_folder"]?.string
        outputFolderDisplay = snapshot["output_folder_display"]?.string ?? ""
        outputDefaultDisplay = snapshot["output_default_display"]?.string ?? ""
        outputSubfolder = snapshot["output_subfolder"]?.string ?? ""
        outputUseSubfolder = snapshot["output_use_subfolder"]?.bool ?? true
        outputFolderError = snapshot["output_folder_error"]?.string ?? ""
        outputSubfolderError = snapshot["output_subfolder_error"]?.string ?? ""
        outputLocked = snapshot["output_locked"]?.bool ?? false
        gridHint = snapshot["grid_hint"]?.bool ?? false
        scanLightText = snapshot["scan_light_text"]?.string ?? Self.scanLightDefaultText
        scanLightWarning = snapshot["scan_light_warning"]?.bool ?? false
        scanLightBlocker = snapshot["scan_light_blocker"]?.string
    }

    @MainActor
    public init(store: AppStore) {
        self.init(snapshot: store.calibrateSnapshot)
    }

    private static func intArray(_ value: JSONValue?) -> [Int] {
        value?.array?.compactMap { $0.int } ?? []
    }

    private static func stringArray(_ value: JSONValue?) -> [String] {
        value?.array?.compactMap { $0.string } ?? []
    }

    private static func rect(from value: JSONValue?) -> CGRect? {
        guard let array = value?.array, array.count >= 4,
              let x0 = array[0].double, let y0 = array[1].double,
              let x1 = array[2].double, let y1 = array[3].double else { return nil }
        return CGRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }
}

// MARK: - Exact copy

public extension CalibrationFlow {
    static let sheetTitle = "Choose the frame with the ColorChecker"
    static let chooseFrameBlocker = "Choose the chart frame to continue."
    static let reversalHeading = "Reversal roll cannot be calibrated"
    static let reversalBodyPrefix = "This roll was converted as reversal film. "
    static let reversalReasonFallback = "Calibration supports C-41 and ECN-2 colour negatives only."
    static let reversalOpenLabel = "Open another roll\u{2026}"
    static let gridDragHint = "Drag handles 1, 6, 19, 24 to align."
    static let gridExcludeHint = "Option-click leaves out a patch."
    static let noCameraReason = "no camera build for this stock"
    static let chooseCameraPlaceholder = "Choose a camera\u{2026}"
    static let chooseCameraBlocker = "Choose a camera to continue."
    static let scanLightDefaultText = "CuteNew RGB Pro Light Source"
    static let scanLightOtherText = "Other light source"
    static let scanLightBlocker = "Calibration requires the CuteNew RGB Pro Light Source."
    static let scanLightTooltip = "Calibration uses the measured spectrum of the CuteNew RGB Pro Light Source. Named for reproducibility only; no affiliation."
    static let notAvailable = "Not available"
    static let chartNotChosen = "Not chosen"
    static let methodChart = "chart"
    static let methodGreys = "greys"
    static let methodMinilab = "minilab"
    static let methodLabel = "C-41 fit"
    static let methodTooltip = "All patches: fit all 24 patches, including colours. Greys only: set tone and colour balance from the five greys and leave colours to the film."
    // From calibrate_flow.MINILAB_PROGRESS.
    static let minilabMethodHelp = "Minilab: fit the greys, then fit a colour matrix for the Minilab table."
    static let methodBetaSuffix = " (beta)"
    static let defaultMethods: [CalibrationMethodOption] = [
        CalibrationMethodOption(label: "All patches", token: "chart"),
        CalibrationMethodOption(label: "Greys only", token: "greys"),
    ]
    static let defaultLights: [CalibrationLightOption] = [
        CalibrationLightOption(label: "Daylight", token: "daylight"),
        CalibrationLightOption(label: "Tungsten (3200 K)", token: "P:3200"),
    ]
}

// MARK: - Derived values

public extension CalibrationFlow {
    var folderDisplay: String {
        guard let folder, !folder.isEmpty else { return "" }
        return PathDisplay.abbreviate(folder)
    }

    var reversalReason: String { rollBlocker ?? Self.reversalReasonFallback }

    var reversalBody: String { Self.reversalBodyPrefix + reversalReason }

    /// The chart-grid canvas is on screen with a decoded grid.
    var gridActive: Bool { !reversalBlocked && chartKey != nil && grid != nil }

    /// A chart frame is chosen (the chart canvas or its decoding placeholder is shown).
    var chartChosen: Bool { !reversalBlocked && chartKey != nil }

    /// The choose-frame contact sheet is shown.
    var showsChooseFrame: Bool { !reversalBlocked && (rollError != nil || chartKey == nil) }

    /// The current stock has no camera build.
    var noCameraBuild: Bool { !reversalBlocked && cameras.isEmpty && !camerasLoading }

    var cameraNote: String? { noCameraBuild ? Self.noCameraReason : nil }

    var cameraPickerEnabled: Bool { !reversalBlocked && !cameras.isEmpty }

    var stockPickerEnabled: Bool { !stockGroups.isEmpty && rollError == nil && !reversalBlocked }

    var chartPickerEnabled: Bool { !reversalBlocked && !keys.isEmpty && rollError == nil }

    var lightPickerEnabled: Bool { rollError == nil && !reversalBlocked }

    var showsMethodPicker: Bool { !isEcn2 }

    var methodPickerEnabled: Bool { rollError == nil && !reversalBlocked && !outputLocked }

    /// The snapshot offers the Minilab choice for this stock.
    var hasMinilab: Bool { methods.contains { $0.token == Self.methodMinilab } }

    /// Three choices use a menu; two use segments.
    var usesMethodMenu: Bool { methods.count >= 3 }

    var methodHelp: String {
        hasMinilab ? Self.methodTooltip + " " + Self.minilabMethodHelp : Self.methodTooltip
    }

    /// Display label of one choice; the menu marks Minilab beta only.
    func methodDisplayLabel(for option: CalibrationMethodOption) -> String {
        guard usesMethodMenu, option.token == Self.methodMinilab else { return option.label }
        return option.label + Self.methodBetaSuffix
    }

    /// `Left out` row value, e.g. `Patch 18 · Patch 22`.
    var leftOutText: String? {
        guard !reversalBlocked, !excluded.isEmpty else { return nil }
        return excluded.map { "Patch \($0)" }.joined(separator: " \u{00B7} ")
    }

    /// Refusal note or report error shown under the exclusion hint.
    var exclusionWarning: String? {
        guard !reversalBlocked else { return nil }
        if let note = exclusionNote, !note.isEmpty { return note }
        if let error = reportError, !error.isEmpty { return error }
        return nil
    }

    /// `3 of 40` style frame pager label, or nil without frames.
    var stepLabel: String? {
        guard !keys.isEmpty else { return nil }
        let index = chartKey.flatMap { keys.firstIndex(of: $0) } ?? 0
        return "\(index + 1) of \(keys.count)"
    }

    var showLastResults: Bool { hasReport && !reversalBlocked }

    var outputResetVisible: Bool {
        guard !outputDefaultDisplay.isEmpty, !outputFolderDisplay.isEmpty else { return false }
        return !Self.samePath(outputFolderDisplay, outputDefaultDisplay)
    }

    var chartOptions: [CalibrationChartOption] {
        if reversalBlocked {
            return [CalibrationChartOption(title: Self.notAvailable, key: nil)]
        }
        var options: [CalibrationChartOption] = []
        if chartKey == nil {
            options.append(CalibrationChartOption(title: Self.chartNotChosen, key: nil))
        }
        for (index, key) in keys.enumerated() {
            let label = index < frameLabels.count ? frameLabels[index] : String(key)
            options.append(CalibrationChartOption(title: label, key: key))
        }
        return options
    }

    var cameraOptions: [CalibrationCameraOption] {
        if reversalBlocked {
            return [CalibrationCameraOption(label: Self.notAvailable, key: nil, enabled: false)]
        }
        if noCameraBuild {
            return [CalibrationCameraOption(label: Self.noCameraReason, key: nil, enabled: false)]
        }
        let listed = cameras.map { key -> CalibrationCameraOption in
            let explicit = cameraLabels[key] ?? ""
            let label = explicit.isEmpty ? CameraLabels.label(for: key) : explicit
            return CalibrationCameraOption(label: label, key: key, enabled: true)
        }
        if camera == nil && !listed.isEmpty {
            return [CalibrationCameraOption(label: Self.chooseCameraPlaceholder, key: nil, enabled: true)] + listed
        }
        return listed
    }

    static func samePath(_ a: String, _ b: String) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        let left = (PathDisplay.expand(a) as NSString).standardizingPath
        let right = (PathDisplay.expand(b) as NSString).standardizingPath
        return left == right
    }
}
