import Foundation

/// One roll-frame image reference key of the roll images map
/// (Python's (index, "before"|"after") tuple key).
public struct CalibrationRollImageKey: Hashable, Sendable {
    public let index: Int
    public let side: String

    public init(index: Int, side: String) {
        self.index = index
        self.side = side
    }
}

/// The tool's flags in the three groups of the design, without changing any
/// text.
struct CalibrationFlagSplit {
    let flags: [JSONValue]
    let stage: String
    /// control label -> [(code, verbatim line)] in flag order.
    var control: [(label: String, pairs: [(code: String, text: String)])] = []
    var controlIndex: [String: Int] = [:]
    var controlIds: [Int: String] = [:]
    var notes: [Int] = []
    var onStage: Set<Int> = []

    private static let stagePattern = try! NSRegularExpression(pattern: "\\bS\\d+\\b")
    private static let otherStageCodes: Set<String> = ["UNDERDETERMINED", "NO_SUPPORTED_IMPROVEMENT"]
    private static let controlCodes: Set<String> = ["AT_LIMIT", "BRACKET_SPREAD"]

    init(result: CalibrationResult, labels: [String]) {
        let rawFlags = result.flags
        let stage = result.recommendedStage
        self.stage = stage
        self.flags = rawFlags.map(CalibrationResultsModelBuilder.flagDict)
        self.control = []
        for (index, flag) in self.flags.enumerated() {
            let code = PythonValue.str(CalibrationResultsModelBuilder.flagField(flag, "flag"))
            let whereText = PythonValue.str(CalibrationResultsModelBuilder.flagField(flag, "where"))
            let named = Set(CalibrationFlagSplit.stageNames(in: whereText))
            var label: String? = nil
            for candidate in labels
            where CalibrationResultsModelBuilder.matchesControl(whereText, candidate) {
                label = candidate
                break
            }
            let concerns: Bool
            if label != nil {
                concerns = true
            } else if CalibrationFlagSplit.otherStageCodes.contains(code) {
                concerns = false
            } else if !named.isEmpty {
                concerns = named.contains(stage)
            } else {
                concerns = true
            }
            if concerns { onStage.insert(index) }
            if let label = label {
                if let position = controlIndex[label] {
                    control[position].pairs.append(
                        (code, CalibrationResultsModelBuilder.flagText(flag)))
                } else {
                    controlIndex[label] = control.count
                    control.append((label, [(code, CalibrationResultsModelBuilder.flagText(flag))]))
                }
                controlIds[index] = label
            } else if concerns && !CalibrationFlagSplit.controlCodes.contains(code) {
                notes.append(index)
            }
        }
    }

    private static func stageNames(in text: String) -> [String] {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return stagePattern.matches(in: text, range: range).map {
            String(text[Range($0.range, in: text)!])
        }
    }

    func total() -> Int { flags.count }
    func onRecommended() -> Int { onStage.count }

    func spreadLabels() -> Set<String> {
        var out = Set<String>()
        for (index, flag) in flags.enumerated() {
            if let label = controlIds[index],
               CalibrationResultsModelBuilder.flagField(flag, "flag") == .string("BRACKET_SPREAD") {
                out.insert(label)
            }
        }
        return out
    }

    var noteFlags: [JSONValue] {
        notes.map { flags[$0] }
    }

    func toDict() -> JSONValue {
        var out = JSONObject()
        out["total"] = .int(total())
        out["on_recommended"] = .int(onRecommended())
        out["spread_labels"] = .array(
            spreadLabels().sorted(by: PyFile.stringLess).map { .string($0) })
        var controlObject = JSONObject()
        for (label, pairs) in control {
            controlObject[label] = .array(pairs.map { pair in
                var entry = JSONObject()
                entry["code"] = .string(pair.code)
                entry["text"] = .string(pair.text)
                return .object(entry)
            })
        }
        out["control"] = .object(controlObject)
        out["flags"] = .array(flags.enumerated().map { index, flag in
            var entry = JSONObject()
            entry["flag"] = .string(PythonValue.str(
                CalibrationResultsModelBuilder.flagField(flag, "flag")))
            entry["where"] = .string(PythonValue.str(
                CalibrationResultsModelBuilder.flagField(flag, "where")))
            entry["detail"] = .string(PythonValue.str(
                CalibrationResultsModelBuilder.flagField(flag, "detail")))
            entry["text"] = .string(CalibrationResultsModelBuilder.flagText(flag))
            entry["on_stage"] = .bool(onStage.contains(index))
            return .object(entry)
        })
        out["notes"] = .array(noteFlags.map {
            .string(CalibrationResultsModelBuilder.flagText($0))
        })
        return .object(out)
    }
}

/// The JSON-safe data for the Calibrate Results
/// screen, its loading state and every helper behind them.
public enum CalibrationResultsModelBuilder {
    public static let standingNote = "Fit is against a stock model, not a film measurement."
    static let greysMeanDeNote = "Mean dE is higher because colours keep their difference from the model. Compare runs with the same fit."
    static let slopeBannerTitle = "Slope limit reached"
    static let copyBlockedText = "Do not enter these values."
    static let pluginOrderC41 = ["Print Adjustment", "Density Crosstalk"]
    static let pluginOrderECN2 = ["Printer Lights ADX16", "Density Crosstalk ADX16"]
    static let tabNames = ["Resolve values", "Diagnostics"]
    static let displayHeaders = ["Stage", "Params", "Patches", "Mean ΔE",
                                 "Held-out ΔE", "Largest error", "Mark"]
    static let controlFlagShort = ["AT_LIMIT": "At limit", "BRACKET_SPREAD": "Spread"]

    static let patchColourKeys: [String: [String]] = [
        "before": ["before", "before_rgb", "before_srgb", "before_rgb8",
                   "measured_rgb", "measured_srgb", "measured_rgb8",
                   "measured_colour", "measured_color"],
        "target": ["target", "target_rgb", "target_srgb", "target_rgb8",
                   "target_colour", "target_color"],
        "after": ["after", "after_rgb", "after_srgb", "after_rgb8",
                  "corrected_rgb", "corrected_srgb", "corrected_rgb8",
                  "corrected_colour", "corrected_color"],
    ]
    static let patchRoleTokens: [String: [String]] = [
        "before": ["before", "measured"],
        "target": ["target"],
        "after": ["after", "corrected"],
    ]
    static let maxNotes = 3

    // MARK: - Colour triples and swatches

    private static func hexValue(_ scalar: Unicode.Scalar) -> Int? {
        let value = scalar.value
        if value >= 48 && value <= 57 { return Int(value - 48) }
        if value >= 97 && value <= 102 { return Int(value - 97 + 10) }
        if value >= 65 && value <= 70 { return Int(value - 65 + 10) }
        return nil
    }

    /// int(text, 16) for the two-character slice of a #rrggbb string.
    private static func parseHexPair(_ text: String) -> Int? {
        let trimmed = PyText.strip(text)
        let scalars = Array(trimmed.unicodeScalars)
        var index = 0
        var negative = false
        if index < scalars.count, scalars[index] == "+" || scalars[index] == "-" {
            negative = scalars[index] == "-"
            index += 1
        }
        var digits: [Int] = []
        var previousWasDigit = false
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "_" {
                guard previousWasDigit, index + 1 < scalars.count,
                      hexValue(scalars[index + 1]) != nil else { return nil }
                previousWasDigit = false
                index += 1
                continue
            }
            guard let value = hexValue(scalar) else { return nil }
            digits.append(value)
            previousWasDigit = true
            index += 1
        }
        guard !digits.isEmpty else { return nil }
        var total = 0
        for digit in digits { total = total * 16 + digit }
        return negative ? -total : total
    }

    static func colourTriple(_ value: JSONValue) -> JSONValue? {
        switch value {
        case .string(let raw):
            let text = PyText.strip(raw)
            let scalars = Array(text.unicodeScalars)
            guard scalars.count == 7, scalars[0] == "#" else { return nil }
            var channels: [JSONValue] = []
            for start in [1, 3, 5] {
                let pair = String(String.UnicodeScalarView(scalars[start..<(start + 2)]))
                guard let number = parseHexPair(pair) else { return nil }
                channels.append(.int(number))
            }
            return .array(channels)
        case .object(let object):
            var keys: [String: JSONValue] = [:]
            for (key, entry) in object.pairs { keys[key.lowercased()] = entry }
            for names in [["r", "g", "b"], ["red", "green", "blue"]] {
                if names.allSatisfy({ keys[$0] != nil }) {
                    return colourTriple(.array(names.map { keys[$0]! }))
                }
            }
            return nil
        case .array(let items):
            guard items.count == 3 else { return nil }
            var numbers: [Double] = []
            for item in items {
                guard let number = try? PythonValue.float(item) else { return nil }
                numbers.append(number)
            }
            guard numbers.allSatisfy({
                $0.isFinite && $0 >= 0 && $0 <= 255 && $0 == $0.rounded(.towardZero)
            }) else { return nil }
            return .array(numbers.map { .int(Int($0)) })
        default:
            return nil
        }
    }

    static func patchColour(_ row: JSONObject, role: String) -> JSONValue? {
        guard let keys = patchColourKeys[role],
              let tokens = patchRoleTokens[role] else { return nil }
        for key in keys {
            if let value = row[key], let colour = colourTriple(value) {
                return colour
            }
        }
        for container in ["rgb", "swatch", "colour", "color"] {
            if case .object(let box)? = row[container], let value = box[role] {
                if let colour = colourTriple(value) { return colour }
            }
        }
        for (key, value) in row.pairs {
            let lowered = key.lowercased()
            guard tokens.contains(where: { lowered.contains($0) }) else { continue }
            guard ["rgb", "srgb", "colour", "color"].contains(where: { lowered.contains($0) })
            else { continue }
            guard !["density", "apd"].contains(where: { lowered.contains($0) }) else { continue }
            if let colour = colourTriple(value) { return colour }
        }
        return nil
    }

    static func cell(
        headers: [String], cells: [JSONValue], predicate: (String) -> Bool,
        default defaultValue: String = "-"
    ) -> String {
        for (index, header) in headers.enumerated() {
            if predicate(header.lowercased()) {
                if index < cells.count {
                    return PythonValue.str(cells[index])
                }
                return defaultValue
            }
        }
        return defaultValue
    }

    static func isHeldOutHeader(_ text: String) -> Bool {
        text.hasPrefix("mean ") && text.contains("held-out")
    }

    static func isMaxHeader(_ text: String) -> Bool {
        text.hasPrefix("max (")
    }

    static func isDeAfterHeader(_ text: String) -> Bool {
        text.hasPrefix("de after")
    }

    static func headingText(_ text: JSONValue?) -> String {
        let source: JSONValue? = {
            guard let text, text.isTruthy else { return nil }
            return text
        }()
        guard let source else { return "" }
        let value = PythonValue.str(source)
        guard !value.isEmpty else { return value }
        let scalars = Array(value.unicodeScalars)
        let first = String(String.UnicodeScalarView([scalars[0]])).uppercased()
        let rest = String(String.UnicodeScalarView(scalars[1...]))
        return first + rest
    }

    static func headingText(_ text: String) -> String {
        let value = text
        guard !value.isEmpty else { return value }
        let scalars = Array(value.unicodeScalars)
        let first = String(String.UnicodeScalarView([scalars[0]])).uppercased()
        let rest = String(String.UnicodeScalarView(scalars[1...]))
        return first + rest
    }

    static func noImprovementText(_ result: CalibrationResult) -> String {
        for flag in result.flags {
            if case .object(let object) = flag,
               object["flag"] == .string("NO_SUPPORTED_IMPROVEMENT") {
                return PythonValue.strOr(object["detail"] ?? .null, "")
            }
        }
        return result.recommendedText.isEmpty ? "" : result.recommendedText
    }

    static func fmtValue(_ value: JSONValue) -> String {
        if value == .null { return "-" }
        guard let number = try? PythonValue.float(value), number.isFinite else { return "-" }
        return PythonValue.formatGeneral(number, 3)
    }

    static func isNumber(_ text: String) -> Bool {
        PyText.parseFloatString(text) != nil
    }

    static func shortControlFlag(_ code: String) -> String {
        let key = PyText.strip(code).uppercased()
        if let short = controlFlagShort[key] { return short }
        if key.isEmpty { return "Flag" }
        return pythonCapitalize(key.replacingOccurrences(of: "_", with: " "))
    }

    private static func pythonCapitalize(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        guard let first = scalars.first else { return text }
        let head = String(String.UnicodeScalarView([first])).uppercased()
        let tail = String(String.UnicodeScalarView(scalars[1...])).lowercased()
        return head + tail
    }

    // MARK: - Rows

    private static func derivedStageName(_ cells: [JSONValue]) -> JSONValue? {
        guard let first = cells.first else { return nil }
        let text = PythonValue.str(first)
        if text.isEmpty { return .string("") }
        let parts = text.split(separator: " ", omittingEmptySubsequences: false)
        return .string(parts.first.map(String.init) ?? "")
    }

    static func stageRows(
        _ result: CalibrationResult
    ) -> (headers: [String], rows: [JSONObject]) {
        let headers = result.stageHeaders
        let flags = result.flags
        var out: [JSONObject] = []
        for row in result.stages {
            var stageName: JSONValue = row["name"] ?? .null
            let cellsValue = row["cells"] ?? .null
            let cellsList = (try? PythonValue.listOrEmpty(cellsValue)) ?? []
            if stageName == .null && cellsValue.isTruthy {
                if let derived = derivedStageName(cellsList) {
                    stageName = derived
                }
            }
            var marks: [String] = []
            if (row["recommended"] ?? .null).isTruthy { marks.append("RECOMMENDED") }
            if row.contains("eligible"), !(row["eligible"] ?? .null).isTruthy {
                marks.append("UNDERDETERMINED")
            }
            for flag in flags {
                guard case .object(let object) = flag,
                      object["flag"] == .string("LOO_GAP"),
                      (object["where"] ?? .null) == stageName else { continue }
                marks.append("LOO_GAP")
            }
            var deduped: [String] = []
            for mark in marks where !deduped.contains(mark) { deduped.append(mark) }
            var entry = JSONObject()
            entry["name"] = stageName
            entry["cells"] = .array(cellsList.map { .string(PythonValue.str($0)) })
            entry["patches"] = row["patches"] ?? .null
            entry["mark"] = .string(deduped.joined(separator: "  "))
            entry["recommended"] = .bool((row["recommended"] ?? .null).isTruthy)
            out.append(entry)
        }
        return (headers, out)
    }

    static func patchItems(_ result: CalibrationResult) throws -> [JSONObject] {
        let headers = result.patchHeaders
        var items: [JSONObject] = []
        for (idx, row) in result.patches.enumerated() {
            let cells = try PythonValue.listOrEmpty(row["cells"] ?? .null)
            let numberRaw = row["number"] ?? .null
            let number: Int
            if numberRaw == .null {
                let text = cell(headers: headers, cells: cells, predicate: { $0 == "#" },
                                default: String(idx + 1))
                do {
                    number = try PythonValue.parseInt(text)
                } catch let error as ServiceError
                    where error.type == "ValueError" || error.type == "TypeError" {
                    number = idx + 1
                }
            } else {
                number = try PythonValue.int(numberRaw)
            }
            let nameDefault = PythonValue.str(row["name"] ?? .string(""))
            let name = cell(headers: headers, cells: cells, predicate: { $0 == "patch" },
                            default: nameDefault)
            let flagsText = cell(headers: headers, cells: cells, predicate: { $0 == "flags" },
                                 default: "")
            var flagsList = PyText.splitWhitespace(flagsText).filter { !$0.isEmpty }
            if flagsList.isEmpty, let rawFlags = row["flags"], rawFlags.isTruthy {
                let values = try PythonValue.listOrEmpty(rawFlags)
                flagsList = values.map { PythonValue.str($0) }
            }
            let deCell = cell(headers: headers, cells: cells, predicate: isDeAfterHeader,
                              default: "-")
            let deText = (flagsList.contains("EXCLUDED") || deCell == "-" || deCell == "")
                ? "n/a" : "ΔE \(deCell)"
            let joined = flagsList.joined(separator: " ")
            var item = JSONObject()
            item["patch_num"] = .int(number)
            item["name"] = .string(name)
            item["before"] = patchColour(row, role: "before") ?? .null
            item["target"] = patchColour(row, role: "target") ?? .null
            item["after"] = patchColour(row, role: "after") ?? .null
            item["de_text"] = .string(deText)
            item["flag_short"] = .string(joined)
            item["flags_full"] = .string(joined)
            items.append(item)
        }
        return items
    }

    // MARK: - Flags

    /// dict.get(key, ""): missing gives "", a present null gives "None".
    static func flagField(_ flag: JSONValue, _ key: String) -> JSONValue {
        if case .object(let object) = flag {
            return object[key] ?? .string("")
        }
        return .string("")
    }

    static func flagText(_ flag: JSONValue) -> String {
        let parts = ["flag", "where", "detail"].map { key in
            PythonValue.str(flagField(flag, key))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }

    static func flagDict(_ flag: JSONValue) -> JSONValue {
        if case .object = flag { return flag }
        var out = JSONObject()
        out["flag"] = .string(PythonValue.str(flag))
        out["where"] = .string("")
        out["detail"] = .string("")
        return .object(out)
    }

    static func matchesControl(_ whereText: String, _ label: String) -> Bool {
        if label.isEmpty { return false }
        return whereText == label || whereText.hasPrefix(label + " (")
    }

    static func noteLabel(_ flag: JSONValue) -> String {
        let code = PythonValue.str(flagTextField(flag, "flag"))
        var whereText = PythonValue.str(flagTextField(flag, "where"))
        whereText = stripStagePrefix(whereText)
        return whereText.isEmpty ? code : "\(code) · \(whereText)"
    }

    private static func flagTextField(_ flag: JSONValue, _ key: String) -> JSONValue {
        if case .object(let object) = flag {
            return object[key] ?? .string("")
        }
        return .string("")
    }

    private static func stripStagePrefix(_ text: String) -> String {
        // re.sub(r"^S\d+,\s*", "", where)
        let scalars = Array(text.unicodeScalars)
        guard let first = scalars.first, first == "S" else { return text }
        var index = 1
        var digits = 0
        while index < scalars.count,
              scalars[index].value >= 48, scalars[index].value <= 57 {
            digits += 1
            index += 1
        }
        guard digits > 0, index < scalars.count, scalars[index] == "," else { return text }
        index += 1
        while index < scalars.count, PyText.isWhitespace(scalars[index]) { index += 1 }
        return String(String.UnicodeScalarView(scalars[index...]))
    }

    /// Flag notes: (shown items, rest count).
    static func flagNotes(_ notes: [JSONValue]) throws -> ([JSONObject], Int) {
        var items: [JSONObject] = []
        func makeItem(_ label: String, _ detail: String, _ count: Int) -> JSONObject {
            var item = JSONObject()
            item["label"] = .string(label)
            item["detail"] = .string(detail)
            item["count"] = .int(count)
            return item
        }
        if notes.count <= maxNotes {
            for flag in notes {
                items.append(makeItem(noteLabel(flag), flagText(flag), 1))
            }
        } else {
            var order: [String] = []
            var groups: [String: [JSONValue]] = [:]
            for flag in notes {
                let code = PythonValue.str(try PythonValue.get(flag, "flag", .string("")))
                if groups[code] == nil { order.append(code) }
                groups[code, default: []].append(flag)
            }
            for code in order {
                let group = groups[code] ?? []
                if group.count == 1 {
                    items.append(makeItem(
                        noteLabel(group[0]), flagText(group[0]), 1))
                } else {
                    let detail = group.map { flagText($0) }.joined(separator: "\n")
                    items.append(makeItem(
                        "\(code) · \(group.count) flags", detail, group.count))
                }
            }
        }
        let shown = Array(items.prefix(maxNotes))
        let rest = items.dropFirst(maxNotes).reduce(0) { $0 + ($1["count"]?.intValue ?? 0) }
        return (shown, rest)
    }

    // MARK: - Plugins

    static func pluginSection(
        _ result: CalibrationResult
    ) throws -> (plugins: [JSONObject], changedTotal: Int, rowTotal: Int,
                 split: CalibrationFlagSplit) {
        var order: [String] = []
        var groups: [String: [CalibrationResult.SettingEntry]] = [:]
        for group in result.settings {
            let title = CalibrationSettingsText.pluginTitle(group.plugin)
            if groups[title] == nil { order.append(title) }
            groups[title] = group.entries
        }
        var titles: [String] = []
        let preferred = result.route == .string("c41") ? pluginOrderC41 : pluginOrderECN2
        for title in preferred where groups[title] != nil { titles.append(title) }
        for title in order where !titles.contains(title) { titles.append(title) }
        var labels: [String] = []
        for title in titles {
            for entry in groups[title] ?? [] where !labels.contains(entry.label) {
                labels.append(entry.label)
            }
        }
        let split = CalibrationFlagSplit(result: result, labels: labels)
        var plugins: [JSONObject] = []
        var changedTotal = 0
        var rowTotal = 0
        var seenFlagged = Set<String>()
        for title in titles {
            var rows: [JSONObject] = []
            var nChanged = 0
            for entry in groups[title] ?? [] {
                let control = entry.label
                let val = entry.value
                let defaultText = entry.defaultValue
                let changed = entry.changed
                let defaultTxt = defaultText.map { "default \($0)" } ?? ""
                var flags: [JSONValue] = []
                if let position = split.controlIndex[control], !seenFlagged.contains(control) {
                    for pair in split.control[position].pairs {
                        var flag = JSONObject()
                        flag["code"] = .string(pair.code)
                        flag["text"] = .string(pair.text)
                        flag["short"] = .string(shortControlFlag(pair.code))
                        flags.append(.object(flag))
                    }
                    seenFlagged.insert(control)
                }
                var row = JSONObject()
                row["control"] = .string(control)
                row["value"] = .string(val)
                row["default_text"] = .string(defaultTxt)
                row["default_value"] = defaultText.map { .string($0) } ?? .null
                row["changed"] = .bool(changed)
                row["numeric"] = .bool(isNumber(val))
                row["copy_label"] = .string("\(title), \(control)")
                row["flags"] = .array(flags)
                rows.append(row)
                if changed {
                    nChanged += 1
                    changedTotal += 1
                }
                rowTotal += 1
            }
            let changedRows = rows.filter { ($0["changed"] ?? .null).isTruthy }
            let subtitleChanged: String
            let subtitleAll: String
            if nChanged == 0 {
                subtitleChanged = "All controls at default"
                subtitleAll = "All controls at default"
            } else {
                subtitleChanged = "\(nChanged) of \(rows.count) changed"
                subtitleAll = "\(nChanged) changed · \(rows.count - nChanged) default"
            }
            var plugin = JSONObject()
            plugin["title"] = .string(title)
            plugin["rows"] = .array(rows.map { .object($0) })
            plugin["n_changed"] = .int(nChanged)
            plugin["n_total"] = .int(rows.count)
            plugin["display_changed_only"] = .array(changedRows.map {
                .string(PythonValue.str($0["control"] ?? .null))
            })
            plugin["display_all"] = .array(rows.map {
                .string(PythonValue.str($0["control"] ?? .null))
            })
            plugin["subtitle_changed_only"] = .string(subtitleChanged)
            plugin["subtitle_all"] = .string(subtitleAll)
            plugins.append(plugin)
        }
        return (plugins, changedTotal, rowTotal, split)
    }

    // MARK: - Stage display rows

    static func stageDisplayRows(
        toolHeaders: [String], rows: [JSONObject]
    ) throws -> [JSONObject] {
        var out: [JSONObject] = []
        for row in rows {
            let cells = try PythonValue.listOrEmpty(row["cells"] ?? .null)
            func find(_ predicate: (String) -> Bool, _ defaultValue: String = "-") -> String {
                for (index, header) in toolHeaders.enumerated() {
                    if predicate(header.lowercased()) {
                        if index < cells.count, PythonValue.str(cells[index]) != "" {
                            return PythonValue.str(cells[index])
                        }
                        return defaultValue
                    }
                }
                return defaultValue
            }
            var nameValue = row["name"] ?? .null
            if nameValue == .null, let derived = derivedStageName(cells) {
                nameValue = derived
            }
            let name: String = nameValue.isTruthy ? PythonValue.str(nameValue) : "-"
            let params = find({ $0 == "params" })
            let patchesRaw = row["patches"] ?? .null
            let patchesText = patchesRaw == .null ? "-" : PythonValue.str(patchesRaw)
            let meanDe = find({
                $0 == "mean de" || $0 == "mean dё" || $0.hasPrefix("mean de ")
            })
            let held = find({ $0.hasPrefix("mean ") && $0.contains("held-out") })
            let largest = find({ $0.hasPrefix("max (") })
            let mark = PythonValue.str(row["mark"] ?? .string(""))
            func isShown(_ index: Int, _ header: String) -> Bool {
                if index == 0 { return true }
                if header == "params" { return true }
                if header == "mean de" || header == "mean dё" || header.hasPrefix("mean de ") {
                    return true
                }
                if header.hasPrefix("mean ") && header.contains("held-out") { return true }
                if header.hasPrefix("max (") { return true }
                return false
            }
            var lines: [String] = []
            for (index, header) in toolHeaders.enumerated() {
                if isShown(index, header.lowercased()) { continue }
                let value = index < cells.count ? PythonValue.str(cells[index]) : ""
                if !value.isEmpty {
                    lines.append("\(header): \(value)")
                }
            }
            var entry = JSONObject()
            entry["name"] = .string(name)
            entry["params"] = .string(params)
            entry["patches"] = .string(patchesText)
            entry["mean_de"] = .string(meanDe)
            entry["held_out"] = .string(held)
            entry["largest"] = .string(largest)
            entry["mark"] = .string(mark)
            entry["tooltip"] = .string(lines.joined(separator: "\n"))
            entry["recommended"] = .bool((row["recommended"] ?? .null).isTruthy)
            out.append(entry)
        }
        return out
    }

    // MARK: - Loading state

    public static func loadingResults(
        summary: JSONValue = .object(JSONObject()), error: JSONValue? = nil
    ) throws -> JSONValue {
        let summaryValue: JSONValue = summary.isTruthy ? summary : .object(JSONObject())
        let summaryObject = try PythonValue.dict(summaryValue)
        let loadingText: String
        if let error, error.isTruthy {
            loadingText = PythonValue.str(error)
        } else {
            loadingText = "Reading report\u{2026}"
        }
        var topBar = JSONObject()
        topBar["title"] = .string(PythonValue.strOr(summaryObject["roll_name"] ?? .null, ""))
        topBar["subtitle"] = .string("")
        var primary = JSONObject()
        primary["label"] = .null
        primary["enabled"] = .bool(false)
        var footer = JSONObject()
        footer["primary"] = .object(primary)
        footer["secondary"] = .array([])
        var out = JSONObject()
        out["loading"] = .bool(true)
        out["loading_text"] = .string(loadingText)
        out["has_result"] = .bool(false)
        out["summary"] = .object(summaryObject)
        out["top_bar"] = .object(topBar)
        out["footer"] = .object(footer)
        return .object(out)
    }

    // MARK: - Results model

    public static func resultsModel(
        result: CalibrationResult,
        exitCode: JSONValue? = nil,
        summary: JSONValue = .object(JSONObject()),
        rollImages: [CalibrationRollImageKey: JSONValue] = [:]
    ) throws -> JSONValue {
        let summaryInput: JSONValue = summary.isTruthy ? summary : .object(JSONObject())
        let summaryObject = try PythonValue.dict(summaryInput)
        let check = result.compiledCheck
        let passed = check.passed
        let value = check.value
        let exitRaw: JSONValue? = (exitCode == nil || exitCode! == .null) ? nil : exitCode
        var compiledFailed: Bool
        if let exitRaw = exitRaw {
            do {
                compiledFailed = try PythonValue.int(exitRaw) == 3
            } catch let error as ServiceError
                where error.type == "TypeError" || error.type == "ValueError" {
                compiledFailed = false
            }
        } else {
            compiledFailed = !passed && value != .null
        }
        let noImprovement = result.noImprovement
        let method = result.method == "greys" ? "greys" : "chart"
        var slopeFlag: JSONValue? = nil
        for rawFlag in result.flags {
            let normalized = flagDict(rawFlag)
            if flagField(normalized, "flag") == .string("SLOPE_LIMIT") {
                slopeFlag = normalized
                break
            }
        }
        let copyBlocked: JSONValue = slopeFlag != nil ? .string(copyBlockedText) : .null
        let (headers, stageRowsData) = stageRows(result)
        let route = result.route
        let recStage = result.recommendedStage
        var recRow: JSONObject? = stageRowsData.first {
            ($0["recommended"] ?? .null).isTruthy
        }
        if recRow == nil {
            recRow = stageRowsData.first {
                ($0["name"] ?? .null) == .string(recStage)
            }
        }
        func rowCells(_ row: JSONObject?) -> [JSONValue] {
            guard let row, let value = row["cells"] else { return [] }
            return (try? PythonValue.listOrEmpty(value)) ?? []
        }
        let looCell = cell(headers: headers, cells: rowCells(recRow),
                           predicate: isHeldOutHeader, default: "-")
        let s0Row = stageRowsData.first { ($0["name"] ?? .null) == .string("S0") }
        let s0Loo = cell(headers: headers, cells: rowCells(s0Row),
                         predicate: isHeldOutHeader, default: "-")
        let maxCell = cell(headers: headers, cells: rowCells(recRow),
                           predicate: isMaxHeader, default: "-")
        let (plugins, changedTotal, rowTotal, split) = try pluginSection(result)

        var titles: [JSONValue] = []
        for row in stageRowsData {
            if let name = row["name"], name.isTruthy { titles.append(name) }
        }
        let tableTitle: String
        if let first = titles.first, let last = titles.last {
            tableTitle = "Stages comparison (\(PythonValue.str(first)) to \(PythonValue.str(last)))"
        } else {
            tableTitle = "Stages comparison"
        }
        let patchesItems = try patchItems(result)
        var missingColours: [Int] = []
        for item in patchesItems {
            let before = item["before"] ?? .null
            let target = item["target"] ?? .null
            let after = item["after"] ?? .null
            if before == .null || target == .null || after == .null {
                missingColours.append(item["patch_num"]?.intValue ?? 0)
            }
        }
        var missingTextValue: JSONValue = .null
        if !missingColours.isEmpty {
            let noun = patchesItems.count == 1 ? "patch" : "patches"
            missingTextValue = .string(
                "No displayable colour in the result for \(missingColours.count) of \(patchesItems.count) \(noun).")
        }
        let spread = split.spreadLabels()
        let ranges = result.lightRanges
        var lightRows: [JSONObject] = []
        for item in ranges {
            let candidates: [JSONValue] = [
                item["control_label"] ?? .null, item["label"] ?? .null,
                item["control"] ?? .null,
            ]
            let chosen = candidates.first { $0.isTruthy } ?? .string("-")
            let key = PythonValue.str(chosen)
            let minText = PythonValue.str(item["min"] ?? .string("-"))
            let maxText = PythonValue.str(item["max"] ?? .string("-"))
            var row = JSONObject()
            row["key"] = .string(key)
            row["text"] = .string("\(minText) to \(maxText)")
            row["marked"] = .bool(spread.contains(key))
            lightRows.append(row)
        }
        let lightCases = result.lightCases
        var lightCardValue: JSONValue = .null
        if !ranges.isEmpty {
            var card = JSONObject()
            card["title"] = .string(lightCases > 0
                ? "Light scenario range (\(lightCases))" : "Light scenario range")
            card["rows"] = .array(lightRows.map { .object($0) })
            lightCardValue = .object(card)
        }
        var flagsCardValue: JSONValue = .null
        if !split.flags.isEmpty {
            var card = JSONObject()
            card["title"] = .string("Flags (\(split.total()))")
            card["total"] = .int(split.total())
            card["on_recommended"] = .int(split.onRecommended())
            card["rows"] = .array(split.flags.enumerated().map { index, flag in
                var row = JSONObject()
                row["text"] = .string(flagText(flag))
                row["on_stage"] = .bool(split.onStage.contains(index))
                return .object(row)
            })
            card["split"] = split.toDict()
            flagsCardValue = .object(card)
        }
        let caveats = result.caveats.filter { !$0.isEmpty }
        var notesCardValue: JSONValue = .null
        if !caveats.isEmpty {
            var card = JSONObject()
            card["title"] = .string("Model notes (verbatim)")
            card["items"] = .array(caveats.map { .string($0) })
            notesCardValue = .object(card)
        }

        // Inspector
        let shown = fmtValue(value)
        let verdict = passed ? "Pass" : "Fail"
        let compiledLabel = value != .null ? "\(verdict) (\(shown))" : verdict
        let recommendedText = "Stage \(recStage)"
        var held = looCell
        if s0Loo != "-" && s0Loo != "" && recStage != "S0" {
            held = "\(looCell) (S0: \(s0Loo))"
        }
        let total = split.total()
        var flagLinkValue: JSONValue = .null
        var noteItems: [JSONObject] = []
        var moreTextValue: JSONValue = .null
        if total > 0 {
            let onRec = split.onRecommended()
            let stageText = recStage
            let unit = total == 1 ? "flag" : "flags"
            let warning: Bool
            let linkText: String
            if onRec > 0 && !stageText.isEmpty {
                warning = true
                if onRec < total {
                    linkText = "\(total) \(unit) (\(onRec) on \(stageText)) · Diagnostics ›"
                } else {
                    linkText = "\(onRec) \(unit) on \(stageText) · Diagnostics ›"
                }
            } else {
                warning = false
                linkText = "\(total) \(unit) · View in Diagnostics ›"
            }
            var link = JSONObject()
            link["text"] = .string(linkText)
            link["warning"] = .bool(warning)
            link["target"] = .string("flags")
            link["total"] = .int(total)
            link["on_recommended"] = .int(onRec)
            flagLinkValue = .object(link)
            var noteSource: [JSONValue] = []
            for index in split.notes {
                let flag = split.flags[index]
                if copyBlocked != .null
                    && PythonValue.str(flagField(flag, "flag")) == "SLOPE_LIMIT" {
                    continue
                }
                noteSource.append(flag)
            }
            let (items, rest) = try flagNotes(noteSource)
            noteItems = items
            if rest != 0 {
                moreTextValue = .string("+\(rest) more in Diagnostics ›")
            }
        }

        // Top bar
        let title = PythonValue.strOr(summaryObject["roll_name"] ?? .null, "")
        let stock = PythonValue.strOr(summaryObject["stock_text"] ?? .null, "")
        let paper = PythonValue.strOr(summaryObject["paper_text"] ?? .null, "")
        let light = PythonValue.strOr(summaryObject["light_text"] ?? .null, "")
        var parts: [String] = []
        if !stock.isEmpty { parts.append(stock) }
        if !(summaryObject["is_ecn2"] ?? .null).isTruthy && !paper.isEmpty {
            parts.append(paper)
        }
        if !light.isEmpty { parts.append(light) }
        if route == .string("c41") {
            parts.append(method == "greys" ? "Greys only" : "All patches")
        }
        let subtitle = parts.joined(separator: " · ")

        // Banners and footer
        var banners: [JSONObject] = []
        var compiledBanner: JSONObject? = nil
        if compiledFailed {
            var banner = JSONObject()
            banner["status"] = .string("error")
            banner["title"] = .string("Compiled check failed")
            banner["detail"] = .string(check.text.isEmpty ? "" : check.text)
            compiledBanner = banner
            banners.append(banner)
        }
        var improvementBanner: JSONObject? = nil
        if noImprovement {
            var banner = JSONObject()
            banner["status"] = .string("info")
            banner["title"] = .string("No supported improvement over the defaults on this chart")
            banner["detail"] = .string("")
            improvementBanner = banner
            banners.append(banner)
        }
        if let slopeFlag = slopeFlag {
            let rawDetail = flagField(slopeFlag, "detail")
            let detailText = rawDetail.isTruthy ? PythonValue.str(rawDetail) : ""
            var slopeDetail = PyText.strip(detailText)
            if !slopeDetail.isEmpty && !slopeDetail.hasSuffix(".") {
                slopeDetail += "."
            }
            var banner = JSONObject()
            banner["status"] = .string("warn")
            banner["title"] = .string(slopeBannerTitle)
            banner["detail"] = .string(slopeDetail)
            banners.insert(banner, at: 0)
        }
        var heroBannerValue: JSONValue = .null
        if let compiledBanner = compiledBanner {
            heroBannerValue = .object(compiledBanner)
        } else if let improvementBanner = improvementBanner {
            heroBannerValue = .object(improvementBanner)
        }
        var heroHeadingValue: JSONValue = .null
        if noImprovement {
            heroHeadingValue = improvementBanner?["title"] ?? .null
        } else if compiledFailed {
            heroHeadingValue = compiledBanner?["title"] ?? .null
        }
        var primary = JSONObject()
        var secondary: [JSONObject] = []
        if noImprovement {
            primary["label"] = .string("Adjust and run again")
            primary["enabled"] = .bool(true)
            for (label, variant) in [
                ("HTML report", "default"), ("Reveal in Finder", "default"),
                ("Copy defaults", "ghost"),
            ] {
                var item = JSONObject()
                item["label"] = .string(label)
                item["variant"] = .string(variant)
                secondary.append(item)
            }
        } else {
            primary["label"] = .string("Copy Resolve values")
            primary["enabled"] = .bool(true)
            for (label, variant) in [
                ("HTML report", "default"), ("Reveal in Finder", "default"),
                ("Run again", "ghost"),
            ] {
                var item = JSONObject()
                item["label"] = .string(label)
                item["variant"] = .string(variant)
                secondary.append(item)
            }
        }

        // Roll frames
        var rollFrames: [JSONObject] = []
        for (index, entry) in result.rollFrames.enumerated() {
            let label = entry.label
            let before = rollImages[CalibrationRollImageKey(index: index, side: "before")] ?? .null
            let after = rollImages[CalibrationRollImageKey(index: index, side: "after")] ?? .null
            var frame = JSONObject()
            frame["label"] = .string(label)
            frame["before"] = before
            frame["after"] = after
            rollFrames.append(frame)
        }
        var missing: [JSONValue] = []
        for frame in rollFrames {
            let label = frame["label"] ?? .string("")
            for side in ["before", "after"] where (frame[side] ?? .null) == .null {
                missing.append(.array([label, .string(side)]))
            }
        }
        let reportPath = result.reportPath
        var info = stat()
        let exists = !reportPath.isEmpty
            && reportPath.withCString({ stat($0, &info) }) == 0
        let revealTarget = exists ? reportPath : PyPath.parent(reportPath)
        let valuesText = copyBlocked != .null
            ? "" : CalibrationSettingsText.text(result)
        let defaultsText = CalibrationSettingsText.text(result, defaults: true)
        let exitOutput: JSONValue = try exitRaw.map { .int(try PythonValue.int($0)) } ?? .null

        // Assemble in Python's key order.
        var out = JSONObject()
        out["loading"] = .bool(false)
        out["loading_text"] = .null
        out["has_result"] = .bool(true)
        out["route"] = route
        out["exit_code"] = exitOutput
        out["compiled_failed"] = .bool(compiledFailed)
        out["no_improvement"] = .bool(noImprovement)
        out["no_improvement_text"] = .string(noImprovementText(result))
        out["banners"] = .array(banners.map { .object($0) })
        out["hero_banner"] = heroBannerValue
        out["hero_heading"] = heroHeadingValue
        var topBar = JSONObject()
        topBar["title"] = .string(title)
        topBar["subtitle"] = .string(subtitle)
        out["top_bar"] = .object(topBar)
        out["summary"] = .object(summaryObject)
        out["tabs"] = .array(tabNames.map { .string($0) })
        var filter = JSONObject()
        filter["labels"] = .array([
            .string("Changed (\(changedTotal))"), .string("All (\(rowTotal))"),
        ])
        filter["changed_count"] = .int(changedTotal)
        filter["total_count"] = .int(rowTotal)
        out["filter"] = .object(filter)
        var resolve = JSONObject()
        resolve["plugins"] = .array(plugins.map { .object($0) })
        resolve["changed_count"] = .int(changedTotal)
        resolve["total_count"] = .int(rowTotal)
        resolve["emphasis"] = .string(noImprovement ? "default" : "accent")
        out["resolve"] = .object(resolve)
        var stagesSection = JSONObject()
        stagesSection["title"] = .string(tableTitle)
        stagesSection["headers"] = .array(displayHeaders.map { .string($0) })
        stagesSection["tool_headers"] = .array(headers.map { .string($0) })
        stagesSection["rows"] = .array(stageRowsData.map { .object($0) })
        stagesSection["display_rows"] = .array(
            try stageDisplayRows(toolHeaders: headers, rows: stageRowsData).map { .object($0) })
        stagesSection["rule"] = .string(result.rule.isEmpty ? "" : result.rule)
        var patchesSection = JSONObject()
        patchesSection["title"] = .string("24 patches")
        patchesSection["subtitle"] = .string("Before · model target · after")
        patchesSection["items"] = .array(patchesItems.map { .object($0) })
        patchesSection["missing_colours"] = .array(missingColours.map { .int($0) })
        patchesSection["missing_text"] = missingTextValue
        var diagnostics = JSONObject()
        diagnostics["stages"] = .object(stagesSection)
        diagnostics["patches"] = .object(patchesSection)
        diagnostics["light_range"] = lightCardValue
        diagnostics["flags"] = flagsCardValue
        diagnostics["notes"] = notesCardValue
        out["diagnostics"] = .object(diagnostics)
        var compiledInspector = JSONObject()
        compiledInspector["passed"] = .bool(passed)
        compiledInspector["value"] = value
        compiledInspector["limit"] = .double(check.limit)
        compiledInspector["text"] = .string(check.text.isEmpty ? "" : check.text)
        compiledInspector["label"] = .string(compiledLabel)
        var inspector = JSONObject()
        inspector["recommended"] = .string(recommendedText)
        inspector["held_out"] = .string(held)
        inspector["largest_error"] = .string(maxCell)
        inspector["compiled_check"] = .object(compiledInspector)
        inspector["flag_link"] = flagLinkValue
        inspector["flag_notes"] = .array(noteItems.map { .object($0) })
        inspector["more_text"] = moreTextValue
        inspector["standing_note"] = .string(standingNote)
        inspector["notes_link"] = notesCardValue != .null
            ? .string("Read full model notes ›") : .null
        inspector["metric_note"] = method == "greys"
            ? .string(greysMeanDeNote) : .null
        out["inspector"] = .object(inspector)
        var footer = JSONObject()
        footer["primary"] = .object(primary)
        footer["secondary"] = .array(secondary.map { .object($0) })
        out["footer"] = .object(footer)
        out["roll_frames"] = .array(rollFrames.map { .object($0) })
        out["missing_images"] = .array(missing)
        out["report_path"] = .string(reportPath)
        out["report_exists"] = .bool(exists)
        out["reveal_target"] = .string(revealTarget)
        out["settings_text"] = .string(valuesText)
        out["defaults_text"] = .string(defaultsText)
        out["light_cases"] = .int(lightCases)
        out["copy_blocked"] = copyBlocked
        return .object(out)
    }
}
