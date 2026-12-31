import Foundation

/// One control of a route's DCTL files (colorchecker_calibration.py:137
/// parse_controls): a float slider, a check box or a combo box.
struct CalibrationControl {
    let label: String
    let type: String
    let defaultValue: Double
    let minValue: Double
    let maxValue: Double
    let step: Double
    let ids: [String]
    let labels: [String]

    init(label: String, type: String, defaultValue: Double, minValue: Double = 0,
         maxValue: Double = 0, step: Double = 0, ids: [String] = [], labels: [String] = []) {
        self.label = label
        self.type = type
        self.defaultValue = defaultValue
        self.minValue = minValue
        self.maxValue = maxValue
        self.step = step
        self.ids = ids
        self.labels = labels
    }
}

/// Controls of one or more DCTL files in file order.
struct CalibrationControlTable {
    private(set) var order: [String] = []
    private(set) var controls: [String: CalibrationControl] = [:]

    subscript(name: String) -> CalibrationControl? { controls[name] }

    mutating func add(_ name: String, _ control: CalibrationControl) {
        if controls[name] == nil { order.append(name) }
        controls[name] = control
    }

    /// {**self, **other}: existing keys keep their place.
    func merging(_ other: CalibrationControlTable) -> CalibrationControlTable {
        var out = self
        for name in other.order {
            out.add(name, other.controls[name]!)
        }
        return out
    }

    /// The pattern of _UI (colorchecker_calibration.py:133).
    private static let uiPattern =
        "^DEFINE_UI_PARAMS\\(\\s*(\\w+)\\s*,\\s*([^,]+?)\\s*,\\s*(DCTLUI_\\w+)\\s*,\\s*(.*)\\)\\s*$"

    /// parse_controls: {name: control} from DEFINE_UI_PARAMS lines.
    static func parse(_ text: String) throws -> CalibrationControlTable {
        var table = CalibrationControlTable()
        guard let regex = try? NSRegularExpression(
            pattern: uiPattern, options: [.anchorsMatchLines]) else {
            return table
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
        for match in matches {
            func group(_ index: Int) -> String {
                let range = match.range(at: index)
                return range.location == NSNotFound ? "" : ns.substring(with: range)
            }
            let name = group(1)
            let label = PyText.strip(group(2))
            let type = group(3)
            let rest = group(4)
            var control = CalibrationControl(label: label, type: type, defaultValue: 0)
            if type == "DCTLUI_SLIDER_FLOAT" {
                let parts = rest.split(separator: ",", omittingEmptySubsequences: false)
                    .map { PyText.strip(String($0)) }
                guard parts.count == 4,
                      let d = Double(parts[0]), let lo = Double(parts[1]),
                      let hi = Double(parts[2]), let st = Double(parts[3]) else {
                    throw ServiceError.runtime("\(label): slider \(name) has \(parts.count) numbers")
                }
                control = CalibrationControl(
                    label: label, type: type, defaultValue: d,
                    minValue: lo, maxValue: hi, step: st)
            } else if type == "DCTLUI_CHECK_BOX" {
                let value = Double(PyText.strip(rest)) ?? 0
                control = CalibrationControl(label: label, type: type, defaultValue: value)
            } else if type == "DCTLUI_COMBO_BOX" {
                let lists = regexGroups(rest, pattern: "\\{([^}]*)\\}")
                guard lists.count == 2 else {
                    throw ServiceError.runtime("\(label): combo \(name) has \(lists.count) lists")
                }
                let ids = lists[0].split(separator: ",", omittingEmptySubsequences: false)
                    .map { PyText.strip(String($0)) }
                let labels = lists[1].split(separator: ",", omittingEmptySubsequences: false)
                    .map { PyText.strip(String($0)) }
                let first = rest.split(separator: ",", omittingEmptySubsequences: false).first
                    .map { PyText.strip(String($0)) } ?? "0"
                control = CalibrationControl(
                    label: label, type: type, defaultValue: Double(first) ?? 0,
                    ids: ids, labels: labels)
            } else {
                throw ServiceError.runtime("\(label): control \(name) has unknown type \(type)")
            }
            table.add(name, control)
        }
        return table
    }

    static func load(path: String, base: String) throws -> CalibrationControlTable {
        let access = CalibrationEnv.accessPath(path, base: base)
        guard let text = PyFile.readText(access) else {
            throw ServiceError.os("cannot read \(path)")
        }
        return try parse(text)
    }

    private static func regexGroups(_ text: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        var out: [String] = []
        for match in regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            out.append(match.range(at: 1).location == NSNotFound ? "" : ns.substring(with: match.range(at: 1)))
        }
        return out
    }
}

/// Text formatting of the report page (colorchecker_calibration.py:927-954,
/// report fragments of route_c41.py and route_ecn2.py).
enum CalibrationHTMLFormat {
    /// A cell marked as pre-escaped text (cc.Raw).
    enum Cell {
        case text(String)
        case raw(String)
    }

    /// html.escape(str(x)) as Python writes it.
    static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for ch in text {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#x27;"
            default: out.append(ch)
            }
        }
        return out
    }

    /// f2: "%.Nf" of a number, "-" for None or a non-finite value.
    static func f2(_ value: JSONValue?, digits: Int = 2) -> String {
        guard let value = value else { return "-" }
        switch value {
        case .int(let number): return PythonValue.formatFixed(Double(number), digits)
        case .double(let number):
            return number.isFinite ? PythonValue.formatFixed(number, digits) : "-"
        default: return "-"
        }
    }

    static func f2(_ value: Double?, digits: Int = 2) -> String {
        guard let value = value, value.isFinite else { return "-" }
        return PythonValue.formatFixed(value, digits)
    }

    /// f3: a three-value row joined with spaces at three decimals.
    static func f3(_ value: JSONValue?) -> String {
        let items = value?.arrayValue ?? []
        return items.map { f2($0, digits: 3) }.joined(separator: " ")
    }

    /// setup_label: "Label (name)".
    static func setupLabel(_ ctl: CalibrationControlTable, _ name: String) -> String {
        "\(ctl[name]?.label ?? name) (\(name))"
    }

    /// fval: the control's displayed value (colorchecker_calibration.fval).
    static func fval(_ ctl: CalibrationControlTable, _ name: String, _ value: JSONValue?) -> String {
        guard let control = ctl[name] else { return "" }
        if let text = PythonValue.fval(
            ids: control.ids, labels: control.labels, type: control.type,
            step: control.step, value: value) {
            return text
        }
        if !control.ids.isEmpty || control.type == "DCTLUI_COMBO_BOX" { return "" }
        return "-"
    }

    /// table: '<table class="cls"><thead>...<tbody>...'.
    static func table(_ headers: [String], _ rows: [[Cell]], cls: String = "") -> String {
        var out = "<table class=\"\(cls)\"><thead><tr>"
        for header in headers {
            out += "<th>\(escape(header))</th>"
        }
        out += "</tr></thead><tbody>"
        for row in rows {
            out += "<tr>"
            for cell in row {
                switch cell {
                case .text(let text): out += "<td>\(escape(text))</td>"
                case .raw(let text): out += "<td>\(text)</td>"
                }
            }
            out += "</tr>"
        }
        out += "</tbody></table>"
        return out
    }

    static func textCells(_ cells: [String]) -> [Cell] {
        cells.map { .text($0) }
    }

    /// Python's % formatting for %s and %d conversions, left to right.
    static func format(_ template: String, _ arguments: [Cell]) -> String {
        var out = ""
        var rest = template[...]
        for argument in arguments {
            let token: String
            let text: String
            switch argument {
            case .text(let value):
                token = "%s"
                text = value
            case .raw(let value):
                token = "%d"
                text = value
            }
            guard let range = rest.range(of: token) else { break }
            out += rest[..<range.lowerBound]
            out += text
            rest = rest[range.upperBound...]
        }
        out += rest
        return out
    }

    /// One step of Python's "%s" substitution, left to right.
    static func substitute(_ template: String, _ arguments: [String]) -> String {
        var out = ""
        var rest = template[...]
        for argument in arguments {
            guard let range = rest.range(of: "%s") else { break }
            out += rest[..<range.lowerBound]
            out += argument
            rest = rest[range.upperBound...]
        }
        out += rest
        return out
    }
}
