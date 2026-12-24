import Darwin
import Foundation

/// User settings at the settings file. A missing or corrupt file
/// yields the defaults; unknown top-level keys are dropped on save.
public final class Settings {
    // Default constants.
    public static let recentLimit = 20
    public static let scanLights = ["cutenew_rgb_pro", "other"]
    public static let appearances = ["system", "light", "dark"]
    public static let roles = ["plain", "dmin", "dmax"]
    static let filmFamilies = ["negative", "reversal"]

    public let path: URL
    public var library: String
    public var workers: Int?
    public var camera: String?
    public var geometry: JSONValue?
    public var inspectorWidth: Int?
    public var lastScanFolder: String?
    public var calibrationOutputs: [String: CalibrationOutput] = [:]
    public var skipCleanReview: Bool = true
    public var lastFilmFamily: String?
    public var lastScanMode: String?
    public var lastStock: String?
    public var lastRois: [String: [Double]] = [:]
    public var historyEnabled: Bool = true
    public var recentRolls: [JSONObject] = []
    public var scanLight: String?
    public var setupCompleted: Bool = false
    public var appearance: String = "system"
    public var chartGridHintSeen: Bool = false
    public var notificationPrompted: Bool = false
    public private(set) var needsRecentSeed: Bool = false

    public struct CalibrationOutput: Equatable, Sendable {
        public var folder: String
        public var subfolder: String?
    }

    public init(path: URL? = nil) {
        if let path = path {
            self.path = path
        } else {
            self.path = URL(fileURLWithPath: Paths.defaultSettingsPath())
        }
        self.library = Settings.defaultLibrary()
        load()
    }

    /// The default library folder. The service never imports the
    /// converter, so LIBRARY_DIR is absent and the default folder applies.
    public static func defaultLibrary(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        let home = Paths.homeDirectory(environment: environment)
        return PyPath.posixPathString(PyPath.join(root: home, "Pictures", "Linear scan"))
    }

    // MARK: - Validation helpers

    /// A normalised ROI: [x0, y0, x1, y1] finite floats inside 0...1 with
    /// x0 < x1 and y0 < y1, else nil.
    public static func normalisedROI(_ value: JSONValue?) -> [Double]? {
        guard let value = value, case .array(let items) = value, items.count == 4 else {
            return nil
        }
        var coordinates: [Double] = []
        for item in items {
            let number: Double
            switch item {
            case .int(let integer): number = Double(integer)
            case .double(let double): number = double
            default: return nil
            }
            if !number.isFinite { return nil }
            coordinates.append(number)
        }
        let x0 = coordinates[0], y0 = coordinates[1], x1 = coordinates[2], y1 = coordinates[3]
        guard 0.0 <= x0, x0 < x1, x1 <= 1.0, 0.0 <= y0, y0 < y1, y1 <= 1.0 else {
            return nil
        }
        return coordinates
    }

    private static func boolMember(_ value: JSONValue?, default fallback: Bool) -> Bool {
        if let value = value, case .bool(let flag) = value {
            return flag
        }
        return fallback
    }

    private static func nonEmptyString(_ value: JSONValue?) -> String? {
        if let value = value, case .string(let text) = value, !text.isEmpty {
            return text
        }
        return nil
    }

    private static func intMember(_ value: JSONValue?) -> Int? {
        if let value = value, case .int(let number) = value {
            return number
        }
        return nil
    }

    /// Python `str(Path(text).expanduser())`.
    public static func pythonPath(_ text: String) -> String {
        PyPath.posixPathString(PyPath.expandUser(text))
    }

    // MARK: - Load and save

    @discardableResult
    public func load() -> Settings {
        var data = JSONObject()
        if let contents = try? Data(contentsOf: path),
           let text = String(data: contents, encoding: .utf8),
           let parsed = try? JSONCodec.parse(text),
           let object = parsed.objectValue {
            data = object
        }
        if let library = Settings.nonEmptyString(data["library"]) {
            self.library = Settings.pythonPath(library)
        } else {
            self.library = Settings.defaultLibrary()
        }
        if let workers = Settings.intMember(data["workers"]), workers > 0 {
            self.workers = workers
        } else {
            self.workers = nil
        }
        camera = Settings.nonEmptyString(data["camera"])
        if let geometry = data["geometry"], !geometry.isNull {
            self.geometry = geometry
        } else {
            self.geometry = nil
        }
        if let width = Settings.intMember(data["inspector_width"]), (280...420).contains(width) {
            inspectorWidth = width
        } else {
            inspectorWidth = nil
        }
        if let last = Settings.nonEmptyString(data["last_scan_folder"]) {
            lastScanFolder = Settings.pythonPath(last)
        } else {
            lastScanFolder = nil
        }
        var outputs: [String: CalibrationOutput] = [:]
        if case .object(let rawOutputs)? = data["calibration_outputs"] {
            for key in rawOutputs.keys where !key.isEmpty {
                guard case .object(let entry)? = rawOutputs[key] else { continue }
                guard let folder = Settings.nonEmptyString(entry["folder"]) else { continue }
                var subfolder: String?
                if let rawSubfolder = entry["subfolder"], !rawSubfolder.isNull {
                    guard case .string(let text) = rawSubfolder else { continue }
                    subfolder = text
                }
                outputs[key] = CalibrationOutput(folder: folder, subfolder: subfolder)
            }
        }
        calibrationOutputs = outputs
        skipCleanReview = Settings.boolMember(data["skip_clean_review"], default: true)
        if let family = data["last_film_family"]?.stringValue,
           Settings.filmFamilies.contains(family) {
            lastFilmFamily = family
        } else {
            lastFilmFamily = nil
        }
        lastScanMode = Settings.nonEmptyString(data["last_scan_mode"])
        lastStock = Settings.nonEmptyString(data["last_stock"])
        var rois: [String: [Double]] = [:]
        if case .object(let rawRois)? = data["last_rois"] {
            for role in Settings.roles {
                if let box = Settings.normalisedROI(rawRois[role]) {
                    rois[role] = box
                }
            }
        }
        lastRois = rois
        historyEnabled = Settings.boolMember(data["history_enabled"], default: true)
        if data.contains("recent_rolls") {
            var rolls: [JSONObject] = []
            if case .array(let items)? = data["recent_rolls"] {
                for item in items {
                    guard case .object(let entry) = item else { continue }
                    guard Settings.nonEmptyString(entry["path"]) != nil else { continue }
                    var copy = entry
                    if let existing = copy["last_used"], case .string = existing {
                        // kept as it is
                    } else {
                        copy["last_used"] = .string("")
                    }
                    rolls.append(copy)
                    if rolls.count >= Settings.recentLimit { break }
                }
            }
            recentRolls = rolls
            needsRecentSeed = false
        } else {
            recentRolls = []
            needsRecentSeed = historyEnabled
        }
        if data.contains("scan_light") {
            if let light = data["scan_light"]?.stringValue,
               Settings.scanLights.contains(light) {
                scanLight = light
            } else {
                scanLight = nil
            }
        } else {
            scanLight = camera == nil ? nil : "cutenew_rgb_pro"
        }
        if let completed = data["setup_completed"]?.boolValue {
            setupCompleted = completed
        } else {
            setupCompleted = camera != nil
        }
        if let appearance = data["appearance"]?.stringValue,
           Settings.appearances.contains(appearance) {
            self.appearance = appearance
        } else {
            self.appearance = "system"
        }
        if let hint = data["chart_grid_hint_seen"]?.boolValue {
            chartGridHintSeen = hint
        } else {
            chartGridHintSeen = !calibrationOutputs.isEmpty
        }
        notificationPrompted = Settings.boolMember(
            data["notification_prompted"], default: false)
        return self
    }

    public func toDict() -> JSONObject {
        var data = JSONObject()
        data["library"] = .string(library)
        data["workers"] = .intOrNull(workers)
        data["camera"] = .stringOrNull(camera)
        data["geometry"] = geometry ?? .null
        data["inspector_width"] = .intOrNull(inspectorWidth)
        data["last_scan_folder"] = .stringOrNull(lastScanFolder)
        var outputs = JSONObject()
        for key in calibrationOutputs.keys.sorted() {
            let entry = calibrationOutputs[key]!
            var row = JSONObject()
            row["folder"] = .string(entry.folder)
            row["subfolder"] = .stringOrNull(entry.subfolder)
            outputs[key] = .object(row)
        }
        data["calibration_outputs"] = .object(outputs)
        data["skip_clean_review"] = .bool(skipCleanReview)
        data["last_film_family"] = .stringOrNull(lastFilmFamily)
        data["last_scan_mode"] = .stringOrNull(lastScanMode)
        data["last_stock"] = .stringOrNull(lastStock)
        var rois = JSONObject()
        for role in lastRois.keys.sorted() {
            rois[role] = .array(lastRois[role]!.map { .double($0) })
        }
        data["last_rois"] = .object(rois)
        data["history_enabled"] = .bool(historyEnabled)
        data["recent_rolls"] = .array(recentRolls.map { .object($0) })
        data["scan_light"] = .stringOrNull(scanLight)
        data["setup_completed"] = .bool(setupCompleted)
        data["appearance"] = .string(appearance)
        data["chart_grid_hint_seen"] = .bool(chartGridHintSeen)
        data["notification_prompted"] = .bool(notificationPrompted)
        return data
    }

    /// Writes atomically: a temp file in the same folder, fsync, rename.
    public func save() throws {
        try Settings.writeAtomic(.object(toDict()), to: path)
    }

    // Like Path.mkdir(parents=True, exist_ok=True).
    private static func ensureDirectory(_ url: URL) throws {
        let path = url.path
        if mkdir(path, 0o777) == 0 { return }
        var code = errno
        let parent = url.deletingLastPathComponent()
        if code == ENOENT && parent.path != path {
            try ensureDirectory(parent)
            if mkdir(path, 0o777) == 0 { return }
            code = errno
        }
        var info = stat()
        if stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR { return }
        throw ServiceError.posix(code, path)
    }

    public static func writeAtomic(_ value: JSONValue, to url: URL) throws {
        let parent = url.deletingLastPathComponent()
        try ensureDirectory(parent)
        let text = JSONCodec.encode(value, pretty: true, indent: 1, ensureASCII: true)
        let bytes = Array(text.utf8)
        let directory = parent.path
        var fd: Int32 = -1
        var temporary = ""
        for _ in 0..<100 {
            let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "")
                .prefix(8).lowercased()
            let candidate = directory + "/.settings-\(suffix).json"
            fd = candidate.withCString { open($0, O_WRONLY | O_CREAT | O_EXCL, 0o600) }
            if fd >= 0 {
                temporary = candidate
                break
            }
            if errno != EEXIST {
                throw ServiceError.posix(errno, candidate)
            }
        }
        guard fd >= 0 else {
            throw ServiceError.posix(EEXIST, directory)
        }
        var offset = 0
        var failure: Int32 = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeBytes { buffer in
                Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), bytes.count - offset)
            }
            if written < 0 {
                if errno == EINTR { continue }
                failure = errno
                break
            }
            offset += written
        }
        if failure == 0 && fsync(fd) != 0 {
            failure = errno
        }
        if Darwin.close(fd) != 0 && failure == 0 { failure = errno }
        if failure != 0 {
            _ = unlink(temporary)
            throw ServiceError.posix(failure, temporary)
        }
        if rename(temporary, url.path) != 0 {
            let code = errno
            _ = unlink(temporary)
            throw ServiceError.posix(code, temporary, to: url.path)
        }
    }

    // MARK: - Time stamps

    private static func isoTime(_ date: Date) -> String {
        var whole = time_t(floor(date.timeIntervalSince1970))
        let fraction = date.timeIntervalSince1970 - Double(whole)
        var micros = Int((fraction * 1_000_000.0).rounded())
        if micros >= 1_000_000 {
            micros -= 1_000_000
            whole += 1
        }
        var tm = tm()
        gmtime_r(&whole, &tm)
        var text = String(format: "%04d-%02d-%02dT%02d:%02d:%02d",
                          Int(tm.tm_year) + 1900, Int(tm.tm_mon) + 1, Int(tm.tm_mday),
                          Int(tm.tm_hour), Int(tm.tm_min), Int(tm.tm_sec))
        if micros != 0 {
            text += String(format: ".%06d", micros)
        }
        return text + "+00:00"
    }

    public static func utcNow() -> String {
        isoTime(Date())
    }

    public static func isoMtime(_ path: String) -> String {
        var info = stat()
        let status = path.withCString { stat($0, &info) }
        guard status == 0 else { return utcNow() }
        let seconds = Double(info.st_mtimespec.tv_sec)
            + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000.0
        return isoTime(Date(timeIntervalSince1970: seconds))
    }

    // MARK: - Recent history

    /// One-time seed of recent_rolls
    /// from the library when the settings file holds no recent_rolls.
    public func seedRecentRollsIfNeeded() throws {
        guard needsRecentSeed else { return }
        guard historyEnabled else {
            needsRecentSeed = false
            return
        }
        let rolls = Array(
            Library.listRolls(library: library, calibrationDirs: calibrationDirs())
                .prefix(Settings.recentLimit))
        var entries: [JSONObject] = []
        for roll in rolls {
            var entry = JSONObject()
            entry["path"] = .string(roll.path)
            entry["name"] = .string(roll.name)
            entry["frames"] = .int(roll.frames)
            entry["film_family"] = .stringOrNull(roll.filmFamily)
            entry["measured"] = .stringOrNull(roll.measured)
            entry["calibrated"] = .bool(roll.calibrated)
            let lastUsed = roll.measured ?? Settings.isoMtime(roll.path)
            entry["last_used"] = .string(lastUsed)
            entries.append(entry)
        }
        recentRolls = entries
        needsRecentSeed = false
        try save()
    }

    /// `meta` keys are appended in order; `path` and
    /// `last_used` are set by the recorder.
    public func recordRoll(_ path: String, meta: JSONObject = JSONObject()) throws {
        guard historyEnabled else { return }
        let stored = Settings.pythonPath(path)
        let key = Settings.rollKey(path)
        var entry = JSONObject()
        entry["path"] = .string(stored)
        for (name, value) in meta.pairs where name != "path" && name != "last_used" {
            entry[name] = value
        }
        entry["last_used"] = .string(Settings.utcNow())
        let kept = recentRolls.filter { Settings.rollKey(Settings.entryPath($0)) != key }
        recentRolls = Array(([entry] + kept).prefix(Settings.recentLimit))
        try save()
    }

    public func recordScanFolder(_ path: String) throws {
        guard historyEnabled else { return }
        lastScanFolder = Settings.pythonPath(path)
        try save()
    }

    public func clearHistory() throws {
        recentRolls = []
        lastScanFolder = nil
        needsRecentSeed = false
        try save()
    }

    public func hasHistory() -> Bool {
        !recentRolls.isEmpty || lastScanFolder != nil
    }

    public func recentRollPaths() -> [String] {
        guard historyEnabled else { return [] }
        return recentRolls.compactMap { entry in
            guard let path = entry["path"]?.stringValue, !path.isEmpty else { return nil }
            return path
        }
    }

    private static func entryPath(_ entry: JSONObject) -> JSONValue {
        entry["path"] ?? .null
    }

    public static func rollKey(_ roll: JSONValue) -> String {
        let text: String
        switch roll {
        case .string(let value): text = value
        default: text = pythonString(roll)
        }
        let expanded = PyPath.expandUser(text)
        return PyPath.realPath(expanded)
    }

    public static func rollKey(_ roll: String) -> String {
        let expanded = PyPath.expandUser(roll)
        return PyPath.realPath(expanded)
    }

    // MARK: - Per-roll calibration output memory

    private func entryDir(_ entry: CalibrationOutput) -> String {
        let base = Settings.pythonPath(entry.folder)
        if let subfolder = entry.subfolder, !subfolder.isEmpty {
            return PyPath.join(base, subfolder)
        }
        return base
    }

    public func calibrationOutput(_ roll: String) -> JSONObject? {
        guard let entry = calibrationOutputs[Settings.rollKey(roll)] else { return nil }
        var out = JSONObject()
        out["folder"] = .string(entry.folder)
        out["subfolder"] = .stringOrNull(entry.subfolder)
        return out
    }

    public func setCalibrationOutput(_ roll: String, folder: String,
                                     subfolder: String?) {
        let key = Settings.rollKey(roll)
        let rollPath = Settings.pythonPath(roll)
        let folderPath = Settings.pythonPath(folder)
        let sameFolder = PyPath.realPath(folderPath) == PyPath.realPath(rollPath)
        if sameFolder && subfolder == "colorchecker_calibration" {
            calibrationOutputs.removeValue(forKey: key)
            return
        }
        calibrationOutputs[key] = CalibrationOutput(folder: folderPath, subfolder: subfolder)
    }

    public func calibrationDir(_ roll: String) -> String {
        if let entry = calibrationOutputs[Settings.rollKey(roll)] {
            return entryDir(entry)
        }
        return PyPath.join(Settings.pythonPath(roll), "colorchecker_calibration")
    }

    public func calibrationDirs() -> [(key: String, dir: String)] {
        calibrationOutputs.map { key, entry in
            (key: PyPath.posixPathString(key), dir: entryDir(entry))
        }
    }

    public func markChartGridHintSeen() throws {
        if !chartGridHintSeen {
            chartGridHintSeen = true
            try save()
        }
    }
}
