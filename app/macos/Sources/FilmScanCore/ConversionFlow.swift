import CoreGraphics
import Foundation

// MARK: - Setup snapshot (02, 02b, 02d–02h)

/// Typed, read-only view of the conversion flow's `setup` snapshot.
public struct ConversionSetupModel: Equatable, Sendable {
    public struct MenuEntry: Equatable, Sendable {
        public let action: String
        public let label: String
        public let checked: Bool
        public let enabled: Bool
        public let tooltip: String
    }

    public struct Tile: Equatable, Sendable, Identifiable {
        public let id: Int
        public let key: String
        public let label: String
        public let badge: String?
        public let warning: Bool
        public let selected: Bool
        public let flat: Bool
        public let noPreview: Bool
        public let decoding: Bool
        public let image: ImageRef?
        public let menu: [MenuEntry]
    }

    public struct RollEdit: Equatable, Sendable {
        public let text: String
        public let state: String
        public let error: String
    }

    public struct ScanMode: Equatable, Sendable {
        public let label: String
        public let value: String
    }

    public struct Orientation: Equatable, Sendable {
        public let mirror: Bool
        public let turns: Int
        public let label: String
        public let isDefault: Bool
        public let portrait: Bool
    }

    public struct OrientationUI: Equatable, Sendable {
        public let label: String
        public let isDefault: Bool
        public let resetVisible: Bool
        public let resetEnabled: Bool
    }

    public struct Preview: Equatable, Sendable {
        public let selectedKey: String?
        public let selectedFrame: Int?
        public let image: ImageRef?
        public let emptyMessage: String
        public let status: String
        public let captionLeft: String
        public let captionRight: String
        public let captionWarn: Bool
        public let fullSize: CGSize?
        public let refining: Bool
        public let noPreview: Bool
        public let zoomActual: Bool
    }

    public struct Sheet: Equatable, Sendable {
        public let headerNote: String
        public let selectedID: Int?
        public let count: Int
    }

    public struct ComboOption: Equatable, Sendable {
        public let label: String
        public let value: String?
        public let enabled: Bool
        public let tooltip: String
        public let selected: Bool
    }

    public struct Combos: Equatable, Sendable {
        public let scan: [ComboOption]
        public let flat: [ComboOption]
        public let dmin: [ComboOption]
        public let dmax: [ComboOption]
    }

    public struct Checks: Equatable, Sendable {
        public struct Row: Equatable, Sendable {
            public let status: String
            public let text: String
            public let frame: Int?
            public let actionText: String?
        }

        public let rows: [Row]
        public let statusText: String
        public let statusKind: String
        public let loading: Bool
    }

    public struct CheckItem: Equatable, Sendable {
        public let level: String
        public let code: String
        public let text: String
        public let frame: Int?
    }

    public struct Output: Equatable, Sendable {
        public let folder: String
        public let folderRaw: String
        public let folderDisplay: String
        public let subfolder: String?
        public let rawSubfolder: String
        public let useSubfolder: Bool
        public let subfolderField: String
        public let subfolderPlaceholder: String
        public let subfolderFollowsName: Bool
        public let folderCustomised: Bool
        public let defaultFolder: String
        public let resetVisible: Bool
        public let resetEnabled: Bool
        public let targetPath: String
        public let createFolder: Bool
        public let fresh: Bool
        public let pending: Bool
        public let folderError: String
        public let subfolderError: String
        public let blocker: String
    }

    public struct Footer: Equatable, Sendable {
        public let primaryLabel: String
        public let primaryEnabled: Bool
        public let note: String?
        public let noteStatus: String?
        public let loadingPhase: String?
        public let blockers: [String]
    }

    public let folder: String
    public let folderDisplay: String
    public let roll: String
    public let rollEdit: RollEdit
    public let family: String?
    public let families: [String]
    public let mode: String
    public let longSet: Bool
    public let scanModes: [ScanMode]
    public let orientation: Orientation
    public let orientationUI: OrientationUI
    public let order: [String]
    public let frameCount: Int
    public let flatKey: String?
    public let dminKey: String?
    public let dmaxKey: String?
    public let flatLabel: String
    public let tiles: [Tile]
    public let frames: [Tile]
    public let selectedKey: String?
    public let selectedFrame: Int?
    public let navLabel: String
    public let frameLabel: String
    public let preview: Preview
    public let sheet: Sheet
    public let combos: Combos
    public let checks: Checks
    public let combinedChecks: [CheckItem]
    public let warningKeys: [String]
    public let output: Output
    public let footer: Footer
    public let startEnabled: Bool
    public let canStart: Bool
    public let primaryEnabled: Bool
    public let blockers: [String]
    public let loadingPhase: String?
    public let settled: Bool
    public let checkError: String?
    public let preflightLoading: Bool
    public let rollChecking: Bool
    public let rollProblem: String?
    public let exposurePending: Bool
    public let exposuresReady: Bool
    public let startWaiting: Bool
    public let conflictsPending: Bool
    public let lastMessage: String?
    public let cancelledBanner: String?
    public let locked: Bool
    public let paused: Bool
    public let topTitle: String
    public let topSubtitle: String

    /// Decodes the `setup` object of the conversion flow snapshot (`store.convertSnapshot`).
    public init(snapshot: JSONValue) {
        let json = snapshot["setup"] ?? .null
        folder = json["folder"]?.string ?? ""
        folderDisplay = json["folder_display"]?.string ?? ""
        let parsedRoll = json["roll"]?.string ?? ""
        roll = parsedRoll
        let rollJSON = json["roll_edit"] ?? .null
        rollEdit = RollEdit(
            text: rollJSON["text"]?.string ?? parsedRoll,
            state: rollJSON["state"]?.string ?? "",
            error: rollJSON["error"]?.string ?? ""
        )
        family = json["family"]?.string
        families = Self.strings(json["families"])
        mode = json["mode"]?.string ?? ""
        longSet = json["long_set"]?.bool ?? false
        scanModes = (json["scan_modes"]?.array ?? []).map { item in
            ScanMode(label: item["label"]?.string ?? "", value: item["value"]?.string ?? "")
        }
        let orientationJSON = json["orientation"] ?? .null
        let parsedOrientation = Orientation(
            mirror: orientationJSON["mirror"]?.bool ?? true,
            turns: orientationJSON["turns"]?.int ?? 0,
            label: orientationJSON["label"]?.string ?? "Default",
            isDefault: orientationJSON["is_default"]?.bool ?? true,
            portrait: orientationJSON["portrait"]?.bool ?? false
        )
        orientation = parsedOrientation
        let orientationUIJSON = json["orientation_ui"] ?? .null
        orientationUI = OrientationUI(
            label: orientationUIJSON["label"]?.string ?? parsedOrientation.label,
            isDefault: orientationUIJSON["is_default"]?.bool ?? parsedOrientation.isDefault,
            resetVisible: orientationUIJSON["reset_visible"]?.bool ?? false,
            resetEnabled: orientationUIJSON["reset_enabled"]?.bool ?? false
        )
        order = Self.strings(json["order"])
        frameCount = json["frame_count"]?.int ?? 0
        flatKey = json["flat_key"]?.string
        dminKey = json["dmin_key"]?.string
        dmaxKey = json["dmax_key"]?.string
        flatLabel = json["flat_label"]?.string ?? ""
        let parsedTiles = (json["tiles"] ?? json["frames"])?.array?.map(Self.tile) ?? []
        tiles = parsedTiles
        frames = parsedTiles
        selectedKey = json["selected_key"]?.string
        selectedFrame = json["selected_frame"]?.int
        let parsedNavLabel = json["nav_label"]?.string ?? ""
        navLabel = parsedNavLabel
        frameLabel = json["frame_label"]?["text"]?.string ?? parsedNavLabel

        let previewJSON = json["preview"] ?? .null
        var fullSize: CGSize?
        if let size = previewJSON["full_size"]?.array, size.count == 2,
           let w = size[0].int, let h = size[1].int {
            fullSize = CGSize(width: w, height: h)
        }
        preview = Preview(
            selectedKey: previewJSON["selected_key"]?.string,
            selectedFrame: previewJSON["selected_frame"]?.int,
            image: previewJSON["image"].flatMap { ImageRef(json: $0) },
            emptyMessage: previewJSON["empty_message"]?.string ?? "Decoding\u{2026}",
            status: previewJSON["status"]?.string ?? "",
            captionLeft: previewJSON["caption_left"]?.string ?? "",
            captionRight: previewJSON["caption_right"]?.string ?? "",
            captionWarn: previewJSON["caption_warn"]?.bool ?? false,
            fullSize: fullSize,
            refining: previewJSON["refining"]?.bool ?? false,
            noPreview: previewJSON["no_preview"]?.bool ?? false,
            zoomActual: previewJSON["zoom_actual"]?.bool ?? false
        )

        let sheetJSON = json["sheet"] ?? .null
        sheet = Sheet(
            headerNote: sheetJSON["header_note"]?.string ?? "",
            selectedID: sheetJSON["selected_frame"]?.int,
            count: sheetJSON["count"]?.int ?? parsedTiles.count
        )

        let combosJSON = json["combos"] ?? .null
        combos = Combos(
            scan: Self.comboOptions(combosJSON["scan"]),
            flat: Self.comboOptions(combosJSON["flat"]),
            dmin: Self.comboOptions(combosJSON["dmin"]),
            dmax: Self.comboOptions(combosJSON["dmax"])
        )

        let checksJSON = json["checks"] ?? .null
        let checkRows = (checksJSON["rows"]?.array ?? []).map { item in
            Checks.Row(
                status: item["status"]?.string ?? "pass",
                text: item["text"]?.string ?? "",
                frame: item["frame"]?.int,
                actionText: item["action_text"]?.string
            )
        }
        checks = Checks(
            rows: checkRows,
            statusText: checksJSON["status_text"]?.string ?? "",
            statusKind: checksJSON["status_kind"]?.string ?? "info",
            loading: checksJSON["loading"]?.bool ?? false
        )
        combinedChecks = (json["combined_checks"]?.array ?? []).map { item in
            CheckItem(
                level: item["level"]?.string ?? "",
                code: item["code"]?.string ?? "",
                text: item["text"]?.string ?? "",
                frame: item["frame"]?.int
            )
        }
        warningKeys = Self.strings(json["warning_keys"])

        let outputJSON = json["output"] ?? .null
        output = Output(
            folder: outputJSON["folder"]?.string ?? "",
            folderRaw: outputJSON["folder_raw"]?.string ?? "",
            folderDisplay: outputJSON["folder_display"]?.string ?? "",
            subfolder: outputJSON["subfolder"]?.string,
            rawSubfolder: outputJSON["raw_subfolder"]?.string ?? "",
            useSubfolder: outputJSON["use_subfolder"]?.bool ?? false,
            subfolderField: outputJSON["subfolder_field"]?.string ?? "",
            subfolderPlaceholder: outputJSON["subfolder_placeholder"]?.string
                ?? "Straight into the folder",
            subfolderFollowsName: outputJSON["subfolder_follows_name"]?.bool ?? false,
            folderCustomised: outputJSON["folder_customised"]?.bool ?? false,
            defaultFolder: outputJSON["default_folder"]?.string ?? "",
            resetVisible: outputJSON["reset_visible"]?.bool ?? false,
            resetEnabled: outputJSON["reset_enabled"]?.bool ?? false,
            targetPath: outputJSON["target_path"]?.string ?? "",
            createFolder: outputJSON["create_folder"]?.bool ?? false,
            fresh: outputJSON["fresh"]?.bool ?? false,
            pending: outputJSON["pending"]?.bool ?? false,
            folderError: outputJSON["folder_error"]?.string ?? "",
            subfolderError: outputJSON["subfolder_error"]?.string ?? "",
            blocker: outputJSON["blocker"]?.string ?? ""
        )

        let footerJSON = json["footer"] ?? .null
        footer = Footer(
            primaryLabel: footerJSON["primary_label"]?.string ?? "Start conversion",
            primaryEnabled: footerJSON["primary_enabled"]?.bool ?? false,
            note: footerJSON["note"]?.string,
            noteStatus: footerJSON["note_status"]?.string,
            loadingPhase: footerJSON["loading_phase"]?.string,
            blockers: Self.strings(footerJSON["blockers"])
        )

        let parsedStartEnabled = json["start_enabled"]?.bool ?? false
        startEnabled = parsedStartEnabled
        canStart = json["can_start"]?.bool ?? parsedStartEnabled
        primaryEnabled = json["primary_enabled"]?.bool ?? parsedStartEnabled
        blockers = Self.strings(json["blockers"])
        loadingPhase = json["loading_phase"]?.string
        settled = json["settled"]?.bool ?? false
        checkError = json["check_error"]?.string
        preflightLoading = json["preflight_loading"]?.bool ?? false
        rollChecking = json["roll_checking"]?.bool ?? false
        rollProblem = json["roll_problem"]?.string
        exposurePending = json["exposure_pending"]?.bool ?? false
        exposuresReady = json["exposures_ready"]?.bool ?? true
        startWaiting = json["start_waiting"]?.bool ?? false
        conflictsPending = json["conflicts_pending"]?.bool ?? false
        lastMessage = json["last_message"]?.string
        cancelledBanner = json["cancelled_banner"]?.string
        locked = json["locked"]?.bool ?? false
        paused = json["paused"]?.bool ?? false
        let topBar = json["top_bar"] ?? .null
        topTitle = topBar["title"]?.string ?? ""
        topSubtitle = topBar["subtitle"]?.string ?? ""
    }

    @MainActor
    public init(store: AppStore) {
        self.init(snapshot: store.convertSnapshot)
    }

    private static func strings(_ value: JSONValue?) -> [String] {
        value?.array?.compactMap { $0.string } ?? []
    }

    private static func tile(_ item: JSONValue) -> Tile {
        let menu = (item["menu"]?.array ?? []).map { entry in
            MenuEntry(
                action: entry["action"]?.string ?? "",
                label: entry["label"]?.string ?? "",
                checked: entry["checked"]?.bool ?? false,
                enabled: entry["enabled"]?.bool ?? false,
                tooltip: entry["tooltip"]?.string ?? ""
            )
        }
        return Tile(
            id: item["id"]?.int ?? 0,
            key: item["key"]?.string ?? "",
            label: item["label"]?.string ?? "",
            badge: item["badge"]?.string,
            warning: item["warning"]?.bool ?? false,
            selected: item["selected"]?.bool ?? false,
            flat: item["flat"]?.bool ?? false,
            noPreview: item["no_preview"]?.bool ?? false,
            decoding: item["decoding"]?.bool ?? false,
            image: item["image"].flatMap { ImageRef(json: $0) },
            menu: menu
        )
    }

    private static func comboOptions(_ value: JSONValue?) -> [ComboOption] {
        (value?.array ?? []).map { item in
            ComboOption(
                label: item["label"]?.string ?? "",
                value: item["value"]?.string,
                enabled: item["enabled"]?.bool ?? true,
                tooltip: item["tooltip"]?.string ?? "",
                selected: item["selected"]?.bool ?? false
            )
        }
    }
}

// MARK: - Measure snapshot (03, 03b–03d)

/// Typed, read-only view of the conversion flow's `measure` snapshot.
public struct ConversionMeasureModel: Equatable, Sendable {
    /// A rectangle in full-resolution image pixels as the flow stores it: `[x, y, width, height]`.
    public struct Box: Equatable, Sendable {
        public let x: Int
        public let y: Int
        public let width: Int
        public let height: Int

        public init(x: Int, y: Int, width: Int, height: Int) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        /// Decodes `[x, y, width, height]` from a snapshot value.
        public init?(array: [JSONValue]?) {
            guard let array, array.count == 4,
                  let x = array[0].double, let y = array[1].double,
                  let w = array[2].double, let h = array[3].double else {
                return nil
            }
            self.init(
                x: Int(x.rounded()),
                y: Int(y.rounded()),
                width: Int(w.rounded()),
                height: Int(h.rounded())
            )
        }

        /// Converts a canvas rectangle in image pixels back to `[x, y, width, height]`.
        public init?(rect: CGRect) {
            let x = Int(rect.minX.rounded())
            let y = Int(rect.minY.rounded())
            let w = Int(rect.width.rounded())
            let h = Int(rect.height.rounded())
            self.init(x: x, y: y, width: w, height: h)
        }

        public var cgRect: CGRect {
            CGRect(x: x, y: y, width: width, height: height)
        }

        public var corners: [JSONValue] {
            [
                .number(Double(x)),
                .number(Double(y)),
                .number(Double(width)),
                .number(Double(height)),
            ]
        }
    }

    public struct FrameInfo: Equatable, Sendable {
        public let name: String
        public let path: String
        public let width: Int
        public let height: Int
        public let filename: String
        public let displayName: String
    }

    public struct Current: Equatable, Sendable {
        public let name: String
        public let displayName: String
        public let path: String
        public let filename: String
        public let frameWidth: Int
        public let frameHeight: Int
        public let box: Box?
        public let image: ImageRef?
        public let previewSize: CGSize?
        public let step: Int
        public let frameLabel: String
        public let loaded: Bool
        public let error: String?
        public let boxSizeText: String
        public let boxOriginText: String
    }

    public struct Anchor: Equatable, Sendable {
        public let index: Int
        public let name: String
        public let displayName: String
        public let filename: String
        public let state: String
        public let status: String
        public let statusColor: String
        public let editable: Bool
        public let editAccessibleName: String
    }

    public struct Banner: Equatable, Sendable {
        public let status: String
        public let title: String
        public let detail: String
    }

    public struct Geometry: Equatable, Sendable {
        public let sizeText: String
        public let originText: String
    }

    public struct SecondaryButton: Equatable, Sendable {
        public let label: String
        public let variant: String
    }

    public struct Footer: Equatable, Sendable {
        public let primaryLabel: String
        public let primaryEnabled: Bool
        public let note: String?
        public let noteStatus: String?
        public let secondary: [SecondaryButton]
        public let reuseVisible: Bool
        public let reuseEnabled: Bool
        public let centralLabel: String
        public let reuseLabel: String
        public let backVisible: Bool
        public let cancelLabel: String
    }

    public struct VerdictUI: Equatable, Sendable {
        public let pill: String
        public let pillStatus: String
        public let title: String
        public let detail: String
        public let status: String
        public let error: Bool
    }

    public let active: Bool
    public let names: [String]
    public let frames: [FrameInfo]
    public let currentIndex: Int
    public let currentName: String
    public let current: Current
    public let boxes: [String: Box]
    public let currentResult: JSONValue?
    public let verdictCurrent: Bool
    public let verdictUI: VerdictUI?
    public let banner: Banner
    public let histogramResult: JSONValue?
    public let histogramPending: Bool
    public let geometry: Geometry
    public let anchors: [Anchor]
    public let footer: Footer
    public let canConfirm: Bool
    public let primaryEnabled: Bool
    public let canReuse: Bool
    public let answered: Bool
    public let backMode: Bool
    public let pending: Bool
    public let measureInflight: Bool
    public let pendingBox: Box?
    public let errorOutline: Bool
    public let loadError: String?
    public let settled: Bool
    public let topTitle: String
    public let topSubtitle: String
    public let role: String?

    /// Decodes the `measure` object of the conversion flow snapshot (`store.convertSnapshot`).
    public init(snapshot: JSONValue) {
        let json = snapshot["measure"] ?? .null
        active = json["active"]?.bool ?? false
        names = json["names"]?.array?.compactMap { $0.string } ?? []
        frames = (json["frames"]?.array ?? []).map { item in
            FrameInfo(
                name: item["name"]?.string ?? "",
                path: item["path"]?.string ?? "",
                width: item["width"]?.int ?? 0,
                height: item["height"]?.int ?? 0,
                filename: item["filename"]?.string ?? "",
                displayName: item["display_name"]?.string ?? ""
            )
        }
        currentIndex = json["current_index"]?.int ?? 0
        let parsedCurrentName = json["current_name"]?.string ?? ""
        currentName = parsedCurrentName

        let currentJSON = json["current"] ?? .null
        let frameJSON = currentJSON["frame"] ?? .null
        var previewSize: CGSize?
        if let values = currentJSON["preview_size"]?.array, values.count == 2,
           let w = values[0].double, let h = values[1].double {
            previewSize = CGSize(width: w, height: h)
        }
        let boxText = currentJSON["box_text"] ?? .null
        current = Current(
            name: currentJSON["name"]?.string ?? parsedCurrentName,
            displayName: currentJSON["display_name"]?.string ?? "",
            path: currentJSON["path"]?.string ?? "",
            filename: currentJSON["filename"]?.string ?? "",
            frameWidth: frameJSON["width"]?.int ?? 0,
            frameHeight: frameJSON["height"]?.int ?? 0,
            box: Box(array: currentJSON["box"]?.array),
            image: currentJSON["image"].flatMap { ImageRef(json: $0) },
            previewSize: previewSize,
            step: currentJSON["step"]?.int ?? 1,
            frameLabel: currentJSON["frame_label"]?.string ?? "",
            loaded: currentJSON["loaded"]?.bool ?? false,
            error: currentJSON["error"]?.string,
            boxSizeText: boxText["size_text"]?.string ?? "-",
            boxOriginText: boxText["origin_text"]?.string ?? "-"
        )

        var parsedBoxes: [String: Box] = [:]
        if let boxesJSON = json["boxes"]?.object {
            for (name, value) in boxesJSON {
                if let box = Box(array: value.array) { parsedBoxes[name] = box }
            }
        }
        boxes = parsedBoxes

        currentResult = Self.present(json["current_result"])
        verdictCurrent = json["verdict_current"]?.bool ?? false
        if let ui = json["verdict_ui"], ui != .null {
            verdictUI = VerdictUI(
                pill: ui["pill"]?.string ?? "",
                pillStatus: ui["pill_status"]?.string ?? "",
                title: ui["title"]?.string ?? "",
                detail: ui["detail"]?.string ?? "",
                status: ui["status"]?.string ?? "info",
                error: ui["error"]?.bool ?? false
            )
        } else {
            verdictUI = nil
        }
        let bannerJSON = json["banner"] ?? .null
        banner = Banner(
            status: bannerJSON["status"]?.string ?? "info",
            title: bannerJSON["title"]?.string ?? "",
            detail: bannerJSON["detail"]?.string ?? ""
        )
        let histogramJSON = json["histogram"] ?? .null
        histogramResult = Self.present(histogramJSON["result"])
        histogramPending = histogramJSON["pending"]?.bool ?? false

        let geometryJSON = json["geometry"] ?? .null
        geometry = Geometry(
            sizeText: geometryJSON["size_text"]?.string ?? "-",
            originText: geometryJSON["origin_text"]?.string ?? "-"
        )

        let anchorsJSON = json["anchors"] ?? json["anchor_rows"]
        anchors = (anchorsJSON?.array ?? []).map { item in
            Anchor(
                index: item["index"]?.int ?? 0,
                name: item["name"]?.string ?? "",
                displayName: item["display_name"]?.string ?? "",
                filename: item["filename"]?.string ?? "",
                state: item["state"]?.string ?? "next",
                status: item["status"]?.string ?? "",
                statusColor: item["status_color"]?.string ?? "text_muted",
                editable: item["editable"]?.bool ?? false,
                editAccessibleName: item["edit_accessible_name"]?.string ?? "Edit"
            )
        }

        let footerJSON = json["footer"] ?? .null
        let secondary = (footerJSON["secondary"]?.array ?? []).map { item in
            SecondaryButton(
                label: item["label"]?.string ?? "",
                variant: item["variant"]?.string ?? "default"
            )
        }
        footer = Footer(
            primaryLabel: footerJSON["primary_label"]?.string ?? "Confirm",
            primaryEnabled: footerJSON["primary_enabled"]?.bool ?? false,
            note: footerJSON["note"]?.string,
            noteStatus: footerJSON["note_status"]?.string,
            secondary: secondary,
            reuseVisible: footerJSON["reuse_visible"]?.bool ?? false,
            reuseEnabled: footerJSON["reuse_enabled"]?.bool ?? false,
            centralLabel: footerJSON["central_label"]?.string ?? "Central 50%",
            reuseLabel: footerJSON["reuse_label"]?.string ?? "Reuse previous",
            backVisible: footerJSON["back_visible"]?.bool ?? false,
            cancelLabel: footerJSON["cancel_label"]?.string ?? "Cancel"
        )

        let parsedCanConfirm = json["can_confirm"]?.bool ?? false
        canConfirm = parsedCanConfirm
        primaryEnabled = json["primary_enabled"]?.bool ?? parsedCanConfirm
        canReuse = json["can_reuse"]?.bool ?? false
        answered = json["answered"]?.bool ?? false
        backMode = json["back_mode"]?.bool ?? false
        pending = json["pending"]?.bool ?? false
        measureInflight = json["measure_inflight"]?.bool ?? false
        pendingBox = Box(array: json["pending_box"]?.array)
        errorOutline = json["error_outline"]?.bool ?? false
        loadError = json["load_error"]?.string
        settled = json["settled"]?.bool ?? false
        let topBar = json["top_bar"] ?? .null
        topTitle = topBar["title"]?.string ?? ""
        topSubtitle = topBar["subtitle"]?.string ?? ""
        role = json["role"]?.string
    }

    @MainActor
    public init(store: AppStore) {
        self.init(snapshot: store.convertSnapshot)
    }

    private static func present(_ value: JSONValue?) -> JSONValue? {
        guard let value, value != .null else { return nil }
        return value
    }
}

// MARK: - Anchor merge model (02c)

/// Read-only view of the running conversion job while the anchor frames are merged.
public struct ConversionAnchorMergeModel: Equatable, Sendable {
    public struct Step: Equatable, Sendable {
        public let key: String
        public let title: String
        public let file: String
        public let label: String
        public let status: String
    }

    public let rollName: String
    public let elapsedSeconds: Double
    public let steps: [Step]
    public let film: String
    public let scan: String
    public let flat: String
    public let dmin: String
    public let dmax: String
    public let orientation: String
    public let output: String

    public var elapsedText: String { Self.formatElapsed(elapsedSeconds) }

    /// Decodes the app snapshot's running-job `request` and `progress` (`store.appSnapshot`).
    public init(appSnapshot: JSONValue) {
        let job = appSnapshot["job"] ?? .null
        let request = job["request"] ?? .null
        let progress = job["progress"] ?? .null
        rollName = request["roll"]?.string ?? ""
        elapsedSeconds = job["elapsed"]?.double ?? 0

        let flats = request["flats"]
        let hasPlain: Bool
        switch flats {
        case .array(let items)?: hasPlain = !items.isEmpty
        case .string(let text)?:
            hasPlain = !(text.isEmpty || text.lowercased() == "none" || text.lowercased() == "no-flats")
        case .bool(let flag)?: hasPlain = flag
        default: hasPlain = false
        }
        let rawDmin = request["dmin_frame"]?.int ?? 0
        let dminNumber = rawDmin == 0 ? 1 : rawDmin
        let dmaxNumber = request["dmax_frame"]?.int ?? 0

        let doneLabels = Self.labels(progress["anchor_done"])
        let activeLabels = Set(progress["anchor_active"]?.array?.compactMap { $0.string } ?? [])

        var builtSteps: [Step] = []
        func append(key: String, title: String, file: String, label: String) {
            let status: String
            if doneLabels.contains(label) {
                status = "done"
            } else if activeLabels.contains(label) {
                status = "active"
            } else {
                status = "pending"
            }
            builtSteps.append(Step(key: key, title: title, file: file, label: label, status: status))
        }
        if hasPlain {
            append(key: "plain", title: "Flat", file: "plain.exr", label: "plain")
        }
        append(
            key: "dmin",
            title: "D-min",
            file: String(format: "%04d.exr", dminNumber),
            label: String(format: "%04d", dminNumber)
        )
        if dmaxNumber != 0 {
            append(
                key: "dmax",
                title: "D-max",
                file: String(format: "%04d.exr", dmaxNumber),
                label: String(format: "%04d", dmaxNumber)
            )
        }
        steps = builtSteps

        let familyRaw = request["film_family"]?.string?.lowercased()
        if familyRaw == "negative" {
            film = "Negative"
        } else if familyRaw == "reversal" {
            film = "Reversal"
        } else {
            film = "-"
        }

        let mode = request["mode"]?.string
        let longSet = request["long_set"]?.bool ?? false
        if mode == "pixelshift" {
            scan = longSet ? "Pixel shift (long exposure)" : "Pixel shift"
        } else if mode == "superpixel" {
            scan = "Superpixel"
        } else {
            scan = "-"
        }

        if let items = flats?.array {
            if items.isEmpty {
                flat = "None"
            } else if items.count == 3 {
                let first = Self.stem(items[0].string ?? "")
                let last = Self.stem(items[2].string ?? "")
                flat = "\(first)\u{2013}\(last)"
            } else {
                flat = "Chosen files"
            }
        } else if case .string(let text)? = flats, !text.isEmpty {
            flat = "Chosen files"
        } else if case .bool(true)? = flats {
            flat = "Chosen files"
        } else {
            flat = "None"
        }

        dmin = "Frame \(dminNumber)"
        dmax = dmaxNumber != 0 ? "Frame \(dmaxNumber)" : "None"

        let orientationJSON = request["orientation"]
        let mirror = orientationJSON?["mirror"]?.bool ?? true
        let turns = ((orientationJSON?["turns"]?.int ?? 0) % 4 + 4) % 4
        orientation = Self.orientationLabel(mirror: mirror, turns: turns)

        let outDir = request["out_dir"]?.string ?? "-"
        output = PathDisplay.abbreviate(outDir)
    }

    @MainActor
    public init(store: AppStore) {
        self.init(appSnapshot: store.appSnapshot)
    }

    public static func formatElapsed(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private static func labels(_ value: JSONValue?) -> Set<String> {
        guard let value else { return [] }
        if let object = value.object {
            return Set(object.keys)
        }
        if let array = value.array {
            return Set(array.compactMap { $0.string })
        }
        return []
    }

    private static func stem(_ path: String) -> String {
        let file = (path as NSString).lastPathComponent
        return (file as NSString).deletingPathExtension
    }

    private static func orientationLabel(mirror: Bool, turns: Int) -> String {
        switch (mirror, turns) {
        case (true, 0): return "Default"
        case (true, 1): return "90\u{00B0} right"
        case (true, 2): return "180\u{00B0}"
        case (true, 3): return "90\u{00B0} left"
        case (false, 0): return "Flipped horizontally"
        case (false, 1): return "90\u{00B0} left \u{00B7} Flipped"
        case (false, 2): return "Flipped vertically"
        case (false, 3): return "90\u{00B0} right \u{00B7} Flipped"
        default: return "Default"
        }
    }
}

// MARK: - Flow accessors

/// Typed accessors over the conversion snapshots, plus the running-job view of the anchor merge.
@MainActor
public struct ConversionFlow {
    private let convertProvider: () -> JSONValue
    private let appProvider: () -> JSONValue

    public init(store: AppStore) {
        self.convertProvider = { store.convertSnapshot }
        self.appProvider = { store.appSnapshot }
    }

    public init(
        convertSnapshot: JSONValue,
        appSnapshot: JSONValue = .null
    ) {
        self.convertProvider = { convertSnapshot }
        self.appProvider = { appSnapshot }
    }

    public var convertSnapshot: JSONValue { convertProvider() }
    public var appSnapshot: JSONValue { appProvider() }
    public var setup: ConversionSetupModel { ConversionSetupModel(snapshot: convertProvider()) }
    public var measure: ConversionMeasureModel { ConversionMeasureModel(snapshot: convertProvider()) }
    public var anchorMerge: ConversionAnchorMergeModel {
        ConversionAnchorMergeModel(appSnapshot: appProvider())
    }
}
