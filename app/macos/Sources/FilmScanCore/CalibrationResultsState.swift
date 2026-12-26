import Foundation

// MARK: - Elapsed clock

/// The `m:ss` elapsed clock of a calibration run (no time-remaining estimate).
public enum CalibrationElapsed {
    public static func text(_ seconds: Double) -> String {
        let rounded: Double
        if seconds.isFinite {
            rounded = min(max(0, seconds.rounded(.toNearestOrEven)), 86_400)
        } else {
            rounded = 0
        }
        let total = Int(rounded)
        return "\(total / 60):" + String(format: "%02d", total % 60)
    }
}

// MARK: - Pipeline rows

public enum CalibrationStepStatus: String, Equatable, Sendable {
    case done
    case active
    case failed
    case pending
}

public struct CalibrationRunRow: Equatable, Sendable, Identifiable {
    public let index: Int
    public let title: String
    public let status: CalibrationStepStatus
    public let detail: String
    public let fraction: Double?

    public var id: Int { index }

    public static let defaultTitles = [
        "Read chart frame",
        "Extract 24 patches",
        "Build model targets",
        "Fit stages",
        "Leave-one-out refits",
        "Light scenarios",
        "Compiled check and report",
    ]

    public init(
        index: Int,
        title: String,
        status: CalibrationStepStatus = .pending,
        detail: String = "",
        fraction: Double? = nil
    ) {
        self.index = index
        self.title = title
        self.status = status
        self.detail = detail
        self.fraction = fraction
    }

    init(index: Int, json: JSONValue, fallbackTitle: String = "") {
        let rawTitle = json["title"]?.string ?? ""
        let rawStatus = json["status"]?.string ?? "pending"
        self.init(
            index: index,
            title: rawTitle.isEmpty ? fallbackTitle : rawTitle,
            status: CalibrationStepStatus(rawValue: rawStatus) ?? .pending,
            detail: json["detail"]?.string ?? "",
            fraction: json["frac"]?.double
        )
    }
}

private func makeRows(
    _ raw: [JSONValue],
    titles: [String]
) -> [CalibrationRunRow] {
    raw.enumerated().map { offset, json in
        let fallback = offset < titles.count ? titles[offset] : ""
        return CalibrationRunRow(index: offset + 1, json: json, fallbackTitle: fallback)
    }
}

private func pendingRows(titles: [String]) -> [CalibrationRunRow] {
    titles.enumerated().map { offset, title in
        CalibrationRunRow(index: offset + 1, title: title, status: .pending)
    }
}

// MARK: - Run summary

public struct CalibrationRunSummary: Equatable, Sendable {
    public let rollName: String
    public let leftText: String
    public let chartFrame: String
    public let stock: String
    public let stockText: String
    public let paper: String
    public let paperText: String
    public let camera: String
    public let stepNames: [String]
    public let light: String
    public let lightText: String
    public let isECN2: Bool
    public let stepsTotal: Int
    public let outputPath: String

    init(json: JSONValue) {
        rollName = json["roll_name"]?.string ?? ""
        leftText = json["left_text"]?.string ?? ""
        chartFrame = json["chart_frame"]?.string ?? "-"
        stock = json["stock"]?.string ?? "-"
        stockText = json["stock_text"]?.string ?? ""
        paper = json["paper"]?.string ?? "-"
        paperText = json["paper_text"]?.string ?? ""
        camera = json["camera"]?.string ?? "-"
        stepNames = json["step_names"]?.array?.compactMap { $0.string } ?? []
        light = json["light"]?.string ?? "-"
        lightText = json["light_text"]?.string ?? ""
        isECN2 = json["is_ecn2"]?.bool ?? false
        stepsTotal = json["steps_total"]?.int ?? 7
        outputPath = json["output_path"]?.string ?? ""
    }
}

// MARK: - Running state (screen 08)

public struct CalibrationRunState: Equatable, Sendable {
    public let rows: [CalibrationRunRow]
    public let stepTitles: [String]
    public let elapsed: Double
    public let jobActive: Bool
    public let summary: CalibrationRunSummary

    public var elapsedText: String { CalibrationElapsed.text(elapsed) }

    public var activeFraction: Double? {
        rows.first { $0.status == .active }?.fraction
    }

    public var completedSteps: Int {
        rows.filter { $0.status == .done }.count
    }

    init(snapshot: JSONValue) {
        let summary = CalibrationRunSummary(json: snapshot["run_summary"] ?? .null)
        self.summary = summary
        let declaredTitles = snapshot["step_titles"]?.array?.compactMap { $0.string } ?? []
        let titles = declaredTitles.isEmpty
            ? (summary.stepNames.isEmpty ? CalibrationRunRow.defaultTitles : summary.stepNames)
            : declaredTitles
        stepTitles = titles
        elapsed = snapshot["elapsed"]?.double ?? 0
        jobActive = snapshot["job_active"]?.bool ?? false
        let rawRows = snapshot["run_rows"]?.array ?? []
        rows = rawRows.isEmpty ? pendingRows(titles: titles) : makeRows(rawRows, titles: titles)
    }
}

// MARK: - Failure state (screen 11b)

public struct CalibrationFailureInfo: Equatable, Sendable {
    public let rollName: String
    public let stockText: String
    public let folder: String?
    public let chartFrame: String
    public let step: Int
    public let totalSteps: Int
    public let stepText: String
    public let message: String
    public let elapsed: Double
    public let rows: [CalibrationRunRow]

    public var heading: String { "Calibration stopped at step \(step)" }
    public var elapsedText: String { CalibrationElapsed.text(elapsed) }

    init(json: JSONValue, fallbackTitles: [String]) {
        rollName = json["roll_name"]?.string ?? ""
        stockText = json["stock_text"]?.string ?? ""
        folder = json["folder"]?.string
        chartFrame = json["chart_frame"]?.string ?? "-"
        let k = json["k"]?.int ?? 1
        let stepValue = max(1, k)
        step = stepValue
        totalSteps = max(1, json["n"]?.int ?? 7)
        stepText = json["step_text"]?.string ?? ""
        let messageValue = json["failure_message"]?.string ?? ""
        message = messageValue
        elapsed = json["elapsed"]?.double ?? 0
        let titles = fallbackTitles.isEmpty ? CalibrationRunRow.defaultTitles : fallbackTitles
        if let rawRows = json["rows"]?.array, !rawRows.isEmpty {
            rows = makeRows(rawRows, titles: titles)
        } else {
            rows = titles.enumerated().map { offset, title in
                let number = offset + 1
                let status: CalibrationStepStatus
                if number < stepValue {
                    status = .done
                } else if number == stepValue {
                    status = .failed
                } else {
                    status = .pending
                }
                return CalibrationRunRow(
                    index: number,
                    title: title,
                    status: status,
                    detail: number == stepValue ? messageValue : ""
                )
            }
        }
    }
}

// MARK: - Results: Resolve values

public struct CalibrationControlFlag: Equatable, Sendable {
    public let code: String
    public let text: String
    public let short: String

    public init(code: String, text: String, short: String) {
        self.code = code
        self.text = text
        self.short = short
    }

    init(json: JSONValue) {
        code = json["code"]?.string ?? ""
        text = json["text"]?.string ?? ""
        short = json["short"]?.string ?? ""
    }
}

public struct CalibrationResolveRow: Equatable, Sendable {
    public let control: String
    public let value: String
    public let defaultText: String
    public let defaultValue: String?
    public let changed: Bool
    public let numeric: Bool
    public let copyLabel: String
    public let flags: [CalibrationControlFlag]

    public init(
        control: String,
        value: String,
        defaultText: String = "",
        defaultValue: String? = nil,
        changed: Bool = false,
        numeric: Bool = true,
        copyLabel: String = "",
        flags: [CalibrationControlFlag] = []
    ) {
        self.control = control
        self.value = value
        self.defaultText = defaultText
        self.defaultValue = defaultValue
        self.changed = changed
        self.numeric = numeric
        self.copyLabel = copyLabel
        self.flags = flags
    }

    init(json: JSONValue) {
        control = json["control"]?.string ?? ""
        value = json["value"]?.string ?? ""
        defaultText = json["default_text"]?.string ?? ""
        defaultValue = json["default_value"]?.string
        changed = json["changed"]?.bool ?? false
        numeric = json["numeric"]?.bool ?? false
        copyLabel = json["copy_label"]?.string ?? ""
        flags = json["flags"]?.array?.map { CalibrationControlFlag(json: $0) } ?? []
    }

    /// The value as pasted into Resolve: no leading "+", ASCII "-".
    public var copyValue: String {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasPrefix("+") {
            text.removeFirst()
        }
        return text.replacingOccurrences(of: "\u{2212}", with: "-")
    }

    public var isFlagged: Bool { !flags.isEmpty }

    public var flagChipText: String {
        var seen: [String] = []
        for flag in flags where !seen.contains(flag.short) {
            seen.append(flag.short)
        }
        return seen.joined(separator: " \u{00B7} ")
    }

    public var flagTooltipText: String {
        flags.map(\.text).joined(separator: "\n")
    }
}

/// A static switch setting shown in a Resolve card (`Hold Neutral: On`).
public struct CalibrationSwitch: Equatable, Sendable, Identifiable {
    public let label: String
    public let value: String

    public var id: String { label }

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }

    init(json: JSONValue) {
        label = json["label"]?.string ?? ""
        value = json["value"]?.string ?? ""
    }
}

public struct CalibrationPlugin: Equatable, Sendable, Identifiable {
    public let title: String
    public let rows: [CalibrationResolveRow]
    public let switches: [CalibrationSwitch]
    public let changedCount: Int
    public let totalCount: Int
    public let displayChangedOnly: [String]
    public let displayAll: [String]
    public let subtitleChangedOnly: String
    public let subtitleAll: String

    public var id: String { title }

    init(json: JSONValue) {
        title = json["title"]?.string ?? ""
        rows = json["rows"]?.array?.map { CalibrationResolveRow(json: $0) } ?? []
        switches = json["switches"]?.array?.map { CalibrationSwitch(json: $0) } ?? []
        changedCount = json["n_changed"]?.int ?? 0
        totalCount = json["n_total"]?.int ?? 0
        displayChangedOnly = json["display_changed_only"]?.array?.compactMap { $0.string } ?? []
        displayAll = json["display_all"]?.array?.compactMap { $0.string } ?? []
        subtitleChangedOnly = json["subtitle_changed_only"]?.string ?? ""
        subtitleAll = json["subtitle_all"]?.string ?? ""
    }

    public func displayedRows(changedOnly: Bool) -> [CalibrationResolveRow] {
        if changedOnly {
            return rows.filter(\.changed)
        }
        var byName: [String: CalibrationResolveRow] = [:]
        for row in rows where byName[row.control] == nil {
            byName[row.control] = row
        }
        return displayAll.compactMap { byName[$0] }
    }

    public func subtitle(changedOnly: Bool) -> String {
        changedOnly ? subtitleChangedOnly : subtitleAll
    }

    /// Every row with each control at its default value (the Stage S0 defaults).
    public var defaultRows: [CalibrationResolveRow] {
        rows.map { row in
            guard let defaultValue = row.defaultValue else { return row }
            return CalibrationResolveRow(
                control: row.control,
                value: defaultValue,
                defaultText: row.defaultText,
                defaultValue: row.defaultValue,
                changed: false,
                numeric: row.numeric,
                copyLabel: row.copyLabel,
                flags: row.flags
            )
        }
    }
}

public extension CalibrationResultsModel {
    /// The `Changed | All` filter is hidden when Stage S0 shows no supported improvement.
    var showsFilterPicker: Bool { !noImprovement && filterLabels.count >= 2 }

    func displayedRows(for plugin: CalibrationPlugin, changedOnly: Bool) -> [CalibrationResolveRow] {
        noImprovement ? plugin.defaultRows : plugin.displayedRows(changedOnly: changedOnly)
    }

    func cardSubtitle(for plugin: CalibrationPlugin, changedOnly: Bool) -> String {
        noImprovement ? "All controls at default" : plugin.subtitle(changedOnly: changedOnly)
    }

    /// Gamma changes are accepted: a C-41 result with `gamma_link` that is not
    /// blocked at a slope limit.
    var gammaAdjustable: Bool { gammaLink != nil && copyBlocked == nil }

    /// Matrix strength changes are accepted: a C-41 result with a matrix that is
    /// not blocked at a slope limit.
    var strengthAdjustable: Bool {
        guard let colourMatrix, colourMatrix.unavailable == nil else { return false }
        return copyBlocked == nil
    }

    /// The detail of the banner at `index`; the top banner carries the
    /// no-improvement explanation on a rejected-stage result.
    func bannerDetail(at index: Int) -> String {
        if index == 0, noImprovement, !noImprovementText.isEmpty {
            return noImprovementText
        }
        return index < banners.count ? banners[index].detail : ""
    }
}

// MARK: - Results: Diagnostics

public struct CalibrationStageRow: Equatable, Sendable, Identifiable {
    public let name: String
    public let cells: [String]
    public let patches: Int?
    public let mark: String
    public let recommended: Bool

    public var id: String { name }

    init(json: JSONValue) {
        name = json["name"]?.string ?? ""
        cells = json["cells"]?.array?.compactMap { $0.string } ?? []
        patches = json["patches"]?.int
        mark = json["mark"]?.string ?? ""
        recommended = json["recommended"]?.bool ?? false
    }
}

public struct CalibrationStageDisplayRow: Equatable, Sendable, Identifiable {
    public let name: String
    public let params: String
    public let patches: String
    public let meanDE: String
    public let heldOut: String
    public let largest: String
    public let mark: String
    public let tooltip: String
    public let recommended: Bool

    public var id: String { name }

    init(json: JSONValue) {
        name = json["name"]?.string ?? ""
        params = json["params"]?.string ?? "-"
        patches = json["patches"]?.string ?? "-"
        meanDE = json["mean_de"]?.string ?? "-"
        heldOut = json["held_out"]?.string ?? "-"
        largest = json["largest"]?.string ?? "-"
        mark = json["mark"]?.string ?? ""
        tooltip = json["tooltip"]?.string ?? ""
        recommended = json["recommended"]?.bool ?? false
    }

    public var isUnderdetermined: Bool {
        mark.contains("UNDERDETERMINED") || mark.contains("LOO_GAP")
    }
}

public struct CalibrationStages: Equatable, Sendable {
    public let title: String
    public let headers: [String]
    public let rows: [CalibrationStageRow]
    public let displayRows: [CalibrationStageDisplayRow]
    public let rule: String

    public static let defaultHeaders = [
        "Stage", "Params", "Patches", "Mean \u{0394}E",
        "Held-out \u{0394}E", "Largest error", "Mark",
    ]

    init(json: JSONValue) {
        title = json["title"]?.string ?? "Stages comparison"
        let declared = json["headers"]?.array?.compactMap { $0.string } ?? []
        headers = declared.isEmpty ? CalibrationStages.defaultHeaders : declared
        rows = json["rows"]?.array?.map { CalibrationStageRow(json: $0) } ?? []
        displayRows = json["display_rows"]?.array?.map { CalibrationStageDisplayRow(json: $0) } ?? []
        rule = json["rule"]?.string ?? ""
    }
}

public struct CalibrationSwatch: Equatable, Sendable {
    public let red: Int
    public let green: Int
    public let blue: Int

    public init(red: Int, green: Int, blue: Int) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public init?(json: JSONValue) {
        guard let values = json.array, values.count == 3 else { return nil }
        var channels: [Int] = []
        for item in values {
            guard let number = item.double, number.isFinite,
                  number == number.rounded(), number >= 0, number <= 255 else {
                return nil
            }
            channels.append(Int(number))
        }
        self.init(red: channels[0], green: channels[1], blue: channels[2])
    }
}

public struct CalibrationPatchItem: Equatable, Sendable, Identifiable {
    public let patchNum: Int
    public let name: String
    public let before: CalibrationSwatch?
    public let target: CalibrationSwatch?
    public let after: CalibrationSwatch?
    public let deText: String
    public let flagShort: String
    public let flagsFull: String

    public var id: Int { patchNum }

    public init(
        patchNum: Int,
        name: String,
        before: CalibrationSwatch? = nil,
        target: CalibrationSwatch? = nil,
        after: CalibrationSwatch? = nil,
        deText: String = "n/a",
        flagShort: String = "",
        flagsFull: String = ""
    ) {
        self.patchNum = patchNum
        self.name = name
        self.before = before
        self.target = target
        self.after = after
        self.deText = deText
        self.flagShort = flagShort
        self.flagsFull = flagsFull
    }

    init(json: JSONValue) {
        patchNum = json["patch_num"]?.int ?? 0
        name = json["name"]?.string ?? ""
        before = json["before"].flatMap { CalibrationSwatch(json: $0) }
        target = json["target"].flatMap { CalibrationSwatch(json: $0) }
        after = json["after"].flatMap { CalibrationSwatch(json: $0) }
        deText = json["de_text"]?.string ?? "n/a"
        flagShort = json["flag_short"]?.string ?? ""
        flagsFull = json["flags_full"]?.string ?? ""
    }

    public var hasColours: Bool {
        before != nil && target != nil && after != nil
    }

    public var numberLabel: String {
        String(format: "P%02d", patchNum)
    }

    public var flagTokens: [String] {
        flagShort.split(separator: " ").map(String.init)
    }

    public var isMutedFlag: Bool {
        let tokens = flagTokens
        return !tokens.isEmpty && tokens.allSatisfy { $0 == "EXCLUDED" }
    }

    public var isWarned: Bool {
        flagTokens.contains { $0 != "EXCLUDED" }
    }

    public var tooltip: String {
        var text = "\(numberLabel) \(name)"
        if !flagsFull.isEmpty {
            text += " \u{00B7} \(flagsFull)"
        }
        return text
    }
}

public struct CalibrationPatches: Equatable, Sendable {
    public let title: String
    public let subtitle: String
    public let items: [CalibrationPatchItem]
    public let missingColours: [Int]
    public let missingText: String?

    init(json: JSONValue) {
        title = json["title"]?.string ?? "24 patches"
        subtitle = json["subtitle"]?.string ?? ""
        items = json["items"]?.array?.map { CalibrationPatchItem(json: $0) } ?? []
        missingColours = json["missing_colours"]?.array?.compactMap { $0.int } ?? []
        missingText = json["missing_text"]?.string
    }
}

public struct CalibrationLightRangeRow: Equatable, Sendable {
    public let key: String
    public let text: String
    public let marked: Bool

    init(json: JSONValue) {
        key = json["key"]?.string ?? ""
        text = json["text"]?.string ?? ""
        marked = json["marked"]?.bool ?? false
    }
}

public struct CalibrationLightRange: Equatable, Sendable {
    public let title: String
    public let rows: [CalibrationLightRangeRow]

    init(json: JSONValue) {
        title = json["title"]?.string ?? ""
        rows = json["rows"]?.array?.map { CalibrationLightRangeRow(json: $0) } ?? []
    }
}

public struct CalibrationFlagRow: Equatable, Sendable {
    public let text: String
    public let onStage: Bool

    init(json: JSONValue) {
        text = json["text"]?.string ?? ""
        onStage = json["on_stage"]?.bool ?? false
    }
}

public struct CalibrationFlagsCard: Equatable, Sendable {
    public let title: String
    public let total: Int
    public let onRecommended: Int
    public let rows: [CalibrationFlagRow]

    init(json: JSONValue) {
        title = json["title"]?.string ?? ""
        total = json["total"]?.int ?? 0
        onRecommended = json["on_recommended"]?.int ?? 0
        rows = json["rows"]?.array?.map { CalibrationFlagRow(json: $0) } ?? []
    }
}

public struct CalibrationNotesCard: Equatable, Sendable {
    public let title: String
    public let items: [String]

    init(json: JSONValue) {
        title = json["title"]?.string ?? "Model notes (verbatim)"
        items = json["items"]?.array?.compactMap { $0.string } ?? []
    }
}

public struct CalibrationDiagnostics: Equatable, Sendable {
    public let stages: CalibrationStages
    public let patches: CalibrationPatches
    public let lightRange: CalibrationLightRange?
    public let flags: CalibrationFlagsCard?
    public let notes: CalibrationNotesCard?

    init(json: JSONValue) {
        stages = CalibrationStages(json: json["stages"] ?? .null)
        patches = CalibrationPatches(json: json["patches"] ?? .null)
        lightRange = objectOrNil(json["light_range"]).map { CalibrationLightRange(json: $0) }
        flags = objectOrNil(json["flags"]).map { CalibrationFlagsCard(json: $0) }
        notes = objectOrNil(json["notes"]).map { CalibrationNotesCard(json: $0) }
    }
}

private func objectOrNil(_ value: JSONValue?) -> JSONValue? {
    guard let value, case .object = value else { return nil }
    return value
}

// MARK: - Results: Inspector, footer, frames

public struct CalibrationCompiledCheck: Equatable, Sendable {
    public let passed: Bool
    public let value: Double?
    public let limit: Double?
    public let text: String
    public let label: String

    init(json: JSONValue) {
        passed = json["passed"]?.bool ?? false
        value = json["value"]?.double
        limit = json["limit"]?.double
        text = json["text"]?.string ?? ""
        label = json["label"]?.string ?? (passed ? "Pass" : "Fail")
    }
}

public struct CalibrationFlagLink: Equatable, Sendable {
    public let text: String
    public let warning: Bool
    public let target: String
    public let total: Int
    public let onRecommended: Int

    init(json: JSONValue) {
        text = json["text"]?.string ?? ""
        warning = json["warning"]?.bool ?? false
        target = json["target"]?.string ?? "flags"
        total = json["total"]?.int ?? 0
        onRecommended = json["on_recommended"]?.int ?? 0
    }
}

public struct CalibrationFlagNote: Equatable, Sendable {
    public let label: String
    public let detail: String
    public let count: Int

    init(json: JSONValue) {
        label = json["label"]?.string ?? ""
        detail = json["detail"]?.string ?? ""
        count = json["count"]?.int ?? 1
    }
}

public struct CalibrationInspectorModel: Equatable, Sendable {
    public static let defaultStandingNote = "Fit is against a stock model, not a film measurement."

    public let recommended: String
    public let heldOut: String
    public let largestError: String?
    public let compiledCheck: CalibrationCompiledCheck
    public let flagLink: CalibrationFlagLink?
    public let flagNotes: [CalibrationFlagNote]
    public let moreText: String?
    public let standingNote: String
    public let notesLink: String?
    public let metricNote: String?

    init(json: JSONValue) {
        recommended = json["recommended"]?.string ?? ""
        heldOut = json["held_out"]?.string ?? ""
        largestError = json["largest_error"]?.string
        compiledCheck = CalibrationCompiledCheck(json: json["compiled_check"] ?? .null)
        flagLink = objectOrNil(json["flag_link"]).map { CalibrationFlagLink(json: $0) }
        flagNotes = json["flag_notes"]?.array?.map { CalibrationFlagNote(json: $0) } ?? []
        moreText = json["more_text"]?.string
        let note = json["standing_note"]?.string ?? ""
        standingNote = note.isEmpty ? CalibrationInspectorModel.defaultStandingNote : note
        notesLink = json["notes_link"]?.string
        metricNote = json["metric_note"]?.string
    }
}

public enum CalibrationResultAction: String, Equatable, Sendable {
    case copyValues = "calibrate.copy_values"
    case copyDefaults = "calibrate.copy_defaults"
    case runAgain = "calibrate.run_again"
    case openReport = "calibrate.open_report"
    case revealReport = "calibrate.reveal_report"

    public static func forLabel(_ label: String) -> CalibrationResultAction? {
        switch label {
        case "Copy Resolve values": return .copyValues
        case "Copy defaults": return .copyDefaults
        case "Run again", "Adjust and run again": return .runAgain
        case "HTML report": return .openReport
        case "Reveal in Finder": return .revealReport
        default: return nil
        }
    }
}

public struct CalibrationFooterPrimary: Equatable, Sendable {
    public let label: String?
    public let enabled: Bool

    public var action: CalibrationResultAction? {
        label.flatMap(CalibrationResultAction.forLabel)
    }

    init(json: JSONValue) {
        label = json["label"]?.string
        enabled = json["enabled"]?.bool ?? false
    }
}

public struct CalibrationFooterSecondary: Equatable, Sendable {
    public let label: String
    public let variant: String

    public var action: CalibrationResultAction? {
        CalibrationResultAction.forLabel(label)
    }

    init(json: JSONValue) {
        label = json["label"]?.string ?? ""
        variant = json["variant"]?.string ?? "default"
    }
}

public struct CalibrationFooter: Equatable, Sendable {
    public let primary: CalibrationFooterPrimary
    public let secondary: [CalibrationFooterSecondary]

    init(json: JSONValue) {
        primary = CalibrationFooterPrimary(json: json["primary"] ?? .null)
        secondary = json["secondary"]?.array?.map { CalibrationFooterSecondary(json: $0) } ?? []
    }
}

public struct CalibrationRollFrame: Equatable, Sendable, Identifiable {
    public let label: String
    public let before: ImageRef?
    public let after: ImageRef?

    public var id: String { label }

    init(json: JSONValue) {
        label = json["label"]?.string ?? ""
        before = json["before"].flatMap { ImageRef(json: $0) }
        after = json["after"].flatMap { ImageRef(json: $0) }
    }
}

public struct CalibrationMissingImage: Equatable, Sendable {
    public let label: String
    public let side: String

    init?(json: JSONValue) {
        guard let pair = json.array, pair.count >= 2,
              let label = pair[0].string, let side = pair[1].string else {
            return nil
        }
        self.label = label
        self.side = side
    }
}

// MARK: - Results model

// MARK: - Results: colour matrix

/// The Gamma row of a C-41 Print Adjustment card: chosen and fitted
/// Gamma, the Print Adjustment slider's bounds and the control's texts.
public struct CalibrationGammaLink: Equatable, Sendable {
    public let value: Double
    public let text: String
    public let fitted: Double
    public let fittedText: String
    public let min: Double
    public let max: Double
    public let step: Double
    public let label: String
    public let help: String
    public let note: String

    init(json: JSONValue) {
        let chosen = json["value"]?.double ?? 1.0
        value = chosen
        text = json["text"]?.string ?? String(format: "%.2f", chosen)
        let fit = json["fitted"]?.double ?? chosen
        fitted = fit
        fittedText = json["fitted_text"]?.string ?? String(format: "%.2f", fit)
        min = json["min"]?.double ?? 0.5
        max = json["max"]?.double ?? 2.0
        step = json["step"]?.double ?? 0.01
        label = json["label"]?.string ?? "Gamma"
        help = json["help"]?.string ?? ""
        note = json["note"]?.string ?? ""
    }
}

public struct CalibrationColourMatrixTable: Equatable, Sendable {
    public let label: String
    public let file: String

    init(json: JSONValue) {
        label = json["label"]?.string ?? ""
        file = json["file"]?.string ?? ""
    }
}

/// One print table the result offers: its key, label and cube file name.
public struct CalibrationPrintTableEntry: Equatable, Sendable, Identifiable {
    public let key: String
    public let label: String
    public let file: String

    public var id: String { key }

    init(json: JSONValue) {
        key = json["key"]?.string ?? ""
        label = json["label"]?.string ?? ""
        file = json["file"]?.string ?? ""
    }
}

public struct CalibrationColourMatrixScannerOption: Equatable, Sendable, Identifiable {
    public let token: String
    public let label: String
    public let available: Bool

    public var id: String { token }

    init(json: JSONValue) {
        token = json["token"]?.string ?? ""
        label = json["label"]?.string ?? ""
        available = json["available"]?.bool ?? false
    }
}

/// The print table choice: the shown table, its control texts and
/// whether a second table can be chosen.
public struct CalibrationColourMatrixScanner: Equatable, Sendable {
    public let value: String
    public let label: String
    public let help: String
    public let options: [CalibrationColourMatrixScannerOption]
    public let note: String?

    init(json: JSONValue) {
        value = CalibrationScannerController.token(json["value"]?.string) ?? "own"
        label = json["label"]?.string ?? "Print table"
        help = json["help"]?.string ?? ""
        options = json["options"]?.array?.map { CalibrationColourMatrixScannerOption(json: $0) } ?? []
        let noteText = json["note"]?.string
        note = (noteText?.isEmpty ?? true) ? nil : noteText
    }

    /// The selected option's label as the service gives it.
    public var selectedLabel: String {
        options.first { $0.token == value }?.label ?? value
    }

    /// The picker is live only when more than one table is offered.
    public var isEnabled: Bool {
        options.filter(\.available).count > 1
    }
}

public struct CalibrationColourMatrixStrength: Equatable, Sendable {
    public let value: Double
    public let percent: Int
    public let text: String
    public let label: String
    public let help: String

    init(json: JSONValue) {
        let rawValue = json["value"]?.double ?? 1.0
        value = rawValue
        percent = json["percent"]?.int ?? Int((rawValue * 100).rounded())
        text = json["text"]?.string ?? "\(percent)%"
        label = json["label"]?.string ?? ""
        help = json["help"]?.string ?? ""
    }
}

public struct CalibrationColourMatrixQuietNote: Equatable, Sendable {
    public let title: String
    public let text: String

    init(json: JSONValue) {
        title = json["title"]?.string ?? ""
        text = json["text"]?.string ?? ""
    }
}

public struct CalibrationColourMatrixScoreRow: Equatable, Sendable, Identifiable {
    public let key: String
    public let label: String
    public let value: Double?
    public let text: String

    public var id: String { key }

    init(json: JSONValue) {
        key = json["key"]?.string ?? ""
        label = json["label"]?.string ?? ""
        value = json["value"]?.double
        text = json["text"]?.string ?? ""
    }
}

public struct CalibrationColourMatrixScores: Equatable, Sendable {
    public let title: String
    public let diagnosticsTitle: String
    public let subtitle: String
    public let rows: [CalibrationColourMatrixScoreRow]
    public let note: String

    init(json: JSONValue) {
        let shown = json["title"]?.string ?? ""
        title = shown
        let diagnostics = json["diagnostics_title"]?.string ?? ""
        diagnosticsTitle = diagnostics.isEmpty ? shown : diagnostics
        subtitle = json["subtitle"]?.string ?? ""
        rows = json["rows"]?.array?.map { CalibrationColourMatrixScoreRow(json: $0) } ?? []
        note = json["note"]?.string ?? ""
    }

    /// The heading of the Result inspector: the Diagnostics tab qualifies the
    /// shown table, the Resolve values tab keeps the plain title.
    public func heading(diagnostics: Bool) -> String {
        diagnostics ? diagnosticsTitle : title
    }
}

public struct CalibrationColourMatrixNode: Equatable, Sendable {
    public let title: String
    public let instruction: String
    public let omitted: Bool
    public let switches: [CalibrationSwitch]
    public let rows: [CalibrationResolveRow]
    public let changedCount: Int
    public let totalCount: Int
    public let displayChangedOnly: [String]
    public let displayAll: [String]
    public let subtitleChangedOnly: String
    public let subtitleAll: String

    init(json: JSONValue) {
        title = json["title"]?.string ?? ""
        instruction = json["instruction"]?.string ?? ""
        omitted = json["omitted"]?.bool ?? false
        switches = json["switches"]?.array?.map { CalibrationSwitch(json: $0) } ?? []
        rows = json["rows"]?.array?.map { CalibrationResolveRow(json: $0) } ?? []
        changedCount = json["n_changed"]?.int ?? 0
        totalCount = json["n_total"]?.int ?? 0
        displayChangedOnly = json["display_changed_only"]?.array?.compactMap { $0.string } ?? []
        displayAll = json["display_all"]?.array?.compactMap { $0.string } ?? []
        subtitleChangedOnly = json["subtitle_changed_only"]?.string ?? ""
        subtitleAll = json["subtitle_all"]?.string ?? ""
    }

    public func displayedRows(changedOnly: Bool) -> [CalibrationResolveRow] {
        if changedOnly {
            return rows.filter(\.changed)
        }
        var byName: [String: CalibrationResolveRow] = [:]
        for row in rows where byName[row.control] == nil {
            byName[row.control] = row
        }
        return displayAll.compactMap { byName[$0] }
    }

    public func subtitle(changedOnly: Bool) -> String {
        changedOnly ? subtitleChangedOnly : subtitleAll
    }
}

public struct CalibrationColourMatrix: Equatable, Sendable {
    public let matrix: CalibrationColourMatrixNode
    public let table: CalibrationColourMatrixTable
    public let scanner: CalibrationColourMatrixScanner?
    public let strength: CalibrationColourMatrixStrength
    public let quietNote: CalibrationColourMatrixQuietNote?
    public let scores: CalibrationColourMatrixScores
    public let previewNote: String
    public let tables: [CalibrationPrintTableEntry]
    public let unavailable: String?

    init(json: JSONValue) {
        matrix = CalibrationColourMatrixNode(json: json["matrix"] ?? .null)
        table = CalibrationColourMatrixTable(json: json["table"] ?? .null)
        scanner = objectOrNil(json["scanner"]).map { CalibrationColourMatrixScanner(json: $0) }
        strength = CalibrationColourMatrixStrength(json: json["strength"] ?? .null)
        if let quiet = objectOrNil(json["quiet_note"]) {
            quietNote = CalibrationColourMatrixQuietNote(json: quiet)
        } else {
            quietNote = nil
        }
        scores = CalibrationColourMatrixScores(json: json["scores"] ?? .null)
        previewNote = json["preview_note"]?.string ?? ""
        tables = json["tables"]?.array?.map { CalibrationPrintTableEntry(json: $0) } ?? []
        let reason = json["unavailable"]?.string
        unavailable = (reason?.isEmpty ?? true) ? nil : reason
    }
}

public struct CalibrationResultsModel: Equatable, Sendable {
    /// A saved film-model report: only the note and Run again are shown.
    public let legacy: Bool
    public let legacyNote: String?
    public let loading: Bool
    public let loadingText: String?
    public let hasResult: Bool
    public let route: String
    public let compiledFailed: Bool
    public let noImprovement: Bool
    public let noImprovementText: String
    public let banners: [CalibrationBanner]
    public let heroBanner: CalibrationBanner?
    public let heroHeading: String?
    public let tabs: [String]
    public let filterLabels: [String]
    public let changedCount: Int
    public let totalCount: Int
    public let plugins: [CalibrationPlugin]
    public let diagnostics: CalibrationDiagnostics
    public let inspector: CalibrationInspectorModel
    public let footer: CalibrationFooter
    public let rollFrames: [CalibrationRollFrame]
    public let missingImages: [CalibrationMissingImage]
    public let reportPath: String
    public let reportExists: Bool
    public let revealTarget: String
    public let settingsText: String
    public let defaultsText: String
    public let lightCases: Int
    public let copyBlocked: String?
    public let gammaLink: CalibrationGammaLink?
    public let colourMatrix: CalibrationColourMatrix?

    /// The text shown while the report is being read (`Reading report…` or the read error).
    public var displayLoadingText: String {
        if let loadingText, !loadingText.isEmpty { return loadingText }
        return "Reading report\u{2026}"
    }

    init(json: JSONValue) {
        legacy = json["legacy"]?.bool ?? false
        let note = json["legacy_note"]?.string
        legacyNote = (note?.isEmpty ?? true) ? nil : note
        loading = json["loading"]?.bool ?? false
        loadingText = json["loading_text"]?.string
        hasResult = json["has_result"]?.bool ?? false
        route = json["route"]?.string ?? "c41"
        compiledFailed = json["compiled_failed"]?.bool ?? false
        noImprovement = json["no_improvement"]?.bool ?? false
        noImprovementText = json["no_improvement_text"]?.string ?? ""
        banners = json["banners"]?.array?.map { CalibrationBanner(json: $0) } ?? []
        heroBanner = objectOrNil(json["hero_banner"]).map { CalibrationBanner(json: $0) }
        heroHeading = json["hero_heading"]?.string
        tabs = json["tabs"]?.array?.compactMap { $0.string } ?? ["Resolve values", "Diagnostics"]
        filterLabels = json["filter"]?["labels"]?.array?.compactMap { $0.string } ?? []
        changedCount = json["filter"]?["changed_count"]?.int ?? 0
        totalCount = json["filter"]?["total_count"]?.int ?? 0
        plugins = json["resolve"]?["plugins"]?.array?.map { CalibrationPlugin(json: $0) } ?? []
        diagnostics = CalibrationDiagnostics(json: json["diagnostics"] ?? .null)
        inspector = CalibrationInspectorModel(json: json["inspector"] ?? .null)
        footer = CalibrationFooter(json: json["footer"] ?? .null)
        rollFrames = json["roll_frames"]?.array?.map { CalibrationRollFrame(json: $0) } ?? []
        missingImages = json["missing_images"]?.array?.compactMap {
            CalibrationMissingImage(json: $0)
        } ?? []
        reportPath = json["report_path"]?.string ?? ""
        reportExists = json["report_exists"]?.bool ?? false
        revealTarget = json["reveal_target"]?.string ?? ""
        settingsText = json["settings_text"]?.string ?? ""
        defaultsText = json["defaults_text"]?.string ?? ""
        lightCases = json["light_cases"]?.int ?? 0
        copyBlocked = json["copy_blocked"]?.string
        gammaLink = objectOrNil(json["gamma_link"]).map { CalibrationGammaLink(json: $0) }
        if let matrixJSON = objectOrNil(json["colour_matrix"]) {
            colourMatrix = CalibrationColourMatrix(json: matrixJSON)
        } else {
            colourMatrix = nil
        }
    }
}

public struct CalibrationBanner: Equatable, Sendable {
    public let status: String
    public let title: String
    public let detail: String

    init(json: JSONValue) {
        status = json["status"]?.string ?? "info"
        title = json["title"]?.string ?? ""
        detail = json["detail"]?.string ?? ""
    }
}

// MARK: - Flow snapshot accessor

/// Typed, read-only view of the calibration flow's running, failure and results state
/// (`store.calibrateSnapshot`).
public struct CalibrationResultsState: Equatable, Sendable {
    public let raw: JSONValue

    public init(snapshot: JSONValue) {
        self.raw = snapshot
    }

    @MainActor
    public init(store: AppStore) {
        self.raw = store.calibrateSnapshot
    }

    /// Screen 08: the seven-step pipeline, elapsed clock and locked settings.
    public var run: CalibrationRunState {
        CalibrationRunState(snapshot: raw)
    }

    /// Screen 11b: the step where the job stopped and the preserved inputs.
    public var failure: CalibrationFailureInfo {
        let titles = raw["step_titles"]?.array?.compactMap { $0.string } ?? []
        return CalibrationFailureInfo(json: raw["failure"] ?? .null, fallbackTitles: titles)
    }

    /// Screens 09, 09b-09e, 10: the report data drawn on Results.
    public var results: CalibrationResultsModel {
        CalibrationResultsModel(json: raw["results"] ?? .null)
    }

    /// Whether the Results screen has a report to draw (otherwise it is still being read).
    public var hasResult: Bool { results.hasResult }
}
