import Foundation

/// Reading a calibration result into the interface's Result, with every
/// helper and settings text.
public struct CalibrationResult: Equatable, Sendable {
    public struct SettingEntry: Equatable, Sendable {
        public let label: String
        public let value: String
        public let defaultValue: String?
        public let changed: Bool
    }

    public struct PluginSettings: Equatable, Sendable {
        public let plugin: String
        public let entries: [SettingEntry]
    }

    public struct CompiledCheck: Equatable, Sendable {
        public let passed: Bool
        public let value: JSONValue
        public let limit: Double
        public let text: String
    }

    /// Roll frame pair entry (label, before, after).
    public struct RollFrame: Equatable, Sendable {
        public let label: String
        public let before: String
        public let after: String
    }

    public let route: JSONValue
    public let recommendedStage: String
    public let recommendedText: String
    public let recommendedBasis: JSONValue
    public let noImprovement: Bool
    public let settings: [PluginSettings]
    public let stageHeaders: [String]
    public let stages: [JSONObject]
    public let patchHeaders: [String]
    public let patches: [JSONObject]
    public var flags: [JSONValue]
    public let lightRanges: [JSONObject]
    public let compiledCheck: CompiledCheck
    public let caveats: [String]
    public let reportPath: String
    public let rollFrames: [RollFrame]
    public let rule: String
    public let lightCases: Int
    public let legacy: Bool
    public var colourMatrix: JSONObject?
    public var colourMatrixScanner: String
    public let colourMatrixTables: [JSONObject]
    public var colourMatrixUnavailable: String?
    public var colourMatrixStrengthValue: Double
    public let reportSettings: JSONObject
    public let fittedGamma: Double
    public let fittedGains: [Double]
    public var gradeGamma: Double?
    /// The shipped C-41 DCTL controls the colour matrix and Gamma-link helpers read.
    public let xtControls: [CalibrationCatalogue.Control]
    public let paControls: [CalibrationCatalogue.Control]
    /// Set after the result is read.
    public var lightToken: String? = nil

    public var recommended: JSONObject {
        var out = JSONObject()
        out["name"] = .string(recommendedStage)
        out["text"] = .string(recommendedText)
        out["basis_label"] = recommendedBasis
        return out
    }

    public var stage: String { recommendedStage }
    public var stageText: String { recommendedText }
    public var report: String { reportPath }
    public var lightRange: [JSONObject] { lightRanges }
    public var stageRows: [JSONObject] { stages }
    public var patchRows: [JSONObject] { patches }

    /// The Result fields in read order for field-by-field tests.
    var jsonValue: JSONValue {
        var out = JSONObject()
        out["route"] = route
        out["recommended_stage"] = .string(recommendedStage)
        out["recommended_text"] = .string(recommendedText)
        out["recommended_basis"] = recommendedBasis
        out["no_improvement"] = .bool(noImprovement)
        out["settings"] = .array(settings.map { group in
            .array([
                .string(group.plugin),
                .array(group.entries.map { entry in
                    .array([
                        .string(entry.label),
                        .string(entry.value),
                        entry.defaultValue.map { .string($0) } ?? .null,
                        .bool(entry.changed),
                    ])
                }),
            ])
        })
        out["stage_headers"] = .array(stageHeaders.map { .string($0) })
        out["stages"] = .array(stages.map { .object($0) })
        out["patch_headers"] = .array(patchHeaders.map { .string($0) })
        out["patches"] = .array(patches.map { .object($0) })
        out["flags"] = .array(flags)
        out["light_ranges"] = .array(lightRanges.map { .object($0) })
        var compiled = JSONObject()
        compiled["passed"] = .bool(compiledCheck.passed)
        compiled["value"] = compiledCheck.value
        compiled["limit"] = .double(compiledCheck.limit)
        compiled["text"] = .string(compiledCheck.text)
        out["compiled_check"] = .object(compiled)
        out["caveats"] = .array(caveats.map { .string($0) })
        out["report_path"] = .string(reportPath)
        out["roll_frames"] = .array(rollFrames.map { frame in
            .array([.string(frame.label), .string(frame.before), .string(frame.after)])
        })
        out["rule"] = .string(rule)
        out["light_cases"] = .int(lightCases)
        out["legacy"] = .bool(legacy)
        out["colour_matrix"] = colourMatrix.map { .object($0) } ?? .null
        out["colour_matrix_scanner"] = .string(colourMatrixScanner)
        out["colour_matrix_tables"] = .array(colourMatrixTables.map { .object($0) })
        out["colour_matrix_unavailable"] = colourMatrixUnavailable.map { .string($0) } ?? .null
        out["colour_matrix_strength_value"] = .double(colourMatrixStrengthValue)
        return .object(out)
    }
}

public enum CalibrationSettingsText {
    static func pluginTitle(_ plugin: String) -> String {
        plugin.hasSuffix(".dctl") ? String(plugin.dropLast(5)) : plugin
    }

    public static func text(_ result: CalibrationResult, defaults: Bool = false) -> String {
        if result.legacy { return "" }
        if result.route == .string("c41") {
            return CalibrationColourMatrix.text(result)
        }
        let order = result.route == .string("c41")
            ? ["Print Adjustment", "Density Crosstalk"]
            : ["Printer Lights ADX", "Density Crosstalk ADX16"]
        let titled = result.settings.map { (pluginTitle($0.plugin), $0.entries) }
        var ordered: [(String, [CalibrationResult.SettingEntry])] = []
        for title in order {
            ordered.append(contentsOf: titled.filter { $0.0 == title })
        }
        ordered.append(contentsOf: titled.filter { !order.contains($0.0) })
        let gammaValues = defaults ? nil : CalibrationGamma.rowValues(result)
        var blocks: [String] = []
        for (title, entries) in ordered {
            var lines = [title]
            for entry in entries {
                var shown = defaults ? entry.defaultValue : entry.value
                if let gammaValues = gammaValues,
                   let override = gammaValues[entry.label], override != .null {
                    shown = PythonValue.str(override)
                }
                guard let shown else { continue }
                lines.append("\(entry.label): \(shown)")
            }
            blocks.append(lines.joined(separator: "\n"))
        }
        if blocks.isEmpty { return "" }
        return blocks.joined(separator: "\n\n") + "\n"
    }
}

/// The public entry point.
public enum CalibrationResultReader {
    public static func read(
        outDir: String,
        catalogue: CalibrationCatalogue,
        packRoot: String? = nil
    ) throws -> CalibrationResult {
        let outPath = PyPath.posixPathString(outDir)
        let reportPath = PyPath.join(outPath, "report.json")
        let report = try readReportJSON(reportPath)
        return try read(report: report, outPath: outPath, catalogue: catalogue,
                        packRoot: packRoot ?? CalibrationRouteSetup.defaultPackRoot())
    }

    private static func readReportJSON(_ path: String) throws -> JSONValue {
        var info = stat()
        if path.withCString({ stat($0, &info) }) != 0 {
            throw ServiceError.posix(errno, path)
        }
        if (info.st_mode & S_IFMT) == S_IFDIR {
            throw ServiceError.posix(EISDIR, path)
        }
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            throw ServiceError.os("\(error)")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ServiceError("UnicodeDecodeError",
                               "'utf-8' codec can't decode: invalid UTF-8")
        }
        do {
            return try JSONCodec.parse(text)
        } catch let error as JSONParseError {
            throw ServiceError("JSONDecodeError", error.message)
        }
    }

    // MARK: - Controls

    struct ControlTable {
        let ordered: [(String, CalibrationCatalogue.Control)]
        let byName: [String: CalibrationCatalogue.Control]

        init(_ controls: [CalibrationCatalogue.Control]) {
            var pairs: [(String, CalibrationCatalogue.Control)] = []
            var map: [String: CalibrationCatalogue.Control] = [:]
            for control in controls {
                pairs.append((control.name, control))
                map[control.name] = control
            }
            ordered = pairs
            byName = map
        }
    }

    struct ReadPlugin {
        let key: String
        let plugin: String
        let controls: [CalibrationCatalogue.Control]
    }

    /// `{**first, **second}`: second's values replace equal names in place.
    private static func mergeControls(
        _ first: [CalibrationCatalogue.Control],
        _ second: [CalibrationCatalogue.Control]
    ) -> [CalibrationCatalogue.Control] {
        var out = first
        var index: [String: Int] = [:]
        for (position, control) in out.enumerated() { index[control.name] = position }
        for control in second {
            if let position = index[control.name] {
                out[position] = control
            } else {
                index[control.name] = out.count
                out.append(control)
            }
        }
        return out
    }

    static func routeControls(
        route: JSONValue, settingsRaw: JSONValue, catalogue: CalibrationCatalogue
    ) throws -> (ControlTable, [ReadPlugin]) {
        if route == .string("c41") {
            let xt = catalogue.parseDctl(route: "c41", key: "density_crosstalk")
            let pa = catalogue.parseDctl(route: "c41", key: "print_adjustment")
            let plugins = [
                ReadPlugin(key: "density_crosstalk", plugin: "Density Crosstalk.dctl", controls: xt),
                ReadPlugin(key: "print_adjustment", plugin: "Print Adjustment.dctl", controls: pa),
            ]
            var selected: [ReadPlugin] = []
            for plugin in plugins
            where try PythonValue.contains(plugin.key, settingsRaw) {
                selected.append(plugin)
            }
            if selected.isEmpty { selected = plugins }
            return (ControlTable(mergeControls(xt, pa)), selected)
        }
        if route == .string("ecn2") {
            let pl = catalogue.parseDctl(route: "ecn2", key: "printer_lights")
            let xtFile = catalogue.dctlFile(route: "ecn2", key: "density_crosstalk")
            let xtExists = xtFile.map { PyPath.isRegularFile(catalogue.path($0.path)) } ?? false
            let xt = xtExists ? catalogue.parseDctl(route: "ecn2", key: "density_crosstalk") : []
            var xtMap: [String: CalibrationCatalogue.Control] = [:]
            for control in xt { xtMap[control.name] = control }
            var combined = pl
            var index: [String: Int] = [:]
            for (position, control) in combined.enumerated() { index[control.name] = position }
            for name in ["cRR", "cGG", "cBB", "cRG", "cRB", "cGR", "cGB", "cBR", "cBG"] {
                guard let control = xtMap[name] else { continue }
                if let position = index[name] {
                    combined[position] = control
                } else {
                    index[name] = combined.count
                    combined.append(control)
                }
            }
            let plugins = [
                ReadPlugin(key: "density_crosstalk", plugin: "Density Crosstalk ADX16.dctl", controls: xt),
                ReadPlugin(key: "printer_lights", plugin: "Printer Lights ADX.dctl", controls: pl),
            ]
            var selected: [ReadPlugin] = []
            for plugin in plugins
            where try PythonValue.contains(plugin.key, settingsRaw) {
                selected.append(plugin)
            }
            if selected.isEmpty { selected = plugins }
            return (ControlTable(combined), selected)
        }
        let keys = try PythonValue.listOrEmpty(settingsRaw)
        let plugins = keys.map { key in
            ReadPlugin(key: PythonValue.str(key), plugin: PythonValue.str(key), controls: [])
        }
        return (ControlTable([]), plugins)
    }

    // MARK: - Settings groups

    /// colorchecker_calibration.fval (exceptions
    /// map to Python str(value)).
    static func fval(
        _ controls: [String: CalibrationCatalogue.Control], name: String, value: JSONValue
    ) -> String {
        if value == .null { return "-" }
        guard let control = controls[name] else { return PythonValue.str(value) }
        return PythonValue.fval(
            ids: control.ids, labels: control.labels, type: control.type,
            step: control.step, value: value) ?? PythonValue.str(value)
    }

    static func settingsGroups(
        _ settingsRaw: JSONValue, _ plugins: [ReadPlugin]
    ) throws -> [CalibrationResult.PluginSettings] {
        guard case .object(let settingsObject) = settingsRaw else {
            throw PythonValue.attributeError(settingsRaw, "get")
        }
        var groups: [CalibrationResult.PluginSettings] = []
        for plugin in plugins {
            let rawValues = settingsObject[plugin.key] ?? .null
            let values: JSONValue = rawValues.isTruthy ? rawValues : .object(JSONObject())
            var entries: [CalibrationResult.SettingEntry] = []
            var seen = Set<String>()
            let table = ControlTable(plugin.controls)
            for control in plugin.controls {
                let label = control.label
                seen.insert(label)
                let defaultText = fval(table.byName, name: control.name,
                                       value: .double(control.defaultValue))
                var valueText: String
                if try PythonValue.contains(label, values) {
                    let looked = try PythonValue.get(values, label)
                    valueText = PythonValue.str(looked)
                } else {
                    valueText = defaultText
                }
                let changed = valueText != defaultText
                entries.append(CalibrationResult.SettingEntry(
                    label: label, value: valueText, defaultValue: defaultText, changed: changed))
            }
            guard case .object(let valuesObject) = values else {
                throw PythonValue.attributeError(values, "items")
            }
            for (label, value) in valuesObject.pairs where !seen.contains(label) {
                entries.append(CalibrationResult.SettingEntry(
                    label: label, value: PythonValue.str(value), defaultValue: nil, changed: false))
            }
            groups.append(CalibrationResult.PluginSettings(plugin: plugin.plugin, entries: entries))
        }
        return groups
    }

    // MARK: - Stage and patch rows

    /// colorchecker_calibration.f2.
    static func f2(_ value: JSONValue, _ digits: Int = 2) throws -> String {
        switch value {
        case .null:
            return "-"
        case .bool(let flag):
            return PythonValue.formatFixed(flag ? 1.0 : 0.0, digits)
        case .int(let number):
            return PythonValue.formatFixed(Double(number), digits)
        case .double(let number):
            return number.isFinite ? PythonValue.formatFixed(number, digits) : "-"
        case .string, .object:
            throw ServiceError.typeError(
                "ufunc 'isfinite' not supported for the input types, and the inputs could not be safely coerced to any supported types according to the casting rule ''safe''")
        case .array(let items):
            if items.isEmpty {
                throw ServiceError.value(
                    "The truth value of an empty array is ambiguous. Use `array.size > 0` to check that an array is not empty.")
            }
            if items.count > 1 {
                throw ServiceError.value(
                    "The truth value of an array with more than one element is ambiguous. Use a.any() or a.all()")
            }
            switch items[0] {
            case .bool, .int, .double: break
            default:
                throw ServiceError.typeError(
                    "ufunc 'isfinite' not supported for the input types, and the inputs could not be safely coerced to any supported types according to the casting rule ''safe''")
            }
            throw ServiceError.typeError("must be real number, not list")
        }
    }

    static func usableFlags(_ patchesRaw: JSONValue) throws -> [Bool] {
        var flags: [Bool] = []
        for raw in try PythonValue.listOrEmpty(patchesRaw) {
            guard case .object(let patch) = raw else {
                flags.append(false)
                continue
            }
            if patch.contains("usable") {
                flags.append((patch["usable"] ?? .null).isTruthy)
            } else {
                let flagValues = try PythonValue.listOrEmpty(patch["flags"] ?? .null)
                var marks = Set<String>()
                for flag in flagValues { marks.insert(PythonValue.str(flag).uppercased()) }
                flags.append(!marks.contains("EXCLUDED") && !marks.contains("NO_DATA"))
            }
        }
        return flags
    }

    /// Python `\d+` with `int()`: Unicode decimal digits, saturated so an
    /// oversized number never traps.
    private static func greysNumber(
        _ scalars: [Unicode.Scalar], _ start: Int
    ) -> (Int, Int)? {
        var index = start
        var value = 0
        while index < scalars.count,
              scalars[index].properties.generalCategory == .decimalNumber {
            let digit = Character(String(scalars[index])).wholeNumberValue ?? 0
            if value <= 900_000_000_000_000_000 {
                value = value * 10 + digit
            }
            index += 1
        }
        guard index > start else { return nil }
        return (value, index)
    }

    /// Python re.search(r"greys\s+(\d+)\s*-\s*(\d+)", text): the leftmost match.
    private static func greysRange(_ scalars: [Unicode.Scalar]) -> (Int, Int)? {
        let word: [Unicode.Scalar] = ["g", "r", "e", "y", "s"]
        var start = 0
        while start + word.count <= scalars.count {
            if Array(scalars[start..<(start + word.count)]) == word {
                var index = start + word.count
                let spacesStart = index
                while index < scalars.count, PyText.isWhitespace(scalars[index]) { index += 1 }
                if index > spacesStart,
                   let (low, afterLow) = greysNumber(scalars, index) {
                    var cursor = afterLow
                    while cursor < scalars.count, PyText.isWhitespace(scalars[cursor]) {
                        cursor += 1
                    }
                    if cursor < scalars.count, scalars[cursor] == "-" {
                        cursor += 1
                        while cursor < scalars.count,
                              PyText.isWhitespace(scalars[cursor]) { cursor += 1 }
                        if let (high, _) = greysNumber(scalars, cursor) {
                            return (low, high)
                        }
                    }
                }
            }
            start += 1
        }
        return nil
    }

    static func stagePatches(_ stage: JSONValue, _ usableFlags: [Bool]) throws -> Int {
        let rawText = try PythonValue.get(stage, "text", .null)
        let text = rawText.isTruthy ? PythonValue.str(rawText).lowercased() : ""
        if text.contains("greys") {
            if let (low, high) = greysRange(Array(text.unicodeScalars)) {
                // Python `range(low - 1, high)` with list indexing.
                let start = low - 1
                if start < high {
                    var count = 0
                    var index = start
                    while index < 0 && index < high {
                        if index >= -usableFlags.count {
                            if usableFlags[usableFlags.count + index] { count += 1 }
                        } else {
                            throw ServiceError("IndexError", "list index out of range")
                        }
                        index += 1
                    }
                    let upper = min(high, usableFlags.count)
                    while index < upper {
                        if index >= 0 && usableFlags[index] { count += 1 }
                        index += 1
                    }
                    return count
                }
                return 0
            }
            var count = 0
            for index in 18..<24 where index < usableFlags.count && usableFlags[index] {
                count += 1
            }
            return count
        }
        return usableFlags.filter { $0 }.count
    }

    static func stageRow(
        _ stageValue: JSONValue, route: JSONValue, crosstalk: Bool,
        controls: ControlTable, recName: String, usableFlags: [Bool]
    ) throws -> JSONObject {
        var row = try PythonValue.dict(stageValue)
        let inRaw = try PythonValue.get(stageValue, "in", .null)
        let block: JSONValue = inRaw.isTruthy ? inRaw : .object(JSONObject())
        if row["patches"] == nil || row["patches"] == .null {
            row["patches"] = .int(try stagePatches(stageValue, usableFlags))
        }
        let atLimit = try PythonValue.listOrEmpty(try PythonValue.get(stageValue, "at_limit", .null))
        var limitTexts: [String] = []
        for name in atLimit {
            if let text = name.stringValue {
                if let control = controls.byName[text] {
                    limitTexts.append(control.label)
                } else {
                    limitTexts.append(text)
                }
            } else {
                if case .array = name {
                    throw ServiceError.typeError("unhashable type: 'list'")
                }
                if case .object = name {
                    throw ServiceError.typeError("unhashable type: 'dict'")
                }
                limitTexts.append(PythonValue.str(name))
            }
        }
        let atLimitText = limitTexts.joined(separator: ", ")
        func get(_ value: JSONValue, _ key: String, _ fallback: JSONValue = .null) throws -> JSONValue {
            try PythonValue.get(value, key, fallback)
        }
        var cells: [String] = []
        if route == .string("c41") {
            cells = [
                PythonValue.str(try PythonValue.get(stageValue, "basis_label", .null)),
                PythonValue.str(try PythonValue.get(stageValue, "n_params", .null)),
                PythonValue.str(try PythonValue.get(stageValue, "text", .null)),
                try f2(get(block, "mean")),
                try f2(get(block, "colours")),
                try f2(get(block, "greys")),
                "\(try f2(get(block, "max"))) (\(PythonValue.str(try get(block, "max_patch"))))",
                try f2(get(stageValue, "rms_density"), 3),
                try f2(get(stageValue, "rms_density_before"), 3),
                PythonValue.str(try PythonValue.get(stageValue, "n_outside", .null)),
                try f2(get(stageValue, "loo_mean")),
                try f2(get(stageValue, "loo_colours")),
                try f2(get(stageValue, "loo_greys")),
            ]
        } else if route == .string("ecn2") {
            if crosstalk {
                cells.append(PythonValue.str(try PythonValue.get(stageValue, "basis_label", .null)))
            }
            cells += [
                PythonValue.str(try PythonValue.get(stageValue, "n_params", .null)),
                PythonValue.str(try PythonValue.get(stageValue, "text", .null)),
                try f2(get(block, "mean")),
                try f2(get(block, "colours")),
                try f2(get(block, "greys")),
                "\(try f2(get(block, "max"))) (\(PythonValue.str(try get(block, "max_patch"))))",
                try f2(get(stageValue, "rms_density"), 3),
                try f2(get(stageValue, "loo_mean")),
                try f2(get(stageValue, "loo_colours")),
                try f2(get(stageValue, "loo_greys")),
            ]
        } else {
            cells = [PythonValue.str(try PythonValue.get(stageValue, "text", .string("")))]
        }
        let eligible = try PythonValue.get(stageValue, "eligible", .bool(true)).isTruthy
        var display = PythonValue.str(try PythonValue.get(stageValue, "name", .string("")))
        if !eligible { display += " (not eligible: underdetermined)" }
        row["cells"] = .array(([display] + cells + [atLimitText]).map { .string($0) })
        let stageName = try PythonValue.get(stageValue, "name", .null)
        row["recommended"] = .bool(stageName == .string(recName))
        row["eligible"] = .bool(eligible)
        row["at_limit_text"] = .string(atLimitText)
        let valuesRaw = try PythonValue.get(stageValue, "values", .null)
        let values: JSONValue = valuesRaw.isTruthy ? valuesRaw : .object(JSONObject())
        guard case .object(let valuesObject) = values else {
            throw PythonValue.attributeError(values, "items")
        }
        var formatted = JSONObject()
        for (name, value) in valuesObject.pairs {
            formatted[name] = .string(fval(controls.byName, name: name, value: value))
        }
        row["formatted_values"] = .object(formatted)
        return row
    }

    static func v3(_ values: JSONValue) throws -> String {
        if values == .null { return "-" }
        let items: [JSONValue]
        do {
            items = try PythonValue.list(values)
        } catch let error as ServiceError where error.type == "TypeError" {
            return try f2(values, 3)
        }
        var parts: [String] = []
        do {
            for item in items {
                parts.append(try f2(item, 3))
            }
        } catch let error as ServiceError where error.type == "TypeError" {
            return try f2(values, 3)
        }
        return parts.joined(separator: " ")
    }

    static func patchRow(_ patchValue: JSONValue, route: JSONValue) throws -> JSONObject {
        var row = try PythonValue.dict(patchValue)
        let flagsRaw = try PythonValue.get(patchValue, "flags", .null)
        var flagItems: [JSONValue] = []
        if flagsRaw.isTruthy {
            switch flagsRaw {
            case .array(let items):
                flagItems = items
            case .string(let text):
                flagItems = text.unicodeScalars.map { .string(String($0)) }
            case .object(let object):
                flagItems = object.keys.map { .string($0) }
            default:
                throw ServiceError.typeError("can only join an iterable")
            }
        }
        var flagStrings: [String] = []
        for (index, flag) in flagItems.enumerated() {
            guard case .string(let text) = flag else {
                throw ServiceError.typeError(
                    "sequence item \(index): expected str instance, \(PythonValue.typeName(flag)) found")
            }
            flagStrings.append(text)
        }
        let flags = flagStrings.joined(separator: " ")
        func get(_ key: String, _ fallback: JSONValue = .null) throws -> JSONValue {
            try PythonValue.get(patchValue, key, fallback)
        }
        var cells: [String] = []
        if route == .string("c41") {
            cells = [
                PythonValue.str(try PythonValue.get(patchValue, "number", .null)),
                PythonValue.str(try PythonValue.get(patchValue, "name", .null)),
                try v3(get("measured_D")),
                try v3(get("target_D")),
                try v3(get("target_master_D")),
                try v3(get("corrected_D")),
                try v3(get("residual_D")),
                try v3(get("residual_before_D")),
                try f2(get("de_s0")),
                try f2(get("de_rec")),
                try f2(get("de_loo")),
                flags,
            ]
        } else if route == .string("ecn2") {
            cells = [
                PythonValue.str(try PythonValue.get(patchValue, "number", .null)),
                PythonValue.str(try PythonValue.get(patchValue, "name", .null)),
                try v3(get("measured_APD")),
                try v3(get("target_APD")),
                try v3(get("target_node_APD")),
                try v3(get("corrected_APD")),
                try v3(get("residual_D")),
                try f2(get("de_s0")),
                try f2(get("de_rec")),
                try f2(get("de_loo")),
                flags,
            ]
        } else {
            cells = [
                PythonValue.str(try PythonValue.get(patchValue, "number", .null)),
                PythonValue.str(try PythonValue.get(patchValue, "name", .null)),
                flags,
            ]
        }
        row["cells"] = .array(cells.map { .string($0) })
        return row
    }

    static func lightRanges(
        _ report: JSONValue, controls: ControlTable
    ) throws -> [JSONObject] {
        let bracketRaw = try PythonValue.get(report, "bracket", .null)
        let bracket: JSONValue = bracketRaw.isTruthy ? bracketRaw : .object(JSONObject())
        let slidersRaw = try PythonValue.get(bracket, "recommended_sliders", .null)
        let sliders: JSONValue = slidersRaw.isTruthy ? slidersRaw : .object(JSONObject())
        guard case .object(let sliderObject) = sliders else {
            throw PythonValue.attributeError(sliders, "items")
        }
        var out: [JSONObject] = []
        for (name, valuesRaw) in sliderObject.pairs {
            let values: JSONValue = valuesRaw.isTruthy ? valuesRaw : .object(JSONObject())
            let label = controls.byName[name]?.label ?? name
            let central = try PythonValue.get(values, "central")
            let low = try PythonValue.get(values, "min")
            let high = try PythonValue.get(values, "max")
            let spread = try PythonValue.get(values, "spread")
            var row = JSONObject()
            row["control"] = .string(name)
            row["label"] = .string("\(label) (\(name))")
            row["control_label"] = .string(label)
            row["central"] = .string(fval(controls.byName, name: name, value: central))
            row["min"] = .string(fval(controls.byName, name: name, value: low))
            row["max"] = .string(fval(controls.byName, name: name, value: high))
            row["spread"] = .string(try f2(spread, 3))
            row["central_value"] = central
            row["min_value"] = low
            row["max_value"] = high
            row["spread_value"] = spread
            out.append(row)
        }
        return out
    }

    /// route_c41.py/route_ecn2.py
    /// stage_headers (the same words; the HTML report renders the At limit
    /// column in the same table).
    static func stageHeaderList(
        route: String, crosstalk: Bool, held: String
    ) -> [String] {
        if route == "c41" {
            return [
                "Stage", "Layer Basis", "Params", "Fit", "Mean dE", "Colours",
                "Greys", "Max (patch)",
                "RMS density residual after node 2's clamp (D)",
                "RMS density residual before the clamp (D)",
                "Values outside [0, 1] before the clamp",
                "Mean " + held, "Colours " + held, "Greys " + held, "At limit",
            ]
        }
        if route == "ecn2" {
            var headers = ["Stage"]
            if crosstalk { headers.append("Layer Basis") }
            headers += [
                "Params", "Fit", "Mean dE", "Colours", "Greys", "Max (patch)",
                "RMS printing-density residual (D)",
                "Mean " + held, "Colours " + held, "Greys " + held, "At limit",
            ]
            return headers
        }
        return ["Stage", "Text", "At limit"]
    }

    static func stageHeaders(
        route: JSONValue, crosstalk: Bool, held: String
    ) -> [String] {
        guard case .string(let name) = route else { return ["Stage", "Text", "At limit"] }
        return stageHeaderList(route: name, crosstalk: crosstalk, held: held)
    }

    static func patchHeaders(route: JSONValue, recName: String, held: String) -> [String] {
        if route == .string("c41") {
            return [
                "#", "Patch", "Measured Status M D (R G B)",
                "Target Status M D (R G B)",
                "Target through master D (R G B)",
                "Corrected D (\(recName), R G B)",
                "Residual D after the clamp (corrected - target through master)",
                "Residual D before the clamp",
                "dE before (S0)", "dE after (\(recName))", "dE " + held,
                "Flags",
            ]
        }
        if route == .string("ecn2") {
            return [
                "#", "Patch", "Measured APD (R G B)", "Target APD (R G B)",
                "Target through the node APD (R G B)",
                "Corrected APD (\(recName), R G B)",
                "Residual D (corrected - target through the node)",
                "dE before (S0)", "dE after (\(recName))", "dE " + held,
                "Flags",
            ]
        }
        return ["#", "Patch", "Flags"]
    }

    /// route_c41.py/route_ecn2.py CAVEATS: the
    /// same engine texts, selected by route and crosstalk.
    static func caveatList(
        route: String, crosstalk: Bool, c41: [String], ecn2: [String], xt: [String]
    ) -> [String] {
        if route == "c41" { return c41 }
        if route == "ecn2" { return crosstalk ? ecn2 + xt : ecn2 }
        return []
    }

    private static func caveats(
        route: JSONValue, inputs: JSONValue, settingsRaw: JSONValue, crosstalk: Bool,
        catalogue: CalibrationCatalogue
    ) throws -> [String] {
        guard case .string(let routeName) = route else { return [] }
        let lists = (
            c41: catalogue.report.caveatsC41, ecn2: catalogue.report.caveatsECN2,
            xt: catalogue.report.caveatsECN2Crosstalk)
        if routeName == "c41" {
            return caveatList(
                route: routeName, crosstalk: crosstalk, c41: lists.c41,
                ecn2: lists.ecn2, xt: lists.xt)
        }
        if routeName != "ecn2" {
            return caveatList(
                route: routeName, crosstalk: crosstalk, c41: lists.c41,
                ecn2: lists.ecn2, xt: lists.xt)
        }
        var addCrosstalk = crosstalk
        if !addCrosstalk {
            addCrosstalk = (try PythonValue.get(inputs, "crosstalk", .null)).isTruthy
            if !addCrosstalk {
                addCrosstalk = try PythonValue.contains("density_crosstalk", settingsRaw)
            }
        }
        return caveatList(
            route: routeName, crosstalk: addCrosstalk, c41: lists.c41,
            ecn2: lists.ecn2, xt: lists.xt)
    }

    private static func pathString(_ value: JSONValue) throws -> String {
        guard case .string(let text) = value else {
            throw ServiceError.typeError(
                "argument should be a str or an os.PathLike object where __fspath__ returns a str, not '\(PythonValue.typeName(value))'")
        }
        return text
    }

    static func rollFramePairs(_ files: JSONValue) throws -> [CalibrationResult.RollFrame] {
        let items = try PythonValue.listOrEmpty(files)
        var pairs: [CalibrationResult.RollFrame] = []
        if items.count < 2 { return pairs }
        var index = 0
        while index < items.count - 1 {
            let before = PyPath.posixPathString(try pathString(items[index]))
            let after = PyPath.posixPathString(try pathString(items[index + 1]))
            var stem = PyPath.stem(before)
            if stem.hasSuffix("_before") { stem = String(stem.dropLast(7)) }
            pairs.append(CalibrationResult.RollFrame(
                label: stem + ".exr", before: before, after: after))
            index += 2
        }
        return pairs
    }

    private static func compareValue(_ value: JSONValue, limit: Double) throws -> Bool {
        switch value {
        case .bool(let flag):
            return (flag ? 1.0 : 0.0) <= limit
        case .int(let number):
            return Double(number) <= limit
        case .double(let number):
            return number <= limit
        default:
            throw ServiceError.typeError(
                "'<=' not supported between instances of '\(PythonValue.typeName(value))' and 'float'")
        }
    }

    // MARK: - Result reading

    static func read(
        report: JSONValue, outPath: String, catalogue: CalibrationCatalogue, packRoot: String
    ) throws -> CalibrationResult {
        let inputsRaw = try PythonValue.get(report, "inputs", .null)
        let inputs: JSONValue = inputsRaw.isTruthy ? inputsRaw : .object(JSONObject())
        let settingsInput = try PythonValue.get(report, "settings", .null)
        let settingsRaw: JSONValue = settingsInput.isTruthy ? settingsInput : .object(JSONObject())
        var route = try PythonValue.get(inputs, "route", .null)
        if !route.isTruthy {
            if try PythonValue.contains("print_adjustment", settingsRaw) {
                route = .string("c41")
            } else if try PythonValue.contains("printer_lights", settingsRaw) {
                route = .string("ecn2")
            } else {
                route = .string("c41")
            }
        }
        let stagesRaw = try PythonValue.get(report, "stages", .null)
        let inputMethod = try PythonValue.get(inputs, "method", .null)
        var legacy = route == .string("c41") && inputMethod != .string("greys")
        if route == .string("ecn2") {
            let hasGreyLift = try PythonValue.contains("grey_lift", inputs)
            legacy = legacy || !hasGreyLift
        }
        let stagesList = try PythonValue.listOrEmpty(stagesRaw)
        var crosstalk = false
        if route == .string("ecn2") {
            if try PythonValue.contains("density_crosstalk", settingsRaw) {
                crosstalk = true
            } else if (try PythonValue.get(inputs, "crosstalk", .null)).isTruthy {
                crosstalk = true
            } else {
                for stage in try PythonValue.listOrEmpty(stagesRaw) {
                    let container: JSONValue = stage.isTruthy ? stage : .object(JSONObject())
                    if try PythonValue.contains("basis_label", container) {
                        crosstalk = true
                        break
                    }
                }
            }
        }
        let xtControls: [CalibrationCatalogue.Control] = route == .string("c41")
            ? catalogue.parseDctl(route: "c41", key: "density_crosstalk") : []
        let paControls: [CalibrationCatalogue.Control] = route == .string("c41")
            ? catalogue.parseDctl(route: "c41", key: "print_adjustment") : []
        let session = CalibrationSession.readSessionFile(outDir: outPath)
        let flagsRaw = try PythonValue.get(report, "flags", .null)
        var flags = try PythonValue.listOrEmpty(flagsRaw)
        var tables: [JSONObject] = []
        var scanner = "own"
        var matrixData: JSONObject? = nil
        var unavailable: String? = nil
        var strength = 1.0
        if !legacy && route == .string("c41") {
            let state = try resultMatrixState(
                outPath: outPath, report: report, inputs: inputs, session: session,
                flags: flags, catalogue: catalogue, xt: xtControls, pa: paControls)
            tables = state.tables
            scanner = state.scanner
            matrixData = state.data
            unavailable = state.unavailable
            strength = state.strength
        }
        if let matrixData {
            flags = CalibrationColourMatrix.resultFlags(flags, data: matrixData, xt: xtControls)
        }
        let fittedGamma = try CalibrationGamma.reportGamma(report, pa: paControls)
        let fittedGains = try CalibrationGamma.reportGains(report, pa: paControls)
        var gradeGamma: Double? = nil
        if route == .string("c41") && !legacy {
            let saved = CalibrationGamma.valid(
                session["grade_gamma"], pa: paControls)
            if let saved = saved, abs(saved - fittedGamma) > 1e-9 {
                gradeGamma = saved
            }
        }
        let (controls, plugins) = try routeControls(
            route: route, settingsRaw: settingsRaw, catalogue: catalogue)
        let groups = try settingsGroups(settingsRaw, plugins)
        let recRaw = try PythonValue.get(report, "recommended", .null)
        let rec: JSONValue = recRaw.isTruthy ? recRaw : .object(JSONObject())
        let recName = PythonValue.str(try PythonValue.get(rec, "name", .string("")))
        let recText = PythonValue.str(try PythonValue.get(rec, "text", .string("")))
        let recBasis = try PythonValue.get(rec, "basis_label", .null)
        var noImprovement = recName == "S0"
        if !noImprovement {
            for flag in flags {
                if case .object(let object) = flag,
                   object["flag"] == .string("NO_SUPPORTED_IMPROVEMENT") {
                    noImprovement = true
                    break
                }
            }
        }
        let patchesRaw = try PythonValue.get(report, "patches", .null)
        let usableFlags = try usableFlags(patchesRaw)
        var stageRows: [JSONObject] = []
        for stage in stagesList {
            stageRows.append(try stageRow(
                stage, route: route, crosstalk: crosstalk, controls: controls,
                recName: recName, usableFlags: usableFlags))
        }
        let setup = CalibrationRouteSetup.build(
            route: route, inputs: inputs, catalogue: catalogue, packRoot: packRoot)
        let colours = try CalibrationRouteSetup.compute(
            report: report, routeName: route, setup: setup, catalogue: catalogue)
        let patchList = try PythonValue.listOrEmpty(patchesRaw)
        var patchRows: [JSONObject] = []
        for (index, raw) in patchList.enumerated() {
            var row = try patchRow(raw, route: route)
            let colour = index < colours.count
                ? colours[index] : CalibrationRouteSetup.Colours()
            row["before"] = colour.beforeJSON
            row["target"] = colour.targetJSON
            row["after"] = colour.afterJSON
            patchRows.append(row)
        }
        let ranges = try lightRanges(report, controls: controls)
        let lightRaw = try PythonValue.get(report, "light", .null)
        let light: JSONValue = lightRaw.isTruthy ? lightRaw : .object(JSONObject())
        var lightList: [JSONValue]? = nil
        if case .object(let lightObject) = light, let cases = lightObject["cases"]?.arrayValue {
            lightList = cases
        }
        if lightList == nil {
            let bracketRaw = try PythonValue.get(report, "bracket", .null)
            let bracket: JSONValue = bracketRaw.isTruthy ? bracketRaw : .object(JSONObject())
            if case .object(let bracketObject) = bracket,
               let cases = bracketObject["cases"]?.arrayValue {
                lightList = cases
            }
        }
        let lightCases = lightList?.count ?? 0
        let compiledRaw = try PythonValue.get(report, "compiled_check", .null)
        let compiled: JSONValue = compiledRaw.isTruthy ? compiledRaw : .object(JSONObject())
        var compiledValue = try PythonValue.get(compiled, "max_dk", .null)
        let limit = catalogue.report.compiledTolerance
        if let matrixData,
           let compiledCheck = matrixData["compiled_check"] {
            let miniRaw = try PythonValue.get(compiledCheck, "max_dk", .null)
            if let miniNum = CalibrationGamma.finiteNumber(miniRaw) {
                if compiledValue == .null {
                    compiledValue = .double(miniNum)
                } else {
                    let current = try PythonValue.float(compiledValue)
                    if miniNum > current { compiledValue = .double(miniNum) }
                }
            }
        }
        var passed = false
        if compiledValue != .null {
            passed = try compareValue(compiledValue, limit: limit)
        }
        let compiledText = PythonValue.str(try PythonValue.get(compiled, "text", .string("")))
        let caveatList = try caveats(
            route: route, inputs: inputs, settingsRaw: settingsRaw, crosstalk: crosstalk,
            catalogue: catalogue)
        let frames = try rollFramePairs(try PythonValue.get(report, "roll_frame_files", .null))
        let rule = PythonValue.strOr(try PythonValue.get(report, "rule", .null), "")
        let reportHTML = PyPath.join(outPath, "report.html")
        return CalibrationResult(
            route: route,
            recommendedStage: recName,
            recommendedText: recText,
            recommendedBasis: recBasis,
            noImprovement: noImprovement,
            settings: groups,
            stageHeaders: stageHeaders(
                route: route, crosstalk: crosstalk, held: catalogue.report.heldOut),
            stages: stageRows,
            patchHeaders: patchHeaders(
                route: route, recName: recName, held: catalogue.report.heldOut),
            patches: patchRows,
            flags: flags,
            lightRanges: ranges,
            compiledCheck: CalibrationResult.CompiledCheck(
                passed: passed, value: compiledValue, limit: limit, text: compiledText),
            caveats: caveatList,
            reportPath: reportHTML,
            rollFrames: frames,
            rule: rule,
            lightCases: lightCases,
            legacy: legacy,
            colourMatrix: matrixData,
            colourMatrixScanner: scanner,
            colourMatrixTables: tables,
            colourMatrixUnavailable: unavailable,
            colourMatrixStrengthValue: strength,
            reportSettings: settingsRaw.objectValue ?? JSONObject(),
            fittedGamma: fittedGamma,
            fittedGains: fittedGains,
            gradeGamma: gradeGamma,
            xtControls: xtControls,
            paControls: paControls)
    }

    struct MatrixState {
        let tables: [JSONObject]
        let scanner: String
        let data: JSONObject?
        let unavailable: String?
        let strength: Double
    }

    /// calibration._result_matrix_state: the tables, scanner, data, reason and
    /// strength of a C-41 result.
    static func resultMatrixState(
        outPath: String, report: JSONValue, inputs: JSONValue, session: JSONObject,
        flags: [JSONValue], catalogue: CalibrationCatalogue,
        xt: [CalibrationCatalogue.Control], pa: [CalibrationCatalogue.Control]
    ) throws -> MatrixState {
        let stock = (try? PythonValue.get(inputs, "stock", .null)) ?? .null
        let stockString: String? = {
            if case .string(let text) = stock { return text }
            return nil
        }()
        let allTables = CalibrationColourMatrix.tables(stockString, catalogue: catalogue)
        let reportHasMatrixFiles = report.objectValue?.contains("matrix_files") == true
        var tables: [JSONObject]
        if reportHasMatrixFiles {
            var names = Set<String>()
            for raw in report.objectValue?["matrix_files"]?.arrayValue ?? [] {
                names.insert(PythonValue.str(raw))
            }
            let recordedKeys = Set(CalibrationColourMatrix.files
                .filter { names.contains($0.value) }.map(\.key))
            let recorded = allTables.filter { table in
                guard let key = table["key"]?.stringValue else { return false }
                return recordedKeys.contains(key)
            }
            if allTables.count > 1 && recorded.count == 1 {
                let others = allTables.filter { table in
                    guard let key = table["key"]?.stringValue else { return false }
                    return !recordedKeys.contains(key)
                }
                let stockValue: JSONValue = stockString.map { .string($0) } ?? .null
                let flagged = others.contains { table in
                    CalibrationColourMatrix.unavailableFlag(
                        flags: .array(flags), stock: stockValue,
                        table: table, catalogue: catalogue) != nil
                }
                tables = flagged ? allTables : recorded
            } else {
                tables = allTables
            }
        } else {
            var recorded: [JSONObject] = []
            for table in allTables {
                let key = table["key"]?.stringValue ?? ""
                if try CalibrationColourMatrix.loadColourMatrix(
                    outPath: outPath, report: report, scanner: key,
                    catalogue: catalogue, xt: xt, pa: pa) != nil {
                    recorded.append(table)
                }
            }
            tables = recorded.isEmpty ? allTables : recorded
        }
        let keys = tables.map { $0["key"]?.stringValue ?? "" }
        var scanner = CalibrationSession.sessionMatrixScanner(session)
        if !keys.isEmpty && !keys.contains(scanner) {
            scanner = keys.contains("own") ? "own" : keys[0]
        }
        let data: JSONObject? = keys.isEmpty ? nil : try CalibrationColourMatrix.loadColourMatrix(
            outPath: outPath, report: report, scanner: scanner,
            catalogue: catalogue, xt: xt, pa: pa)
        var unavailable: String? = nil
        var strength = CalibrationSession.sessionMatrixStrength(session)
        if let data {
            strength = CalibrationColourMatrix.strength(data)
        } else {
            let table = tables.first(where: { $0["key"] == .string(scanner) })
            unavailable = CalibrationColourMatrix.unavailableReason(
                flags: .array(flags), stock: stock, table: table, catalogue: catalogue)
        }
        return MatrixState(
            tables: tables, scanner: scanner, data: data,
            unavailable: unavailable, strength: strength)
    }
}
