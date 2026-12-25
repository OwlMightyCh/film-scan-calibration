import Foundation

/// The calibration catalogue provider: rolls, frames, sessions, stock groups,
/// cameras, lights, paper labels and the thumbnail cache folder. The
/// catalogue belongs to the calibration result reader; the flow reaches it
/// here and the tests supply recorded answers.
public protocol CalibrationCatalogueLink: AnyObject {
    func isRoll(_ folder: String) -> Bool
    func frames(_ roll: String) -> [String]
    func loadSession(roll: String, outDir: String?) -> JSONObject?
    func stockGroups() -> [JSONValue]
    func guessStock(folderName: String) -> String?
    func cameras(stock: String) -> [String]
    func defaultLight(stock: String) -> String?
    func paperLabel(stock: String) -> String
    func paperToken(stock: String) -> String?
    func rule() -> JSONObject
    func rollFilmFamily(_ folder: String) -> String
    func thumbCacheDir(roll: String) -> String
    /// calibration.minilab_available: accepted stock with its minilab cube.
    func minilabAvailable(stock: String?) -> Bool
    /// calibration._gamma_control: the Print Adjustment Gamma slider.
    func gammaControl() -> CalibrationGammaControl
}

/// Live catalogue through FilmScanService/CalibrationResult: the catalogue
/// file is read once at construction, off the main loop.
public final class EngineCalibrationCatalogue: CalibrationCatalogueLink {
    private let loaded: CalibrationCatalogue?
    private let homeDirectory: String

    public init(projectRoot: String? = nil, cataloguePath: String? = nil,
                homeDirectory: String? = nil,
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        loaded = try? CalibrationCatalogue.load(
            projectRoot: projectRoot, cataloguePath: cataloguePath,
            environment: environment)
        self.homeDirectory = homeDirectory ?? Paths.homeDirectory(environment: environment)
    }

    public func isRoll(_ folder: String) -> Bool {
        CalibrationRoll.isRoll(folder)
    }

    public func frames(_ roll: String) -> [String] {
        CalibrationRoll.frames(roll)
    }

    public func loadSession(roll: String, outDir: String?) -> JSONObject? {
        CalibrationSession.load(roll: roll, outDir: outDir, home: homeDirectory)
    }

    public func stockGroups() -> [JSONValue] {
        loaded?.stockGroupsJSON().arrayValue ?? []
    }

    public func guessStock(folderName: String) -> String? {
        loaded?.guessStock(folderName)
    }

    public func cameras(stock: String) -> [String] {
        loaded?.cameras(stock) ?? []
    }

    public func defaultLight(stock: String) -> String? {
        loaded?.defaultLight(stock)
    }

    /// Paper label; an unknown stock answers "-" where the callers catch the error.
    public func paperLabel(stock: String) -> String {
        guard let loaded = loaded else { return "-" }
        return (try? loaded.paperLabel(stock)) ?? "-"
    }

    /// colorchecker_calibration_gui.paper_or_none.
    public func paperToken(stock: String) -> String? {
        guard let loaded = loaded else { return nil }
        guard let token = try? loaded.paperOrNone(stock) else { return nil }
        return token
    }

    /// The open-roll rule from colorchecker_calibration.py
    /// constants N5 (0-based 21), MIN_USABLE 6 and GREYS 18..23.
    public func rule() -> JSONObject {
        var out = JSONObject()
        out["n5"] = .int(22)
        out["min_usable"] = .int(6)
        out["greys"] = .array((19...24).map { .int($0) })
        out["n5_reason"] = .string(
            "Neutral 5 (patch 22) is the required anchor of every target and is "
                + "flagged EXCLUDED; re-mark the corners or re-shoot the chart")
        return out
    }

    public func rollFilmFamily(_ folder: String) -> String {
        Library.rollFilmFamily(folder)
    }

    /// The app's preview cache folder for a
    /// roll, named by the roll's resolved path digest.
    public func thumbCacheDir(roll: String) -> String {
        CalibrationFiles.thumbCacheDir(roll, home: homeDirectory)
    }

    public func minilabAvailable(stock: String?) -> Bool {
        loaded?.minilabAvailable(stock) ?? false
    }

    public func gammaControl() -> CalibrationGammaControl {
        var controls: [CalibrationCatalogue.Control] = []
        if let loaded = loaded {
            controls = loaded.parseDctl(route: "c41", key: "print_adjustment")
        }
        return CalibrationGamma.control(controls)
    }
}

/// Examined calibration result as the result
/// reader returns it; the flow reaches it only through CalibrationResultLink.
public protocol CalibrationResultLink: AnyObject {
    /// The calibration result plus the report light token.
    func readResult(outDir: String) throws -> CalibrationResult
    func settingsText(result: CalibrationResult, defaults: Bool) -> String
    /// Loading-results state for the results screen.
    func loadingResults(summary: JSONObject, error: String?) throws -> JSONObject
    /// Results model for one calibration result.
    func resultsModel(result: CalibrationResult, exitCode: Int?, summary: JSONObject,
                      rollImages: [CalibrationRollImageKey: JSONValue]) throws -> JSONObject
    /// calibration.minilab_with_strength: the result at a new matrix strength.
    func minilabWithStrength(result: CalibrationResult, strength: Double) throws -> JSONObject?
    /// calibration.minilab_switch: the other valid file at the present
    /// strength, or nil when nothing changes.
    func minilabSwitch(result: CalibrationResult, scanner: String) throws -> JSONObject?
}

/// Live result link through FilmScanService/CalibrationResult: the reader
/// (ResultReader), the clipboard text (ResultReader) and the results page
/// model (ResultsModel). The catalogue the reader needs is loaded on first
/// read, on a worker thread.
public final class LiveCalibrationResult: CalibrationResultLink {
    private let projectRoot: String?
    private let cataloguePath: String?
    private let environment: [String: String]
    private let lock = NSLock()
    private var loadedCatalogue: CalibrationCatalogue?

    public init(projectRoot: String? = nil, cataloguePath: String? = nil,
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.projectRoot = projectRoot
        self.cataloguePath = cataloguePath
        self.environment = environment
    }

    private func catalogue() throws -> CalibrationCatalogue {
        lock.lock()
        defer { lock.unlock() }
        if let loaded = loadedCatalogue { return loaded }
        let value = try CalibrationCatalogue.load(
            projectRoot: projectRoot, cataloguePath: cataloguePath,
            environment: environment)
        loadedCatalogue = value
        return value
    }

    public func readResult(outDir: String) throws -> CalibrationResult {
        try CalibrateWork.workReadResult(outDir: outDir, catalogue: try catalogue())
    }

    public func settingsText(result: CalibrationResult, defaults: Bool) -> String {
        CalibrationSettingsText.text(result, defaults: defaults)
    }

    public func loadingResults(summary: JSONObject, error: String?) throws -> JSONObject {
        let value = try CalibrationResultsModelBuilder.loadingResults(
            summary: .object(summary), error: error.map { .string($0) })
        return value.objectValue ?? JSONObject()
    }

    public func resultsModel(
        result: CalibrationResult, exitCode: Int?, summary: JSONObject,
        rollImages: [CalibrationRollImageKey: JSONValue]
    ) throws -> JSONObject {
        let value = try CalibrationResultsModelBuilder.resultsModel(
            result: result, exitCode: exitCode.map { .int($0) },
            summary: .object(summary), rollImages: rollImages)
        return value.objectValue ?? JSONObject()
    }

    public func minilabWithStrength(
        result: CalibrationResult, strength: Double
    ) throws -> JSONObject? {
        guard result.minilab != nil else { return nil }
        let root: String
        if let projectRoot = projectRoot, !projectRoot.isEmpty {
            root = projectRoot
        } else {
            root = try Paths.projectRoot(environment: environment)
        }
        let packRoot = CalibrationEnv.packRoot(environment: environment)
        let base = CalibrationEnv.workerBase(root: root)
        return try CalibrationMinilab.withStrength(
            result: result, strength: strength, projectRoot: root,
            packRoot: packRoot, base: base)
    }

    public func minilabSwitch(
        result: CalibrationResult, scanner: String
    ) throws -> JSONObject? {
        guard result.minilab != nil else { return nil }
        let root: String
        if let projectRoot = projectRoot, !projectRoot.isEmpty {
            root = projectRoot
        } else {
            root = try Paths.projectRoot(environment: environment)
        }
        let packRoot = CalibrationEnv.packRoot(environment: environment)
        let base = CalibrationEnv.workerBase(root: root)
        return try CalibrationMinilab.switchScanner(
            result: result, scanner: scanner, catalogue: try catalogue(),
            projectRoot: root, packRoot: packRoot, base: base)
    }
}

/// One sampled RGB preview and, for negative frames, its density limits.
public struct CalibrateChartDecode: @unchecked Sendable {
    public let width: Int
    public let height: Int
    public let pixels: FloatRGBImage
    public let preview: RGBImage
    public let previewStep: Int
    public let previewLo: [Double]?
    public let previewHi: [Double]?

    public init(width: Int, height: Int, pixels: FloatRGBImage, preview: RGBImage,
                previewStep: Int, previewLo: [Double]?, previewHi: [Double]?) {
        self.width = width
        self.height = height
        self.pixels = pixels
        self.preview = preview
        self.previewStep = previewStep
        self.previewLo = previewLo
        self.previewHi = previewHi
    }
}

/// One decoded full-resolution crop and its clamped rect.
public struct CalibrateChartCrop: Sendable {
    public let rect: [Int]
    public let image: RGBImage

    public init(rect: [Int], image: RGBImage) {
        self.rect = rect
        self.image = image
    }
}

/// The pictures the calibration job decodes: previews, density
/// limits, crops, Pillow-exact LANCZOS resize and PNG write.
public protocol CalibrateImagingLink: AnyObject {
    func decodeChart(path: String) throws -> CalibrateChartDecode
    func decodeCrop(path: String, x0: Int, y0: Int, x1: Int, y1: Int,
                    lo: [Double]?, hi: [Double]?) throws -> CalibrateChartCrop
    func calibThumbnail(path: String, cacheDir: String, maxSide: Int) throws -> RGBImage
}

/// Live pictures through the Imaging module (ScanCore).
public final class LiveCalibrateImaging: CalibrateImagingLink {
    public init() {}

    public func decodeChart(path: String) throws -> CalibrateChartDecode {
        do {
            let decoded = try Imaging.decodeChart(path: path)
            return CalibrateChartDecode(
                width: decoded.width, height: decoded.height, pixels: decoded.pixels,
                preview: decoded.preview, previewStep: decoded.previewStep,
                previewLo: decoded.previewLo, previewHi: decoded.previewHi)
        } catch {
            throw LiveCalibrateImaging.exrError(error, path: path)
        }
    }

    public func decodeCrop(path: String, x0: Int, y0: Int, x1: Int, y1: Int,
                           lo: [Double]?, hi: [Double]?) throws -> CalibrateChartCrop {
        do {
            let crop = try Imaging.decodeCrop(
                path: path, x0: x0, y0: y0, x1: x1, y1: y1, lo: lo, hi: hi)
            return CalibrateChartCrop(
                rect: [crop.x0, crop.y0, crop.x1, crop.y1], image: crop.image)
        } catch {
            throw LiveCalibrateImaging.exrError(error, path: path)
        }
    }

    public func calibThumbnail(path: String, cacheDir: String, maxSide: Int) throws -> RGBImage {
        do {
            return try Imaging.calibThumbnail(
                path: path, cacheDir: cacheDir, maxSide: maxSide)
        } catch {
            throw LiveCalibrateImaging.exrError(error, path: path)
        }
    }

    /// OpenEXR reports any file it cannot open or parse as RuntimeError;
    /// ScanCore reports its own reader text (EXR: ...).
    static func exrError(_ error: Error, path: String) -> Error {
        guard let service = error as? ServiceError else { return error }
        let message = service.message
        if service.type == "OSError" || message.hasPrefix("EXR: ")
            || message.hasPrefix("cannot open EXR") || message.hasPrefix("cannot read EXR")
            || message.hasPrefix("scancore exr_read") {
            return ServiceError.runtime("Unable to open '\(path)' for read")
        }
        return error
    }
}

/// The run stages of CalibrateFlow: the existing-results question, staging,
/// start, running, failing, results, retry and clipboard. The setup path
/// calls these members and
/// shows their state in the snapshot.
public protocol CalibrateRunStages: AnyObject {
    /// The flow these stages serve; set by CalibrateFlow at construction.
    var flow: CalibrateFlow? { get set }

    // Existing-results question
    func afterFreshOutput(_ dest: Destination)               // _after_fresh_output
    func askExistingResults()                               // _ask_existing_results
    func existingFinished(_ answer: JSONValue?)             // existing_finished

    // Start
    func runClicked()                                       // run_clicked
    func startRunAfterConfirm(replace: Bool)                // _start_run_after_confirm

    // Running and outcome
    func onStep(_ k: Int, _ n: Int, _ text: String)         // on_step
    func onCount(_ k: Int, _ n: Int, _ text: String)        // on_count
    func jobEnded(_ outcome: String, _ payload: JSONValue?) // job_ended

    // Results, retry, cancel, clipboard
    func showLastResults()                                  // show_last_results
    func retry()                                            // retry
    func cancel()                                           // cancel
    func runAgain()                                         // run_again
    func returnToSetup()                                    // return_to_setup
    func copyValues() -> JSONObject                         // copy_values
    func copyDefaults() -> JSONObject                       // copy_defaults
    func copyFromShortcut() -> JSONObject                   // copy_from_shortcut
    func openReport() -> JSONObject                         // open_report
    func revealReport() -> JSONObject                       // reveal_report
    func revealRoll() -> JSONObject                         // reveal_roll
    func copyLog() -> JSONObject                            // copy_log

    // Snapshot and lifecycle queries for stage-owned state
    func existingDialog() -> JSONValue?                     // _existing_dialog_dict
    func runRows() -> [JSONValue]                           // [dict(r) for r in _run_steps]
    func runStep() -> JSONValue?                            // list(_last_step)
    func runCount() -> JSONValue?                           // list(_last_count)
    func elapsed() -> Double                                // _last_elapsed
    func jobActive() -> Bool                                // _job_active
    func failureInfo(summary: JSONObject, rollName: String, folder: String?,
                     chartFrame: String) -> JSONObject      // _failure_info
    func resultsDict(summary: JSONObject, reportError: String?) throws -> JSONObject // _results_dict
    func cancelled() -> Bool                                // _cancelled_banner
    func cancelStep() -> JSONValue?                         // _cancelled_step
    func outputLocked() -> Bool                             // output_locked key
    func refreshBlocked() -> Bool                           // refresh_output_check guard
    func isBusy() -> Bool                                   // pending stage work in is_settled
    func runChoices() -> JSONObject?                        // _run_choices
    func runOutputTarget() -> String?                       // _run_output["target"]
    func resultMethod() -> String?                          // _result.method
    func currentResult() -> CalibrationResult?              // the loaded _result
    func updateResult(_ value: CalibrationResult)           // replace the loaded _result
    func abortPendingRun()                                  // _run_pending = False
    func resetRollState()                                   // stage fields of _reset_roll_state
    func shutdown()                                         // stage fields of shutdown
}
