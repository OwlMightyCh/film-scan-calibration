import Foundation

// Constants and texts of the calibration flow.
private let calDefaultWindow = 0.45
private let calMaxThumbInflight = 3
private let calDefaultSubfolder = "colorchecker_calibration"
private let calOutputCheckDelayMs = 300
private let calMinPictureStep = 256
private let calChooseFrameBlocker = "Choose the chart frame to continue."
private let calReversalReason = "Calibration supports C-41 and ECN-2 colour negatives only."
private let calNoCameraReason = "no camera build for this stock"
private let calChooseCameraBlocker = "Choose a camera to continue."
private let calScanLightDefaultText = "CuteNew RGB Pro Light Source"
private let calScanLightOtherText = "Other light source"
private let calScanLightBlocker = "Calibration requires the CuteNew RGB Pro Light Source."
private let calFolderText: [String: (String, String)] = [
    "missing": ("This folder does not exist.", "Choose an existing folder."),
    "disconnected": ("The disk \"{volume}\" is not connected.",
                     "Connect the disk or choose another folder."),
    "not_writable": ("This folder is not writable.", "Choose a writable folder."),
    "not_a_folder": ("This is a file, not a folder.", "Choose an existing folder."),
]
private let calSubfolderEmpty = "Enter a name, or untick Subfolder."
private let calSubfolderInvalid = "Use one folder name (no \"/\" or leading \".\")."
private let calSubfolderBlocker = "Enter a valid subfolder name to continue."
private let calLights: [[String]] = [
    ["Daylight", "daylight"], ["Tungsten (3200 K)", "P:3200"],
]
private let calLightTokens: [String] = ["daylight", "P:3200"]
private let calMethods: [[String]] = [
    ["All patches", "chart"], ["Greys only", "greys"],
]
private let calMinilabMethod: [String] = ["Minilab", "minilab"]
private let calMethodTokens: [String] = ["chart", "greys", "minilab"]
// colorchecker_calibration_gui.METHODS and calibrate_flow's blockers.
private let calGreysBlocker = "Include at least 4 of patches 19 to 23."
private let calMinilabPatch22Blocker = "Include Neutral 5 (patch 22)."
private let calMinilabColoursBlocker = "Include at least 12 of patches 1 to 18."
private let calStepTitles = [
    "Read chart frame", "Extract 24 patches", "Build model targets",
    "Fit stages", "Leave-one-out refits", "Light scenarios",
    "Compiled check and report",
]

// CalibrateFlow's Python `or` choice between two optional texts.
private enum PyValue {
    static func firstTruthy(_ lhs: String?, _ rhs: String?) -> String? {
        if let lhs = lhs, !lhs.isEmpty { return lhs }
        if let rhs = rhs, !rhs.isEmpty { return rhs }
        return nil
    }
}

struct CalibrateOpenRollResult {
    var isRoll = false
    var message: String?
    var folder = ""
    var record: String?
    var filmFamily = "negative"
    var frames: [String] = []
    var survivingFrame: String?
    var corners: [[Double]]?
    var excluded: [Int] = []
    var stockKey: String?
    var stockSource: String?
    var stocks: [JSONValue] = []
    var cameras: [String] = []
    var camera: String?
    var cameraFromSession = false
    var light = "daylight"
    var lightAuto = true
    var method = "chart"
    var window = calDefaultWindow
    var paper = "-"
    var paperToken: String?
    var reportExists = false
    var rule = JSONObject()
}

struct CalibrateThumbPair: Hashable {
    let key: Int
    let step: Int
}

struct CalibrateOutputKey: Equatable {
    let folder: String?
    let subfolder: String?
}

/// A flow whose snapshot reports failure the way Python's flow.snapshot()
/// raises: the service loop logs the traceback and sends no snapshot event.
public protocol ThrowingSnapshotFlow: AnyObject {
    func snapshotThrowing() throws -> JSONValue
}

/// The Calibration flow of the service.
/// It opens a roll, decodes the chart frame and its grid, previews, thumbnails
/// and crops, tracks the choices and output folder and publishes the snapshot
/// up to the point where a run can start. Running a calibration is reached
/// through CalibrateRunStages.
public final class CalibrateFlow: ServiceFlow, CalibrateFlowLink, ThrowingSnapshotFlow {
    let ctx: Context
    let loop: Loop
    let settings: Settings
    public let imaging: CalibrateImagingLink
    public let catalogue: CalibrationCatalogueLink
    public let resultLink: CalibrationResultLink
    public let stages: CalibrateRunStages
    let imageFolder: ImageFolder
    let homeDirectory: String

    // Set by a test or replaced before registration; production shares the
    // service image folder and the process home.
    var alive = true
    var gen = 0
    var decodeGen = 0
    var cameraGen = 0
    var thumbGen = 0
    var runGen = 0
    var resultGen = 0
    var imgGen = 0
    var cropGen = 0
    var outputGen = 0
    var nextGen = 0
    var stageGen = 0

    var pendingOpen = 0
    var pendingDecode = 0
    var pendingRead = 0
    var pendingImages = 0
    var pendingRunBuild = false
    var pendingPromote = false
    var pendingStageOps = 0

    var roll: String?
    var record: String?
    var rollLoaded = false
    var rollError: String?
    var reversalBlocked = false
    var frames: [String] = []
    var keys: [Int] = []
    var frameByKey: [Int: String] = [:]
    var labelFmt = "{:04d}.exr"
    var thumbs = JSONObject()
    var thumbFailed = Set<Int>()
    var thumbInflight = 0
    var thumbDone = Set<CalibrateThumbPair>()
    var thumbInflightPairs = Set<CalibrateThumbPair>()
    var thumbStep: [Int: Int] = [:]
    var thumbTarget = calMinPictureStep
    var thumbVisible: [Int] = []

    var chartKey: Int?
    var chartPath: String?
    var sessionFrameName: String?
    var sessionCorners: [[Double]]?
    var grid: CalibrateChartGrid?
    var gridW = 0
    var gridH = 0
    var gridInitial: [[Double]]?
    var previewImage: ImageRef?
    var previewStep = 1
    var previewLo: [Double]?
    var previewHi: [Double]?
    var cropImage: ImageRef?
    var cropRect: [Int]?
    var cropInflight = false
    var cropPendingRect: [Int]?
    var cropFailedRect: [Int]?
    var decodeError: String?

    var excluded = Set<Int>()
    var exclusionNote: String?
    var rule = JSONObject()

    var stocks: [JSONValue] = []
    var stockKey: String?
    var stockSource: String?
    var stockNote: String?
    var stockName = ""
    var groupLabel = ""
    var isEcn2 = false
    var paperLabel = "-"
    var paperToken: String?
    var cameras: [String] = []
    var camera: String?
    var camerasLoading = false
    var light: String?
    var lightAuto = true
    var method = "chart"
    var minilabOk: [String: Bool] = [:]
    var window = calDefaultWindow
    var crosstalk = false
    var hasReport = false

    // Shared with the run stages.
    var runPending = false
    var lastRequest: JSONObject?
    var setupError: String?
    var reportError: String?

    var outputFolder: String?
    var outputSubfolder = calDefaultSubfolder
    var outputUseSubfolder = true
    var outputDefaultFolder: String?
    var outputDestination: Destination?
    var outputKey: CalibrateOutputKey?
    var outputChecked = false
    var outputChecking = false
    var outputTimerHandle: TimerHandle?
    var outputTimerActive = false

    // MARK: - Init

    public init(ctx: Context,
                imaging: CalibrateImagingLink = LiveCalibrateImaging(),
                catalogue: CalibrationCatalogueLink = EngineCalibrationCatalogue(),
                results: CalibrationResultLink = LiveCalibrationResult(),
                stages: CalibrateRunStages? = nil,
                imageFolder: ImageFolder = .shared,
                homeDirectory: String? = nil) {
        self.ctx = ctx
        self.loop = ctx.loop
        self.settings = ctx.settings
        self.imaging = imaging
        self.catalogue = catalogue
        self.resultLink = results
        self.stages = stages ?? LiveCalibrateRunStages()
        self.imageFolder = imageFolder
        self.homeDirectory = homeDirectory ?? Paths.homeDirectory()
        self.stages.flow = self
    }

    /// Registers the flow and every "calibrate.<method>" operation.
    @discardableResult
    public static func register(_ ctx: Context, imaging: CalibrateImagingLink = LiveCalibrateImaging(),
                                catalogue: CalibrationCatalogueLink = EngineCalibrationCatalogue(),
                                results: CalibrationResultLink = LiveCalibrationResult(),
                                stages: CalibrateRunStages? = nil,
                                imageFolder: ImageFolder = .shared,
                                homeDirectory: String? = nil) -> CalibrateFlow {
        let flow = CalibrateFlow(
            ctx: ctx, imaging: imaging, catalogue: catalogue, results: results,
            stages: stages, imageFolder: imageFolder, homeDirectory: homeDirectory)
        ctx.registerFlow("calibrate", flow)
        flow.registerOps(in: ctx)
        return flow
    }

    // MARK: - Helpers

    var appFlow: AppFlowLink? {
        ctx.flow("app") as? AppFlowLink
    }

    func publish() {
        loop.publish("calibrate")
    }

    func applySetup() {
        publish()
    }

    func applyResults() {
        publish()
    }

    func requestState(_ state: String) {
        _ = appFlow?.requestState(state)
    }

    func expand(_ raw: String) -> String {
        PyPath.posixPathString(PyPath.expandUser(raw, home: homeDirectory))
    }

    func submit<T>(_ work: @escaping () throws -> T,
                   onDone: @escaping (T) -> Void,
                   onError: @escaping (String) -> Void) {
        loop.submit(work, onDone: onDone, onError: onError)
    }

    // MARK: - Opening a roll

    func openRollRaw(_ folderValue: JSONValue, _ recordValue: JSONValue?) {
        guard alive else { return }
        let folder = expand(pythonString(folderValue))
        let recordValueName: String?
        if let value = recordValue, value.isTruthy {
            recordValueName = PyFile.name(pythonString(value))
        } else {
            recordValueName = nil
        }
        if roll == folder && record == recordValueName
            && (pendingOpen > 0 || rollLoaded) {
            return
        }
        resetRollState()
        roll = folder
        record = recordValueName
        let remembered = rememberedOutput(folder)
        initOutputState(roll: folder, remembered: remembered)
        let outDir: String? = remembered != nil ? outputTarget() : nil
        pendingOpen = 1
        gen += 1
        let currentGen = gen

        let done: (CalibrateOpenRollResult) -> Void = { [weak self] result in
            guard let self = self, self.alive, currentGen == self.gen else { return }
            self.pendingOpen = 0
            self.onRollOpened(result)
        }
        let failed: (String) -> Void = { [weak self] message in
            guard let self = self, self.alive, currentGen == self.gen else { return }
            self.pendingOpen = 0
            self.rollError = message
            self.rollLoaded = false
            self.applySetup()
        }
        let catalogue = self.catalogue
        let home = self.homeDirectory
        if recordValueName != nil {
            submit({ CalibrateFlow.workOpenRoll(
                folder: folder, outDir: outDir, record: recordValueName,
                catalogue: catalogue, home: home) }, onDone: done, onError: failed)
        } else if outDir == nil {
            submit({ CalibrateFlow.workOpenRoll(
                folder: folder, outDir: nil, record: nil,
                catalogue: catalogue, home: home) }, onDone: done, onError: failed)
        } else {
            submit({ CalibrateFlow.workOpenRoll(
                folder: folder, outDir: outDir, record: nil,
                catalogue: catalogue, home: home) }, onDone: done, onError: failed)
        }
        applySetup()
        scheduleOutputCheck(delayMs: 0)
    }

    static func recordFrames(_ folder: String, _ record: String) -> [String] {
        var skip: Set<String> = ["plain.exr"]
        if let object = PyFile.readJSONObject(PyFile.join(folder, record)),
           let data = object["frames"]?.objectValue,
           let dmin = data["dmin"]?.objectValue,
           let channel = dmin["R"]?.objectValue,
           let name = channel["file"]?.stringValue, !name.isEmpty {
            skip.insert(name)
        }
        var found: [String] = []
        for name in PyFile.sortedEntries(folder)
        where name.hasSuffix(".exr") && !skip.contains(name) {
            found.append(PyFile.join(folder, name))
        }
        return found
    }

    static func recordFilmFamily(_ folder: String, _ record: String) -> String {
        guard let object = PyFile.readJSONObject(PyFile.join(folder, record)) else {
            return "negative"
        }
        if let family = object["film_family"]?.stringValue,
           family.lowercased() == "reversal" {
            return "reversal"
        }
        return "negative"
    }

    static func workOpenRoll(folder rawFolder: String, outDir: String?, record: String?,
                             catalogue: CalibrationCatalogueLink,
                             home: String) -> CalibrateOpenRollResult {
        let folder = PyFile.pathString(rawFolder)
        let recordName: String?
        if let record = record, !record.isEmpty {
            recordName = PyFile.name(record)
        } else {
            recordName = nil
        }
        let resolved = PyFile.exists(folder) ? PyFile.resolve(folder) : folder
        var result = CalibrateOpenRollResult()
        result.folder = folder
        result.record = recordName
        if !catalogue.isRoll(folder) {
            result.message = resolved + " is not a scan roll folder: it needs at "
                + "least one .exr and a roll JSON (<folder name>.json or the only .json)."
            return result
        }
        let frames: [String]
        if let recordName = recordName {
            frames = recordFrames(folder, recordName)
        } else {
            frames = catalogue.frames(folder)
        }
        result.isRoll = true
        result.frames = frames
        let sessionObject: JSONObject
        if outDir != nil {
            sessionObject = catalogue.loadSession(roll: folder, outDir: outDir) ?? JSONObject()
        } else {
            sessionObject = catalogue.loadSession(roll: folder, outDir: nil) ?? JSONObject()
        }
        let groups = catalogue.stockGroups()
        var available: [String: Bool] = [:]
        for group in groups {
            guard case .object(let groupObject) = group,
                  case .array(let stocks)? = groupObject["stocks"] else { continue }
            for stock in stocks {
                guard case .object(let stockObject) = stock else { continue }
                available[pythonString(stockObject["key"] ?? .null)] =
                    (stockObject["available"] ?? .null).isTruthy
            }
        }
        let guess = catalogue.guessStock(folderName: PyFile.name(folder))
        var stockKey: String?
        var stockSource: String?
        if let sessionStock = sessionObject["stock"], !sessionStock.isNull {
            let name = pythonString(sessionStock)
            if available[name] == true {
                stockKey = name
                stockSource = "session"
            }
        }
        if stockKey == nil, let guess = guess, available[guess] == true {
            stockKey = guess
            stockSource = "guess"
        }
        if stockKey == nil {
            outer: for group in groups {
                guard case .object(let groupObject) = group,
                      case .array(let stocks)? = groupObject["stocks"] else { continue }
                for stock in stocks {
                    guard case .object(let stockObject) = stock else { continue }
                    if (stockObject["available"] ?? .null).isTruthy {
                        stockKey = pythonString(stockObject["key"] ?? .null)
                        stockSource = "first"
                        break outer
                    }
                }
            }
        }
        let cameras = stockKey.map { catalogue.cameras(stock: $0) } ?? []
        let sessionSensor = sessionObject["sensor"]
        var cameraFromSession = false
        var sessionCamera: String?
        if let sensor = sessionSensor, case .string(let name) = sensor,
           cameras.contains(name) {
            cameraFromSession = true
            sessionCamera = name
        }
        result.stockKey = stockKey
        result.stockSource = stockSource
        result.stocks = groups
        result.cameras = cameras
        result.cameraFromSession = cameraFromSession
        result.camera = sessionCamera
        var stockDefaultLight: String?
        if let stockKey = stockKey {
            stockDefaultLight = catalogue.defaultLight(stock: stockKey)
        }
        if stockDefaultLight == nil || !calLightTokens.contains(stockDefaultLight!) {
            stockDefaultLight = "daylight"
        }
        let sessionLight = sessionObject["light"]
        let sessionLightAuto = (sessionObject["light_auto"] ?? .null).isTruthy
        if let sessionLight = sessionLight, case .string(let token) = sessionLight,
           calLightTokens.contains(token), !sessionLightAuto {
            result.light = token
            result.lightAuto = false
        } else {
            result.light = stockDefaultLight ?? "daylight"
            result.lightAuto = true
        }
        if let rawWindow = sessionObject["window"], let value = PyText.float(rawWindow) {
            result.window = value
        } else {
            result.window = calDefaultWindow
        }
        let sessionMethod = CalibrationSession.sessionMethod(sessionObject)
        if sessionMethod == "minilab" && !catalogue.minilabAvailable(stock: stockKey) {
            result.method = "greys"
        } else {
            result.method = sessionMethod
        }
        if let stockKey = stockKey {
            result.paper = catalogue.paperLabel(stock: stockKey)
            result.paperToken = catalogue.paperToken(stock: stockKey)
        } else {
            result.paper = "-"
            result.paperToken = nil
        }
        var excluded: [Int] = []
        if case .array(let items)? = sessionObject["exclude"] {
            for item in items {
                if let value = PythonValue.intOrNil(item), value >= 1, value <= 24 {
                    excluded.append(value)
                }
            }
        }
        result.excluded = excluded
        var framePath: String?
        if let name = sessionObject["frame"]?.stringValue {
            for path in frames where PyFile.name(path) == name {
                framePath = path
                break
            }
        }
        result.survivingFrame = framePath
        if case .array(let rawCorners)? = sessionObject["corners"], rawCorners.count == 4 {
            var parsed: [[Double]] = []
            var ok = true
            for item in rawCorners {
                var xValue: JSONValue?
                var yValue: JSONValue?
                switch item {
                case .array(let pair):
                    if pair.count >= 2 {
                        xValue = pair[0]
                        yValue = pair[1]
                    } else {
                        ok = false
                    }
                case .string(let text):
                    let scalars = Array(text.unicodeScalars)
                    if scalars.count >= 2 {
                        xValue = .string(String(scalars[0]))
                        yValue = .string(String(scalars[1]))
                    } else {
                        ok = false
                    }
                default:
                    ok = false
                }
                if !ok { break }
                guard let x = PyText.float(xValue), let y = PyText.float(yValue) else {
                    ok = false
                    break
                }
                parsed.append([x, y])
            }
            result.corners = ok && parsed.count == 4 ? parsed : nil
        } else {
            result.corners = nil
        }
        let target: String
        if let outDir = outDir {
            target = PyPath.posixPathString(PyPath.expandUser(outDir, home: home))
        } else {
            target = PyFile.join(folder, calDefaultSubfolder)
        }
        result.reportExists = PyFile.isFile(PyFile.join(target, "report.json"))
        result.rule = catalogue.rule()
        if let recordName = recordName {
            result.filmFamily = recordFilmFamily(folder, recordName)
        } else {
            result.filmFamily = catalogue.rollFilmFamily(folder)
        }
        return result
    }

    func rememberedOutput(_ roll: String) -> JSONObject? {
        guard let entry = settings.calibrationOutput(roll) else { return nil }
        guard let folder = entry["folder"], folder.isTruthy else { return nil }
        return entry
    }

    func initOutputState(roll: String, remembered: JSONObject?) {
        outputDefaultFolder = roll
        if let remembered = remembered {
            let folder = expand(pythonString(remembered["folder"] ?? .null))
            outputFolder = folder
            if let sub = remembered["subfolder"], !sub.isNull {
                outputUseSubfolder = true
                outputSubfolder = pythonString(sub)
            } else {
                outputUseSubfolder = false
                outputSubfolder = calDefaultSubfolder
            }
        } else {
            outputFolder = roll
            outputUseSubfolder = true
            outputSubfolder = calDefaultSubfolder
        }
    }

    func resetRollState() {
        decodeGen += 1
        cameraGen += 1
        thumbGen += 1
        runGen += 1
        resultGen += 1
        imgGen += 1
        cropGen += 1
        outputGen += 1
        nextGen += 1
        stageGen += 1
        outputTimerStop()
        cropInflight = false
        cropPendingRect = nil
        cropFailedRect = nil
        pendingDecode = 0
        stages.resetRollState()
        rollLoaded = false
        rollError = nil
        record = nil
        reversalBlocked = false
        frames = []
        keys = []
        frameByKey = [:]
        labelFmt = "{:04d}.exr"
        thumbs = JSONObject()
        thumbFailed = []
        thumbInflight = 0
        thumbDone = []
        thumbInflightPairs = []
        thumbStep = [:]
        thumbTarget = calMinPictureStep
        thumbVisible = []
        chartKey = nil
        chartPath = nil
        sessionFrameName = nil
        sessionCorners = nil
        grid = nil
        gridW = 0
        gridH = 0
        gridInitial = nil
        previewImage = nil
        previewStep = 1
        previewLo = nil
        previewHi = nil
        cropImage = nil
        cropRect = nil
        decodeError = nil
        excluded = []
        exclusionNote = nil
        rule = JSONObject()
        stocks = []
        stockKey = nil
        stockSource = nil
        stockNote = nil
        stockName = ""
        groupLabel = ""
        isEcn2 = false
        paperLabel = "-"
        paperToken = nil
        cameras = []
        camera = nil
        camerasLoading = false
        light = nil
        lightAuto = true
        method = "chart"
        minilabOk = [:]
        window = calDefaultWindow
        crosstalk = false
        hasReport = false
        setupError = nil
        reportError = nil
        outputFolder = nil
        outputSubfolder = calDefaultSubfolder
        outputUseSubfolder = true
        outputDefaultFolder = nil
        outputDestination = nil
        outputKey = nil
        outputChecked = false
        outputChecking = false
    }

    func onRollOpened(_ result: CalibrateOpenRollResult) {
        guard result.isRoll else {
            rollError = result.message ?? "not a scan roll folder"
            rollLoaded = false
            applySetup()
            return
        }
        rollError = nil
        reversalBlocked = result.filmFamily == "reversal"
        frames = result.frames.map { PyFile.pathString($0) }
        var keysBuilt: [Int] = []
        var used = Set<Int>()
        for (index, path) in frames.enumerated() {
            let stem = PyPath.stem(path)
            var key: Int?
            if !stem.isEmpty, stem.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }) {
                key = Int(stem)
            }
            if key == nil || used.contains(key!) {
                var candidate = index + 1
                while used.contains(candidate) { candidate += 1 }
                key = candidate
            }
            used.insert(key!)
            keysBuilt.append(key!)
        }
        keys = keysBuilt
        var byKey: [Int: String] = [:]
        for (key, path) in zip(keys, frames) {
            byKey[key] = path
        }
        frameByKey = byKey
        if !frames.isEmpty && zip(keys, frames).allSatisfy({ key, path in
            PyFile.name(path) == String(format: "%04d.exr", key)
        }) {
            labelFmt = "{:04d}.exr"
        } else if !frames.isEmpty && frames.allSatisfy({ path in
            let stem = PyPath.stem(path)
            return !stem.isEmpty
                && stem.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 })
        }) {
            labelFmt = "{}"
        } else {
            labelFmt = "{}"
        }
        stocks = result.stocks
        let originalStock = result.stockKey
        stockKey = originalStock
        stockSource = result.stockSource
        let rememberedStock = rememberedStockFor(result)
        if let rememberedStock = rememberedStock {
            stockKey = rememberedStock
            stockSource = "remembered"
        }
        if stockSource == "guess", let roll = roll {
            stockNote = "Matched from folder name \"\(PyFile.name(roll))\"."
        } else {
            stockNote = nil
        }
        updateStockLabels()
        cameras = result.cameras
        let sessionSensor = result.cameraFromSession ? result.camera : nil
        let preferred = settings.camera
        if let sessionSensor = sessionSensor, cameras.contains(sessionSensor) {
            camera = sessionSensor
        } else if let preferred = preferred, !preferred.isEmpty,
                  cameras.contains(preferred) {
            camera = preferred
        } else {
            camera = nil
        }
        var resolvedLight = result.light
        if !calLightTokens.contains(resolvedLight) {
            resolvedLight = "daylight"
        }
        light = resolvedLight
        lightAuto = result.lightAuto
        method = result.method == "greys" || result.method == "minilab"
            ? result.method : "chart"
        if let rememberedStock = rememberedStock, rememberedStock != originalStock {
            applyRememberedStock(result)
        }
        if method == "minilab" && !hasMinilab() {
            method = "greys"
        }
        window = result.window
        crosstalk = false
        hasReport = result.reportExists
        rule = result.rule
        var excludedSet = Set<Int>()
        for patch in result.excluded {
            if patch >= 1, patch <= 24, refusalFor(patch, excluding: excludedSet) == nil {
                excludedSet.insert(patch)
            }
        }
        excluded = excludedSet
        exclusionNote = nil
        sessionFrameName = nil
        sessionCorners = result.corners
        if let framePath = result.survivingFrame {
            let path = PyFile.pathString(framePath)
            for (key, candidate) in frameByKey {
                if candidate == path {
                    chartKey = key
                    chartPath = candidate
                    sessionFrameName = PyFile.name(candidate)
                    break
                }
            }
        }
        rollLoaded = true
        applySetup()
        pumpThumbs()
        if let chartKey = chartKey, let chartPath = chartPath {
            let corners = sessionFrameName == PyFile.name(chartPath) ? sessionCorners : nil
            startDecode(key: chartKey, corners: corners)
        }
        if !reversalBlocked && chartKey == nil && keys.count == 1 {
            frameChosenKey(keys[0])
        }
    }

    func rememberedStockFor(_ result: CalibrateOpenRollResult) -> String? {
        if reversalBlocked { return nil }
        if let source = result.stockSource, source == "session" || source == "guess" {
            return nil
        }
        guard let remembered = settings.lastStock, !remembered.isEmpty else { return nil }
        for group in stocks {
            guard case .object(let groupObject) = group,
                  case .array(let stockItems)? = groupObject["stocks"] else { continue }
            for stock in stockItems {
                guard case .object(let stockObject) = stock else { continue }
                if pythonString(stockObject["key"] ?? .null) == remembered,
                   (stockObject["available"] ?? .null).isTruthy {
                    return remembered
                }
            }
        }
        return nil
    }

    func applyRememberedStock(_ result: CalibrateOpenRollResult) {
        var resolvedCameras: [String] = []
        if let stockKey = stockKey {
            resolvedCameras = catalogue.cameras(stock: stockKey)
        }
        cameras = resolvedCameras
        let sessionSensor = result.cameraFromSession ? result.camera : nil
        let preferred = settings.camera
        if let sessionSensor = sessionSensor, resolvedCameras.contains(sessionSensor) {
            camera = sessionSensor
        } else if let preferred = preferred, !preferred.isEmpty,
                  resolvedCameras.contains(preferred) {
            camera = preferred
        } else {
            camera = nil
        }
        if result.lightAuto {
            var resolved = "daylight"
            if let stockKey = stockKey {
                resolved = catalogue.defaultLight(stock: stockKey) ?? "daylight"
            }
            if !calLightTokens.contains(resolved) {
                resolved = "daylight"
            }
            light = resolved
        }
    }

    func updateStockLabels() {
        let info = stockInfo(stockKey.map { .string($0) } ?? .null)
        stockName = info.name
        groupLabel = info.groupLabel
        isEcn2 = info.groupKey == "ecn2"
        guard let stockKey = stockKey else {
            paperLabel = "-"
            paperToken = nil
            return
        }
        paperToken = catalogue.paperToken(stock: stockKey)
        if isEcn2 {
            paperLabel = "None (ECN-2)"
        } else {
            paperLabel = catalogue.paperLabel(stock: stockKey)
        }
    }

    func stockInfo(_ key: JSONValue?) -> (groupLabel: String, groupKey: String, name: String) {
        let target = key ?? .null
        for group in stocks {
            guard case .object(let groupObject) = group,
                  case .array(let stockItems)? = groupObject["stocks"] else { continue }
            for stock in stockItems {
                guard case .object(let stockObject) = stock else { continue }
                if (stockObject["key"] ?? .null) == target {
                    let label = pythonString(groupObject["label"] ?? .string(""))
                    let groupKey = pythonString(groupObject["key"] ?? .string(""))
                    let name = pythonString(stockObject["name"] ?? target)
                    return (label, groupKey, name)
                }
            }
        }
        if let key = key, !key.isNull {
            return ("", "", pythonString(key))
        }
        return ("", "", "")
    }

    // MARK: - Thumbnails

    func thumbsViewRaw(_ targetValue: JSONValue?, _ visibleValue: JSONValue?) throws {
        guard alive else { return }
        let target = PythonValue.intOrNil(targetValue) ?? calMinPictureStep
        thumbTarget = max(calMinPictureStep, target)
        var visible: [Int] = []
        for item in try PythonValue.listOrEmpty(visibleValue) {
            guard let key = PythonValue.intOrNil(item) else { continue }
            if frameByKey[key] != nil && !visible.contains(key) {
                visible.append(key)
            }
        }
        thumbVisible = visible
        pumpThumbs()
    }

    func pumpThumbs() {
        guard alive, let roll = roll, !keys.isEmpty else { return }
        let cacheDir = catalogue.thumbCacheDir(roll: roll)
        var order = keys
        if let chartKey = chartKey, let index = order.firstIndex(of: chartKey) {
            order.remove(at: index)
            order.insert(chartKey, at: 0)
        }
        let currentGen = thumbGen
        let small = calMinPictureStep
        let imaging = self.imaging

        func submitThumb(_ key: Int, _ step: Int) -> Bool {
            if thumbInflight >= calMaxThumbInflight { return false }
            guard let path = frameByKey[key] else { return false }
            let pair = CalibrateThumbPair(key: key, step: step)
            if thumbDone.contains(pair) || thumbInflightPairs.contains(pair) {
                return true
            }
            thumbInflightPairs.insert(pair)
            thumbInflight += 1
            let stem = PyPath.stem(path)
            submit({
                try imaging.calibThumbnail(path: path, cacheDir: cacheDir, maxSide: step)
            }, onDone: { [weak self] image in
                guard let self = self, self.alive, currentGen == self.thumbGen else { return }
                self.thumbInflight = max(0, self.thumbInflight - 1)
                self.thumbInflightPairs.remove(pair)
                self.thumbDone.insert(pair)
                var ref: ImageRef?
                do {
                    ref = try Images.imageRef(
                        rgb: image.pixels, width: image.width, height: image.height,
                        nameHint: "cal_thumb_\(stem)_\(step)", folder: self.imageFolder)
                } catch {
                    ref = nil
                }
                if let ref = ref {
                    if step >= (self.thumbStep[key] ?? 0) {
                        self.thumbs[String(key)] = .object(ref.jsonObject)
                        self.thumbStep[key] = step
                    }
                } else {
                    self.thumbFailed.insert(key)
                }
                self.applySetup()
                self.pumpThumbs()
            }, onError: { [weak self] _ in
                guard let self = self, self.alive, currentGen == self.thumbGen else { return }
                self.thumbInflight = max(0, self.thumbInflight - 1)
                self.thumbInflightPairs.remove(pair)
                self.thumbDone.insert(pair)
                self.thumbFailed.insert(key)
                self.applySetup()
                self.pumpThumbs()
            })
            return true
        }

        for key in order {
            if thumbFailed.contains(key) { continue }
            let pair = CalibrateThumbPair(key: key, step: small)
            if thumbDone.contains(pair) || thumbInflightPairs.contains(pair) { continue }
            if (thumbStep[key] ?? 0) >= small {
                thumbDone.insert(pair)
                continue
            }
            if !submitThumb(key, small) { return }
        }
        if order.contains(where: { thumbInflightPairs.contains(CalibrateThumbPair(key: $0, step: small)) }) {
            return
        }
        if order.contains(where: {
            !thumbFailed.contains($0) && !thumbDone.contains(CalibrateThumbPair(key: $0, step: small))
        }) {
            return
        }
        let target = thumbTarget == 0 ? small : thumbTarget
        if target <= small { return }
        let visible = Set(thumbVisible)
        for key in order {
            if !visible.contains(key) || thumbFailed.contains(key) { continue }
            if (thumbStep[key] ?? 0) >= target { continue }
            let pair = CalibrateThumbPair(key: key, step: target)
            if thumbDone.contains(pair) || thumbInflightPairs.contains(pair) { continue }
            if !thumbDone.contains(CalibrateThumbPair(key: key, step: small)) { continue }
            if !submitThumb(key, target) { return }
        }
    }

    // MARK: - Chart frame decode and grid

    func startDecode(key: Int, corners: [[Double]]?) {
        guard let path = frameByKey[key] else { return }
        decodeGen += 1
        let currentGen = decodeGen
        pendingDecode = 1
        decodeError = nil
        grid = nil
        previewImage = nil
        previewStep = 1
        previewLo = nil
        previewHi = nil
        cropImage = nil
        cropRect = nil
        cropGen += 1
        cropInflight = false
        cropPendingRect = nil
        cropFailedRect = nil
        let window = self.window
        let imaging = self.imaging
        let stem = PyPath.stem(path)
        submit({
            let decoded = try imaging.decodeChart(path: path)
            let resolvedCorners: [[Double]]
            if let corners = corners {
                resolvedCorners = corners
            } else {
                resolvedCorners = try CalibrateChartGrid.defaultCorners(
                    width: decoded.width, height: decoded.height)
            }
            let grid = try CalibrateChartGrid(
                pixels: decoded.pixels, height: decoded.height, width: decoded.width,
                corners: resolvedCorners, window: window)
            return (decoded, grid)
        }, onDone: { [weak self] pair in
            guard let self = self, self.alive, currentGen == self.decodeGen else { return }
            let (decoded, grid) = pair
            self.pendingDecode = 0
            self.grid = grid
            self.gridW = decoded.width
            self.gridH = decoded.height
            var ref: ImageRef?
            do {
                ref = try Images.imageRef(
                    rgb: decoded.preview.pixels, width: decoded.preview.width,
                    height: decoded.preview.height, nameHint: "chart_preview_\(stem)",
                    folder: self.imageFolder)
            } catch {
                self.grid = nil
                self.decodeError = errorText(error)
                self.applySetup()
                return
            }
            self.previewImage = ref
            self.previewStep = decoded.previewStep > 0 ? decoded.previewStep : 1
            self.previewLo = decoded.previewLo
            self.previewHi = decoded.previewHi
            self.cropImage = nil
            self.cropRect = nil
            self.gridInitial = grid.corners
            self.applySetup()
        }, onError: { [weak self] message in
            guard let self = self, self.alive, currentGen == self.decodeGen else { return }
            self.pendingDecode = 0
            self.grid = nil
            self.decodeError = message
            self.applySetup()
        })
    }

    func frameChosenKey(_ key: Int) {
        guard let path = frameByKey[key] else { return }
        if key == chartKey && (grid != nil || pendingDecode > 0) { return }
        chartKey = key
        chartPath = path
        decodeError = nil
        exclusionNote = nil
        let corners = sessionFrameName == PyFile.name(path) ? sessionCorners : nil
        startDecode(key: key, corners: corners)
        applySetup()
    }

    func frameChosenRaw(_ value: JSONValue?) {
        guard let key = PythonValue.intOrNil(value) else { return }
        guard frameByKey[key] != nil else { return }
        frameChosenKey(key)
    }

    func stepFrameRaw(_ value: JSONValue?) throws {
        if keys.isEmpty { return }
        var index = 0
        if let chartKey = chartKey, let found = keys.firstIndex(of: chartKey) {
            index = found
        }
        let delta = try PythonValue.int(value ?? .null)
        let sum: Int
        if delta > 0 && index > Int.max - delta {
            sum = Int.max
        } else if delta < 0 && index < Int.min - delta {
            sum = Int.min
        } else {
            sum = index + delta
        }
        let newIndex = max(0, min(keys.count - 1, sum))
        let key = keys[newIndex]
        if key != chartKey {
            frameChosenKey(key)
        }
    }

    func dismissGridHint() -> Bool {
        if settings.chartGridHintSeen { return false }
        do {
            try settings.markChartGridHintSeen()
            return true
        } catch {
            settings.chartGridHintSeen = true
            try? settings.save()
            return true
        }
    }

    func dismissGridHintOp() {
        guard alive else { return }
        if dismissGridHint() {
            publish()
        }
    }

    func rotateGrid() {
        guard alive, let grid = grid else { return }
        _ = dismissGridHint()
        try? grid.rotate()
        applySetup()
    }

    func flipGrid() {
        guard alive, let grid = grid else { return }
        _ = dismissGridHint()
        try? grid.flip()
        applySetup()
    }

    func resetGrid() {
        guard alive, let grid = grid, let initial = gridInitial else { return }
        try? grid.setCorners(initial)
        applySetup()
    }

    func setGridCornersRaw(_ raw: JSONValue) throws {
        guard alive, let grid = grid else { return }
        var parsed: [[Double]] = []
        do {
            let items = try PythonValue.listOrEmpty(raw)
            for corner in items {
                switch corner {
                case .array(let pair):
                    if pair.count < 2 { return }
                    guard let x = PyText.float(pair[0]), let y = PyText.float(pair[1]) else {
                        return
                    }
                    if !x.isFinite || !y.isFinite { return }
                    parsed.append([x, y])
                case .string(let text):
                    let scalars = Array(text.unicodeScalars)
                    if scalars.count < 2 { return }
                    guard let x = PyText.float(.string(String(scalars[0]))),
                          let y = PyText.float(.string(String(scalars[1]))) else {
                        return
                    }
                    if !x.isFinite || !y.isFinite { return }
                    parsed.append([x, y])
                case .object(let object):
                    if object.count < 2 { return }
                    throw ServiceError("KeyError", "'0'")
                default:
                    return
                }
            }
        } catch let error as ServiceError where error.type == "KeyError" {
            throw error
        } catch {
            return
        }
        if parsed.count != 4 { return }
        _ = dismissGridHint()
        try? grid.setCorners(parsed)
        applySetup()
    }

    func cropRequestedRaw(_ values: [JSONValue]) throws {
        guard alive, chartPath != nil, !(decodeError?.isEmpty == false) else { return }
        if pendingDecode > 0 || grid == nil { return }
        let rect = [try PythonValue.int(values[0]), try PythonValue.int(values[1]),
                    try PythonValue.int(values[2]), try PythonValue.int(values[3])]
        cropPendingRect = rect
        if cropInflight { return }
        if let failed = cropFailedRect, failed == rect { return }
        startCrop(rect)
    }

    func startCrop(_ rect: [Int]) {
        let x0 = rect[0], y0 = rect[1], x1 = rect[2], y1 = rect[3]
        cropPendingRect = nil
        guard let path = chartPath, let lo = previewLo, let hi = previewHi else { return }
        cropInflight = true
        let currentGen = cropGen
        let imaging = self.imaging
        let stem = PyPath.stem(path)
        submit({
            try imaging.decodeCrop(
                path: path, x0: x0, y0: y0, x1: x1, y1: y1, lo: lo, hi: hi)
        }, onDone: { [weak self] crop in
            guard let self = self, self.alive, currentGen == self.cropGen else { return }
            self.cropInflight = false
            self.cropRect = crop.rect
            var ref: ImageRef?
            do {
                ref = try Images.imageRef(
                    rgb: crop.image.pixels, width: crop.image.width,
                    height: crop.image.height,
                    nameHint: "chart_crop_\(stem)_\(x0)_\(y0)", folder: self.imageFolder)
            } catch {
                ref = nil
            }
            guard let ref = ref else {
                self.cropFailedRect = rect
                self.cropPendingRect = nil
                return
            }
            self.cropImage = ref
            self.cropFailedRect = nil
            self.applySetup()
            if let pending = self.cropPendingRect {
                let current = self.cropRect
                let covered: Bool
                if let current = current, current.count == 4 {
                    covered = current[0] <= pending[0] && current[1] <= pending[1]
                        && current[2] >= pending[2] && current[3] >= pending[3]
                } else {
                    covered = false
                }
                if !covered {
                    self.startCrop(pending)
                }
            }
        }, onError: { [weak self] _ in
            guard let self = self, self.alive, currentGen == self.cropGen else { return }
            self.cropInflight = false
            self.cropFailedRect = rect
            self.cropPendingRect = nil
        })
    }

    // MARK: - Exclusions

    func refusalFor(_ patch: Int, excluding excludedSet: Set<Int>) -> String? {
        let rule = self.rule
        let n5Value: Int
        if let raw = rule["n5"], raw.isTruthy, let parsed = PythonValue.intOrNil(raw) {
            n5Value = parsed
        } else {
            n5Value = 22
        }
        if patch == n5Value {
            if let reason = rule["n5_reason"], reason.isTruthy {
                return pythonString(reason)
            }
            return "Neutral 5 (patch 22) is the required anchor of every target and is "
                + "flagged EXCLUDED"
        }
        var candidate = excludedSet
        candidate.insert(patch)
        var remaining = Set(1...24)
        remaining.subtract(candidate)
        var minUsable = 0
        if let raw = rule["min_usable"], raw.isTruthy, let parsed = PythonValue.intOrNil(raw) {
            minUsable = parsed
        }
        var greys = Set<Int>()
        if case .array(let items)? = rule["greys"] {
            for item in items {
                if let value = PythonValue.intOrNil(item) {
                    greys.insert(value)
                }
            }
        }
        if minUsable != 0 && remaining.count < minUsable {
            return "at least \(minUsable) usable patches and 3 greys are needed"
        }
        if !greys.isEmpty && remaining.intersection(greys).count < 3 {
            return minUsable != 0
                ? "at least \(minUsable) usable patches and 3 greys are needed"
                : "at least 3 usable greys are needed"
        }
        return nil
    }

    func patchToggledRaw(_ value: JSONValue?) {
        guard let patch = PythonValue.intOrNil(value) else { return }
        if patch < 1 || patch > 24 { return }
        if excluded.contains(patch) {
            excluded.remove(patch)
            exclusionNote = nil
        } else {
            if let why = refusalFor(patch, excluding: excluded) {
                exclusionNote = why
                applySetup()
                return
            }
            excluded.insert(patch)
            exclusionNote = nil
        }
        applySetup()
    }

    // MARK: - Choices

    func stockChangedRaw(_ value: JSONValue) {
        let key = pythonString(value)
        var available: [String: Bool] = [:]
        for group in stocks {
            guard case .object(let groupObject) = group,
                  case .array(let stockItems)? = groupObject["stocks"] else { continue }
            for stock in stockItems {
                guard case .object(let stockObject) = stock else { continue }
                available[pythonString(stockObject["key"] ?? .null)] =
                    (stockObject["available"] ?? .null).isTruthy
            }
        }
        if available[key] != true { return }
        if key == stockKey && !cameras.isEmpty && !camerasLoading { return }
        stockKey = key
        stockSource = "user"
        stockNote = nil
        if method == "minilab" && !hasMinilab() {
            method = "greys"
        }
        if lightAuto {
            let resolved = catalogue.defaultLight(stock: key) ?? "daylight"
            light = calLightTokens.contains(resolved) ? resolved : "daylight"
        }
        updateStockLabels()
        applySetup()

        cameraGen += 1
        let currentGen = cameraGen
        let previous = camera
        camerasLoading = true
        cameras = []
        camera = nil
        applySetup()
        submit({ [catalogue] in catalogue.cameras(stock: key) },
               onDone: { [weak self] resolved in
            guard let self = self, self.alive, currentGen == self.cameraGen else { return }
            self.camerasLoading = false
            self.cameras = resolved
            let preferred = self.settings.camera
            if let previous = previous, resolved.contains(previous) {
                self.camera = previous
            } else if let preferred = preferred, !preferred.isEmpty,
                      resolved.contains(preferred) {
                self.camera = preferred
            } else {
                self.camera = nil
            }
            self.applySetup()
        }, onError: { [weak self] _ in
            guard let self = self, self.alive, currentGen == self.cameraGen else { return }
            self.camerasLoading = false
            self.cameras = []
            self.camera = nil
            self.applySetup()
        })
    }

    func cameraChangedRaw(_ value: JSONValue) throws {
        let name = pythonString(value)
        if cameras.contains(name) {
            camera = name
            if settings.camera != name {
                settings.camera = name
                try settings.save()
            }
            applySetup()
        }
    }

    func lightChangedRaw(_ value: JSONValue) {
        let token = pythonString(value)
        if !calLightTokens.contains(token) { return }
        light = token
        lightAuto = false
        applySetup()
    }

    func crosstalkChangedRaw(_ value: JSONValue) {
        if !isEcn2 { return }
        crosstalk = value.isTruthy
        applySetup()
    }

    /// calibration.minilab_available for the selected stock, memoised per stock.
    func hasMinilab() -> Bool {
        guard let key = stockKey else { return false }
        if let cached = minilabOk[key] { return cached }
        let ok = catalogue.minilabAvailable(stock: key)
        minilabOk[key] = ok
        return ok
    }

    /// The offered method choices; Minilab joins for a stock with its cube.
    func methodPairs() -> [JSONValue] {
        var pairs = calMethods
        if hasMinilab() { pairs.append(calMinilabMethod) }
        return pairs.map { .array($0.map { .string($0) }) }
    }

    /// The method in effect: an ECN-2 stock always runs "chart"; the chosen
    /// token stays dormant while an ECN-2 stock is selected.
    func activeMethod() -> String {
        if isEcn2 { return "chart" }
        if method == "minilab" { return hasMinilab() ? "minilab" : "greys" }
        return method == "greys" ? "greys" : "chart"
    }

    func methodChangedRaw(_ value: JSONValue) {
        let token = pythonString(value)
        if !calMethodTokens.contains(token) { return }
        if isEcn2 || reversalBlocked { return }
        if token == "minilab" && !hasMinilab() { return }
        method = token
        applySetup()
    }

    // MARK: - Choices for a run

    func currentChoices() -> JSONObject {
        var out = JSONObject()
        out["frame"] = chartPath.map { .string($0) } ?? .string("")
        if let grid = grid {
            out["corners"] = .array(grid.corners.map { corner in
                .array(corner.map { .int(PythonValue.roundInt($0)) })
            })
        } else {
            out["corners"] = .array([])
        }
        out["stock"] = .stringOrNull(stockKey)
        out["sensor"] = .stringOrNull(camera)
        out["light"] = .stringOrNull(light)
        out["light_auto"] = .bool(lightAuto)
        out["window"] = .double(window)
        out["paper"] = .stringOrNull(paperToken)
        out["method"] = .string(activeMethod())
        out["crosstalk"] = .bool(isEcn2 ? crosstalk : false)
        out["exclude"] = .array(excluded.sorted().map { .int($0) })
        return out
    }

    // MARK: - Output folder

    func outputTarget() -> String {
        let folder = outputFolder ?? roll ?? homeDirectory
        if outputUseSubfolder {
            return PyPath.join(folder, outputSubfolder)
        }
        return folder
    }

    func outputSpec() -> (folder: String?, subfolder: String?) {
        let folder = outputFolder ?? roll
        let subfolder = outputUseSubfolder ? outputSubfolder : nil
        return (folder, subfolder)
    }

    func sourceKey() -> CalibrateOutputKey {
        CalibrateOutputKey(folder: outputFolder, subfolder: outputSpec().subfolder)
    }

    func invalidateOutput(abortRun: Bool) {
        outputGen += 1
        nextGen += 1
        outputTimerStop()
        outputDestination = nil
        outputKey = nil
        outputChecked = false
        outputChecking = false
        hasReport = false
        if abortRun {
            stages.abortPendingRun()
        }
    }

    func scheduleOutputCheck(delayMs: Int) {
        guard alive, roll != nil else { return }
        outputTimerStop()
        outputTimerActive = true
        outputTimerHandle = loop.callLater(Double(max(0, delayMs)) / 1000.0) { [weak self] in
            self?.onOutputTimer()
        }
    }

    func onOutputTimer() {
        outputTimerHandle = nil
        outputTimerActive = false
        guard alive else { return }
        requestOutputCheck(force: false)
    }

    func outputTimerStop() {
        let handle = outputTimerHandle
        outputTimerHandle = nil
        outputTimerActive = false
        handle?.cancel()
    }

    func requestOutputCheck(force: Bool) {
        guard alive, let roll = roll else { return }
        _ = roll
        let spec = outputSpec()
        let key = CalibrateOutputKey(folder: spec.folder, subfolder: spec.subfolder)
        if !force && outputChecked && outputKey == key && outputDestination != nil {
            return
        }
        outputTimerStop()
        outputGen += 1
        let currentGen = outputGen
        outputKey = key
        outputDestination = nil
        outputChecked = false
        outputChecking = true
        applySetup()
        let folder = spec.folder
        let sub = spec.subfolder
        submit({ CalibrateFlow.workCheckOutput(folder: folder, subfolder: sub) },
               onDone: { [weak self] dest in
            guard let self = self, self.alive, currentGen == self.outputGen else { return }
            self.outputChecking = false
            self.outputDestination = dest
            self.outputChecked = true
            self.hasReport = dest.report
            self.applySetup()
            if self.runPending {
                self.stages.afterFreshOutput(dest)
            }
        }, onError: { [weak self] _ in
            guard let self = self, self.alive, currentGen == self.outputGen else { return }
            self.outputChecking = false
            let dest = Destination(path: nil, problem: "missing")
            self.outputDestination = dest
            self.outputChecked = true
            self.hasReport = false
            self.applySetup()
            if self.runPending {
                self.stages.afterFreshOutput(dest)
            }
        })
    }

    static func workCheckOutput(folder: String?, subfolder: String?) -> Destination {
        let dest = Destination.check(folder: folder, subfolder: subfolder, createFolder: false)
        guard !dest.report, let path = dest.path else { return dest }
        let report = PyFile.isFile(PyFile.join(path, "minilab.json"))
            || PyFile.isFile(PyFile.join(path, "minilab_sp3000.json"))
        return Destination(
            path: path, problem: dest.problem, volume: dest.volume, report: report)
    }

    func refreshOutputCheck() {
        guard alive, roll != nil else { return }
        if stages.refreshBlocked() { return }
        invalidateOutput(abortRun: false)
        applySetup()
        requestOutputCheck(force: true)
    }

    func outputSubfolderEditedRaw(_ value: JSONValue) {
        guard alive else { return }
        let text = pythonString(value)
        if outputUseSubfolder && text == outputSubfolder { return }
        outputUseSubfolder = true
        outputSubfolder = text
        invalidateOutput(abortRun: true)
        applySetup()
        scheduleOutputCheck(delayMs: calOutputCheckDelayMs)
    }

    func outputWidgetChangedRaw(_ subfolderValue: JSONValue?) {
        guard alive else { return }
        let use = subfolderValue != nil
        let name = use ? pythonString(subfolderValue!) : outputSubfolder
        if use == outputUseSubfolder && (!use || name == outputSubfolder) { return }
        outputUseSubfolder = use
        if use {
            outputSubfolder = name
        }
        invalidateOutput(abortRun: true)
        applySetup()
        scheduleOutputCheck(delayMs: 0)
    }

    func outputFolderChosenRaw(_ value: JSONValue) {
        guard alive else { return }
        outputFolder = expand(pythonString(value))
        invalidateOutput(abortRun: true)
        applySetup()
        scheduleOutputCheck(delayMs: 0)
    }

    func outputResetClicked() {
        guard alive, let roll = roll else { return }
        outputFolder = roll
        outputUseSubfolder = true
        outputSubfolder = calDefaultSubfolder
        invalidateOutput(abortRun: true)
        applySetup()
        scheduleOutputCheck(delayMs: 0)
    }

    func outputMatches() -> Bool {
        if !outputChecked || outputDestination == nil { return false }
        return outputKey == sourceKey()
    }

    func outputErrors() -> (folder: String, subfolder: String, blocker: String) {
        if !outputMatches() { return ("", "", "") }
        guard let destination = outputDestination else { return ("", "", "") }
        return CalibrateFlow.outputProblemTexts(
            destination: destination, subfolderName: outputSpec().subfolder)
    }

    static func outputProblemTexts(destination: Destination,
                                   subfolderName: String?) -> (String, String, String) {
        let problem = destination.problem
        if problem == "bad_subfolder"
            || (problem == nil && subfolderName != nil
                && Destination.subfolderProblem(subfolderName)) {
            let name = subfolderName ?? ""
            let error = name.isEmpty ? calSubfolderEmpty : calSubfolderInvalid
            return ("", error, calSubfolderBlocker)
        }
        if let problem = problem, let (template, blocker) = calFolderText[problem] {
            let text: String
            if problem == "disconnected" {
                text = template.replacingOccurrences(
                    of: "{volume}", with: destination.volume)
            } else {
                text = template
            }
            return (text, "", blocker)
        }
        return ("", "", "")
    }

    // MARK: - Blocker, titles and grid state

    func blockerHint() -> (blocker: String?, hint: String?) {
        if roll == nil { return ("No roll folder is open.", nil) }
        if let error = rollError, !error.isEmpty { return (error, nil) }
        if let error = setupError, !error.isEmpty { return (error, nil) }
        if reversalBlocked { return (calReversalReason, nil) }
        if pendingOpen > 0 || !rollLoaded { return (nil, "Reading roll folder\u{2026}") }
        if chartKey == nil { return (calChooseFrameBlocker, nil) }
        if let error = decodeError, !error.isEmpty { return (error, nil) }
        if pendingDecode > 0 || grid == nil { return (nil, "Decoding chart frame\u{2026}") }
        if stockKey == nil { return ("choose an available stock", nil) }
        if camerasLoading { return (nil, "Reading camera builds\u{2026}") }
        if cameras.isEmpty { return (calNoCameraReason, nil) }
        if camera == nil { return (calChooseCameraBlocker, nil) }
        if let grid = grid, let blocker = grid.blocker, !blocker.isEmpty {
            return (blocker, nil)
        }
        if activeMethod() == "greys" || activeMethod() == "minilab" {
            let kept = (19...23).filter { !excluded.contains($0) }.count
            if kept < 4 { return (calGreysBlocker, nil) }
            if activeMethod() == "minilab" {
                if excluded.contains(22) { return (calMinilabPatch22Blocker, nil) }
                let colours = (1...18).filter { !excluded.contains($0) }.count
                if colours < 12 { return (calMinilabColoursBlocker, nil) }
            }
        }
        if !outputMatches() { return (nil, "Checking output folder\u{2026}") }
        let errors = outputErrors()
        if !errors.blocker.isEmpty { return (errors.blocker, nil) }
        return (nil, nil)
    }

    func topTitleLine() -> (String, String) {
        let rollName = roll.map { PyFile.name($0) } ?? ""
        if roll == nil { return ("", "") }
        if (rollError?.isEmpty == false) || !rollLoaded { return (rollName, "") }
        var parts: [String] = []
        let count = keys.count
        if count > 0 {
            parts.append("\(count) \(count == 1 ? "frame" : "frames")")
        }
        if reversalBlocked {
            parts.append("Reversal")
        } else if !stockName.isEmpty {
            parts.append(stockName)
        }
        return (rollName, parts.joined(separator: " \u{00B7} "))
    }

    func gridDict() -> JSONObject? {
        guard let grid = grid else { return nil }
        let state = grid.state
        var out = JSONObject()
        out["corners"] = .array(state.corners.map { corner in
            .array(corner.map { .double($0) })
        })
        out["rects"] = .array(state.rects.map { rect in
            .array(rect.map { .double(Double($0)) })
        })
        out["inside"] = .array(state.inside.map { .bool($0) })
        out["blocker"] = state.blocker.map { .string($0) } ?? .null
        out["status"] = .string(state.status)
        out["grey_ok"] = .bool(state.greyOK)
        out["degenerate"] = .bool(state.degenerate)
        out["window"] = .double(grid.window)
        return out
    }

    func gridState() -> JSONObject {
        let reverse = reversalBlocked
        let chartKeyValue: Int? = reverse ? nil : chartKey
        let gridValue = grid
        let errorText = PyValue.firstTruthy(rollError, decodeError)
        var out = JSONObject()
        if reverse {
            out["text"] = .string("Unavailable")
            out["kind"] = .string("muted")
            out["tooltip"] = .string("")
            return out
        }
        if (rollError?.isEmpty == false) || chartKeyValue == nil {
            out["text"] = .string("No frame")
            out["kind"] = .string("muted")
            out["tooltip"] = .string("")
            return out
        }
        guard let gridValue = gridValue else {
            if let errorText = errorText {
                out["text"] = .string("Blocked")
                out["kind"] = .string("error")
                out["tooltip"] = .string(errorText)
            } else {
                out["text"] = .string("Decoding\u{2026}")
                out["kind"] = .string("muted")
                out["tooltip"] = .string("Decoding chart frame\u{2026}")
            }
            return out
        }
        let state = gridValue.state
        if let blocker = state.blocker, !blocker.isEmpty {
            if blocker.lowercased().contains("degenerate") {
                out["text"] = .string("Handles overlapping")
            } else {
                out["text"] = .string("Grey order wrong")
            }
            out["kind"] = .string("error")
            out["tooltip"] = .string(blocker)
            return out
        }
        out["text"] = .string("Grey order correct")
        out["kind"] = .string("pass")
        out["tooltip"] = .string(
            state.status.isEmpty ? "Grey patches 19 to 24 run light to dark." : state.status)
        return out
    }

    func scanLightKey() -> String? {
        settings.scanLight
    }

    func scanLightBlocks() -> Bool {
        if scanLightKey() != "other" { return false }
        if reversalBlocked || (rollError?.isEmpty == false) { return false }
        if roll == nil || pendingOpen > 0 { return false }
        return true
    }

    // MARK: - Summaries

    func paperFor(_ stockKeyValue: JSONValue?) -> String {
        guard let stockKeyValue = stockKeyValue, !stockKeyValue.isNull else { return "-" }
        let info = stockInfo(stockKeyValue)
        let currentStock = stockKey.map { JSONValue.string($0) } ?? .null
        var isEcn2Choice = info.groupKey == "ecn2"
        if !isEcn2Choice && info.groupLabel.isEmpty && isEcn2
            && stockKeyValue == currentStock {
            isEcn2Choice = true
        }
        if isEcn2Choice { return "None (ECN-2)" }
        if stockKeyValue == currentStock, !paperLabel.isEmpty {
            return paperLabel
        }
        if case .string(let name) = stockKeyValue {
            return catalogue.paperLabel(stock: name)
        }
        return "-"
    }

    func lightLabelText(_ token: JSONValue?) -> String {
        let text: String
        if let token = token, !token.isNull {
            text = pythonString(token)
        } else {
            text = ""
        }
        if text == "daylight" || text == "Daylight" { return "Daylight" }
        if text == "P:3200" { return "Tungsten (3200 K)" }
        if text == "A" || text == "Tungsten (A)" { return "2856 K" }
        if text.hasPrefix("P:") {
            let value = PyText.strip(String(text.dropFirst(2)))
            return value.isEmpty ? "Tungsten" : "Tungsten (\(value) K)"
        }
        if text.hasPrefix("D:") {
            let value = PyText.strip(String(text.dropFirst(2)))
            return value.isEmpty ? "Daylight" : "Daylight (\(value) K)"
        }
        return text.isEmpty ? "-" : text
    }

    func runSummary() -> JSONObject {
        let choices: JSONObject
        if let runChoices = stages.runChoices() {
            choices = runChoices
        } else {
            choices = currentChoices()
        }
        let stockKeyChoice = choices["stock"]
        let info = stockInfo(stockKeyChoice)
        let lightToken = choices["light"]
        let lightText = lightLabelText(lightToken)
        let rollName = roll.map { PyFile.name($0) } ?? ""
        var frameName = "-"
        if let framePath = choices["frame"], framePath.isTruthy {
            frameName = PyFile.name(pythonString(framePath))
        }
        var paper = paperFor(stockKeyChoice)
        let isEcn2Summary = info.groupLabel == "ECN-2" || isEcn2
        let methodToken: String
        if let resultMethod = stages.resultMethod() {
            methodToken = resultMethod.isEmpty ? "chart" : resultMethod
        } else if let rawMethod = choices["method"], rawMethod.isTruthy {
            methodToken = pythonString(rawMethod)
        } else {
            methodToken = "chart"
        }
        let fit: JSONValue = isEcn2Summary
            ? .null : .string(methodToken == "minilab" ? "Minilab"
                : (methodToken == "greys" ? "Greys only" : "All patches"))
        let stockText: String
        if !info.groupLabel.isEmpty && !info.name.isEmpty {
            stockText = "\(info.name) (\(info.groupLabel))"
        } else {
            stockText = info.name
        }
        let leftParts = [rollName, info.name].filter { !$0.isEmpty }
        var target: String?
        if methodToken == "minilab" { paper = "Minilab" }
        if let runTarget = stages.runOutputTarget() {
            target = runTarget
        } else if roll != nil {
            target = outputTarget()
        }
        let cameraText: String
        if let sensor = choices["sensor"], sensor.isTruthy {
            cameraText = Cameras.cameraLabel(pythonString(sensor))
        } else {
            cameraText = "-"
        }
        var out = JSONObject()
        out["roll_name"] = .string(rollName)
        out["left_text"] = .string(leftParts.joined(separator: " \u{00B7} "))
        out["chart_frame"] = .string(frameName)
        out["stock"] = .string(stockText.isEmpty ? "-" : stockText)
        out["stock_text"] = .string(info.name)
        out["paper"] = .string(paper)
        out["fit"] = fit
        out["paper_text"] = .string(paper)
        out["camera"] = .string(cameraText)
        out["step_names"] = .array(calStepTitles.map { .string($0) })
        out["light"] = .string(lightText)
        out["light_text"] = .string(lightText)
        out["is_ecn2"] = .bool(isEcn2Summary)
        out["steps_total"] = .int(7)
        out["output_path"] = .string(target.map {
            CalibrateFlow.displayPath($0, home: homeDirectory)
        } ?? "")
        return out
    }

    func stepTitles() -> [String] {
        calStepTitles
    }

    static func displayPath(_ path: String, home: String) -> String {
        let text = PyPath.posixPathString(PyPath.expandUser(path, home: home))
        if text == home { return "~" }
        if text.hasPrefix(home + "/") {
            return "~" + String(text.dropFirst(home.count))
        }
        return text
    }

    // MARK: - Snapshot

    func snapshotObjectThrowing() throws -> JSONObject {
        let initial = blockerHint()
        var blocker = initial.blocker
        var hint = initial.hint
        var canRun = blocker == nil && hint == nil && roll != nil
            && rollLoaded && grid != nil && chartKey != nil && outputMatches()
        if scanLightBlocks() {
            blocker = calScanLightBlocker
            hint = nil
            canRun = false
        }
        let currentKeys = keys
        let chartName = chartPath.map { PyFile.name($0) }
        let rollBlocker: String? = reversalBlocked ? calReversalReason : nil
        let titleLine = topTitleLine()
        let frameLabels = currentKeys.compactMap { key in
            frameByKey[key].map { PyFile.name($0) }
        }
        let errors = outputErrors()
        let outputLocked = stages.outputLocked()
        let outputDisplay = outputFolder.map {
            CalibrateFlow.displayPath($0, home: homeDirectory)
        } ?? ""
        let defaultDisplay = outputDefaultFolder.map {
            CalibrateFlow.displayPath($0, home: homeDirectory)
        } ?? ""
        let scanLightOther = scanLightKey() == "other"

        var out = JSONObject()
        out["folder"] = roll.map { .string($0) } ?? .null
        out["roll_error"] = .stringOrNull(rollError)
        out["roll_blocker"] = .stringOrNull(rollBlocker)
        out["reversal_blocked"] = .bool(reversalBlocked)
        out["loading_roll"] = .bool(pendingOpen > 0 || (
            roll != nil && !rollLoaded && rollError == nil))
        out["decode_error"] = .stringOrNull(decodeError)
        out["keys"] = .array(currentKeys.map { .int($0) })
        out["frame_labels"] = .array(frameLabels.map { .string($0) })
        out["thumbs"] = .object(thumbs)
        out["first_name"] = currentKeys.first.flatMap { frameByKey[$0] }
            .map { .string(PyFile.name($0)) } ?? .null
        out["last_name"] = currentKeys.last.flatMap { frameByKey[$0] }
            .map { .string(PyFile.name($0)) } ?? .null
        out["label_fmt"] = .string(labelFmt)
        out["chart_key"] = .intOrNull(chartKey)
        out["chart_name"] = .stringOrNull(chartName)
        out["badge_name"] = .string("Chart")
        out["grid"] = gridDict().map { .object($0) } ?? .null
        out["grid_state"] = .object(gridState())
        out["grid_w"] = .int(gridW)
        out["grid_h"] = .int(gridH)
        out["preview"] = previewImage.map { .object($0.jsonObject) } ?? .null
        out["preview_step"] = .int(previewStep)
        out["crop_rect"] = cropRect.map { rect in
            .array(rect.map { .int($0) })
        } ?? .null
        out["crop_image"] = cropImage.map { .object($0.jsonObject) } ?? .null
        out["excluded"] = .array(excluded.sorted().map { .int($0) })
        out["exclusion_note"] = .stringOrNull(exclusionNote)
        out["report_error"] = .stringOrNull(reportError)
        out["stocks"] = .array(stocks)
        out["stock_key"] = .stringOrNull(stockKey)
        out["stock_note"] = .stringOrNull(stockNote)
        out["paper"] = .string(
            reversalBlocked ? "-" : (activeMethod() == "minilab" ? "Minilab" : paperLabel))
        out["cameras"] = .array(cameras.map { .string($0) })
        var cameraLabels = JSONObject()
        for name in cameras {
            cameraLabels[name] = .string(Cameras.cameraLabel(name))
        }
        out["camera_labels"] = .object(cameraLabels)
        out["camera"] = .stringOrNull(camera)
        out["cameras_loading"] = .bool(camerasLoading)
        out["lights"] = .array(calLights.map { .array($0.map { .string($0) }) })
        out["light"] = .stringOrNull(light)
        out["light_auto"] = .bool(lightAuto)
        out["methods"] = .array(methodPairs())
        out["method"] = .string(activeMethod())
        out["crosstalk"] = .bool(crosstalk)
        out["is_ecn2"] = .bool(isEcn2)
        out["has_report"] = .bool(hasReport)
        out["cancelled"] = .bool(stages.cancelled())
        out["cancel_step"] = stages.cancelStep() ?? .null
        out["step_titles"] = .array(stepTitles().map { .string($0) })
        out["blocker"] = .stringOrNull(blocker)
        out["hint"] = .stringOrNull(hint)
        out["can_run"] = .bool(canRun)
        out["top_title"] = .string(titleLine.0)
        out["top_line"] = .string(titleLine.1)
        out["output_folder"] = .stringOrNull(outputFolder)
        out["output_folder_display"] = .string(outputDisplay)
        out["output_default_display"] = .string(defaultDisplay)
        out["output_subfolder"] = .string(outputSubfolder)
        out["output_use_subfolder"] = .bool(outputUseSubfolder)
        out["output_folder_error"] = .string(errors.folder)
        out["output_subfolder_error"] = .string(errors.subfolder)
        out["output_locked"] = .bool(outputLocked)
        out["grid_hint"] = .bool(!settings.chartGridHintSeen)
        out["scan_light_text"] = .string(
            scanLightOther ? calScanLightOtherText : calScanLightDefaultText)
        out["scan_light_warning"] = .bool(scanLightOther)
        out["scan_light_blocker"] = scanLightBlocks()
            ? .string(calScanLightBlocker) : .null
        out["existing_dialog"] = stages.existingDialog() ?? .null
        out["run_rows"] = .array(stages.runRows())
        out["run_step"] = stages.runStep() ?? .null
        out["run_count"] = stages.runCount() ?? .null
        out["elapsed"] = .double(stages.elapsed())
        out["job_active"] = .bool(stages.jobActive())
        let summary = runSummary()
        out["run_summary"] = .object(summary)
        let chartFrame = chartPath.map { PyFile.name($0) } ?? "-"
        out["failure"] = .object(stages.failureInfo(
            summary: summary, rollName: roll.map { PyFile.name($0) } ?? "",
            folder: roll, chartFrame: chartFrame))
        out["results"] = .object(try stages.resultsDict(
            summary: runSummary(), reportError: reportError))
        return out
    }

    // MARK: - ServiceFlow / CalibrateFlowLink

    func snapshotObject() -> JSONObject {
        (try? snapshotObjectThrowing()) ?? JSONObject()
    }

    /// The App flow's layout queries call this and treat a Python exception
    /// as no answer.
    public func snapshot() -> JSONValue {
        .object(snapshotObject())
    }

    public func snapshotThrowing() throws -> JSONValue {
        .object(try snapshotObjectThrowing())
    }

    public func openRoll(_ folder: String, record: String?) {
        openRollRaw(.string(folder), record.map { .string($0) })
    }

    public func refreshSettings() {
        guard alive else { return }
        let preferred = settings.camera
        if camera == nil, let preferred = preferred, !preferred.isEmpty,
           cameras.contains(preferred) {
            camera = preferred
            applySetup()
        }
    }

    public func reloadRolls() {}

    public func onStateChanged(_ old: State, _ new: State, _ event: Event?) {
        if new.rawValue.hasPrefix("CALIBRATE_") {
            publish()
        }
    }

    public func onLog(_ text: String) {}

    public func onPhase(_ name: String) {}

    public func onFrameStarted(_ frame: Int) {}

    public func onStep(_ k: Int, _ n: Int, _ text: String) {
        stages.onStep(k, n, text)
    }

    public func onCount(_ k: Int, _ n: Int, _ text: String) {
        stages.onCount(k, n, text)
    }

    public func jobEnded(_ outcome: String, _ payload: JSONObject?) {
        stages.jobEnded(outcome, payload.map { .object($0) })
    }

    public func retry() {
        stages.retry()
    }

    public func shutdown() {
        alive = false
        outputTimerStop()
        outputGen += 1
        nextGen += 1
        stageGen += 1
        stages.shutdown()
        grid = nil
        previewImage = nil
        cropImage = nil
        cropRect = nil
        cropPendingRect = nil
        cropInflight = false
        thumbs = JSONObject()
    }

    // MARK: - Matrix strength and Gamma link

    /// calibrate.strength_changed: rescale the stored full matrix to `strength`.
    func strengthChangedRaw(_ strengthValue: JSONValue?, live: Bool) throws {
        guard let strengthValue, strengthValue != .null else {
            throw ServiceError.value("strength must be a number from 0 to 1")
        }
        let number: Double
        switch strengthValue {
        case .bool, .null, .string, .array, .object:
            throw ServiceError.value("strength must be a number from 0 to 1")
        case .int(let integer):
            number = Double(integer)
        case .double(let double):
            number = double
        }
        if !number.isFinite || number < 0.0 || number > 1.0 {
            throw ServiceError.value("strength must be a number from 0 to 1")
        }
        let value = calRoundDigits(number, 2)
        guard let result = stages.currentResult(), result.method == "minilab",
              let data = result.minilab else { return }
        guard let updated = live
            ? CalibrationMinilab.liveStrength(data, strength: value)
            : try resultLink.minilabWithStrength(result: result, strength: value)
        else { return }
        if !live {
            let outDir = PyPath.parent(result.reportPath)
            let scanner = result.minilabScanner
            try CalibrationMinilab.writeMinilabJSON(
                outDir: outDir, data: updated, scanner: scanner)
            try CalibrationSession.writeSessionStrength(
                outDir: outDir, strength: value, scanner: scanner)
        }
        var changed = result
        changed.minilab = updated
        stages.updateResult(changed)
        applyResults()
    }

    /// calibrate.scanner_changed: switch a loaded minilab result between its
    /// two print tables at the present strength. The reply is the table shown
    /// afterwards.
    @discardableResult
    func scannerChangedRaw(_ scannerValue: JSONValue?) throws -> JSONValue {
        guard case .string(let scanner)? = scannerValue,
              CalibrationMinilab.scanners.contains(scanner) else {
            throw ServiceError.value("scanner must be \"own\" or \"sp3000\"")
        }
        guard let result = stages.currentResult(), result.method == "minilab",
              let previous = result.minilab else { return .null }
        let shown = JSONValue.string(result.minilabScanner)
        if scanner == result.minilabScanner { return shown }
        guard let updated = try resultLink.minilabSwitch(
            result: result, scanner: scanner) else { return shown }
        var changed = result
        changed.minilab = updated
        changed.minilabScanner = scanner
        changed.minilabSp3000 = true
        changed.flags = CalibrationMinilab.resultFlags(
            result.flags, data: updated, previous: previous, xt: result.xtControls)
        stages.updateResult(changed)
        applyResults()
        return .string(scanner)
    }

    /// calibrate.gamma_changed: the Gamma shown for a greys or Minilab result.
    func gammaChangedRaw(_ gammaValue: JSONValue?, live: Bool) throws {
        let slider = catalogue.gammaControl()
        guard let value = CalibrationGamma.valid(gammaValue, pa: sliderControls(slider)) else {
            throw ServiceError.value(
                "gamma must be a number on the Print Adjustment slider's step "
                    + "inside its bounds")
        }
        guard let result = stages.currentResult(), result.route == .string("c41"),
              result.method == "greys" || result.method == "minilab" else { return }
        if result.flags.contains(where: { flag in
            if case .object(let object) = flag {
                return object["flag"] == .string("SLOPE_LIMIT")
            }
            return false
        }) { return }
        let fitted = result.fittedGamma == 0 ? 1.0 : result.fittedGamma
        let chosen: Double? = abs(value - fitted) <= 1e-9 ? nil : value
        if !live {
            let outDir = PyPath.parent(result.reportPath)
            try CalibrationSession.writeSessionGamma(outDir: outDir, gamma: chosen)
        }
        var changed = result
        changed.gradeGamma = chosen
        stages.updateResult(changed)
        applyResults()
    }

    private func sliderControls(
        _ slider: CalibrationGammaControl
    ) -> [CalibrationCatalogue.Control] {
        [CalibrationCatalogue.Control(
            name: "gamma", label: slider.label, type: "DCTLUI_SLIDER_FLOAT",
            defaultValue: slider.defaultValue, min: slider.min, max: slider.max,
            step: slider.step, ids: [], labels: [])]
    }

    func isSettled() -> Bool {
        if pendingOpen > 0 || pendingDecode > 0 || camerasLoading || thumbInflight > 0
            || cropInflight || outputTimerActive || outputChecking {
            return false
        }
        if stages.isBusy() { return false }
        if rollLoaded && rollError == nil {
            let small = calMinPictureStep
            for key in keys {
                if thumbFailed.contains(key) { continue }
                if !thumbs.contains(String(key))
                    && !thumbDone.contains(CalibrateThumbPair(key: key, step: small)) {
                    return false
                }
                if thumbInflightPairs.contains(CalibrateThumbPair(key: key, step: small)) {
                    return false
                }
            }
            let target = thumbTarget == 0 ? small : thumbTarget
            if target > small {
                let visible = Set(thumbVisible)
                for key in keys {
                    if !visible.contains(key) || thumbFailed.contains(key) { continue }
                    if (thumbStep[key] ?? 0) >= target { continue }
                    if !thumbDone.contains(CalibrateThumbPair(key: key, step: target)) {
                        return false
                    }
                }
            }
        }
        return true
    }

    // MARK: - Operations

    public func registerOps(in ctx: Context) {
        let base = "CalibrateFlow."

        ctx.register("calibrate.open_roll", params: ["folder", "record"], required: 1,
                     errorName: base + "open_roll") { [weak self] args in
            guard let self = self else { return .null }
            self.openRollRaw(args.raw("folder") ?? .null, args.value("record"))
            return .null
        }
        ctx.register("calibrate.thumbs_view", params: ["target", "visible_keys"], required: 1,
                     errorName: base + "thumbs_view") { [weak self] args in
            guard let self = self else { return .null }
            try self.thumbsViewRaw(args.raw("target"), args.value("visible_keys"))
            return .null
        }
        ctx.register("calibrate.frame_chosen", params: ["key"], required: 1,
                     errorName: base + "frame_chosen") { [weak self] args in
            guard let self = self else { return .null }
            self.frameChosenRaw(args.raw("key"))
            return .null
        }
        ctx.register("calibrate.step_frame", params: ["delta"], required: 1,
                     errorName: base + "step_frame") { [weak self] args in
            guard let self = self else { return .null }
            try self.stepFrameRaw(args.raw("delta"))
            return .null
        }
        ctx.register("calibrate.rotate_grid", onLoop: true,
                     errorName: base + "rotate_grid") { [weak self] _ in
            self?.rotateGrid()
            return .null
        }
        ctx.register("calibrate.flip_grid", onLoop: true,
                     errorName: base + "flip_grid") { [weak self] _ in
            self?.flipGrid()
            return .null
        }
        ctx.register("calibrate.reset_grid", onLoop: true,
                     errorName: base + "reset_grid") { [weak self] _ in
            self?.resetGrid()
            return .null
        }
        ctx.register("calibrate.set_grid_corners", params: ["corners"], required: 1,
                     errorName: base + "set_grid_corners") { [weak self] args in
            guard let self = self else { return .null }
            try self.setGridCornersRaw(args.raw("corners") ?? .null)
            return .null
        }
        // crop_requested is an alias; its
        // TypeError text carries the function's own name.
        ctx.register("calibrate.crop_requested", params: ["x0", "y0", "x1", "y1"],
                     required: 4, errorName: base + "_on_crop_requested") { [weak self] args in
            guard let self = self else { return .null }
            try self.cropRequestedRaw([
                args.raw("x0") ?? .null, args.raw("y0") ?? .null,
                args.raw("x1") ?? .null, args.raw("y1") ?? .null,
            ])
            return .null
        }
        ctx.register("calibrate.patch_toggled", params: ["patch"], required: 1,
                     errorName: base + "patch_toggled") { [weak self] args in
            guard let self = self else { return .null }
            self.patchToggledRaw(args.raw("patch"))
            return .null
        }
        ctx.register("calibrate.stock_changed", params: ["key"], required: 1,
                     errorName: base + "stock_changed") { [weak self] args in
            guard let self = self else { return .null }
            self.stockChangedRaw(args.raw("key") ?? .null)
            return .null
        }
        ctx.register("calibrate.camera_changed", params: ["name"], required: 1,
                     errorName: base + "camera_changed") { [weak self] args in
            guard let self = self else { return .null }
            try self.cameraChangedRaw(args.raw("name") ?? .null)
            return .null
        }
        ctx.register("calibrate.light_changed", params: ["token"], required: 1,
                     errorName: base + "light_changed") { [weak self] args in
            guard let self = self else { return .null }
            self.lightChangedRaw(args.raw("token") ?? .null)
            return .null
        }
        ctx.register("calibrate.crosstalk_changed", params: ["checked"], required: 1,
                     errorName: base + "crosstalk_changed") { [weak self] args in
            guard let self = self else { return .null }
            self.crosstalkChangedRaw(args.raw("checked") ?? .null)
            return .null
        }
        ctx.register("calibrate.method_changed", params: ["method"], required: 1,
                     errorName: base + "method_changed") { [weak self] args in
            guard let self = self else { return .null }
            self.methodChangedRaw(args.raw("method") ?? .null)
            return .null
        }
        ctx.register("calibrate.strength_changed", params: ["strength", "live"], required: 1,
                     errorName: base + "strength_changed") { [weak self] args in
            guard let self = self else { return .null }
            let live = (args.value("live") ?? .bool(false)).isTruthy
            try self.strengthChangedRaw(args.raw("strength"), live: live)
            return .null
        }
        ctx.register("calibrate.scanner_changed", params: ["scanner"], required: 1,
                     errorName: base + "scanner_changed") { [weak self] args in
            guard let self = self else { return .null }
            return try self.scannerChangedRaw(args.raw("scanner"))
        }
        ctx.register("calibrate.gamma_changed", params: ["gamma", "live"], required: 1,
                     errorName: base + "gamma_changed") { [weak self] args in
            guard let self = self else { return .null }
            let live = (args.value("live") ?? .bool(false)).isTruthy
            try self.gammaChangedRaw(args.raw("gamma"), live: live)
            return .null
        }
        ctx.register("calibrate.roll_changed", params: ["path"], required: 1,
                     errorName: base + "roll_changed") { [weak self] args in
            guard let self = self else { return .null }
            self.openRollRaw(args.raw("path") ?? .null, nil)
            self.requestState("CALIBRATE_SETUP")
            return .null
        }
        ctx.register("calibrate.dismiss_grid_hint", onLoop: true,
                     errorName: base + "dismiss_grid_hint") { [weak self] _ in
            self?.dismissGridHintOp()
            return .null
        }
        ctx.register("calibrate.output_subfolder_edited", params: ["text"], required: 1,
                     errorName: base + "output_subfolder_edited") { [weak self] args in
            guard let self = self else { return .null }
            self.outputSubfolderEditedRaw(args.raw("text") ?? .null)
            return .null
        }
        ctx.register("calibrate.output_widget_changed", params: ["subfolder"], required: 0,
                     errorName: base + "output_widget_changed") { [weak self] args in
            guard let self = self else { return .null }
            self.outputWidgetChangedRaw(args.value("subfolder"))
            return .null
        }
        ctx.register("calibrate.output_folder_chosen", params: ["path"], required: 1,
                     errorName: base + "output_folder_chosen") { [weak self] args in
            guard let self = self else { return .null }
            self.outputFolderChosenRaw(args.raw("path") ?? .null)
            return .null
        }
        ctx.register("calibrate.output_reset_clicked", onLoop: true,
                     errorName: base + "output_reset_clicked") { [weak self] _ in
            self?.outputResetClicked()
            return .null
        }
        ctx.register("calibrate.refresh_output_check", onLoop: true,
                     errorName: base + "refresh_output_check") { [weak self] _ in
            self?.refreshOutputCheck()
            return .null
        }
        ctx.register("calibrate.window_activated", onLoop: true,
                     errorName: base + "window_activated") { [weak self] _ in
            self?.refreshOutputCheck()
            return .null
        }
        ctx.register("calibrate.run_clicked", onLoop: true,
                     errorName: base + "run_clicked") { [weak self] _ in
            self?.stages.runClicked()
            return .null
        }
        ctx.register("calibrate.retry", onLoop: true,
                     errorName: base + "retry") { [weak self] _ in
            self?.stages.retry()
            return .null
        }
        ctx.register("calibrate.show_last_results", onLoop: true,
                     errorName: base + "show_last_results") { [weak self] _ in
            self?.stages.showLastResults()
            return .null
        }
        ctx.register("calibrate.cancel", onLoop: true,
                     errorName: base + "cancel") { [weak self] _ in
            self?.stages.cancel()
            return .null
        }
        ctx.register("calibrate.existing_finished", params: ["answer"], required: 0,
                     errorName: base + "existing_finished") { [weak self] args in
            self?.stages.existingFinished(args.value("answer"))
            return .null
        }
        ctx.register("calibrate.copy_values", onLoop: true,
                     errorName: base + "copy_values") { [weak self] _ in
            guard let self = self else { return .object(JSONObject()) }
            return .object(self.stages.copyValues())
        }
        ctx.register("calibrate.copy_defaults", onLoop: true,
                     errorName: base + "copy_defaults") { [weak self] _ in
            guard let self = self else { return .object(JSONObject()) }
            return .object(self.stages.copyDefaults())
        }
        ctx.register("calibrate.copy_from_shortcut", onLoop: true,
                     errorName: base + "copy_from_shortcut") { [weak self] _ in
            guard let self = self else { return .object(JSONObject()) }
            return .object(self.stages.copyFromShortcut())
        }
        ctx.register("calibrate.open_report", onLoop: true,
                     errorName: base + "open_report") { [weak self] _ in
            guard let self = self else { return .object(JSONObject()) }
            return .object(self.stages.openReport())
        }
        ctx.register("calibrate.reveal_report", onLoop: true,
                     errorName: base + "reveal_report") { [weak self] _ in
            guard let self = self else { return .object(JSONObject()) }
            return .object(self.stages.revealReport())
        }
        ctx.register("calibrate.run_again", onLoop: true,
                     errorName: base + "run_again") { [weak self] _ in
            self?.stages.runAgain()
            return .null
        }
        ctx.register("calibrate.return_to_setup", onLoop: true,
                     errorName: base + "return_to_setup") { [weak self] _ in
            self?.stages.returnToSetup()
            return .null
        }
        ctx.register("calibrate.reveal_roll", onLoop: true,
                     errorName: base + "reveal_roll") { [weak self] _ in
            guard let self = self else { return .object(JSONObject()) }
            return .object(self.stages.revealRoll())
        }
        ctx.register("calibrate.copy_log", onLoop: true,
                     errorName: base + "copy_log") { [weak self] _ in
            guard let self = self else { return .object(JSONObject()) }
            return .object(self.stages.copyLog())
        }
        ctx.register("calibrate.mode_requested", params: ["mode"], required: 1,
                     errorName: base + "mode_requested") { [weak self] args in
            guard let self = self else { return .null }
            let mode = pythonString(args.raw("mode") ?? .null)
            self.appFlow?.requestMode(mode)
            return .null
        }
        ctx.register("calibrate.refresh_settings", onLoop: true,
                     errorName: base + "refresh_settings") { [weak self] _ in
            self?.refreshSettings()
            return .null
        }
    }
}

private func errorText(_ error: Error) -> String {
    if let service = error as? ServiceError {
        return service.message
    }
    let info = error.serviceErrorInfo()
    return info.message.isEmpty ? info.type : info.message
}
