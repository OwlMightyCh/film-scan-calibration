import CryptoKit
import Darwin
import Foundation

/// Helpers for the calibration job: the working folder, file
/// hashes, the build revision, the default worker count and the calibration
/// pack lookup.
enum CalibrationEnv {
    /// The job works from
    /// data/sensors when it exists, so relative request paths resolve there.
    static func workerBase(root: String) -> String {
        let sensors = pyJoin([root, "data", "sensors"])
        return PyFile.isDirectory(sensors) ? sensors : PyPath.currentDirectory()
    }

    /// The file-system path used to open `path`, resolving a relative path
    /// against the base folder.
    static func accessPath(_ path: String, base: String) -> String {
        if path.hasPrefix("/") { return PyPath.posixPathString(path) }
        return PyFile.join(base, path)
    }

    /// pathlib joins of several parts: an absolute part replaces what came
    /// before, as `Path(a) / b / c` does.
    static func pyJoin(_ parts: [String]) -> String {
        guard var out = parts.first else { return "." }
        for part in parts.dropFirst() {
            out = PyFile.join(out, part)
        }
        return out
    }

    /// The literal `--flag value` or
    /// `--flag=value` in argv, scanning in order.
    static func argValue(_ argv: [String], _ flag: String) -> String? {
        let prefix = flag + "="
        for (index, item) in argv.enumerated() {
            if item == flag && index + 1 < argv.count {
                return argv[index + 1]
            }
            if item.hasPrefix(prefix) {
                return String(item.dropFirst(prefix.count))
            }
        }
        return nil
    }

    /// The request argument list: `argv`
    /// of the request (an array, or absent/null for none).
    static func requestArgv(_ request: JSONObject) -> [String] {
        guard let value = request["argv"], !value.isNull else { return [] }
        if let items = value.arrayValue {
            return items.map { pythonString($0) }
        }
        if let text = value.stringValue {
            // list("abc") in Python: a string request would split into characters.
            return text.map(String.init)
        }
        return []
    }

    /// The stock is an ECN-2 Vision3 key (route_ecn2.KEYS) and not a C-41 one.
    static let ecn2Stocks: Set<String> = ["50D", "250D", "200T", "500T"]
    static let c41Stocks: Set<String> = [
        "portra400", "portra160", "ektar100", "gold200", "ultramax400",
        "proimage100", "portra800", "fujifilm400", "fujifilm200",
        "fujicolor100", "superiapremium400", "pro400h",
    ]

    /// analysis_main's default_jobs (colorchecker_calibration.py:346).
    static func defaultJobs() -> (jobs: Int, performanceCores: Int?) {
        let perf = sysctlInt("hw.perflevel0.physicalcpu")
        var jobs: Int
        if let perf = perf {
            jobs = perf - 2
        } else {
            let count = ProcessInfo.processInfo.processorCount
            jobs = (count > 0 ? count : 2) / 2 - 1
        }
        if let mem = sysctlInt("hw.memsize") {
            jobs = min(jobs, Int(0.4 * Double(mem) / Double(400 * (1 << 20))))
        }
        return (max(1, jobs), perf)
    }

    /// default_jobs' `jobs:` report line (colorchecker_calibration.py:1133).
    static func jobsLine(_ jobsArg: Int?) -> String {
        if let requested = jobsArg {
            return "jobs: \(max(1, requested)) (--jobs override)"
        }
        let (jobs, perf) = defaultJobs()
        let perfText = perf.map(String.init) ?? "unknown"
        return "jobs: \(jobs) (performance cores \(perfText), reserving 2; efficiency cores left free)"
    }

    private static func sysctlInt(_ name: String) -> Int? {
        guard let result = runProcess("/usr/sbin/sysctl", ["-n", name]),
              result.status == 0,
              let output = String(data: result.stdout, encoding: .utf8),
              let value = parsePythonInt(output) else {
            return nil
        }
        return value
    }

    struct ProcessResult {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    static func runProcess(_ executable: String, _ arguments: [String]) -> ProcessResult? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            return nil
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return ProcessResult(status: process.terminationStatus, stdout: outData, stderr: errData)
    }

    /// paths.build_info(): app_build.json in the checkout, or an empty object.
    static func buildInfo(root: String) -> JSONObject {
        let path = PyFile.join(root, "app_build.json")
        return PyFile.readJSONObject(path) ?? JSONObject()
    }

    /// colorchecker_calibration.py:171 git_revision, with the job's
    /// override: build_info's revision when truthy, else `git rev-parse
    /// --short HEAD` in the checkout.
    static func gitRevision(root: String, buildInfo: JSONObject) -> JSONValue {
        if let revision = buildInfo["revision"], PyConvert.truthy(revision) {
            return revision
        }
        guard let result = runProcess("/usr/bin/git", ["-C", root, "rev-parse", "--short", "HEAD"]),
              let text = String(data: result.stdout, encoding: .utf8) else {
            return .null
        }
        let trimmed = PyText.strip(text)
        return trimmed.isEmpty ? .null : .string(trimmed)
    }

    /// analysis_main:1379: datetime.datetime.now().strftime("%Y-%m-%d %H:%M").
    static func generatedTimestamp(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    /// SHA-256 of a file as lowercase hex (colorchecker_calibration.py:167).
    static func sha256FileHex(_ path: String) throws -> String {
        let fd = Darwin.open(path, O_RDONLY)
        if fd < 0 {
            throw ServiceError.posix(errno, path)
        }
        defer { Darwin.close(fd) }
        var hasher = SHA256()
        let size = 1 << 20
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { buffer.deallocate() }
        while true {
            let got = Darwin.read(fd, buffer, size)
            if got < 0 {
                if errno == EINTR { continue }
                throw ServiceError.posix(errno, path)
            }
            if got == 0 { break }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: got))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Pack root: FILMSCAN_CALIB_PACKS, else the per-user cache folder
    /// (calibration_packs/calib_packs.py:169-170).
    static func packRoot(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let value = environment["FILMSCAN_CALIB_PACKS"], !value.isEmpty {
            return PyPath.expandUser(value)
        }
        return Paths.homeDirectory(environment: environment)
            + "/Library/Caches/film-scan-calibration/calib"
    }

    /// ScanCore's find_pack_dir (Calibrate/Full.cpp): the pack folder whose
    /// manifest.json names `format` under `packRoot`, else the first
    /// candidate folder.
    static func findPackDir(
        _ packRoot: String, _ rels: [String], format: String, base: String
    ) -> String {
        func good(_ folder: String) -> Bool {
            let manifestPath = accessPath(PyFile.join(folder, "manifest.json"), base: base)
            guard let manifest = PyFile.readJSONObject(manifestPath) else { return false }
            if format.isEmpty { return true }
            guard let found = manifest["format"] else { return false }
            if let text = found.stringValue { return text == format }
            if let number = found.intValue, format == "2" { return number == 2 }
            return false
        }
        if good(packRoot) { return packRoot }
        for rel in rels {
            let candidate = pyJoin([packRoot, rel])
            if good(candidate) { return candidate }
        }
        return pyJoin([packRoot, rels.first ?? ""])
    }
}

/// Density Crosstalk ADX16.dctl's parsed parameters
/// (route_ecn2.py:160 parse_crosstalk).
struct CalibrationCrosstalkInfo {
    let label: String
    let pivot: [Double]
    let neutral: [Double]
    let sn: [[Double]]
}

enum CalibrationCrosstalk {
    static let node = "Density Crosstalk ADX16 (EXPERIMENTAL)"
    static let chain = "Vision3 to ADX16.cube -> Density Crosstalk ADX16 -> Printer Lights ADX16 -> ADX (16-bit)"
    static let layerBasis = "per stage: on for S4, S6, S8; off otherwise"

    private static let numeric = "-?\\d+\\.\\d+(?:e[+-]\\d+)?"

    static func parse(project: String, stock: String, base: String) throws -> CalibrationCrosstalkInfo {
        let path = CalibrationEnv.pyJoin([
            project, "dctl", "experimental", "Density Crosstalk ADX16.dctl",
        ])
        guard let text = PyFile.readText(CalibrationEnv.accessPath(path, base: base)) else {
            throw ServiceError.os("cannot read \(path)")
        }
        let ident = "XS_VISION3_" + stock.uppercased()
        // Stock combo labels: DEFINE_UI_PARAMS(stock, Stock, DCTLUI_COMBO_BOX, 0, { ids }, { labels })
        var label = ""
        let combos = regexMatches(
            text, "DEFINE_UI_PARAMS\\(\\s*stock\\s*,[^,]*,[^,]*,[^,]*,\\s*\\{([^}]*)\\}\\s*,\\s*\\{([^}]*)\\}\\s*\\)")
        if let groups = combos.first {
            let ids = groups[0].split(separator: ",", omittingEmptySubsequences: false).map {
                PyText.strip(String($0))
            }
            let labels = groups[1].split(separator: ",", omittingEmptySubsequences: false).map {
                PyText.strip(String($0))
            }
            if let index = ids.firstIndex(of: ident), index < labels.count {
                label = labels[index]
            }
        }
        guard !label.isEmpty else {
            throw ServiceError.runtime("crosstalk: \(ident) absent from the stock combo")
        }
        let blocks = regexMatches(text, "(?:else )?if \\(stock == \(ident)\\)\\s*\\{(.*?)\\n    \\}")
        guard let body = blocks.first?.first else {
            throw ServiceError.runtime("crosstalk: no block for \(ident)")
        }
        var values: [String: Double] = [:]
        for groups in regexMatches(body, "\\b([pmnt]\\w+) = (\(numeric))f") {
            if let number = Double(groups[1]) { values[groups[0]] = number }
        }
        let needed = ["pR", "pG", "pB", "tR", "tB", "m01", "m02", "m10", "m12", "m20", "m21"]
        for name in needed where values[name] == nil {
            throw ServiceError.runtime("crosstalk: block \(ident) is incomplete: \(name)")
        }
        let pivot = [values["pR"]!, values["pG"]!, values["pB"]!]
        let neutral = [values["tR"]!, 1.0, values["tB"]!]
        let sn = [
            [1.0, values["m01"]!, values["m02"]!],
            [values["m10"]!, 1.0, values["m12"]!],
            [values["m20"]!, values["m21"]!, 1.0],
        ]
        return CalibrationCrosstalkInfo(label: label, pivot: pivot, neutral: neutral, sn: sn)
    }

    /// All matches of `pattern`: each result holds the capture groups (1...n)
    /// of one match.
    private static func regexMatches(_ text: String, _ pattern: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return []
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
        var out: [[String]] = []
        for match in matches {
            var groups: [String] = []
            for index in 1..<match.numberOfRanges {
                let range = match.range(at: index)
                groups.append(range.location == NSNotFound ? "" : ns.substring(with: range))
            }
            out.append(groups)
        }
        return out
    }
}
