import CScanCore
import Darwin
import Foundation

/// The Print Adjustment Gamma slider: its bounds and step come from the
/// shipped DCTL (calibration._gamma_control), with the engine's own defaults
/// when the control is absent.
public struct CalibrationGammaControl: Equatable, Sendable {
    public let label: String
    public let defaultValue: Double
    public let min: Double
    public let max: Double
    public let step: Double

    public static let fallback = CalibrationGammaControl(
        label: "Gamma", defaultValue: 1.0, min: 0.5, max: 2.0, step: 0.01)
}

/// Python round(x, digits): nearest decimal to `digits` places, ties to even
/// on the exact binary value (libc printf rounds the same way).
func calRoundDigits(_ value: Double, _ digits: Int) -> Double {
    if !value.isFinite { return value }
    let text = PythonValue.formatFixed(value, digits)
    return Double(text) ?? value
}

/// calibration.py's Gamma-link helpers: the fitted and chosen Gamma of a
/// report, the linked Gain R/G/B and the results model's Gamma control.
enum CalibrationGamma {
    private static func map(_ controls: [CalibrationCatalogue.Control]) -> [String: CalibrationCatalogue.Control] {
        var out: [String: CalibrationCatalogue.Control] = [:]
        for control in controls { out[control.name] = control }
        return out
    }

    /// calibration._gamma_control.
    static func control(_ controls: [CalibrationCatalogue.Control]) -> CalibrationGammaControl {
        if let gamma = map(controls)["gamma"],
           let min = gamma.min, let max = gamma.max, let step = gamma.step {
            return CalibrationGammaControl(
                label: gamma.label, defaultValue: gamma.defaultValue,
                min: min, max: max, step: step)
        }
        return .fallback
    }

    /// calibration._finite_number: bool and non-numbers give nil.
    static func finiteNumber(_ value: JSONValue?) -> Double? {
        guard let value, value != .null else { return nil }
        if case .bool = value { return nil }
        guard let number = try? PythonValue.float(value), number.isFinite else { return nil }
        return number
    }

    /// calibration.valid_grade_gamma: a Gamma on the slider's step inside its
    /// bounds, else nil.
    static func valid(
        _ value: JSONValue?, pa: [CalibrationCatalogue.Control]
    ) -> Double? {
        guard let value else { return nil }
        switch value {
        case .bool, .null, .string, .array, .object:
            return nil
        case .int(let number):
            return valid(Double(number), pa: pa)
        case .double(let number):
            return valid(number, pa: pa)
        }
    }

    static func valid(
        _ number: Double, pa: [CalibrationCatalogue.Control]
    ) -> Double? {
        if !number.isFinite { return nil }
        let slider = control(pa)
        if number < slider.min || number > slider.max { return nil }
        let ratio = number / slider.step
        if abs(ratio - PythonValue.round(ratio)) > 1e-6 { return nil }
        let rounded = calRoundDigits(PythonValue.round(ratio) * slider.step, 6)
        if rounded < slider.min - 1e-9 || rounded > slider.max + 1e-9 { return nil }
        return rounded + 0.0
    }

    /// calibration._parse_controls(...).get("gamma") ...
    static func reportGamma(
        _ report: JSONValue, pa: [CalibrationCatalogue.Control]
    ) throws -> Double {
        let inputsRaw = try PythonValue.get(report, "inputs", .null)
        let inputs: JSONValue = inputsRaw.isTruthy ? inputsRaw : .object(JSONObject())
        if let number = finiteNumber(try PythonValue.get(inputs, "gamma", .null)) {
            return number
        }
        let settingsRaw = try PythonValue.get(report, "settings", .null)
        let settings: JSONValue = settingsRaw.isTruthy ? settingsRaw : .object(JSONObject())
        let paRaw = try PythonValue.get(settings, "print_adjustment", .null)
        let paValues: JSONValue = paRaw.isTruthy ? paRaw : .object(JSONObject())
        if let number = finiteNumber(try PythonValue.get(paValues, "Gamma", .null)) {
            return number
        }
        return control(pa).defaultValue
    }

    /// calibration.report_gains: the fitted Gain R/G/B in DCTL order.
    static func reportGains(
        _ report: JSONValue, pa: [CalibrationCatalogue.Control]
    ) throws -> [Double] {
        let controls = map(pa)
        let settingsRaw = try PythonValue.get(report, "settings", .null)
        let settings: JSONValue = settingsRaw.isTruthy ? settingsRaw : .object(JSONObject())
        let paRaw = try PythonValue.get(settings, "print_adjustment", .null)
        let values: JSONValue = paRaw.isTruthy ? paRaw : .object(JSONObject())
        var out: [Double] = []
        for name in CalibrationReportText.c41Trim {
            let control = controls[name]
            let label = control?.label ?? name
            var number = finiteNumber(try PythonValue.get(values, label, .null))
            if number == nil { number = control?.defaultValue ?? 0.0 }
            out.append(number ?? 0.0)
        }
        return out
    }

    /// route_c41.gains_at_gamma: the gain at another Gamma, on the slider step.
    static func gainsAtGamma(_ gains: [Double], fitted: Double, gamma: Double) -> [Double] {
        let step = 0.001
        let limit = 0.25
        return gains.map { gain in
            let scaled = PythonValue.round(gain * gamma / fitted / step) * step
            let clamped = min(max(scaled, -limit), limit)
            return calRoundDigits(clamped, 6) + 0.0
        }
    }

    /// calibration.chosen_gamma: the saved grade Gamma, else the fitted one.
    static func chosenGamma(_ result: CalibrationResult) -> Double {
        let fitted = result.fittedGamma == 0 ? 1.0 : result.fittedGamma
        return result.gradeGamma ?? fitted
    }

    /// calibration.gamma_row_values: label -> displayed text for Gamma and
    /// Gain R/G/B at the chosen Gamma; nil for other results.
    static func rowValues(_ result: CalibrationResult) -> JSONObject? {
        guard result.route == .string("c41"),
              result.method == "greys" || result.method == "minilab" else { return nil }
        let controls = map(result.paControls)
        var fitted = result.fittedGamma == 0 ? 1.0 : result.fittedGamma
        if fitted <= 0 { fitted = 1.0 }
        var gains = Array(result.fittedGains.prefix(3))
        while gains.count < 3 { gains.append(0.0) }
        let chosen = chosenGamma(result)
        let linked = gainsAtGamma(gains, fitted: fitted, gamma: chosen)
        var out = JSONObject()
        if let gamma = controls["gamma"] {
            out[gamma.label] = .string(CalibrationResultReader.fval(
                controls, name: "gamma", value: .double(chosen)))
        }
        for (name, gain) in zip(CalibrationReportText.c41Trim, linked) {
            if let control = controls[name] {
                out[control.label] = .string(CalibrationResultReader.fval(
                    controls, name: name, value: .double(gain)))
            }
        }
        return out
    }

    /// calibration.gamma_link: the results model's Gamma control data, or null.
    static func link(_ result: CalibrationResult) -> JSONValue {
        guard result.route == .string("c41"),
              result.method == "greys" || result.method == "minilab" else { return .null }
        let slider = control(result.paControls)
        let fitted = result.fittedGamma == 0 ? 1.0 : result.fittedGamma
        let chosen = chosenGamma(result)
        var out = JSONObject()
        out["value"] = .double(chosen)
        out["text"] = .string(PythonValue.formatFixed(chosen, 2))
        out["fitted"] = .double(fitted)
        out["fitted_text"] = .string(PythonValue.formatFixed(fitted, 2))
        out["min"] = .double(slider.min)
        out["max"] = .double(slider.max)
        out["step"] = .double(slider.step)
        out["label"] = .string(CalibrationReportText.gammaLinkLabel)
        out["help"] = .string(CalibrationReportText.gammaLinkHelp)
        out["note"] = .string(CalibrationReportText.gammaLinkNote)
        return .object(out)
    }
}

/// calibration.py's Minilab helpers: minilab.json reading and validation, the
/// matrix strength, the AT_LIMIT / CHART_LIGHT flags, the copy text and the
/// strength change request to ScanCore.
enum CalibrationMinilab {
    static let chartLightFlag = "CHART_LIGHT"
    static let slopeLimitFlag = "SLOPE_LIMIT"
    static let exposurePrefix = "EXPOSURE:"
    static let slopeLimitPrefix = "SLOPE_LIMIT"
    static let noClearGainPrefix = "NO_CLEAR_GAIN"
    static let atLimitPrefix = "AT_LIMIT: matrix at a slider limit: "
    static let scanners = ["own", "sp3000"]
    static let files = ["own": "minilab.json", "sp3000": "minilab_sp3000.json"]
    static let cubePapers = ["own": "Minilab", "sp3000": "MinilabSP3000"]

    static func progressText() -> String { CalibrationReportText.minilabProgress }

    static func controlMap(
        _ controls: [CalibrationCatalogue.Control]
    ) -> [String: CalibrationCatalogue.Control] {
        var out: [String: CalibrationCatalogue.Control] = [:]
        for control in controls { out[control.name] = control }
        return out
    }

    /// calibration._fval: a control's formatted value, "-" for None, str on error.
    static func fval(
        _ controls: [CalibrationCatalogue.Control], name: String, value: JSONValue?
    ) -> String {
        guard let value, value != .null else { return "-" }
        return CalibrationResultReader.fval(
            controlMap(controls), name: name, value: value)
    }

    // MARK: - Availability and strength

    /// calibration.minilab_available: the stock is accepted and its minilab
    /// cube for scanner exists.
    static func available(
        _ stock: String?, scanner: String = "own", catalogue: CalibrationCatalogue
    ) -> Bool {
        catalogue.minilabCubePath(stock, scanner: scanner) != nil
    }

    /// calibration.minilab_cube_path for a job without a catalogue: the
    /// report's setup pack names the stock's cube prefix and the SP-3000 cube
    /// exists in the project.
    static func sp3000CubeExists(
        fields: ReportFields, projectRoot: String, packRoot: String, base: String
    ) -> Bool {
        let setup = packFolders(fields: fields, packRoot: packRoot, base: base).setup
        guard let manifest = PyFile.readJSONObject(PyFile.join(setup, "manifest.json")),
              let prefix = manifest["route"]?.objectValue?["prefix"]?.stringValue,
              !prefix.isEmpty else { return false }
        let cube = PyPath.join(
            projectRoot,
            "builds/print/DisplayP3/\(prefix)_MinilabSP3000_DisplayP3.cube")
        return PyPath.isRegularFile(cube)
    }

    /// calibration._valid_strength.
    static func validStrength(_ value: JSONValue?, defaultValue: Double = 1.0) -> Double {
        guard let value else { return defaultValue }
        let number: Double
        switch value {
        case .int(let integer):
            number = Double(integer)
        case .double(let double):
            number = double
        default:
            return defaultValue
        }
        if !number.isFinite || number < 0.0 || number > 1.0 { return defaultValue }
        return calRoundDigits(number, 2)
    }

    /// calibration.minilab_strength.
    static func strength(_ data: JSONObject) -> Double {
        guard let inputs = data["inputs"]?.objectValue else { return 1.0 }
        return validStrength(inputs["strength"])
    }

    // MARK: - Reading minilab.json

    private static func numericValue(_ value: JSONValue?) -> Bool {
        guard let value else { return false }
        switch value {
        case .int, .double: return true
        default: return false
        }
    }

    /// calibration._valid_minilab.
    static func validMinilab(
        _ data: JSONValue, xt: [CalibrationCatalogue.Control]
    ) -> Bool {
        guard case .object(let object) = data,
              let inputs = object["inputs"]?.objectValue,
              let settings = object["settings"]?.objectValue,
              let comparison = object["comparison"]?.objectValue else { return false }
        for key in ["stock", "sensor", "print_cube"] {
            guard let raw = inputs[key], case .string(let text) = raw, !text.isEmpty else {
                return false
            }
        }
        for key in ["node_A_density_crosstalk", "print_adjustment", "node_B_density_crosstalk"] {
            guard let raw = settings[key], case .object = raw else { return false }
        }
        guard let full = object["matrix_full"]?.objectValue else { return false }
        let controls = controlMap(xt)
        for name in CalibrationReportText.c41Offd {
            guard let label = controls[name]?.label,
                  numericValue(full[label]) else { return false }
        }
        guard let means = comparison["mean_dE2000"]?.objectValue else { return false }
        for key in ["plain", "matrix", "matrix_left_out"] {
            guard numericValue(means[key]) else { return false }
        }
        guard let warningsRaw = object["warnings"], case .array = warningsRaw else { return false }
        guard let compiledRaw = object["compiled_check"], case .object = compiledRaw else { return false }
        guard object.contains("chart_frame_gain") else { return false }
        return true
    }

    /// calibration._same_setting.
    static func sameSetting(_ a: JSONValue?, _ b: JSONValue?) -> Bool {
        guard let a, let b, a != .null, b != .null else { return false }
        if let na = CalibrationGamma.finiteNumber(a),
           let nb = CalibrationGamma.finiteNumber(b) {
            return abs(na - nb) <= 1e-9
        }
        return PythonValue.str(a) == PythonValue.str(b)
    }

    private static func truthyOrEmpty(_ value: JSONValue) -> JSONValue {
        value.isTruthy ? value : .object(JSONObject())
    }

    /// calibration._minilab_matches_report: stock, sensor, gamma, node A
    /// slopes and Gain R/G/B agree with the report.
    static func matchesReport(
        _ data: JSONObject, _ report: JSONValue,
        xt: [CalibrationCatalogue.Control], pa: [CalibrationCatalogue.Control]
    ) throws -> Bool {
        guard case .object(let reportObject) = report else { return false }
        let reportInputsRaw = try PythonValue.get(.object(reportObject), "inputs", .null)
        let inputs: JSONValue = truthyOrEmpty(reportInputsRaw)
        let miniInputs = data["inputs"]?.objectValue ?? JSONObject()
        let reportStock = try PythonValue.get(inputs, "stock", .null)
        let reportSensor = try PythonValue.get(inputs, "sensor", .null)
        if miniInputs["stock"] != reportStock { return false }
        if miniInputs["sensor"] != reportSensor { return false }
        let fittedValue = try CalibrationGamma.reportGamma(report, pa: pa)
        let fitted: Double? = fittedValue.isFinite ? fittedValue : nil
        let miniGamma = CalibrationGamma.finiteNumber(miniInputs["gamma"])
        guard let fitted, let miniGamma, abs(fitted - miniGamma) <= 1e-9 else {
            return false
        }
        let settingsValue = truthyOrEmpty(data["settings"] ?? .null)
        let reportSettings = truthyOrEmpty(
            try PythonValue.get(.object(reportObject), "settings", .null))
        let nodeA = truthyOrEmpty(try PythonValue.get(settingsValue, "node_A_density_crosstalk", .null))
        let reportXt = truthyOrEmpty(try PythonValue.get(reportSettings, "density_crosstalk", .null))
        let xtMap = controlMap(xt)
        for name in CalibrationReportText.c41Diag {
            guard let label = xtMap[name]?.label else { return false }
            let reportValue = try PythonValue.get(reportXt, label, .null)
            if !sameSetting(try PythonValue.get(nodeA, label, .null), reportValue) {
                return false
            }
        }
        let paValues = truthyOrEmpty(try PythonValue.get(settingsValue, "print_adjustment", .null))
        let reportPa = truthyOrEmpty(try PythonValue.get(reportSettings, "print_adjustment", .null))
        let paMap = controlMap(pa)
        for name in CalibrationReportText.c41Trim {
            guard let label = paMap[name]?.label else { return false }
            let reportValue = try PythonValue.get(reportPa, label, .null)
            if !sameSetting(try PythonValue.get(paValues, label, .null), reportValue) {
                return false
            }
        }
        return true
    }

    /// calibration._minilab_sp3000_cube: the second file names the SP-3000
    /// table of its stock.
    private static func sp3000Cube(
        _ data: JSONObject, catalogue: CalibrationCatalogue?
    ) -> Bool {
        guard let inputs = data["inputs"]?.objectValue,
              case .string(let stock)? = inputs["stock"],
              let catalogue,
              let entry = catalogue.stock(stock), entry.route == "c41",
              let prefix = entry.cubePrefix else { return false }
        let name = PyFile.name(PythonValue.strOr(inputs["print_cube"], ""))
        return name == "\(prefix)_MinilabSP3000_DisplayP3.cube"
    }

    /// calibration.load_minilab: minilab.json (own) or minilab_sp3000.json
    /// (sp3000) beside report.json, or nil when missing, damaged, not
    /// belonging to the report or, for sp3000, not naming the SP-3000 table.
    static func loadMinilab(
        outPath: String, report: JSONValue, scanner: String = "own",
        catalogue: CalibrationCatalogue? = nil,
        xt: [CalibrationCatalogue.Control], pa: [CalibrationCatalogue.Control]
    ) throws -> JSONObject? {
        let chosen = files[scanner] != nil ? scanner : "own"
        let path = PyPath.join(PyPath.posixPathString(outPath), files[chosen]!)
        guard let text = PyFile.readText(path),
              let parsed = try? JSONCodec.parse(text),
              validMinilab(parsed, xt: xt),
              case .object(let data) = parsed else { return nil }
        if try !matchesReport(data, report, xt: xt, pa: pa) { return nil }
        if chosen == "sp3000" && !sp3000Cube(data, catalogue: catalogue) {
            return nil
        }
        return data
    }

    // MARK: - Flags and warnings

    /// calibration._chart_light_warning.
    static func chartLightWarning(_ light: String) -> String {
        let template = CalibrationReportText.chartLightTemplate
        if let range = template.range(of: "%s") {
            return template.replacingCharacters(in: range, with: light)
        }
        return template
    }

    /// calibration._minilab_chart_light_detail.
    static func chartLightDetail(_ data: JSONObject?) -> String? {
        let prefix = CalibrationReportText.chartLightPrefix
        for warning in data?["warnings"]?.arrayValue ?? [] {
            let text = PythonValue.str(warning)
            if text.hasPrefix(prefix) {
                return String(text.dropFirst(prefix.count))
            }
        }
        return nil
    }

    /// calibration.minilab_chart_light_flags.
    static func chartLightFlags(_ data: JSONObject?) -> [JSONValue] {
        guard let detail = chartLightDetail(data) else { return [] }
        var flag = JSONObject()
        flag["flag"] = .string(chartLightFlag)
        flag["where"] = .string("")
        flag["detail"] = .string(detail)
        return [.object(flag)]
    }

    /// calibration._minilab_light_warnings: CHART_LIGHT placed after
    /// SLOPE_LIMIT and before the other warnings.
    static func lightWarnings(_ warnings: [String], light: String) -> [String] {
        let prefix = CalibrationReportText.chartLightPrefix
        let kept = warnings.filter { !$0.hasPrefix(prefix) }
        let scalars = Array(light.unicodeScalars)
        let activates: Bool
        if scalars.isEmpty {
            activates = true
        } else {
            activates = scalars[0] == "A" || scalars[0] == "P"
        }
        if !activates { return kept }
        let warning = chartLightWarning(light)
        var out: [String] = []
        var inserted = false
        for item in kept {
            if !inserted && !item.hasPrefix(slopeLimitPrefix) {
                out.append(warning)
                inserted = true
            }
            out.append(item)
        }
        if !inserted { out.append(warning) }
        return out
    }

    /// calibration.minilab_at_limit_flags: AT_LIMIT flags of the matrix
    /// sliders at the full fitted matrix.
    static func atLimitFlags(
        _ data: JSONObject, xt: [CalibrationCatalogue.Control]
    ) -> [JSONValue] {
        let controls = controlMap(xt)
        var labels: [String: String] = [:]
        for name in CalibrationReportText.c41Offd {
            if let label = controls[name]?.label { labels[label] = name }
        }
        var warned = Set<String>()
        for warning in data["warnings"]?.arrayValue ?? [] {
            let text = PythonValue.str(warning)
            if !text.hasPrefix(atLimitPrefix) { continue }
            var body = String(text.dropFirst(atLimitPrefix.count))
            while body.hasSuffix(".") { body.removeLast() }
            for label in body.components(separatedBy: ", ") {
                if let name = labels[label] { warned.insert(name) }
            }
        }
        var flags: [JSONValue] = []
        let full = data["matrix_full"]?.objectValue ?? JSONObject()
        for name in CalibrationReportText.c41Offd {
            guard let control = controls[name],
                  let lo = control.min, let hi = control.max, let step = control.step,
                  let value = full[control.label], numericValue(value) else { continue }
            let label = control.label
            let number = value.doubleValue ?? 0
            if !warned.contains(name) && min(number - lo, hi - number) > step * 1.001 {
                continue
            }
            var flag = JSONObject()
            flag["flag"] = .string("AT_LIMIT")
            flag["where"] = .string("\(label) (\(name))")
            let valueText = PythonValue.str(value)
            let stepText = PythonValue.str(.double(step))
            let loText = PythonValue.str(.double(lo))
            let hiText = PythonValue.str(.double(hi))
            flag["detail"] = .string(
                "value \(valueText) within one step (\(stepText)) of a bound [\(loText), \(hiText)]")
            flags.append(.object(flag))
        }
        return flags
    }

    /// Python equality of two JSON values: objects compare by key set, and
    /// bool, int and double compare by numeric value.
    private static func pythonEqual(_ a: JSONValue, _ b: JSONValue) -> Bool {
        switch (a, b) {
        case (.object(let left), .object(let right)):
            if left.count != right.count { return false }
            for (key, value) in left.pairs {
                guard let other = right[key], pythonEqual(value, other) else {
                    return false
                }
            }
            return true
        case (.array(let left), .array(let right)):
            return left.count == right.count
                && zip(left, right).allSatisfy { pythonEqual($0, $1) }
        case (.int(let left), .double(let right)): return Double(left) == right
        case (.double(let left), .int(let right)): return left == Double(right)
        case (.bool(let left), .int(let right)): return (left ? 1 : 0) == right
        case (.int(let left), .bool(let right)): return left == (right ? 1 : 0)
        case (.bool(let left), .double(let right)): return (left ? 1.0 : 0.0) == right
        case (.double(let left), .bool(let right)): return left == (right ? 1.0 : 0.0)
        default: return a == b
        }
    }

    /// calibration.minilab_result_flags: report flags with the shown minilab
    /// file's CHART_LIGHT and AT_LIMIT flags appended, replacing those of
    /// previous when it is given.
    static func resultFlags(
        _ flags: [JSONValue], data: JSONObject, previous: JSONObject? = nil,
        xt: [CalibrationCatalogue.Control]
    ) -> [JSONValue] {
        var drop: [JSONValue] = []
        if let previous {
            drop += chartLightFlags(previous)
            drop += atLimitFlags(previous, xt: xt)
        }
        let kept = flags.filter { flag in
            !drop.contains { pythonEqual($0, flag) }
        }
        return kept + chartLightFlags(data) + atLimitFlags(data, xt: xt)
    }

    // MARK: - Scaled values and copy text

    /// calibration.minilab_scaled_value.
    static func scaledValue(
        _ controls: [CalibrationCatalogue.Control], name: String,
        full: Double, strength: Double
    ) -> Double {
        guard let control = controlMap(controls)[name],
              let lo = control.min, let hi = control.max, let step = control.step else {
            return 0.0
        }
        let inner = PythonValue.round(full * strength / step) * step
        let clamped = max(min(inner, hi), lo)
        let value = calRoundDigits(clamped, 6)
        return value == 0 ? 0.0 : value
    }

    /// calibration.minilab_control_line.
    static func controlLine(
        _ controls: [CalibrationCatalogue.Control], _ values: JSONObject, _ name: String
    ) -> String {
        let control = controlMap(controls)[name]
        let label = control?.label ?? name
        if let value = values[label] {
            return "\(label): \(PythonValue.str(value))"
        }
        if let control = control {
            return "\(label): \(fval(controls, name: name, value: .double(control.defaultValue)))"
        }
        return "\(label): -"
    }

    /// calibration._setting_text.
    static func settingText(
        _ controls: [CalibrationCatalogue.Control], _ values: JSONObject,
        _ name: String, fallback: Int
    ) -> String {
        let control = controlMap(controls)[name]
        let label = control?.label ?? name
        if let value = values[label], value != .null {
            return PythonValue.str(value)
        }
        return fval(controls, name: name, value: .int(fallback))
    }

    /// calibration._minilab_text: the clipboard text of a Minilab result.
    static func text(_ result: CalibrationResult) -> String {
        let data = result.minilab ?? JSONObject()
        let settings = data["settings"]?.objectValue ?? JSONObject()
        let inputs = data["inputs"]?.objectValue ?? JSONObject()
        let xt = result.xtControls
        let pa = result.paControls
        let xtMap = controlMap(xt)
        let nodeA = settings["node_A_density_crosstalk"]?.objectValue ?? JSONObject()
        let paValues = settings["print_adjustment"]?.objectValue ?? JSONObject()
        let nodeB = settings["node_B_density_crosstalk"]?.objectValue ?? JSONObject()
        var groups: [String] = []

        var lines = [CalibrationReportText.minilabTitleRoll]
        for name in CalibrationReportText.c41Diag {
            lines.append(controlLine(xt, nodeA, name))
        }
        let holdLabel = xtMap["hold"]?.label ?? "Hold Neutral"
        let basisLabel = xtMap["basis"]?.label ?? "Layer Basis"
        lines.append("\(holdLabel): \(settingText(xt, nodeA, "hold", fallback: 0))")
        lines.append("\(basisLabel): \(settingText(xt, nodeA, "basis", fallback: 0))")
        groups.append(lines.joined(separator: "\n"))

        let gammaValues = CalibrationGamma.rowValues(result) ?? JSONObject()
        lines = [CalibrationReportText.minilabTitlePrint]
        for control in pa {
            let label = control.label
            if let shown = gammaValues[label], shown != .null {
                lines.append("\(label): \(PythonValue.str(shown))")
            } else {
                lines.append(controlLine(pa, paValues, control.name))
            }
        }
        groups.append(lines.joined(separator: "\n"))

        let strength = self.strength(data)
        if strength > 0 {
            lines = [CalibrationReportText.minilabTitleMatrix]
            lines.append("\(holdLabel): \(settingText(xt, nodeB, "hold", fallback: 1))")
            lines.append("\(basisLabel): \(settingText(xt, nodeB, "basis", fallback: 0))")
            let full = data["matrix_full"]?.objectValue ?? JSONObject()
            for name in CalibrationReportText.c41Offd {
                guard let control = xtMap[name] else { continue }
                let label = control.label
                var raw = 0.0
                if let value = full[label], value != .null,
                   let number = try? PythonValue.float(value) {
                    raw = number
                }
                let value = scaledValue(xt, name: name, full: raw, strength: strength)
                lines.append("\(label): \(fval(xt, name: name, value: .double(value)))")
            }
            groups.append(lines.joined(separator: "\n"))
        }
        let table = PythonValue.strOr(inputs["print_cube"], "")
        groups.append("\(CalibrationReportText.minilabTableLabel): \(table)")
        return groups.joined(separator: "\n\n") + "\n"
    }

    // MARK: - Writing

    /// calibration._write_text_atomic.
    static func writeAtomic(path: String, text: String) throws {
        let parent = PyPath.parent(path)
        if !parent.isEmpty {
            do {
                try FileManager.default.createDirectory(
                    atPath: parent, withIntermediateDirectories: true)
            } catch {
                throw ServiceError.os("\(error)")
            }
        }
        let name = PyFile.name(path)
        let tempPath = PyPath.join(
            parent.isEmpty ? "." : parent,
            ".\(name).\(UUID().uuidString.lowercased()).tmp")
        let fd = tempPath.withCString { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL, 0o600) }
        if fd < 0 { throw ServiceError.posix(errno, tempPath) }
        let bytes = Array(text.utf8)
        var failed = false
        var failure: Int32 = 0
        bytes.withUnsafeBufferPointer { buffer in
            var offset = 0
            while offset < buffer.count {
                let wrote = Darwin.write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if wrote < 0 {
                    if errno == EINTR { continue }
                    failed = true
                    failure = errno
                    break
                }
                offset += wrote
            }
        }
        if Darwin.close(fd) != 0 && !failed {
            failed = true
            failure = errno
        }
        if failed {
            _ = tempPath.withCString { Darwin.unlink($0) }
            throw ServiceError.posix(Int32(failure), tempPath)
        }
        let moved = tempPath.withCString { old in
            path.withCString { new in Darwin.rename(old, new) }
        }
        if moved != 0 {
            let code = errno
            _ = tempPath.withCString { Darwin.unlink($0) }
            throw ServiceError.posix(code, path)
        }
    }

    /// calibration.write_minilab_json: json.dumps(indent=1) plus a newline.
    static func writeMinilabJSON(
        outDir: String, data: JSONObject, scanner: String = "own"
    ) throws {
        let chosen = files[scanner] != nil ? scanner : "own"
        let text = JSONCodec.encode(
            .object(data), pretty: true, indent: 1, ensureASCII: true) + "\n"
        try writeAtomic(
            path: PyPath.join(PyPath.posixPathString(outDir), files[chosen]!),
            text: text)
    }

    // MARK: - ScanCore call

    /// scancore_minilab_calibrate with the service's error mapping.
    static func call(_ request: JSONObject, cancel: StopFlag? = nil) throws -> JSONValue {
        let text = CalibrationJob.encodeRequest(.object(request))
        var out: UnsafeMutablePointer<CChar>?
        let cancelFn: sc_calibrate_cancel_fn? = cancel == nil ? nil : StopFlag.cCallback
        let code = text.withCString { requestC in
            scancore_minilab_calibrate(
                requestC, nil, nil, cancelFn, cancel?.cContext, &out)
        }
        defer {
            if let pointer = out { sc_free(UnsafeMutableRawPointer(pointer)) }
        }
        if code == Int32(SC_ERR_CALIB_CANCELLED) { throw JobCancelled() }
        if code == Int32(SC_ERR_CALIB_VERDICT) {
            throw ServiceError("SystemExit", ScanCore.lastError())
        }
        if code == Int32(SC_ERR_CALIB_EXCEPTION) {
            let message = ScanCore.lastError()
            if let newline = message.firstIndex(of: "\n") {
                let type = String(message[..<newline])
                let body = String(message[message.index(after: newline)...])
                throw ServiceError(type, body)
            }
            throw ServiceError("RuntimeError", message)
        }
        if code != Int32(SC_OK) {
            throw ScanCore.error(forStatus: code, what: "scancore_minilab_calibrate")
        }
        guard let pointer = out,
              let value = try? JSONCodec.parse(String(cString: pointer)) else {
            throw ServiceError.runtime("scancore_minilab_calibrate returned no result")
        }
        return value
    }

    // MARK: - Request fields from a report

    struct ReportFields {
        let stock: String
        let sensor: String
        let light: String
        let chart: String
        let measuredD: [JSONValue]
        let usable: [JSONValue]
    }

    /// The Minilab request's report fields: stock, sensor, light, chart file,
    /// measured_D (24 rows of three, null for a missing value) and usable.
    static func reportFields(_ report: JSONObject) throws -> ReportFields {
        let inputsRaw = try PythonValue.get(.object(report), "inputs", .null)
        let inputs: JSONValue = truthyOrEmpty(inputsRaw)
        func string(_ key: String) throws -> String {
            let raw = try PythonValue.get(inputs, key, .null)
            guard case .string(let text) = raw else { throw PythonValue.keyError(key) }
            return text
        }
        let stock = try string("stock")
        let sensor = try string("sensor")
        let light = try string("light")
        let chart = try string("chart_file")
        let patchesRaw = try PythonValue.get(.object(report), "patches", .null)
        let patches = try PythonValue.listOrEmpty(patchesRaw)
        var measuredD: [JSONValue] = []
        var usable: [JSONValue] = []
        for patch in patches {
            let container: JSONValue = patch.isTruthy ? patch : .object(JSONObject())
            let rowRaw = try PythonValue.get(container, "measured_D", .null)
            if case .array(let values) = rowRaw, values.count == 3 {
                var row: [JSONValue] = []
                for value in values {
                    switch value {
                    case .int(let number): row.append(.int(number))
                    case .double(let number): row.append(.double(number))
                    default: row.append(.null)
                    }
                }
                measuredD.append(.array(row))
            } else {
                measuredD.append(.null)
            }
            let usableRaw = try PythonValue.get(container, "usable", .null)
            usable.append(.bool(usableRaw.isTruthy))
        }
        return ReportFields(
            stock: stock, sensor: sensor, light: light, chart: chart,
            measuredD: measuredD, usable: usable)
    }

    private static func modelPackToken(_ light: String) -> String {
        light == "P:3200" ? "P3200" : light
    }

    /// The setup and model pack folders of a report's stock, sensor and light.
    static func packFolders(
        fields: ReportFields, packRoot: String, base: String
    ) -> (setup: String, model: String) {
        let setupRel = "\(fields.sensor)/\(fields.stock)/setup"
        let setupFolder = CalibrationEnv.findPackDir(
            packRoot, [setupRel], format: "filmscan.calib.setup", base: base)
        let modelRel = "\(fields.sensor)/\(fields.stock)/\(modelPackToken(fields.light))"
        let modelFolder = CalibrationEnv.findPackDir(
            packRoot, [modelRel], format: "", base: base)
        return (
            CalibrationEnv.accessPath(setupFolder, base: base),
            CalibrationEnv.accessPath(modelFolder, base: base)
        )
    }

    /// calibration.minilab_run's request: the report's fields, strength 1.0,
    /// matrix own, no full sliders.
    static func fitRequest(
        fields: ReportFields, gamma: Double, packRoot: String, base: String,
        projectRoot: String, scanner: String = "own"
    ) -> JSONObject {
        let packs = packFolders(fields: fields, packRoot: packRoot, base: base)
        var request = JSONObject()
        request["setup_pack"] = .string(packs.setup)
        request["model_pack"] = .string(packs.model)
        request["project_root"] = .string(projectRoot)
        request["stock"] = .string(fields.stock)
        request["sensor"] = .string(fields.sensor)
        request["light"] = .string(fields.light)
        request["gamma"] = .double(gamma)
        request["strength"] = .double(1.0)
        request["matrix"] = .string("own")
        request["measured_D"] = .array(fields.measuredD)
        request["usable"] = .array(fields.usable)
        request["chart"] = .string(fields.chart)
        request["scanner"] = .string(scanner)
        return request
    }

    /// The full ML result() object with `generated` inserted where ML puts it.
    static func fitResult(_ reply: JSONValue, generated: String) throws -> JSONObject {
        guard let object = reply.objectValue else {
            throw ServiceError.runtime("minilab reply is not an object")
        }
        var out = JSONObject()
        var inserted = false
        for (key, value) in object.pairs {
            if !inserted && key == "chart" {
                out["generated"] = .string(generated)
                inserted = true
            }
            out[key] = value
        }
        if !inserted { out["generated"] = .string(generated) }
        return out
    }

    // MARK: - Strength change

    /// calibration.minilab_live_strength: the result while the strength slider
    /// moves; the page scales the matrix from `matrix_full` and this value.
    static func liveStrength(_ data: JSONObject, strength: Double) -> JSONObject {
        var updated = data
        var inputs = updated["inputs"]?.objectValue ?? JSONObject()
        inputs["strength"] = .double(strength)
        updated["inputs"] = .object(inputs)
        return updated
    }

    /// calibration.minilab_with_strength: the result at a new strength,
    /// recomputing only the strength-dependent values through ScanCore's
    /// `full` request.
    static func withStrength(
        result: CalibrationResult, strength: Double,
        projectRoot: String, packRoot: String, base: String
    ) throws -> JSONObject {
        guard let data = result.minilab else {
            throw ServiceError.runtime("no minilab result")
        }
        return try dataAtStrength(
            data: data, outDir: PyPath.parent(result.reportPath),
            scanner: result.minilabScanner, strength: strength,
            xt: result.xtControls, projectRoot: projectRoot, packRoot: packRoot,
            base: base)
    }

    /// calibration._minilab_data_at_strength: one scanner's minilab data at a
    /// new strength, scaled from its matrix_full.
    static func dataAtStrength(
        data: JSONObject, outDir: String, scanner: String, strength: Double,
        xt: [CalibrationCatalogue.Control],
        projectRoot: String, packRoot: String, base: String
    ) throws -> JSONObject {
        let chosen = files[scanner] != nil ? scanner : "own"
        let reportPath = PyPath.join(outDir, "report.json")
        var reportInputs: JSONValue? = nil
        var reportGamma: JSONValue? = nil
        if let text = PyFile.readText(reportPath),
           let parsed = try? JSONCodec.parse(text) {
            let raw = try PythonValue.get(parsed, "inputs", .null)
            reportInputs = truthyOrEmpty(raw)
            reportGamma = try PythonValue.get(reportInputs!, "gamma", .null)
        }
        let inputs = data["inputs"]?.objectValue ?? JSONObject()
        var gammaRaw: JSONValue? = reportGamma
        if gammaRaw == nil || gammaRaw == .null { gammaRaw = inputs["gamma"] }
        let gamma: Double
        if let gammaRaw, gammaRaw != .null {
            gamma = try PythonValue.float(gammaRaw)
        } else {
            gamma = 0.80
        }
        guard let reportObject = PyFile.readJSONObject(reportPath) else {
            throw ServiceError.os("Cannot read report.json at \(reportPath)")
        }
        let fields = try reportFields(reportObject)
        let use = PythonValue.strOr(data["matrix_used"], "own")
        let matrixUse = use == "own" ? "own" : "off"
        let fullObj = data["matrix_full"]?.objectValue ?? JSONObject()
        let xtMap = controlMap(xt)
        var full: [JSONValue] = []
        for name in CalibrationReportText.c41Offd {
            guard let label = xtMap[name]?.label else { throw PythonValue.keyError(name) }
            let raw = fullObj[label] ?? .double(0.0)
            let number = try PythonValue.float(raw)
            full.append(.double(number))
        }
        let packs = packFolders(fields: fields, packRoot: packRoot, base: base)
        var request = JSONObject()
        request["setup_pack"] = .string(packs.setup)
        request["model_pack"] = .string(packs.model)
        request["project_root"] = .string(projectRoot)
        request["stock"] = .string(fields.stock)
        request["sensor"] = .string(fields.sensor)
        request["light"] = .string(fields.light)
        request["gamma"] = .double(gamma)
        request["strength"] = .double(strength)
        request["matrix"] = .string(matrixUse)
        request["measured_D"] = .array(fields.measuredD)
        request["usable"] = .array(fields.usable)
        request["chart"] = .string(fields.chart)
        request["full"] = .array(full)
        request["scanner"] = .string(chosen)
        let reply = try call(request)
        guard let replyObject = reply.objectValue else {
            throw ServiceError.runtime("minilab full reply is not an object")
        }
        var updated = data
        if var inputsObject = updated["inputs"]?.objectValue {
            inputsObject["strength"] = .double(strength)
            updated["inputs"] = .object(inputsObject)
        }
        if let settings = replyObject["settings"] { updated["settings"] = settings }
        if let gain = replyObject["chart_frame_gain"] { updated["chart_frame_gain"] = gain }
        updated["matrix_used"] = .string(use)
        var warnings: [String] = []
        for raw in data["warnings"]?.arrayValue ?? [] {
            let text = PythonValue.str(raw)
            if !text.hasPrefix(exposurePrefix) { warnings.append(text) }
        }
        if let reportInputs {
            let lightRaw = try PythonValue.get(reportInputs, "light", .null)
            if case .string(let light) = lightRaw {
                warnings = lightWarnings(warnings, light: light)
            }
        }
        for raw in replyObject["warnings"]?.arrayValue ?? [] {
            warnings.append(PythonValue.str(raw))
        }
        updated["warnings"] = .array(warnings.map { .string($0) })
        if let compiled = replyObject["compiled_check"] {
            updated["compiled_check"] = compiled
        }
        return updated
    }

    /// calibration.minilab_switch: switch a minilab result to scanner: the
    /// other valid file at the present strength. Rewrites that file when its
    /// stored strength differs, and session.json. Returns the new data, or nil
    /// when nothing changes.
    static func switchScanner(
        result: CalibrationResult, scanner: String,
        catalogue: CalibrationCatalogue?,
        projectRoot: String, packRoot: String, base: String
    ) throws -> JSONObject? {
        guard let data = result.minilab, files[scanner] != nil,
              scanner != result.minilabScanner else { return nil }
        let outDir = PyPath.parent(result.reportPath)
        let reportPath = PyPath.join(outDir, "report.json")
        guard let text = PyFile.readText(reportPath),
              let report = try? JSONCodec.parse(text) else { return nil }
        guard var other = try loadMinilab(
            outPath: outDir, report: report, scanner: scanner,
            catalogue: catalogue, xt: result.xtControls, pa: result.paControls)
        else { return nil }
        let strength = CalibrationMinilab.strength(data)
        if abs(CalibrationMinilab.strength(other) - strength) > 1e-9 {
            let updated = try dataAtStrength(
                data: other, outDir: outDir, scanner: scanner,
                strength: strength, xt: result.xtControls,
                projectRoot: projectRoot, packRoot: packRoot, base: base)
            try writeMinilabJSON(outDir: outDir, data: updated, scanner: scanner)
            other = updated
        }
        try CalibrationSession.writeSessionStrength(
            outDir: outDir, strength: strength, scanner: scanner)
        return other
    }
}
