import Foundation

// MARK: - Shared pieces

public enum ConversionRunTileState: String, Equatable, Sendable {
    case normal
    case queued
    case active
    case failed
}

/// One frame of a conversion contact sheet (Convert running, Done, Failure).
public struct ConversionRunTile: Equatable, Sendable, Identifiable {
    public let id: Int
    public let label: String
    public let image: ImageRef?
    public let badge: String?
    public let state: ConversionRunTileState

    public init(
        id: Int,
        label: String,
        image: ImageRef? = nil,
        badge: String? = nil,
        state: ConversionRunTileState = .normal
    ) {
        self.id = id
        self.label = label
        self.image = image
        self.badge = badge
        self.state = state
    }
}

public struct ConversionChannelTable: Equatable, Sendable {
    public let columns: [String]
    public let rows: [[String]]

    public init(columns: [String], rows: [[String]]) {
        self.columns = columns
        self.rows = rows
    }
}

public struct ConversionFooterAction: Equatable, Sendable {
    public let label: String
    public let variant: String

    public init(label: String, variant: String = "default") {
        self.label = label
        self.variant = variant
    }
}

public struct ConversionReviewBanner: Equatable, Sendable {
    public let status: String
    public let title: String
    public let detail: String

    public init(status: String, title: String, detail: String) {
        self.status = status
        self.title = title
        self.detail = detail
    }
}

public struct ConversionReviewOrientation: Equatable, Sendable {
    public let mirror: Bool
    public let turns: Int
    public let label: String
    public let isDefault: Bool
    public let portrait: Bool

    public init(mirror: Bool, turns: Int, label: String, isDefault: Bool, portrait: Bool) {
        self.mirror = mirror
        self.turns = turns
        self.label = label
        self.isDefault = isDefault
        self.portrait = portrait
    }
}

public struct ConversionReviewValues: Equatable, Sendable {
    public let dmin: [String: Double]
    public let gain: [String: Double]?
    public let dmaxAboveBase: [String: Double]?

    public init(
        dmin: [String: Double],
        gain: [String: Double]?,
        dmaxAboveBase: [String: Double]?
    ) {
        self.dmin = dmin
        self.gain = gain
        self.dmaxAboveBase = dmaxAboveBase
    }
}

public struct ConversionReviewAck: Equatable, Sendable {
    public let shown: Bool
    public let label: String
    public let checked: Bool
    public let enabled: Bool

    public init(shown: Bool, label: String, checked: Bool, enabled: Bool) {
        self.shown = shown
        self.label = label
        self.checked = checked
        self.enabled = enabled
    }
}

public struct ConversionReviewOutput: Equatable, Sendable {
    public let folder: String
    public let outDir: String
    public let firstName: String
    public let lastName: String
    public let framesText: String
    public let record: String
    public let suffix: String
    public let orientation: ConversionReviewOrientation
    public let showOrientation: Bool

    public init(
        folder: String,
        outDir: String,
        firstName: String,
        lastName: String,
        framesText: String,
        record: String,
        suffix: String,
        orientation: ConversionReviewOrientation,
        showOrientation: Bool
    ) {
        self.folder = folder
        self.outDir = outDir
        self.firstName = firstName
        self.lastName = lastName
        self.framesText = framesText
        self.record = record
        self.suffix = suffix
        self.orientation = orientation
        self.showOrientation = showOrientation
    }
}

public struct ConversionReviewFooter: Equatable, Sendable {
    public let primaryLabel: String
    public let primaryEnabled: Bool
    public let blockerReason: String?
    public let blockerStatus: String?
    public let secondary: [ConversionFooterAction]
    public let backLabel: String
    public let cancelLabel: String

    public init(
        primaryLabel: String,
        primaryEnabled: Bool,
        blockerReason: String?,
        blockerStatus: String?,
        secondary: [ConversionFooterAction],
        backLabel: String,
        cancelLabel: String
    ) {
        self.primaryLabel = primaryLabel
        self.primaryEnabled = primaryEnabled
        self.blockerReason = blockerReason
        self.blockerStatus = blockerStatus
        self.secondary = secondary
        self.backLabel = backLabel
        self.cancelLabel = cancelLabel
    }
}

// MARK: - Review

public struct ConversionReviewPatch: Equatable, Sendable, Identifiable {
    public let name: String
    public let title: String
    public let filename: String
    public let roiPx: [Int]?
    public let rect: [Int]?
    public let sizeText: String
    public let bimodal: [String]
    public let verdictText: String
    public let verdictStatus: String
    public let image: ImageRef?
    public let message: String
    public let state: String
    public let tileHeight: Double

    public var id: String { name }
    public var showsImage: Bool { state == "image" && image != nil }

    init(json: JSONValue) {
        name = json["name"]?.string ?? ""
        title = json["title"]?.string ?? ""
        filename = json["filename"]?.string ?? ""
        roiPx = json["roi_px"]?.array?.compactMap { $0.int }
        rect = json["rect"]?.array?.compactMap { $0.int }
        sizeText = json["size_text"]?.string ?? ""
        bimodal = ConversionRunParse.strings(json["bimodal"])
        verdictText = json["verdict_text"]?.string ?? ""
        verdictStatus = json["verdict_status"]?.string ?? "info"
        image = json["image"].flatMap(ImageRef.init(json:))
        message = json["message"]?.string ?? ""
        state = json["state"]?.string ?? "decoding"
        tileHeight = json["tile_height"]?.double ?? 150
    }
}

public struct ConversionReviewState: Equatable, Sendable {
    public let active: Bool
    public let askID: Int?
    public let skipped: Bool
    public let frameCount: Int
    public let anchorCount: Int
    public let blocked: String?
    public let blockedBanner: ConversionReviewBanner?
    public let error: String?
    public let errorBanner: ConversionReviewBanner?
    public let portrait: Bool
    public let patches: [ConversionReviewPatch]
    public let recordFrames: [String]
    public let values: ConversionReviewValues
    public let channelTable: ConversionChannelTable
    public let warnings: [String]
    public let ack: ConversionReviewAck
    public let output: ConversionReviewOutput
    public let footer: ConversionReviewFooter
    public let topBarTitle: String
    public let topBarSubtitle: String
    public let heading: String
    public let columnMaxWidth: Double
    public let answered: Bool
    public let settled: Bool
    public let imagePending: Int
    public let recordName: String

    public var hasWarnings: Bool { !warnings.isEmpty && blocked == nil }

    init(json: JSONValue) {
        active = json["active"]?.bool ?? false
        askID = json["ask_id"]?.int
        skipped = json["skipped"]?.bool ?? false
        frameCount = json["frame_count"]?.int ?? 0
        anchorCount = json["anchor_count"]?.int ?? 0
        blocked = json["blocked"]?.string
        blockedBanner = json["blocked_banner"].flatMap(ConversionReviewBanner.init(json:))
        error = json["error"]?.string
        errorBanner = json["error_banner"].flatMap(ConversionReviewBanner.init(json:))
        portrait = json["portrait"]?.bool ?? false
        patches = json["patches"]?.array?.map(ConversionReviewPatch.init(json:)) ?? []
        recordFrames = ConversionRunParse.strings(json["record_frames"])

        let values = json["values"] ?? .null
        let dmax = values["dmax_above_base"]
        let gain = values["gain"]
        self.values = ConversionReviewValues(
            dmin: ConversionRunParse.doubles(values["dmin"]),
            gain: gain?.object != nil ? ConversionRunParse.doubles(gain) : nil,
            dmaxAboveBase: dmax?.object != nil ? ConversionRunParse.doubles(dmax) : nil
        )

        let table = json["channel_table"] ?? .null
        channelTable = ConversionChannelTable(
            columns: ConversionRunParse.strings(table["columns"]),
            rows: table["rows"]?.array?.map { row in
                row.array?.map { $0.string ?? "" } ?? []
            } ?? []
        )
        warnings = ConversionRunParse.strings(json["warnings"])
        let ack = json["ack"] ?? .null
        self.ack = ConversionReviewAck(
            shown: ack["shown"]?.bool ?? false,
            label: ack["label"]?.string ?? "",
            checked: ack["checked"]?.bool ?? false,
            enabled: ack["enabled"]?.bool ?? false
        )

        let output = json["output"] ?? .null
        let orientation = ConversionReviewOrientation(json: output["orientation"] ?? .null)
        self.output = ConversionReviewOutput(
            folder: output["folder"]?.string ?? "-",
            outDir: output["out_dir"]?.string ?? "",
            firstName: output["first_name"]?.string ?? "-",
            lastName: output["last_name"]?.string ?? "-",
            framesText: output["frames_text"]?.string ?? "-",
            record: output["record"]?.string ?? "-",
            suffix: output["suffix"]?.string ?? "",
            orientation: orientation,
            showOrientation: output["show_orientation"]?.bool ?? !orientation.isDefault
        )

        let footer = json["footer"] ?? .null
        let secondary = footer["secondary"]?.array?.map { item in
            ConversionFooterAction(
                label: item["label"]?.string ?? "",
                variant: item["variant"]?.string ?? "default"
            )
        } ?? []
        self.footer = ConversionReviewFooter(
            primaryLabel: footer["primary_label"]?.string ?? "",
            primaryEnabled: footer["primary_enabled"]?.bool ?? false,
            blockerReason: footer["blocker_reason"]?.string,
            blockerStatus: footer["blocker_status"]?.string,
            secondary: secondary,
            backLabel: footer["back_label"]?.string ?? "Back to rectangles",
            cancelLabel: footer["cancel_label"]?.string ?? "Cancel"
        )

        topBarTitle = json["top_bar"]?["title"]?.string ?? ""
        topBarSubtitle = json["top_bar"]?["subtitle"]?.string ?? ""
        heading = json["layout"]?["heading"]?.string ?? "Anchor measurement"
        columnMaxWidth = json["layout"]?["column_max_width"]?.double ?? 820
        answered = json["answered"]?.bool ?? false
        settled = json["settled"]?.bool ?? true
        imagePending = json["image_pending"]?.int ?? 0
        recordName = json["record_name"]?.string ?? output["record"]?.string ?? ""
    }
}

private extension ConversionReviewOrientation {
    init(json: JSONValue) {
        self.init(
            mirror: json["mirror"]?.bool ?? true,
            turns: json["turns"]?.int ?? 0,
            label: json["label"]?.string ?? "Default",
            isDefault: json["is_default"]?.bool ?? true,
            portrait: json["portrait"]?.bool ?? false
        )
    }
}

private extension ConversionReviewBanner {
    init?(json: JSONValue) {
        guard json.object != nil else { return nil }
        self.init(
            status: json["status"]?.string ?? "error",
            title: json["title"]?.string ?? "",
            detail: json["detail"]?.string ?? ""
        )
    }
}

// MARK: - Running

public struct ConversionRunningState: Equatable, Sendable {
    public let done: Int
    public let total: Int
    public let elapsed: Double
    public let elapsedText: String
    public let framesText: String
    public let outDir: String
    public let outDirDisplay: String
    public let recordName: String
    public let orientationLabel: String
    public let showOrientation: Bool
    public let rollName: String
    public let dminFrame: Int
    public let anchorTable: ConversionChannelTable
    public let tiles: [ConversionRunTile]

    init(convert: JSONValue, app: JSONValue) {
        let request = app["job"]?["request"] ?? .null
        let progress = app["job"]?["progress"] ?? .null
        let doneJSON = convert["done"] ?? .null
        let setup = convert["setup"] ?? .null
        let review = convert["review"] ?? .null

        let frameCount = doneJSON["frame_count"]?.int ?? setup["frame_count"]?.int ?? 0
        var doneFrames = progress["done_frames"]?.array?.compactMap { $0.int } ?? []
        if doneFrames.isEmpty, let bakeDone = progress["bake_done"]?.object {
            doneFrames = bakeDone.keys.compactMap { Int($0) }
        }
        let activeFrames = progress["active_frames"]?.array?.compactMap { $0.int } ?? []
        let failedFrame = progress["failed_frame"]?.int
        var total = max(
            frameCount,
            doneFrames.max() ?? 0,
            activeFrames.max() ?? 0,
            failedFrame ?? 0
        )
        if total == 0 {
            total = max(0, progress["bake_counts"]?[1]?.int ?? 0)
        }
        let doneSet = Set(doneFrames.filter { $0 >= 1 && $0 <= total })
        let activeSet = Set(activeFrames.filter { $0 >= 1 && $0 <= total })
        self.total = total
        self.done = doneSet.count

        let elapsedValue = app["job"]?["elapsed"]?.double ?? 0
        self.elapsed = elapsedValue
        self.elapsedText = ConversionRunFormat.elapsed(elapsedValue)

        let dminValue = request["dmin_frame"]?.int ?? doneJSON["dmin_frame"]?.int ?? 1
        dminFrame = dminValue == 0 ? 1 : dminValue

        let roll = request["roll"]?.string ?? doneJSON["roll_name"]?.string
            ?? setup["roll"]?.string ?? ""
        rollName = roll
        let out = request["out_dir"]?.string ?? doneJSON["out_dir"]?.string ?? ""
        outDir = out
        let display = doneJSON["out_dir_display"]?.string ?? ""
        outDirDisplay = display.isEmpty ? PathDisplay.abbreviate(out) : display

        let existing = request["existing"] ?? .null
        let keepBoth = existing["action"]?.string == "keep_both"
        let suffix = keepBoth ? (existing["suffix"]?.string ?? "") : ""
        let record = keepBoth ? (existing["record"]?.string ?? "") : ""
        let first = total > 0 ? "0001\(suffix).exr" : "-"
        let last = total > 0
            ? ConversionRunFormat.frameLabel(total) + suffix + ".exr"
            : "-"
        framesText = total > 0 ? "\(first) to \(last)" : "-"
        recordName = record.isEmpty
            ? "\(roll.isEmpty ? "roll" : roll).json"
            : record

        let orientation = setup["orientation"] ?? doneJSON["orientation"] ?? .null
        orientationLabel = orientation["label"]?.string ?? "Default"
        showOrientation = !(orientation["is_default"]?.bool ?? true)

        let reviewValues = review["values"] ?? .null
        let approved = doneJSON["approved_values"] ?? .null
        var dminValues = ConversionRunParse.doubles(reviewValues["dmin"])
        var gainValues = ConversionRunParse.doubles(reviewValues["gain"])
        if dminValues.isEmpty { dminValues = ConversionRunParse.doubles(approved["dmin"]) }
        if gainValues.isEmpty { gainValues = ConversionRunParse.doubles(approved["gain"]) }
        var rows: [[String]] = []
        for channel in ["R", "G", "B"] {
            let dminText = dminValues[channel].map { ConversionRunFormat.fixed($0) } ?? "-"
            let gainText = gainValues[channel].map {
                ConversionRunFormat.fixed($0, prefix: "\u{00d7}")
            } ?? "-"
            rows.append([channel, dminText, gainText])
        }
        anchorTable = ConversionChannelTable(columns: ["D-min", "Gain"], rows: rows)

        let images = ConversionRunParse.frameImages(setup)
        var items: [ConversionRunTile] = []
        if total > 0 {
            for frame in 1...total {
                let state: ConversionRunTileState
                if doneSet.contains(frame) {
                    state = .normal
                } else if activeSet.contains(frame) {
                    state = .active
                } else {
                    state = .queued
                }
                items.append(ConversionRunTile(
                    id: frame,
                    label: ConversionRunFormat.frameLabel(frame),
                    image: images[frame],
                    badge: frame == dminFrame ? "D-min" : nil,
                    state: state
                ))
            }
        }
        tiles = items
    }
}

// MARK: - Done

public struct ConversionDoneState: Equatable, Sendable {
    public let available: Bool
    public let rollName: String
    public let title: String
    public let outDir: String
    public let outDirDisplay: String
    public let files: [String]
    public let frameCount: Int
    public let jsonName: String
    public let folder: String
    public let firstFile: String
    public let lastFile: String
    public let recordName: String
    public let timeText: String
    public let orientationLabel: String
    public let showOrientation: Bool
    public let isReversal: Bool
    public let filmFamily: String?
    public let headerTitle: String
    public let anchorTable: ConversionChannelTable
    public let dmaxText: String?
    public let primaryLabel: String
    public let primaryEnabled: Bool
    public let calibrateVisible: Bool
    public let calibrateLabel: String
    public let calibrateEnabled: Bool
    public let dminFrame: Int
    public let tiles: [ConversionRunTile]

    init(json: JSONValue, setup: JSONValue) {
        available = json["available"]?.bool ?? false
        let roll = json["roll_name"]?.string ?? json["title"]?.string ?? ""
        rollName = roll
        title = json["title"]?.string ?? roll
        let out = json["out_dir"]?.string ?? ""
        outDir = out
        let display = json["out_dir_display"]?.string ?? ""
        outDirDisplay = display.isEmpty ? PathDisplay.abbreviate(out) : display

        let names = ConversionRunParse.strings(json["files"])
        let count = json["frame_count"]?.int ?? names.count
        files = names
        frameCount = count
        let jsonName = json["json_name"]?.string ?? "\(roll.isEmpty ? "roll" : roll).json"
        self.jsonName = jsonName

        let summary = json["summary"] ?? .null
        folder = summary["folder"]?.string ?? (display.isEmpty ? PathDisplay.abbreviate(out) : display)
        firstFile = summary["first"]?.string ?? names.first ?? "-"
        lastFile = summary["last"]?.string ?? names.last ?? "-"
        recordName = summary["record"]?.string ?? jsonName
        timeText = summary["time"]?.string ?? json["elapsed_text"]?.string ?? "-"

        let orientation = json["orientation"] ?? .null
        orientationLabel = orientation["label"]?.string ?? "Default"
        let isDefault = orientation["is_default"]?.bool ?? orientation["default"]?.bool ?? true
        showOrientation = !isDefault

        let reversal = json["is_reversal"]?.bool ?? false
        isReversal = reversal
        filmFamily = json["film_family"]?.string

        let header = json["header_title"]?.string ?? ""
        headerTitle = header.isEmpty
            ? "\(count) frame\(count == 1 ? "" : "s") written"
            : header

        let table = json["anchor_table"] ?? .null
        let tableRows = table["rows"]?.array?.map { row in
            row.array?.map { $0.string ?? "" } ?? []
        }
        let anchorRows = json["anchor_rows"]?.array?.map { row in
            row.array?.map { $0.string ?? "" } ?? []
        }
        let rows = tableRows ?? anchorRows ?? []
        let columns = ConversionRunParse.strings(table["columns"])
        anchorTable = ConversionChannelTable(
            columns: columns.isEmpty ? ["D-min", "Gain"] : columns,
            rows: rows
        )
        let dmax = json["dmax_text"]?.string
        dmaxText = (dmax?.isEmpty ?? true) ? nil : dmax

        let footer = json["footer"] ?? .null
        primaryLabel = footer["primary_label"]?.string
            ?? footer["primary"]?.string ?? "Convert another"
        primaryEnabled = footer["primary_enabled"]?.bool ?? true
        let secondary = footer["secondary"]?.string ?? footer["calibrate_label"]?.string
        calibrateVisible = !reversal && secondary != nil
            && (footer["can_calibrate"]?.bool ?? true)
        calibrateLabel = footer["calibrate_label"]?.string
            ?? secondary ?? "Calibrate this roll"
        calibrateEnabled = footer["secondary_enabled"]?.bool ?? calibrateVisible

        let dminValue = json["dmin_frame"]?.int ?? 1
        dminFrame = dminValue == 0 ? 1 : dminValue

        let images = ConversionRunParse.frameImages(setup)
        var items: [ConversionRunTile] = []
        for (index, _) in names.enumerated() {
            let number = index + 1
            items.append(ConversionRunTile(
                id: number,
                label: ConversionRunFormat.frameLabel(number),
                image: images[number],
                badge: number == dminFrame ? "D-min" : nil,
                state: .normal
            ))
        }
        tiles = items
    }
}

// MARK: - Failure

public struct ConversionFailureState: Equatable, Sendable {
    public let heading: String
    public let detail: String
    public let failedLabel: String?
    public let folderChanged: Bool
    public let changedFile: String
    public let failedFrame: Int?
    public let doneFrames: [Int]
    public let total: Int
    public let failedStep: Int?
    public let outDir: String
    public let inDir: String
    public let folderDisplay: String
    public let outputValue: String
    public let outputStatus: String
    public let outputStatement: String
    public let showStatement: Bool
    public let statementIsError: Bool
    public let revealLabel: String
    public let revealPath: String
    public let primaryLabel: String
    public let retryVisible: Bool
    public let dminFrame: Int
    public let tiles: [ConversionRunTile]

    init(json: JSONValue, convert: JSONValue, app: JSONValue) {
        let failedLabel = json["failed_label"]?.string
        self.failedLabel = failedLabel
        heading = json["heading"]?.string ?? (failedLabel.map { "\($0) failed" } ?? "Conversion failed")
        detail = json["detail"]?.string ?? json["display_message"]?.string
            ?? json["message"]?.string ?? ""
        folderChanged = json["folder_changed"]?.bool ?? false
        let changed = json["changed_file"]?.string ?? ""
        changedFile = changed.isEmpty ? "A file" : changed
        failedFrame = json["failed_frame"]?.int
        let done = json["done_frames"]?.array?.compactMap { $0.int } ?? []
        doneFrames = done
        var total = json["total"]?.int ?? 0
        if total == 0 {
            total = max(
                convert["setup"]?["frame_count"]?.int ?? 0,
                done.max() ?? 0,
                failedFrame ?? 0
            )
        }
        self.total = total
        failedStep = json["failed_step"]?.int

        let request = app["job"]?["request"] ?? .null
        let out = json["out_dir"]?.string ?? request["out_dir"]?.string ?? ""
        outDir = out
        inDir = request["in_dir"]?.string ?? app["folders"]?["convert"]?.string ?? ""
        let doneJSON = convert["done"] ?? .null
        let doneDisplay = doneJSON["out_dir_display"]?.string ?? ""
        let doneOut = doneJSON["out_dir"]?.string ?? ""
        if !doneDisplay.isEmpty && doneOut == out {
            folderDisplay = doneDisplay
        } else {
            folderDisplay = out.isEmpty ? "-" : PathDisplay.abbreviate(out)
        }

        let status = json["output_status"]?.string ?? ""
        outputStatus = status
        outputValue = json["output_value"]?.string ?? (status.isEmpty ? "Unchanged" : status)
        let statement = json["output_statement"]?.string ?? ""
        outputStatement = statement
        showStatement = !statement.isEmpty && status != "Unchanged"
        let previous = json["previous_dir"]?.string ?? ""
        statementIsError = !previous.isEmpty

        revealLabel = folderChanged ? "Reveal output folder" : "Reveal raw scan folder"
        revealPath = folderChanged ? out : inDir
        primaryLabel = folderChanged ? "Return to setup" : "Retry conversion"
        retryVisible = !folderChanged

        let dminValue = request["dmin_frame"]?.int ?? doneJSON["dmin_frame"]?.int ?? 1
        dminFrame = dminValue == 0 ? 1 : dminValue

        let setup = convert["setup"] ?? .null
        let images = ConversionRunParse.frameImages(setup)
        let doneSet = Set(done)
        var items: [ConversionRunTile] = []
        if total > 0 {
            for frame in 1...total {
                let tileState: ConversionRunTileState
                if folderChanged {
                    tileState = .normal
                } else if failedFrame == frame {
                    tileState = .failed
                } else if doneSet.contains(frame) {
                    tileState = .normal
                } else {
                    tileState = .queued
                }
                items.append(ConversionRunTile(
                    id: frame,
                    label: ConversionRunFormat.frameLabel(frame),
                    image: images[frame],
                    badge: frame == dminFrame ? "D-min" : nil,
                    state: tileState
                ))
            }
        }
        tiles = items
    }
}

// MARK: - Sheets

public enum ConversionExistingFilesSource: String, Equatable, Sendable {
    case convert
    case calibrate
}

public struct ConversionExistingFilesState: Equatable, Sendable {
    public let source: ConversionExistingFilesSource
    public let title: String
    public let path: String
    public let keepText: String
    public let replaceText: String
    public let keepLabel: String
    public let replaceLabel: String
    public let cancelLabel: String

    public init?(convert: JSONValue, calibrate: JSONValue) {
        if let conflict = convert["setup"]?["conflict"], conflict.object != nil {
            source = .convert
            title = conflict["title"]?.string ?? ""
            path = conflict["path"]?.string ?? ""
            keepText = conflict["keep_text"]?.string ?? ""
            replaceText = conflict["replace_text"]?.string ?? ""
            keepLabel = conflict["keep_label"]?.string ?? "Keep both"
            replaceLabel = conflict["replace_label"]?.string ?? "Replace"
            cancelLabel = conflict["cancel_label"]?.string ?? "Cancel"
        } else if let dialog = calibrate["existing_dialog"], dialog.object != nil {
            source = .calibrate
            title = dialog["title"]?.string ?? ""
            path = dialog["target"]?.string ?? ""
            keepText = dialog["keep_text"]?.string ?? ""
            replaceText = dialog["replace_text"]?.string ?? ""
            keepLabel = "Keep both"
            replaceLabel = "Replace"
            cancelLabel = "Cancel"
        } else {
            return nil
        }
    }
}

public struct ConversionMissingExposureState: Equatable, Sendable {
    public let active: Bool
    public let askID: Int?
    public let label: String
    public let filename: String
    public let channel: String?
    public let title: String
    public let intro: String
    public let rowLabel: String
    public let accessibleName: String
    public let text: String
    public let readout: String
    public let readoutStatus: String
    public let inlineError: String?
    public let fieldError: Bool
    public let continueEnabled: Bool
    public let footerNote: String?
    public let cancelLabel: String
    public let continueLabel: String
    public let backendError: String?

    public init?(json: JSONValue) {
        guard json.object != nil, json["active"]?.bool == true else { return nil }
        active = true
        askID = json["ask_id"]?.int
        label = json["label"]?.string ?? ""
        filename = json["filename"]?.string ?? ""
        let channelValue = json["channel"]?.string ?? ""
        channel = channelValue.isEmpty ? nil : channelValue
        title = json["title"]?.string ?? "Missing exposure for \(filename)"
        intro = json["intro"]?.string ?? ""
        rowLabel = json["row_label"]?.string ?? "Shutter speed"
        accessibleName = json["accessible_name"]?.string ?? "Shutter speed"
        text = json["text"]?.string ?? ""
        readout = json["readout"]?.string ?? ""
        readoutStatus = json["readout_status"]?.string ?? "pass"
        let inline = json["inline_error"]?.string ?? ""
        inlineError = inline.isEmpty ? nil : inline
        fieldError = json["field_error"]?.bool ?? false
        continueEnabled = json["continue_enabled"]?.bool ?? false
        let note = json["footer_note"]?.string ?? ""
        footerNote = note.isEmpty ? nil : note
        cancelLabel = json["cancel_label"]?.string ?? "Cancel conversion"
        continueLabel = json["continue_label"]?.string ?? "Continue"
        let backend = json["backend_error"]?.string ?? ""
        backendError = backend.isEmpty ? nil : backend
    }
}

// MARK: - Container

/// Typed, read-only view of the service snapshots used by Review, Convert running,
/// Done, Failure and the two conversion sheets.
public struct ConversionRunState: Equatable, Sendable {
    public let convert: JSONValue
    public let app: JSONValue
    public let calibrate: JSONValue

    public init(convert: JSONValue, app: JSONValue = .null, calibrate: JSONValue = .null) {
        self.convert = convert
        self.app = app
        self.calibrate = calibrate
    }

    @MainActor
    public init(store: AppStore) {
        self.convert = store.convertSnapshot
        self.app = store.appSnapshot
        self.calibrate = store.calibrateSnapshot
    }

    /// Anchor measurement review (04), present while the review ask is open.
    public var review: ConversionReviewState? {
        guard let json = convert["review"], json.object != nil else { return nil }
        let state = ConversionReviewState(json: json)
        return state.active ? state : nil
    }

    /// Convert running (05): header counts, contact sheet states and anchor facts.
    public var running: ConversionRunningState? {
        guard app["state"]?.string == "CONVERT_BAKING" else { return nil }
        return ConversionRunningState(convert: convert, app: app)
    }

    /// Conversion done (06), when the result is available.
    public var done: ConversionDoneState? {
        guard let json = convert["done"], json.object != nil else { return nil }
        let state = ConversionDoneState(json: json, setup: convert["setup"] ?? .null)
        let screen = app["state"]?.string
        return (state.available || screen == "CONVERT_DONE") ? state : nil
    }

    /// Conversion failure (11, 11c).
    public var failure: ConversionFailureState? {
        guard let json = app["failure"], json.object != nil else { return nil }
        return ConversionFailureState(json: json, convert: convert, app: app)
    }

    /// Existing files or existing calibration results sheet (12a, 12a2, 12a3).
    public var existingFiles: ConversionExistingFilesState? {
        ConversionExistingFilesState(convert: convert, calibrate: calibrate)
    }

    /// Missing exposure sheet (12b), while the flow asks for a shutter speed.
    public var missingExposure: ConversionMissingExposureState? {
        guard let json = convert["measure"]?["shutter"] else { return nil }
        return ConversionMissingExposureState(json: json)
    }
}

// MARK: - Parsing helpers

private enum ConversionRunParse {
    static func strings(_ value: JSONValue?) -> [String] {
        value?.array?.compactMap { $0.string } ?? []
    }

    static func doubles(_ value: JSONValue?) -> [String: Double] {
        guard let object = value?.object else { return [:] }
        var out: [String: Double] = [:]
        for (key, item) in object {
            if let number = item.double { out[key] = number }
        }
        return out
    }

    static func frameImages(_ setup: JSONValue) -> [Int: ImageRef] {
        let frames = setup["frames"]?.array ?? setup["tiles"]?.array ?? []
        var images: [Int: ImageRef] = [:]
        for frame in frames {
            guard let number = frame["number"]?.int,
                  let image = frame["image"].flatMap(ImageRef.init(json:)) else {
                continue
            }
            images[number] = image
        }
        return images
    }
}

public enum ConversionRunFormat {
    static func posix(_ format: String, _ arguments: CVarArg...) -> String {
        String(
            format: format,
            locale: Locale(identifier: "en_US_POSIX"),
            arguments: arguments
        )
    }

    static func fixed(_ value: Double, digits: Int = 4, prefix: String = "") -> String {
        prefix + posix("%.\(digits)f", value)
    }

    static func frameLabel(_ frame: Int) -> String {
        posix("%04d", frame)
    }

    public static func elapsed(_ seconds: Double) -> String {
        let safe = seconds.isFinite ? max(0, seconds) : 0
        let total = Int(safe)
        return posix("%d:%02d", total / 60, total % 60)
    }
}
