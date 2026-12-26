import Foundation

/// Record history, roll rows, formatting and the snapshot.
extension AppFlow {
    // MARK: - Formatting helpers

    static let shortcutHint = "\u{2318}O Raw scan  \u{00B7}  \u{21E7}\u{2318}O EXR roll"

    static let startCards: [JSONValue] = [
        .object(JSONObject([
            ("key", .string("convert")),
            ("icon", .string("convert")),
            ("title", .string("Conversion")),
            ("tag", .string("Any film")),
            ("in", .string("Raw scan folder")),
            ("out", .string("Linear EXR roll")),
            ("button_label", .string("Open raw scan folder\u{2026}")),
            ("accessible_name", .string("Open raw scan folder")),
            ("tooltip", .string("Open or drop a raw scan folder (negative or reversal film) to write a linear EXR roll anchored to the film base.")),
            ("primary", .bool(true)),
            ("action", .string("open_scan")),
        ])),
        .object(JSONObject([
            ("key", .string("calibrate")),
            ("icon", .string("calibrate")),
            ("title", .string("Calibration")),
            ("tag", .string("Optional \u{00B7} C-41 & ECN-2")),
            ("in", .string("Negative EXR roll with ColorChecker")),
            ("out", .string("Resolve DCTL values")),
            ("button_label", .string("Open EXR roll\u{2026}")),
            ("accessible_name", .string("Open EXR roll")),
            ("tooltip", .string("Open or drop a converted C-41 or ECN-2 negative EXR roll containing a ColorChecker Classic frame to fit Resolve DCTL values. Optional; done once per stock and camera setup.")),
            ("primary", .bool(false)),
            ("action", .string("open_roll")),
        ])),
    ]

    static func folderDisplay(_ path: String?) -> String {
        var text = ConvertText.displayPath(path)
        if !text.isEmpty && !text.hasSuffix("/") { text += "/" }
        return text
    }

    static func shortDate(_ text: String) -> String {
        let prefix = String(text.prefix(10))
        guard let (year, month, day) = parseISODate(prefix) else { return text }
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep",
                      "Oct", "Nov", "Dec"]
        let today = Calendar.current.component(.year, from: Date())
        let suffix = year == today ? "" : " \(year)"
        return "\(day) \(months[month - 1])\(suffix)"
    }

    private static func parseISODate(_ text: String) -> (Int, Int, Int)? {
        let scalars = Array(text.unicodeScalars)
        func digit(_ index: Int) -> Int? {
            guard index < scalars.count, scalars[index].value >= 0x30,
                  scalars[index].value <= 0x39 else { return nil }
            return Int(scalars[index].value - 0x30)
        }
        var year = 0, month = 0, day = 0
        if scalars.count == 10 && scalars[4] == "-" && scalars[7] == "-" {
            guard let y0 = digit(0), let y1 = digit(1), let y2 = digit(2), let y3 = digit(3),
                  let m0 = digit(5), let m1 = digit(6),
                  let d0 = digit(8), let d1 = digit(9) else { return nil }
            year = y0 * 1000 + y1 * 100 + y2 * 10 + y3
            month = m0 * 10 + m1
            day = d0 * 10 + d1
        } else if scalars.count == 8 {
            var values: [Int] = []
            for index in 0..<8 {
                guard let value = digit(index) else { return nil }
                values.append(value)
            }
            year = values[0] * 1000 + values[1] * 100 + values[2] * 10 + values[3]
            month = values[4] * 10 + values[5]
            day = values[6] * 10 + values[7]
        } else if scalars.count == 10 && scalars[4] == "-" && scalars[5] == "W"
                    && scalars[8] == "-" {
            guard let y0 = digit(0), let y1 = digit(1), let y2 = digit(2), let y3 = digit(3),
                  let w0 = digit(6), let w1 = digit(7), let d = digit(9) else { return nil }
            let isoYear = y0 * 1000 + y1 * 100 + y2 * 10 + y3
            let week = w0 * 10 + w1
            guard (1...53).contains(week), (1...7).contains(d) else { return nil }
            var calendar = Calendar(identifier: .iso8601)
            calendar.timeZone = TimeZone.current
            var components = DateComponents()
            components.yearForWeekOfYear = isoYear
            components.weekOfYear = week
            components.weekday = d
            guard let date = calendar.date(from: components) else { return nil }
            let gregorian = Calendar(identifier: .gregorian)
            let parts = gregorian.dateComponents([.year, .month, .day], from: date)
            guard let y = parts.year, let m = parts.month, let dd = parts.day else {
                return nil
            }
            year = y; month = m; day = dd
        } else {
            return nil
        }
        guard (1...12).contains(month) else { return nil }
        let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard year >= 1, day >= 1, day <= lengths[month - 1] else { return nil }
        return (year, month, day)
    }

    func rollMeta(_ roll: RollSummary) -> String {
        let unit = roll.frames == 1 ? "frame" : "frames"
        var meta = "\(roll.frames) \(unit)"
        if roll.filmFamily == "reversal" {
            meta += " \u{00B7} Reversal"
        }
        if let measured = roll.measured, !measured.isEmpty {
            meta += " \u{00B7} \(AppFlow.shortDate(measured))"
        }
        return meta
    }

    func rollRow(_ roll: RollSummary) -> JSONObject {
        var row = JSONObject()
        row["name"] = .string(roll.name)
        row["meta"] = .string(rollMeta(roll))
        row["state"] = .string(roll.calibrated ? "Calibrated" : "Converted")
        row["path"] = .string(roll.path)
        row["film_family"] = .stringOrNull(roll.filmFamily)
        row["frames"] = .int(roll.frames)
        row["measured"] = .stringOrNull(roll.measured)
        row["calibrated"] = .bool(roll.calibrated)
        row["baked"] = .bool(roll.baked)
        row["stock"] = roll.stock ?? .null
        row["chart_frame"] = roll.chartFrame ?? .null
        return row
    }

    // MARK: - Record history

    func recentEntry(_ path: String) -> JSONObject? {
        let key = AppFlow.pathKey(path)
        for entry in settings.recentRolls {
            if let entryPath = entry["path"]?.stringValue,
               AppFlow.pathKey(entryPath) == key {
                return entry
            }
        }
        return nil
    }

    func recordRoll(_ path: String, meta: JSONObject) {
        if !settings.historyEnabled { return }
        let folder = PyFile.expand(path)
        let existing = recentEntry(folder)
        var data = JSONObject()
        if let existing = existing {
            for (key, value) in existing.pairs
                where key != "path" && key != "last_used" {
                data[key] = value
            }
        }
        if !data.contains("name") {
            data["name"] = .string(PyFile.name(folder))
        }
        for (key, value) in meta.pairs {
            data[key] = value
        }
        try? settings.recordRoll(folder, meta: data)
    }

    func recordFinishedConversion() {
        let currentResult = result ?? JSONObject()
        var out = jobOutputFolder
        if let outDir = currentResult["out_dir"], outDir.isTruthy {
            out = PyFile.expand(PyFile.pyStr(outDir))
        }
        guard let outFolder = out else { return }
        var meta = JSONObject()
        meta["name"] = .string(PyFile.name(outFolder))
        meta["calibrated"] = .bool(false)
        if let framesValue = currentResult["frames"], case .int(let frames) = framesValue {
            meta["frames"] = .int(frames)
        } else if conversionFrameCount != 0 {
            meta["frames"] = .int(conversionFrameCount)
        }
        let request = pickTruthyObject(jobRequest) ?? pickTruthyObject(convertRequest)
            ?? JSONObject()
        var family: JSONValue? = request["film_family"]
        var measured: String?
        if let anchorJson = currentResult["anchor_json"],
           case .string(let anchorText) = anchorJson, !anchorText.isEmpty {
            var record = JSONObject()
            if let text = PyFile.readText(anchorText),
               let value = try? JSONCodec.parse(text),
               let object = value.objectValue {
                record = object
            }
            if let recordFamily = record["film_family"],
               case .string(let text) = recordFamily {
                family = .string(text)
            }
            if let recordMeasured = record["measured"],
               case .string(let text) = recordMeasured {
                measured = text
            }
        }
        if let family = family, case .string(let text) = family, !text.isEmpty {
            meta["film_family"] = .string(text)
        }
        if let measured = measured, !measured.isEmpty {
            meta["measured"] = .string(measured)
        }
        recordRoll(outFolder, meta: meta)
    }

    func recordFinishedCalibration() {
        let request = pickTruthyObject(jobRequest) ?? JSONObject()
        var path: String?
        if let roll = request["roll"], roll.isTruthy {
            path = PyFile.pyStr(roll)
        }
        if path == nil {
            path = rollFolder
        }
        guard let chosen = path else { return }
        var meta = JSONObject()
        meta["calibrated"] = .bool(true)
        recordRoll(chosen, meta: meta)
    }

    static func outputsKey(_ settings: Settings) -> String {
        var text = ""
        for key in PyFile.sorted(Array(settings.calibrationOutputs.keys)) {
            let entry = settings.calibrationOutputs[key]!
            text += key + "\u{0}" + entry.folder + "\u{0}"
                + (entry.subfolder ?? "\u{1}") + "\u{2}"
        }
        return text
    }

    func loadedRolls() -> [RollSummary] {
        guard settings.historyEnabled else {
            recentRolls = []
            recentKey = nil
            return []
        }
        let paths = settings.recentRollPaths()
        let key = RecentKey(paths: paths, outputs: AppFlow.outputsKey(settings),
                            historyOn: true)
        if key == recentKey { return recentRolls }
        let rolls = Library.listRecentRolls(paths: paths,
                                            calibrationDirs: settings.calibrationDirs())
        recentRolls = rolls
        recentKey = key
        return rolls
    }

    struct RecentEntry {
        let path: String
        let name: String
        let filmFamily: String?
    }

    func recentRollEntries() -> [RecentEntry] {
        var known: [String: RollSummary] = [:]
        for roll in loadedRolls() {
            known[AppFlow.pathKey(roll.path)] = roll
        }
        var entries: [RecentEntry] = []
        for raw in settings.recentRolls {
            guard let rawPath = raw["path"]?.stringValue, !rawPath.isEmpty else { continue }
            let path = PyFile.expand(rawPath)
            if !PyFile.isDirectory(path) { continue }
            let roll = known[AppFlow.pathKey(path)]
            var name: String? = raw["name"]?.stringValue
            if name == nil || name!.isEmpty {
                name = roll?.name
            }
            if name == nil || name!.isEmpty {
                name = PyFile.name(path)
            }
            let rawFamily = raw["film_family"]
            var family: String?
            if let rawFamily = rawFamily, !rawFamily.isNull {
                family = rawFamily.stringValue
            } else {
                var resolved = roll?.filmFamily
                if resolved == nil {
                    resolved = Library.rollFilmFamily(path)
                }
                family = resolved
            }
            entries.append(RecentEntry(path: path, name: name ?? PyFile.name(path),
                                       filmFamily: family))
        }
        return entries
    }

    func recentMenu() -> JSONValue {
        if !settings.historyEnabled {
            var disabled = JSONObject()
            disabled["kind"] = .string("disabled")
            disabled["label"] = .string("History is off")
            return .array([.object(disabled)])
        }
        var items: [JSONValue] = []
        var added = false
        if let last = settings.lastScanFolder {
            var header = JSONObject()
            header["kind"] = .string("header")
            header["label"] = .string("Conversion")
            items.append(.object(header))
            var item = JSONObject()
            item["kind"] = .string("item")
            item["label"] = .string(ConvertText.displayPath(last))
            item["action"] = .string("open_scan")
            item["path"] = .string(PyFile.pathString(last))
            items.append(.object(item))
            added = true
        }
        let negativeRolls = recentRollEntries().filter { $0.filmFamily != "reversal" }
        if !negativeRolls.isEmpty {
            if added {
                var separator = JSONObject()
                separator["kind"] = .string("separator")
                items.append(.object(separator))
            }
            var header = JSONObject()
            header["kind"] = .string("header")
            header["label"] = .string("Calibration")
            items.append(.object(header))
            for entry in negativeRolls.prefix(10) {
                var item = JSONObject()
                item["kind"] = .string("item")
                item["label"] = .string(entry.name)
                item["action"] = .string("open_roll")
                item["path"] = .string(entry.path)
                items.append(.object(item))
            }
            added = true
        }
        if !added {
            var disabled = JSONObject()
            disabled["kind"] = .string("disabled")
            disabled["label"] = .string("No recent items")
            return .array([.object(disabled)])
        }
        var separator = JSONObject()
        separator["kind"] = .string("separator")
        items.append(.object(separator))
        var clear = JSONObject()
        clear["kind"] = .string("item")
        clear["label"] = .string("Clear Menu")
        clear["action"] = .string("clear_history")
        items.append(.object(clear))
        return .array(items)
    }

    func hasRecentMenuItems() -> Bool {
        if !settings.historyEnabled { return false }
        if settings.lastScanFolder != nil { return true }
        return recentRollEntries().contains { $0.filmFamily != "reversal" }
    }

    // MARK: - Folder classification

    static func classifyFolder(_ path: String) -> String {
        let folder = PyFile.expand(path)
        if !PyFile.exists(folder) { return "missing" }
        if PyFile.isFile(folder) { return "file" }
        if !PyFile.isDirectory(folder) { return "none" }
        guard let names = PyFile.entries(folder) else { return "none" }
        var hasExr = false
        var hasJson = false
        var hasScan = false
        let exts = Cameras.rawExts + Cameras.tiffExts
        for name in names {
            let entry = PyFile.join(folder, name)
            if !PyFile.isFile(entry) { continue }
            let suffix = PyFile.suffix(entry).lowercased()
            if suffix == ".exr" { hasExr = true }
            if suffix == ".json" { hasJson = true }
            if exts.contains(suffix) { hasScan = true }
        }
        if hasExr && hasJson { return "roll" }
        if hasScan { return "scan" }
        return "none"
    }

    // MARK: - Snapshot pieces

    func stepsSnapshot() -> JSONObject {
        let state = machine.state
        let visible = !(state == .FIRST_RUN || state == .START
            || state == .CONVERT_EMPTY || state == .CALIBRATE_EMPTY)
        let (steps, current, failed) = StateMachine.step(for: state)
        var out = JSONObject()
        out["visible"] = .bool(visible)
        out["titles"] = .array(visible ? steps.map { .string($0) } : [])
        out["current"] = .int(current)
        out["failed"] = .intOrNull(failed)
        return out
    }

    func firstRunSnapshot() -> JSONObject {
        let camera = settings.camera
        let light = settings.scanLight
        let cameras = Cameras.cameraNames()
        var labels = JSONObject()
        for name in cameras {
            labels[name] = .string(Cameras.cameraLabel(name))
        }
        var out = JSONObject()
        out["title"] = .string(AppFlow.appName)
        out["heading"] = .string("Scanning setup")
        out["scope"] = .string("Used for Calibration.")
        out["camera"] = .stringOrNull(camera)
        if let camera = camera, !camera.isEmpty {
            out["camera_label"] = .string(Cameras.cameraLabel(camera))
        } else {
            out["camera_label"] = .null
        }
        out["scan_light"] = .stringOrNull(light)
        out["cameras"] = .array(cameras.map { .string($0) })
        out["camera_labels"] = .object(labels)
        out["camera_placeholder"] = .string("Choose a camera\u{2026}")
        out["light_placeholder"] = .string("Choose light source\u{2026}")
        out["lights"] = .array([
            .object(JSONObject([
                ("label", .string("CuteNew RGB Pro Light Source")),
                ("value", .string("cutenew_rgb_pro")),
            ])),
            .object(JSONObject([
                ("label", .string("Other light source")),
                ("value", .string("other")),
            ])),
        ])
        out["scan_light_tooltip"] = .string(AppFlow.scanLightTooltip)
        out["light_note"] = .string("Calibration requires the CuteNew RGB Pro Light Source.")
        out["light_note_visible"] = .bool(light == "other")
        out["blocker"] = .string("Choose a camera and scan light, or skip.")
        let hasCamera = !(camera == nil || camera!.isEmpty)
        let hasLight = !(light == nil || light!.isEmpty)
        out["continue_enabled"] = .bool(hasCamera && hasLight)
        out["skip_label"] = .string("Skip for now")
        out["continue_label"] = .string("Continue")
        out["footer"] = .string("Change later in Settings (\u{2318},)")
        return out
    }

    func recentSnapshot(_ rows: [JSONObject], emptyText: String) -> JSONObject {
        let historyOn = settings.historyEnabled
        var out = JSONObject()
        out["rows"] = .array(rows.map { .object($0) })
        out["empty_text"] = .string(historyOn ? emptyText : "History is off.")
        out["history_enabled"] = .bool(historyOn)
        out["clear_visible"] = .bool(historyOn && !rows.isEmpty)
        return out
    }

    func startSnapshot() -> JSONObject {
        let rows = loadedRolls().map { rollRow($0) }
        var footer = JSONObject()
        footer["library"] = .string(ConvertText.displayPath(settings.library))
        footer["settings_label"] = .string("Settings\u{2026}")
        var out = JSONObject()
        out["title"] = .string(AppFlow.appName)
        out["cards"] = .array(AppFlow.startCards)
        out["recent"] = .object(recentSnapshot(rows, emptyText: "No recent rolls."))
        out["footer"] = .object(footer)
        out["hint"] = .string(AppFlow.shortcutHint)
        return out
    }

    func emptySnapshot() -> JSONObject {
        let rolls = loadedRolls()
        let rows = rolls.map { rollRow($0) }
        let historyOn = settings.historyEnabled
        let last = settings.lastScanFolder
        var lastOk = false
        if let last = last, !last.isEmpty {
            lastOk = PyFile.isDirectory(PyFile.expand(last))
        }
        let negativeRows = rows.filter { $0["film_family"]?.stringValue != "reversal" }
        let footerWorkers = settings.workers.map { "\($0) workers" } ?? "Default workers"
        let camera = settings.camera
        let cameraName: String
        if let camera = camera, !camera.isEmpty {
            cameraName = Cameras.cameraLabel(camera)
        } else {
            cameraName = "No default camera"
        }
        let lightName = settings.scanLight == "other" ? "Other light" : "CuteNew RGB Pro"
        let calibrateFooter = "\(cameraName) \u{00B7} \(lightName)"

        var convert = JSONObject()
        convert["mode"] = .string("convert")
        convert["title"] = .string(AppFlow.appName)
        convert["heading"] = .string("Conversion")
        convert["body"] = .string("Raw captures of any film to linear EXR.")
        convert["button_label"] = .string("Open raw scan folder\u{2026}")
        convert["button_name"] = .string("Open raw scan folder")
        convert["button_tooltip"] = .string("Open or drop a raw scan folder (single shots, pixel-shift or long-exposure sets, with optional flats) to write a linear EXR roll.")
        convert["hint"] = .string("\u{2318}O Raw scan")
        var convertFooter = JSONObject()
        convertFooter["workers"] = .string(footerWorkers)
        convertFooter["settings_label"] = .string("Settings\u{2026}")
        convert["footer"] = .object(convertFooter)
        var lastRaw = JSONObject()
        lastRaw["visible"] = .bool(lastOk && historyOn)
        lastRaw["path"] = .string(lastOk ? ConvertText.displayPath(last) : "")
        lastRaw["can_open"] = .bool(lastOk)
        convert["last_raw"] = .object(lastRaw)
        convert["recent_title"] = .string("Recent conversions")
        convert["recent"] = .object(recentSnapshot(rows, emptyText: "No recent conversions."))

        var calibrate = JSONObject()
        calibrate["mode"] = .string("calibrate")
        calibrate["title"] = .string(AppFlow.appName)
        calibrate["heading"] = .string("Calibration")
        calibrate["body"] = .string("Optional \u{00B7} C-41 and ECN-2 colour negatives only.\nRequires a ColorChecker frame and CuteNew RGB Pro Light Source.")
        calibrate["button_label"] = .string("Open EXR roll\u{2026}")
        calibrate["button_name"] = .string("Open EXR roll")
        calibrate["button_tooltip"] = .string("Open or drop a converted C-41 or ECN-2 negative EXR roll containing a ColorChecker Classic frame to fit Resolve DCTL values. Optional; done once per stock and camera setup.")
        calibrate["hint"] = .string("\u{21E7}\u{2318}O EXR roll")
        var calibrationFooter = JSONObject()
        calibrationFooter["text"] = .string(calibrateFooter)
        calibrationFooter["color"] = .string(
            settings.scanLight == "other" ? "status_warn_text" : "text_muted")
        calibrationFooter["settings_label"] = .string("Settings\u{2026}")
        calibrate["footer"] = .object(calibrationFooter)
        calibrate["recent_title"] = .string("Recent negative rolls")
        calibrate["recent"] = .object(recentSnapshot(negativeRows,
                                                     emptyText: "No recent negative rolls."))

        var out = JSONObject()
        out["convert"] = .object(convert)
        out["calibrate"] = .object(calibrate)
        return out
    }

    func progressDict() -> JSONObject {
        let p = progress
        var out = JSONObject()
        out["phase"] = .stringOrNull(p.phase)
        out["phases"] = .array(p.phases.map { .string($0) })
        out["anchor_done"] = .object(p.anchorDoneDict)
        out["anchor_order"] = .array(p.anchorOrder.map { .string($0) })
        out["anchor_active"] = .array(PyFile.sorted(Array(p.anchorActive)).map { .string($0) })
        out["anchor_failed"] = .stringOrNull(p.anchorFailed)
        out["bake_done"] = .object(p.bakeDoneDict)
        out["bake_order"] = .array(p.bakeOrder.map { .string($0) })
        out["bake_active"] = .array(PyFile.sorted(Array(p.bakeActive)).map { .string($0) })
        out["bake_failed"] = .stringOrNull(p.bakeFailed)
        out["started_order"] = .array(p.startedOrder.map { .int($0) })
        out["anchor_counts"] = .array([.int(p.anchorCounts.0), .int(p.anchorCounts.1)])
        out["bake_counts"] = .array([.int(p.bakeCounts.0), .int(p.bakeCounts.1)])
        out["staged_count"] = .int(p.stagedCount())
        out["anchor_done_count"] = .int(p.anchorDoneCount())
        out["done_frames"] = .array(p.bakeFramesDone().sorted().map { .int($0) })
        out["active_frames"] = .array(p.bakeFramesActive().sorted().map { .int($0) })
        out["failed_frame"] = .intOrNull(p.bakeFailedFrame())
        var durations = JSONObject()
        for (key, value) in p.bakeDurations() {
            durations[String(key)] = .double(value)
        }
        out["durations"] = .object(durations)
        return out
    }

    func jobSnapshot() -> JSONObject {
        let running = job != nil
        var out = JSONObject()
        out["running"] = .bool(running)
        out["flow"] = running ? .stringOrNull(jobFlow) : .null
        out["module"] = running ? .stringOrNull(jobModule) : .null
        out["kind"] = running ? .stringOrNull(jobKind) : .null
        out["request"] = jobRequest.map { .object($0) } ?? .null
        out["step"] = jobStep.map { .object($0) } ?? .null
        out["progress"] = .object(progressDict())
        out["started_at"] = running ? .doubleOrNull(jobStartedAt) : .null
        out["elapsed"] = running ? .double(elapsed()) : .doubleOrNull(jobElapsed)
        out["log"] = .array(lines.suffix(AppFlow.logTail).map { .string($0) })
        out["last_outcome"] = .stringOrNull(lastOutcome)
        return out
    }

    func orientationFromRequest(_ request: JSONObject) -> (Bool, String) {
        guard let orientation = ConvertText.orientationFromRequest(request)
        else { return (true, "") }
        return (orientation.isDefault, orientation.label)
    }

    func filmFamily(request: JSONObject, result: JSONObject, outDir: String,
                    anchorJson: JSONValue?) -> String {
        var family = ""
        if let raw = request["film_family"], raw.isTruthy {
            family = pythonString(raw).lowercased()
        }
        if family == "negative" || family == "reversal" {
            return family
        }
        var anchor: JSONValue?
        if let fromResult = result["anchor_json"], fromResult.isTruthy {
            anchor = fromResult
        } else if let fromRequest = request["anchor_json"], fromRequest.isTruthy {
            anchor = fromRequest
        }
        let rollDir: String
        if let anchor = anchor {
            rollDir = PyPath.parent(PyFile.pathString(pythonString(anchor)))
        } else {
            rollDir = outDir
        }
        if Library.rollJSONPath(rollDir) != nil {
            return Library.rollFilmFamily(rollDir)
        }
        return family == "reversal" ? "reversal" : "negative"
    }

    func doneSnapshot() -> JSONObject {
        let currentResult = result ?? JSONObject()
        let request = pickTruthyObject(jobRequest) ?? pickTruthyObject(convertRequest)
            ?? JSONObject()
        var outValue: JSONValue?
        if let fromResult = currentResult["out_dir"], fromResult.isTruthy {
            outValue = fromResult
        } else if let fromRequest = request["out_dir"], fromRequest.isTruthy {
            outValue = fromRequest
        }
        let outDir: String = outValue.map { PyFile.expand(PyFile.pyStr($0)) } ?? "."
        let rollName: String
        if let roll = request["roll"], roll.isTruthy {
            rollName = pythonString(roll)
        } else {
            rollName = PyFile.name(outDir)
        }
        var fileList: [String] = []
        if let files = currentResult["files"], case .array(let items) = files,
           !items.isEmpty {
            fileList = items.map { pythonString($0) }
        } else {
            let fallback: [JSONValue] = [
                currentResult["frames"] ?? .null,
                conversionFrameCount != 0 ? .int(conversionFrameCount) : .null,
                request["_frames"] ?? .null,
                .int(0),
            ]
            let chosen = fallback.first(where: { $0.isTruthy }) ?? .int(0)
            let count = ConvertText.int(chosen) ?? 0
            if count > 0 {
                fileList = (1...count).map { String(format: "%04d.exr", $0) }
            }
        }
        let frameCount = fileList.count
        let anchorJson = currentResult["anchor_json"]
        let jsonName: String
        let anchorPath: String
        if let anchorJson = anchorJson, anchorJson.isTruthy {
            jsonName = PyFile.name(PyFile.pyStr(anchorJson))
            anchorPath = pythonString(anchorJson)
        } else {
            jsonName = rollName + ".json"
            anchorPath = PyFile.join(outDir, jsonName)
        }
        let (orientationDefault, orientationLabel) = orientationFromRequest(request)
        let family = filmFamily(request: request, result: currentResult, outDir: outDir,
                                anchorJson: anchorJson)
        let isReversal = family == "reversal"
        var dminFrame = 1
        if let raw = request["dmin_frame"], raw.isTruthy, let number = ConvertText.int(raw) {
            dminFrame = number
        }
        let dmin = currentResult["dmin_exr_scale"]?.objectValue ?? JSONObject()
        let gain = currentResult["gain"]?.objectValue ?? JSONObject()
        var rows: [JSONValue] = []
        for channel in ["R", "G", "B"] {
            let dminText = dmin.contains(channel)
                ? ConvertText.fmtFloat(dmin[channel], digits: 4) : "-"
            let gainText = gain.contains(channel)
                ? ConvertText.fmtFloat(gain[channel], digits: 4, prefix: "\u{00D7}") : "-"
            rows.append(.array([.string(channel), .string(dminText), .string(gainText)]))
        }
        var dmaxText: String?
        if let approved = approvedValues,
           let dmaxValue = approved["dmax_above_base"],
           let dmax = dmaxValue.objectValue {
            let parts = ["R", "G", "B"].map {
                ConvertText.fmtFloat(dmax[$0], digits: 2)
            }
            dmaxText = parts.joined(separator: " / ") + " D"
        }
        var parts = [ConvertText.plural(frameCount, "frame"),
                     isReversal ? "Reversal" : "Negative"]
        if !orientationDefault {
            parts.append(orientationLabel)
        }
        let headerTitle = (frameCount == 1 ? "1 frame" : "\(frameCount) frames")
            + " written"
        let elapsedText = jobElapsed.map { formatElapsed($0) } ?? "-"
        var summary = JSONObject()
        summary["folder"] = .string(ConvertText.displayPath(outDir))
        summary["first"] = .string(fileList.first ?? "-")
        summary["last"] = .string(fileList.last ?? "-")
        summary["record"] = .string(jsonName)
        summary["time"] = .string(elapsedText)
        if !orientationDefault {
            summary["orientation"] = .string(orientationLabel)
        }
        var orientation = JSONObject()
        orientation["default"] = .bool(orientationDefault)
        orientation["label"] = .string(orientationLabel)
        var footer = JSONObject()
        footer["primary"] = .string("Convert another")
        footer["primary_enabled"] = .bool(true)
        footer["secondary"] = isReversal ? .null : .string("Calibrate this roll")
        footer["secondary_enabled"] = .bool(!isReversal)

        var out = JSONObject()
        out["title"] = .string(rollName)
        out["roll_name"] = .string(rollName)
        out["subtitle"] = .string(parts.joined(separator: " \u{00B7} "))
        out["out_dir"] = .string(outDir)
        out["out_dir_display"] = .string(ConvertText.displayPath(outDir))
        out["files"] = .array(fileList.map { .string($0) })
        out["frame_count"] = .int(frameCount)
        out["json_name"] = .string(jsonName)
        out["anchor_path"] = .string(anchorPath)
        out["elapsed"] = .doubleOrNull(jobElapsed)
        out["elapsed_text"] = .string(elapsedText)
        out["film_family"] = .string(family)
        out["is_reversal"] = .bool(isReversal)
        out["orientation"] = .object(orientation)
        out["dmin_frame"] = .int(dminFrame)
        out["header_title"] = .string(headerTitle)
        out["anchor_rows"] = .array(rows)
        out["dmax_text"] = .stringOrNull(dmaxText)
        out["summary"] = .object(summary)
        out["footer"] = .object(footer)
        return out
    }

    func pythonIndex(_ value: JSONValue, _ index: Int) -> JSONValue? {
        switch value {
        case .array(let items):
            return items.indices.contains(index) ? items[index] : nil
        case .string(let text):
            let scalars = Array(text.unicodeScalars)
            return scalars.indices.contains(index)
                ? .string(String(scalars[index])) : nil
        default:
            return nil
        }
    }

    func intOrZero(_ value: JSONValue?) -> Int? {
        guard let value = value, value.isTruthy else { return 0 }
        return ConvertText.int(value)
    }

    func roiSupportsActualSize() -> Bool {
        guard let convert = convertLink else { return false }
        let snapshot = convert.snapshot()
        let root: JSONObject
        if let object = snapshot.objectValue {
            root = object
        } else if !snapshot.isTruthy {
            root = JSONObject()
        } else {
            return false
        }
        let measure: JSONObject
        if let raw = root["measure"], raw.isTruthy {
            guard let object = raw.objectValue else { return false }
            measure = object
        } else {
            measure = JSONObject()
        }
        let current: JSONObject
        if let raw = measure["current"], raw.isTruthy {
            guard let object = raw.objectValue else { return false }
            current = object
        } else {
            current = JSONObject()
        }
        guard nonNull(current["image"]) != nil else { return false }
        let stepValue: JSONValue
        if let raw = current["step"], raw.isTruthy { stepValue = raw } else { stepValue = .int(0) }
        guard let step = ConvertText.int(stepValue), step == 1 else { return false }
        let preview: JSONValue
        if let raw = current["preview_size"], raw.isTruthy {
            preview = raw
        } else {
            preview = .array([.int(0), .int(0)])
        }
        let frame: JSONObject
        if let raw = current["frame"], raw.isTruthy {
            guard let object = raw.objectValue else { return false }
            frame = object
        } else {
            frame = JSONObject()
        }
        guard let p0 = pythonIndex(preview, 0), let p1 = pythonIndex(preview, 1),
              let p0i = ConvertText.int(p0), let p1i = ConvertText.int(p1),
              let width = intOrZero(frame["width"]),
              let height = intOrZero(frame["height"]) else { return false }
        return p0i == width && p1i == height && width > 0 && height > 0
    }

    func calibrateChartZoom() -> (Bool, Bool) {
        guard let calibrate = calibrateLink else { return (false, false) }
        let snapshot = calibrate.snapshot()
        let root: JSONObject
        if let object = snapshot.objectValue {
            root = object
        } else if !snapshot.isTruthy {
            root = JSONObject()
        } else {
            return (false, false)
        }
        let reversal = root["reversal_blocked"]?.isTruthy ?? false
        let chartKey: JSONValue? = reversal ? nil : root["chart_key"]
        let hasChartKey = chartKey != nil && !(chartKey?.isNull ?? true)
        let gridIsNone = root["grid"] == nil || (root["grid"]?.isNull ?? false)
        if reversal || !hasChartKey || gridIsNone { return (false, false) }
        let preview = root["preview"]
        return (true, preview != nil && !(preview?.isNull ?? false))
    }

    func calibrateHasResult() -> Bool {
        guard let calibrate = calibrateLink else { return false }
        let snapshot = calibrate.snapshot()
        let root: JSONObject
        if let object = snapshot.objectValue {
            root = object
        } else if !snapshot.isTruthy {
            root = JSONObject()
        } else {
            return false
        }
        let results: JSONObject
        if let raw = root["results"], raw.isTruthy {
            guard let object = raw.objectValue else { return false }
            results = object
        } else {
            results = JSONObject()
        }
        return results["has_result"]?.isTruthy ?? false
    }

    func menuActions() -> JSONObject {
        let state = machine.state
        let locked = LOCKED_STATES.contains(state)
        var zoomOk = false
        var actualOk = false
        if state == .CONVERT_SETUP && !locked {
            zoomOk = true
            actualOk = true
        } else if state == .CONVERT_ROI {
            zoomOk = true
            actualOk = roiSupportsActualSize()
        } else if state == .CALIBRATE_SETUP && !locked {
            (zoomOk, actualOk) = calibrateChartZoom()
        }
        let inResults = state == .CALIBRATE_RESULTS && !locked
        var out = JSONObject()
        out["resolve_values"] = .bool(inResults)
        out["diagnostics"] = .bool(inResults)
        out["zoom_in"] = .bool(zoomOk)
        out["zoom_out"] = .bool(zoomOk)
        out["zoom_fit"] = .bool(zoomOk)
        out["zoom_actual"] = .bool(actualOk)
        out["toggle_job_log"] = .bool(true)
        let openReport = state == .CALIBRATE_RESULTS && calibrateHasResult()
        out["open_html_report"] = .bool(openReport)
        return out
    }

    func actionsSnapshot() -> JSONObject {
        let state = machine.state
        let locked = LOCKED_STATES.contains(state)
        let firstRun = state == .FIRST_RUN
        let canOpen = !locked && !firstRun
        let mode = StateMachine.mode(for: state)
        var actions = JSONObject()
        actions["open_scan"] = .bool(canOpen)
        actions["open_roll"] = .bool(canOpen)
        actions["recent_menu"] = .bool(canOpen && hasRecentMenuItems())
        actions["reveal_active_roll"] = .bool(activeRollFolder != nil)
        actions["start_continue"] = .bool(!locked)
        actions["cancel_job"] = .bool(ACTIVE_STATES.contains(state) || job != nil)
        actions["start_screen"] = .bool(!locked && state != .START && state != .FIRST_RUN)
        actions["switch_convert"] = .bool(canOpen)
        actions["switch_calibrate"] = .bool(canOpen)
        actions["mode"] = .stringOrNull(mode)
        actions["appearance"] = .bool(true)
        actions.merge(menuActions())
        return actions
    }

    func quitInfo() -> JSONObject {
        let state = machine.state
        var completed: Int?
        var total: Int?
        if state == .CONVERT_BAKING {
            if conversionFrameCount != 0 {
                total = conversionFrameCount
            } else if progress.bakeCounts.1 != 0 {
                total = progress.bakeCounts.1
            } else {
                total = nil
            }
            completed = progress.bakeFramesDone().count
            if total == nil || total == 0 {
                completed = nil
            }
        }
        let destination: String
        if let out = jobOutputFolder {
            destination = AppFlow.folderDisplay(out)
        } else {
            destination = AppFlow.folderDisplay(settings.library)
        }
        var out = JSONObject()
        out["active"] = .bool(!canQuit())
        out["kind"] = .string(CALIBRATE_STATES.contains(state)
                              ? "calibration" : "conversion")
        out["destination"] = .string(destination)
        out["completed"] = .intOrNull(completed)
        out["total"] = .intOrNull(total)
        return out
    }

    // MARK: - Snapshot

    public func snapshot() -> JSONValue {
        let state = machine.state
        var folders = JSONObject()
        folders["convert"] = .stringOrNull(convertFolder)
        folders["roll"] = .stringOrNull(rollFolder)
        folders["active_roll"] = .stringOrNull(activeRollFolder)
        var data = JSONObject()
        data["state"] = .string(state.rawValue)
        data["function"] = .stringOrNull(StateMachine.mode(for: state))
        data["switch_locked"] = .bool(LOCKED_STATES.contains(state))
        data["steps"] = .object(stepsSnapshot())
        data["first_run"] = .object(firstRunSnapshot())
        data["start"] = .object(startSnapshot())
        data["empty"] = .object(emptySnapshot())
        data["job"] = .object(jobSnapshot())
        data["done"] = state == .CONVERT_DONE ? .object(doneSnapshot()) : .null
        if state == .CONVERT_FAILED, let failure = failure {
            data["failure"] = .object(failure)
        } else {
            data["failure"] = .null
        }
        data["can_quit"] = .bool(canQuit())
        data["message"] = .stringOrNull(lastMessage)
        data["cancelled_banner"] = .stringOrNull(cancelledBanner)
        data["folders"] = .object(folders)
        data["recent_menu"] = recentMenu()
        data["actions"] = .object(actionsSnapshot())
        data["quit"] = .object(quitInfo())
        return .object(data)
    }
}
