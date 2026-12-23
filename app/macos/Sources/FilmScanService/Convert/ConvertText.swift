import CScanCore
import Darwin
import Foundation

/// Constants and text helpers of the Convert flow.
public enum ConvertConstants {
    static let channelNames3 = ["R", "G", "B"]
    static let channelNames6 = ["R", "G", "B", "R long", "G long", "B long"]
    static let scanModes: [(label: String, value: String)] = [
        ("Pixel shift", "pixelshift"),
        ("Pixel shift (long exposure)", "pixelshift_long"),
        ("Superpixel", "superpixel"),
    ]
    static let validScanModes = ["pixelshift", "pixelshift_long", "superpixel"]
    static let familyLabels = ["Negative", "Reversal"]
    static let noFlat = "\u{0}no-flat"
    static let tileMaxSide = 256
    static let tileMaxLimit = 1024
    static let tileSteps = [256, 512, 1024]
    static let canvasMaxSide = 1600
    static let canvasMaxLimit = 2560
    static let pictureByteLimit = 400 * 1024 * 1024
    static let outputDebounce = 0.25
    static let pictureThreads = 3

    static let folderText: [String: (text: String, blocker: String)] = [
        "missing": ("This folder does not exist.", "Choose an existing folder."),
        "disconnected": ("The disk \"{volume}\" is not connected.",
                         "Connect the disk or choose another folder."),
        "not_writable": ("This folder is not writable.", "Choose a writable folder."),
        "not_a_folder": ("This is a file, not a folder.", "Choose an existing folder."),
    ]
    static let subfolderEmpty = "Enter a name, or untick Subfolder."
    static let subfolderInvalid = "Use one folder name (no \"/\" or leading \".\")."
    static let subfolderBlocker = "Enter a valid subfolder name to continue."
    static let notMeasured = "Not measured"
    static let blockedBlocker = "Select a clear film base to continue."
    static let missingShutterError = "Enter a positive shutter speed, for example 125, 1/30 or 2s."
    static let missingShutterNote = "Enter a valid shutter speed for every missing channel to continue."
    static let anchorNames = ["plain": "Flat", "dmin": "D-min", "dmax": "D-max"]
}

/// Python-coercion and text helpers shared by the Convert flow files.
public enum ConvertText {
    static func samePath(_ a: String?, _ b: String?) -> Bool {
        guard let a = a, let b = b else { return false }
        let left = normalisedAbsolute(a)
        let right = normalisedAbsolute(b)
        return left == right
    }

    private static func normalisedAbsolute(_ path: String) -> String {
        let expanded = PyPath.expandUser(path)
        if expanded.hasPrefix("/") {
            return PyPath.normpath(expanded)
        }
        return PyPath.normpath(PyPath.currentDirectory() + "/" + expanded)
    }

    static func displayPath(_ path: String?) -> String {
        guard let path = path else { return "" }
        let text = PyPath.posixPathString(PyPath.expandUser(path))
        let home = PyPath.posixPathString(Paths.homeDirectory())
        if text == home { return "~" }
        if text.hasPrefix(home + "/") {
            return "~" + String(text.dropFirst(home.count))
        }
        return text
    }

    private static func isDecimalDigit(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .decimalNumber
    }

    /// Python re.match(r"^(\D*)(\d+)$", stem): a prefix with no decimal digit
    /// followed by one or more decimal digits.
    private static func splitStem(_ stem: String) -> (prefix: String, digits: String)? {
        let scalars = Array(stem.unicodeScalars)
        guard let firstDigit = scalars.firstIndex(where: isDecimalDigit) else {
            return nil
        }
        for scalar in scalars[firstDigit...] where !isDecimalDigit(scalar) {
            return nil
        }
        let prefix = String(String.UnicodeScalarView(scalars[..<firstDigit]))
        let digits = String(String.UnicodeScalarView(scalars[firstDigit...]))
        return (prefix, digits)
    }

    /// First and last capture stems with an en
    /// dash; a common non-digit prefix and trailing number keep only the last
    /// number after the dash.
    static func span(_ files: [String]) -> String {
        guard let firstPath = files.first, let lastPath = files.last else {
            return ""
        }
        let first = PyPath.stem(firstPath)
        let last = PyPath.stem(lastPath)
        if files.count == 1 { return first }
        if let m1 = splitStem(first), let m2 = splitStem(last),
           m1.prefix.unicodeScalars.elementsEqual(m2.prefix.unicodeScalars) {
            return "\(first)\u{2013}\(m2.digits)"
        }
        return "\(first)\u{2013}\(last)"
    }

    static func formatShutter(_ value: String?) -> String {
        guard let value = value else { return "-" }
        return formatShutter(.string(value))
    }

    /// Typed variant for a nil-able number.
    static func formatShutter(double value: Double?) -> String {
        guard let value = value else { return "-" }
        return formatShutter(.double(value))
    }

    static func formatShutter(_ value: JSONValue?) -> String {
        guard let value = value, !value.isNull else { return "-" }
        guard let seconds = PyText.float(value), seconds.isFinite, seconds > 0 else {
            return "-"
        }
        if seconds >= 1.0 {
            return PyText.percentG(seconds) + " s"
        }
        let denominator = 1.0 / seconds
        guard denominator.isFinite else {
            return PyText.percentG(seconds) + " s"
        }
        let rounded = denominator.rounded(.toNearestOrEven)
        if rounded > 0 && abs(denominator - rounded) < 1e-3 {
            return "1/" + PyText.integerText(rounded) + " s"
        }
        return PyText.percentG(seconds) + " s"
    }

    static func formatNumber(_ value: JSONValue?) -> String {
        guard let value = value, !value.isNull else { return "-" }
        guard let number = PyText.float(value), number.isFinite else { return "-" }
        if number == number.rounded(.towardZero) {
            return PyText.integerText(number)
        }
        return PyText.percentG(number)
    }

    static func formatNumber(double value: Double?) -> String {
        guard let value = value else { return "-" }
        return formatNumber(.double(value))
    }

    static func plural(_ count: Int, _ singular: String, _ pluralWord: String? = nil) -> String {
        let word: String
        if count == 1 {
            word = singular
        } else if let custom = pluralWord, !custom.isEmpty {
            word = custom
        } else {
            word = singular + "s"
        }
        return "\(count) \(word)"
    }

    static func fmtFloat(_ value: JSONValue?, digits: Int = 4, prefix: String = "") -> String {
        guard let value = value, !value.isNull else { return "-" }
        guard let number = PyText.float(value), number.isFinite else { return "-" }
        return prefix + String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"),
                               number)
    }

    static func fmtFloat(double value: Double?, digits: Int = 4, prefix: String = "") -> String {
        guard let value = value else { return "-" }
        return fmtFloat(.double(value), digits: digits, prefix: prefix)
    }

    static func anchorDisplayName(_ name: String?) -> String {
        let text = name ?? ""
        let lowered = text.lowercased()
        if let label = ConvertConstants.anchorNames[lowered] { return label }
        return text
    }

    static func templateLabel(_ name: String?, _ filename: String?) -> String {
        let nameText = name ?? ""
        let fileText = filename ?? ""
        if nameText == "plain" { return "Flat" }
        if !fileText.isEmpty { return "\(nameText) (\(fileText))" }
        return nameText
    }

    static func flatLabel(_ value: JSONValue?) -> String {
        guard let value = value, !value.isNull else { return "None" }
        if case .string(let text) = value {
            if text == "last" { return "Last 3 files" }
            return text
        }
        if case .array = value { return "Chosen files" }
        return pythonString(value)
    }

    static func subfolderProblem(_ name: String?) -> Bool {
        guard let name = name, !name.isEmpty else { return true }
        if name.contains("/") || name.contains(":") || name.hasPrefix(".") {
            return true
        }
        return false
    }

    static func outputProblemTexts(problem: String?, volume: String,
                                   subfolderName: String?) -> (folder: String, sub: String, blocker: String) {
        if problem == "bad_subfolder" ||
            (problem == nil && subfolderName != nil &&
             subfolderProblem(subfolderName)) {
            let error = (subfolderName ?? "").isEmpty
                ? ConvertConstants.subfolderEmpty : ConvertConstants.subfolderInvalid
            return ("", error, ConvertConstants.subfolderBlocker)
        }
        if let problem = problem, let entry = ConvertConstants.folderText[problem] {
            if problem == "disconnected" {
                return (entry.text.replacingOccurrences(
                    of: "{volume}", with: volume), "", entry.blocker)
            }
            return (entry.text, "", entry.blocker)
        }
        return ("", "", "")
    }

    /// Non-finite numbers become null.
    static func jsonable(_ value: JSONValue) -> JSONValue {
        switch value {
        case .double(let number):
            return number.isFinite ? value : .null
        case .array(let items):
            return .array(items.map { jsonable($0) })
        case .object(let object):
            var out = JSONObject()
            for (key, item) in object.pairs {
                out[key] = jsonable(item)
            }
            return .object(out)
        default:
            return value
        }
    }

    static func rejudgeExposures(_ checks: [Check]?, longSet: Bool) -> [Check] {
        var out: [Check] = []
        for check in checks ?? [] {
            if (check.code == "long_set_not_longer" ||
                check.code == "long_set_exposure_unknown") && !longSet {
                continue
            }
            if check.code == "exposures_ok" { continue }
            out.append(check)
        }
        let hasProblem = out.contains { $0.level == "warning" || $0.level == "blocker" }
        if !hasProblem {
            out.append(Check(level: "ok", code: "exposures_ok",
                             text: "Exposures match across the roll."))
        }
        return out
    }

    /// Python sorted() over strings: UTF-8 byte order equals code point order.
    static func sortedStrings(_ values: some Sequence<String>) -> [String] {
        values.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    /// pathlib.Path(path).name.
    static func pathName(_ path: String) -> String {
        let norm = PyPath.posixPathString(path)
        if norm == "/" || norm == "//" || norm == "." { return "" }
        if let slash = norm.lastIndex(of: "/") {
            return String(norm[norm.index(after: slash)...])
        }
        return norm
    }

    /// Orientation from a request; nil where Python raises.
    static func orientationFromRequest(_ request: JSONObject) -> Orientation? {
        try? Orientation.fromRequest(.object(request))
    }

    /// Comma-grouped decimal text of an integer, as the review and measure
    /// summaries show counts and sizes.
    static func commaInt(_ value: Int) -> String {
        let text = String(value)
        let negative = text.hasPrefix("-")
        let digits = negative ? Array(text.dropFirst()) : Array(text)
        var reversed = ""
        var count = 0
        for character in digits.reversed() {
            if count == 3 {
                reversed.append(",")
                count = 0
            }
            reversed.append(character)
            count += 1
        }
        let grouped = String(reversed.reversed())
        return negative ? "-" + grouped : grouped
    }

    private static func isASCIIDigit(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= 0x30 && scalar.value <= 0x39
    }

    private static func digitValue(_ scalar: Unicode.Scalar) -> UInt32? {
        if isASCIIDigit(scalar) { return scalar.value - 0x30 }
        if scalar.properties.generalCategory == .decimalNumber,
           let value = scalar.properties.numericValue,
           value >= 0, value <= 9, value == value.rounded(.towardZero) {
            return UInt32(value)
        }
        return nil
    }

    /// Python int(value) for a JSON value: nil where Python raises
    /// TypeError or ValueError (non-finite doubles included). Returns nil
    /// for values beyond Int64 as well; callers swallow the failure.
    static func int(_ value: JSONValue?) -> Int? { PyConvert.int(value) }

    /// Python int(value % 4) when only the orientation turn is needed; a very
    /// large integer still reduces correctly.
    static func intModulo4(_ value: JSONValue?) -> Int? {
        guard let value = value else { return nil }
        if case .string(let text) = value {
            var scalars = Array(PyText.strip(text).unicodeScalars)
            guard !scalars.isEmpty else { return nil }
            var negative = false
            if scalars[0] == "+" || scalars[0] == "-" {
                negative = scalars[0] == "-"
                scalars.removeFirst()
            }
            guard !scalars.isEmpty else { return nil }
            var mod = 0
            var lastDigit = false
            for (index, scalar) in scalars.enumerated() {
                if scalar == "_" {
                    guard index > 0, index + 1 < scalars.count,
                          isASCIIDigit(scalars[index - 1]),
                          isASCIIDigit(scalars[index + 1]) else { return nil }
                    continue
                }
                guard let digit = digitValue(scalar) else { return nil }
                mod = (mod * 10 + Int(digit)) % 4
                lastDigit = true
            }
            guard lastDigit else { return nil }
            if negative { mod = (4 - mod) % 4 }
            return mod
        }
        guard let number = int(value) else { return nil }
        return ((number % 4) + 4) % 4
    }

}
