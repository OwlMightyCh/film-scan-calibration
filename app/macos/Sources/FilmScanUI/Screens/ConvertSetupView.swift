import AppKit
import FilmScanCore
import SwiftUI

/// Screen 02, 02b, 02d–02h: Conversion Setup workspace (preview above the contact sheet).
public struct ConvertSetupView: View {
    @Environment(\.theme) private var theme
    private let store: AppStore
    @State private var logOpen = false
    @State private var sheetRatio: Double?
    @State private var zoomMode: CanvasZoom = .fit
    @State private var zoomState: CanvasZoomState?
    @State private var keyMonitor: Any?

    public init(store: AppStore) {
        self.store = store
    }

    private var flow: ConversionFlow { ConversionFlow(store: store) }

    public var body: some View {
        let setup = flow.setup
        VStack(spacing: 0) {
            AdaptivePreviewSheetSplitView(
                sheetRatio: $sheetRatio,
                sheetIdealHeight: { width in
                    CGFloat(ContactSheetGeometry.idealSheetHeight(
                        totalWidth: Double(width),
                        count: setup.tiles.count,
                        aspect: aspect(setup)
                    ))
                }
            ) {
                FramePreviewCanvasView(
                    imageRef: setup.preview.image,
                    fullSize: setup.preview.fullSize,
                    zoom: zoomMode,
                    captionLeft: setup.preview.captionLeft,
                    captionRight: setup.preview.captionRight,
                    captionRightWarn: setup.preview.captionWarn,
                    previewStatus: setup.preview.status,
                    emptyMessage: setup.preview.emptyMessage,
                    contextMenu: { previewMenu(setup) },
                    onPreviousFrame: { store.send("convert.previous_frame", [:]) },
                    onNextFrame: { store.send("convert.next_frame", [:]) },
                    onZoomChanged: { state in
                        zoomMode = state.zoom
                        zoomState = state
                        sendZoom(state.zoom)
                    }
                )
            } sheet: {
                ContactSheetView(
                    items: setup.tiles.map { tile in
                        ContactSheetItem(
                            id: tile.id,
                            label: tile.label,
                            image: tile.image,
                            badge: tile.badge,
                            warning: tile.warning,
                            decoding: tile.decoding,
                            noPreview: tile.noPreview,
                            state: .normal
                        )
                    },
                    selectedID: setup.sheet.selectedID,
                    layout: .splitSheet,
                    onFrameChosen: { tileId in
                        store.send("convert.select_tile", ["tile_id": .number(Double(tileId))])
                    },
                    onContextMenu: { tileId in
                        guard let tile = setup.tiles.first(where: { $0.id == tileId }) else {
                            return []
                        }
                        return menuItems(tile.menu, key: tile.key)
                    }
                )
            }
            if LogDrawerRules.showsStrip(hasBottomBar: true, isOpen: logOpen) {
                LogDrawerView(lines: store.logLines, isOpen: $logOpen)
            }
            bottomBar(setup)
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanPrimaryAction)) { _ in
            let current = flow.setup
            if current.footer.primaryEnabled && !current.startWaiting {
                store.send("convert.start_conversion", [:])
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanToggleJobLog)) { _ in
            logOpen.toggle()
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanZoom)) { note in
            applyMenuZoom(note.object as? String)
        }
        .onAppear { installKeyMonitor() }
        .onDisappear { removeKeyMonitor() }
    }

    // MARK: - Sheet

    private func aspect(_ setup: ConversionSetupModel) -> Double {
        if let image = setup.preview.image, image.h > 0 {
            return Double(image.w) / Double(image.h)
        }
        for tile in setup.tiles {
            if let image = tile.image, image.h > 0 {
                return Double(image.w) / Double(image.h)
            }
        }
        return ContactSheetGeometry.defaultAspect
    }

    // MARK: - Context menu

    private func previewMenu(_ setup: ConversionSetupModel) -> [CanvasMenuItem] {
        guard let key = setup.selectedKey,
              let tile = setup.tiles.first(where: { $0.key == key }) else {
            return []
        }
        return menuItems(tile.menu, key: key)
    }

    private func menuItems(
        _ menu: [ConversionSetupModel.MenuEntry],
        key: String
    ) -> [CanvasMenuItem] {
        menu.map { entry in
            if entry.action == "separator" {
                return .separator()
            }
            return CanvasMenuItem(title: entry.label, isEnabled: entry.enabled) {
                store.send("convert.apply_context_choice", [
                    "key": .string(key),
                    "action": .string(entry.action),
                ])
            }
        }
    }

    // MARK: - Bottom bar

    private func bottomBar(_ setup: ConversionSetupModel) -> some View {
        BottomCanvasBarView {
            BottomBarLogButton(isOpen: logOpen) { logOpen.toggle() }
        } centre: {
            HStack(spacing: theme.space("space_1")) {
                GhostIconButton(
                    "",
                    icon: .chevronLeft,
                    iconSize: theme.size("icon_sm"),
                    height: theme.size("control_h_sm"),
                    accessibilityLabel: "Previous frame"
                ) {
                    store.send("convert.previous_frame", [:])
                }
                Text(setup.frameLabel)
                    .font(theme.font(.sizeSm, weight: .medium))
                    .foregroundStyle(theme.color("text_primary"))
                    .lineLimit(1)
                    .frame(minWidth: theme.size("label_col_w"), alignment: .center)
                GhostIconButton(
                    "",
                    icon: .chevronRight,
                    iconSize: theme.size("icon_sm"),
                    height: theme.size("control_h_sm"),
                    accessibilityLabel: "Next frame"
                ) {
                    store.send("convert.next_frame", [:])
                }
            }
        } trailing: {
            zoomControls
        }
    }

    private var zoomControls: some View {
        ZoomGroupView(
            label: zoomState?.label ?? "Fit",
            isActual: zoomState?.actual == true,
            onOut: { applyMenuZoom("out") },
            onIn: { applyMenuZoom("in") },
            onFit: { setZoom(.fit, label: "Fit", isFit: true, actual: false) },
            onActual: { setZoom(.actual, label: "100%", isFit: false, actual: true) }
        )
    }

    private func sendZoom(_ mode: CanvasZoom) {
        switch mode {
        case .fit:
            store.send("convert.set_zoom", ["mode": .string("fit")])
        case .actual:
            store.send("convert.set_zoom", ["mode": .string("actual")])
        case .percent(let percent):
            store.send("convert.set_zoom", ["mode": .number(percent)])
        }
    }

    private func applyMenuZoom(_ action: String?) {
        guard let action else { return }
        switch action {
        case "fit":
            setZoom(.fit, label: "Fit", isFit: true, actual: false)
        case "actual":
            setZoom(.actual, label: "100%", isFit: false, actual: true)
        case "in", "out":
            let current = zoomState?.zoom ?? zoomMode
            let base: Double
            switch current {
            case .percent(let percent): base = percent
            case .fit, .actual: base = 100
            }
            let delta = Double(action == "in" ? FramePreviewGeometry.zoomStep : -FramePreviewGeometry.zoomStep)
            let target = max(
                Double(FramePreviewGeometry.zoomMin),
                min(Double(FramePreviewGeometry.zoomMax), base + delta)
            )
            let percent = Int(CanvasMath.roundHalfEven(target))
            setZoom(.percent(Double(percent)), label: "\(percent)%", isFit: false, actual: false)
        default:
            break
        }
    }

    private func setZoom(_ mode: CanvasZoom, label: String, isFit: Bool, actual: Bool) {
        zoomMode = mode
        zoomState = CanvasZoomState(
            zoom: mode,
            label: label,
            effectivePercent: actual ? 100 : nil,
            actual: actual,
            isFit: isFit
        )
        sendZoom(mode)
    }

    // MARK: - Keyboard

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let handled = MainActor.assumeIsolated { handleKey(event) }
            return handled ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    @MainActor
    private func handleKey(_ event: NSEvent) -> Bool {
        if event.isARepeat { return false }
        guard let keyWindow = NSApp.keyWindow, !keyWindow.isSheet,
              keyWindow.attachedSheet == nil else { return false }
        if let responder = keyWindow.firstResponder, responder is NSTextView { return false }
        if !event.modifierFlags.intersection([.command, .control, .option]).isEmpty { return false }
        guard let chars = event.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty else {
            return false
        }
        let shift = event.modifierFlags.contains(.shift)
        let setup = flow.setup
        if setup.locked { return false }
        switch (chars, shift) {
        case ("d", false):
            guard let key = setup.selectedKey else { return false }
            store.send("convert.use_as_dmin", ["key": .string(key)])
            return true
        case ("d", true):
            guard let key = setup.selectedKey else { return false }
            store.send("convert.use_as_dmax", ["key": .string(key)])
            return true
        case ("f", false):
            guard let key = setup.selectedKey else { return false }
            store.send("convert.use_as_flat", ["key": .string(key)])
            return true
        case ("[", false):
            store.send("convert.rotate_left", [:])
            return true
        case ("]", false):
            store.send("convert.rotate_right", [:])
            return true
        case ("h", false):
            store.send("convert.flip_h", [:])
            return true
        case ("v", false):
            store.send("convert.flip_v", [:])
            return true
        case ("r", true):
            store.send("convert.reset_orientation", [:])
            return true
        default:
            return false
        }
    }
}

/// Inspector of Conversion Setup: Roll, Output, Capture, Orientation, Checks and the Start footer.
public struct ConvertSetupInspector: View {
    private static let noneTag = "\u{0}none"

    @Environment(\.theme) private var theme
    private let store: AppStore
    @State private var rollDraft: String?
    @State private var rollSent: String?
    @State private var subfolderDraft: String?
    @State private var subfolderSent: String?

    public init(store: AppStore) {
        self.store = store
    }

    private var flow: ConversionFlow { ConversionFlow(store: store) }

    public var body: some View {
        let setup = flow.setup
        InspectorPanelView {
            VStack(spacing: 0) {
                if let banner = setup.cancelledBanner, !banner.isEmpty {
                    StatusBannerView(status: .info, title: banner)
                        .padding(.top, theme.space("space_2"))
                        .padding(.bottom, theme.space("space_1"))
                }
                rollSection(setup)
                outputSection(setup)
                captureSection(setup)
                orientationSection(setup)
                checksSection(setup)
            }
        } footer: {
            footer(setup)
        }
        .onChange(of: setup.rollEdit.text) { _, value in syncRoll(value) }
        .onChange(of: setup.output.subfolderField) { _, value in syncSubfolder(value) }
    }

    // MARK: - Roll

    private func rollSection(_ setup: ConversionSetupModel) -> some View {
        InspectorSectionView(
            title: "Roll",
            right: {
                GhostIconButton(
                    "Change\u{2026}",
                    help: "Change scan folder",
                    accessibilityLabel: "Change scan folder",
                    action: { chooseScanFolder() }
                )
            }
        ) {
            VStack(alignment: .leading, spacing: theme.space("space_2")) {
                FormRowView("Name") {
                    TextField("", text: rollBinding(setup))
                        .textFieldStyle(FilmScanTextFieldStyle(
                            theme: theme,
                            error: setup.rollEdit.state == "error"
                        ))
                        .accessibilityLabel(Text("Roll name"))
                }
                FormRowView("Source") {
                    ElidedPathView(
                        path: setup.folderDisplay.isEmpty ? setup.folder : setup.folderDisplay,
                        surface: .card
                    )
                    .accessibilityLabel(Text("Source"))
                    .accessibilityValue(Text(setup.folder))
                    .help(setup.folder)
                }
                if !setup.rollEdit.error.isEmpty {
                    fieldNote(setup.rollEdit.error, error: true)
                }
            }
        }
    }

    private func rollBinding(_ setup: ConversionSetupModel) -> Binding<String> {
        Binding(
            get: { rollDraft ?? setup.rollEdit.text },
            set: { value in
                rollDraft = value
                rollSent = value
                store.send("convert.set_roll", ["name": .string(value)])
            }
        )
    }

    private func syncRoll(_ value: String) {
        guard let draft = rollDraft else { return }
        if value == draft {
            rollDraft = nil
            rollSent = nil
        } else if draft != rollSent {
            rollDraft = value
            rollSent = nil
        }
    }

    private func chooseScanFolder() {
        let setup = flow.setup
        let start = setup.folder.isEmpty ? nil : setup.folder
        FolderPicker.chooseFolder(title: "Change scan folder", prompt: "Open", startingAt: start) { path in
            store.send("app.open_scan_folder", ["path": .string(path)])
        }
    }

    // MARK: - Output

    private func outputSection(_ setup: ConversionSetupModel) -> some View {
        InspectorSectionView(
            title: "Output",
            right: {
                HStack(spacing: 0) {
                    if setup.output.resetVisible {
                        GhostIconButton(
                            "Use library",
                            help: "Use library folder",
                            accessibilityLabel: "Use library folder",
                            action: { store.send("convert.reset_output_folder", [:]) }
                        )
                        .disabled(!setup.output.resetEnabled)
                    }
                    GhostIconButton(
                        "Choose\u{2026}",
                        help: "Choose export folder",
                        accessibilityLabel: "Choose export folder",
                        action: { chooseOutputFolder() }
                    )
                }
            }
        ) {
            VStack(alignment: .leading, spacing: theme.space("space_2")) {
                FormRowView("Folder") {
                    ElidedPathView(
                        path: setup.output.folderDisplay.isEmpty
                            ? setup.output.folder : setup.output.folderDisplay,
                        surface: .card,
                        error: !setup.output.folderError.isEmpty
                    )
                    .accessibilityLabel(Text("Export folder"))
                    .accessibilityValue(Text(setup.output.folder))
                    .help(setup.output.folderRaw.isEmpty ? setup.output.folder : setup.output.folderRaw)
                }
                if !setup.output.folderError.isEmpty {
                    fieldNote(setup.output.folderError, error: true)
                }
                FormRowView("Subfolder") {
                    HStack(spacing: theme.space("space_1")) {
                        Toggle("", isOn: Binding(
                            get: { setup.output.useSubfolder },
                            set: { store.send("convert.set_use_subfolder", ["value": .bool($0)]) }
                        ))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                        .accessibilityLabel(Text("Write into a subfolder"))
                        .help("Write into a subfolder")

                        TextField(
                            "",
                            text: subfolderBinding(setup),
                            prompt: Text(setup.output.subfolderPlaceholder)
                        )
                        .textFieldStyle(FilmScanTextFieldStyle(
                            theme: theme,
                            error: !setup.output.subfolderError.isEmpty
                        ))
                        .disabled(!setup.output.useSubfolder)
                        .accessibilityLabel(Text("Export subfolder name"))
                    }
                }
                if !setup.output.subfolderError.isEmpty {
                    fieldNote(setup.output.subfolderError, error: true)
                }
            }
        }
    }

    private func subfolderBinding(_ setup: ConversionSetupModel) -> Binding<String> {
        Binding(
            get: { subfolderDraft ?? setup.output.subfolderField },
            set: { value in
                subfolderDraft = value
                subfolderSent = value
                store.send("convert.set_subfolder", ["name": .string(value)])
            }
        )
    }

    private func syncSubfolder(_ value: String) {
        guard let draft = subfolderDraft else { return }
        if value == draft {
            subfolderDraft = nil
            subfolderSent = nil
        } else if draft != subfolderSent {
            subfolderDraft = value
            subfolderSent = nil
        }
    }

    private func chooseOutputFolder() {
        let setup = flow.setup
        let start = setup.output.folderRaw.isEmpty ? nil : setup.output.folderRaw
        FolderPicker.chooseFolder(title: "Choose export folder", prompt: "Choose", startingAt: start) { path in
            store.send("convert.set_output_folder", ["path": .string(path)])
        }
    }

    // MARK: - Capture

    private func captureSection(_ setup: ConversionSetupModel) -> some View {
        InspectorSectionView(title: "Capture") {
            VStack(alignment: .leading, spacing: theme.space("space_2")) {
                FormRowView("Film") {
                    FilmFamilySegmentedControl(
                        theme: theme,
                        options: FilmFamilyOptions.options(families: setup.families),
                        selection: setup.family,
                        onSelect: { value in
                            store.send("convert.set_family", ["family": .string(value)])
                        }
                    )
                    .overlay {
                        if setup.family == nil {
                            RoundedRectangle(cornerRadius: theme.radius("radius_sm"), style: .continuous)
                                .strokeBorder(theme.color("status_error_text"), lineWidth: 1)
                        }
                    }
                }
                if setup.family == nil {
                    fieldNote("Select Negative or Reversal.", error: true)
                }
                FormRowView("Scan") {
                    Picker("Scan", selection: Binding(
                        get: { setup.mode },
                        set: { value in
                            store.send("convert.set_scan_mode", ["mode": .string(value)])
                        }
                    )) {
                        ForEach(Array(scanOptions(setup).enumerated()), id: \.offset) { _, option in
                            Text(option.label).tag(option.value)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityLabel(Text("Scan"))
                }
                FormRowView("Flat") {
                    Picker("Flat frame", selection: Binding(
                        get: { selectedValue(setup.combos.flat) ?? Self.noneTag },
                        set: { value in
                            store.send("convert.set_flat", ["key": value == Self.noneTag ? .null : .string(value)])
                        }
                    )) {
                        ForEach(setup.combos.flat, id: \.label) { option in
                            Text(option.label)
                                .tag(option.value ?? Self.noneTag)
                                .disabled(!option.enabled)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityLabel(Text("Flat frame"))
                }
                FormRowView("D-min") {
                    Picker("D-min frame", selection: Binding(
                        get: { selectedValue(setup.combos.dmin) ?? "" },
                        set: { value in
                            store.send("convert.set_dmin", ["key": .string(value)])
                        }
                    )) {
                        ForEach(setup.combos.dmin, id: \.label) { option in
                            Text(option.label)
                                .tag(option.value ?? "")
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityLabel(Text("D-min frame"))
                }
                FormRowView("D-max") {
                    Picker("D-max frame", selection: Binding(
                        get: { selectedValue(setup.combos.dmax) ?? Self.noneTag },
                        set: { value in
                            store.send("convert.set_dmax", ["key": value == Self.noneTag ? .null : .string(value)])
                        }
                    )) {
                        ForEach(setup.combos.dmax, id: \.label) { option in
                            Text(option.label)
                                .tag(option.value ?? Self.noneTag)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityLabel(Text("D-max frame"))
                }
            }
        }
    }

    private func scanOptions(_ setup: ConversionSetupModel) -> [(label: String, value: String)] {
        if !setup.scanModes.isEmpty {
            return setup.scanModes.map { ($0.label, $0.value) }
        }
        return [
            ("Pixel shift", "pixelshift"),
            ("Pixel shift (long exposure)", "pixelshift_long"),
            ("Superpixel", "superpixel"),
        ]
    }

    private func selectedValue(_ options: [ConversionSetupModel.ComboOption]) -> String? {
        options.first(where: { $0.selected })?.value
    }

    // MARK: - Orientation

    private func orientationSection(_ setup: ConversionSetupModel) -> some View {
        InspectorSectionView(
            title: "Orientation",
            right: {
                HStack(spacing: theme.space("space_1")) {
                    Text(setup.orientationUI.label)
                        .font(theme.font(.sizeXs, weight: .medium))
                        .foregroundStyle(theme.color(
                            setup.orientationUI.isDefault ? "text_muted" : "accent_text"
                        ))
                        .lineLimit(1)
                    if setup.orientationUI.resetVisible {
                        GhostIconButton(
                            "Reset",
                            height: theme.size("control_h_sm"),
                            accessibilityLabel: "Reset orientation to default",
                            action: { store.send("convert.reset_orientation", [:]) }
                        )
                        .disabled(!setup.orientationUI.resetEnabled)
                    }
                }
            }
        ) {
            ControlGroup {
                Button("90\u{00B0} L") {
                    store.send("convert.rotate_left", [:])
                }
                .help("Rotate 90\u{00B0} left ([)")
                .accessibilityLabel(Text("Rotate 90 degrees left"))

                Button("90\u{00B0} R") {
                    store.send("convert.rotate_right", [:])
                }
                .help("Rotate 90\u{00B0} right (])")
                .accessibilityLabel(Text("Rotate 90 degrees right"))

                Button("Flip H") {
                    store.send("convert.flip_h", [:])
                }
                .help("Flip horizontally (H)")
                .accessibilityLabel(Text("Flip horizontally"))

                Button("Flip V") {
                    store.send("convert.flip_v", [:])
                }
                .help("Flip vertically (V)")
                .accessibilityLabel(Text("Flip vertically"))
            }
            .frame(height: theme.size("control_h_md"))
        }
    }

    // MARK: - Checks

    private func checksSection(_ setup: ConversionSetupModel) -> some View {
        InspectorSectionView(
            title: "Checks",
            last: true,
            right: {
                Text(setup.checks.statusText)
                    .font(theme.font(.sizeXs, weight: .medium))
                    .foregroundStyle(theme.color(checksStatusColor(setup.checks.statusKind)))
                    .lineLimit(1)
            }
        ) {
            VStack(alignment: .leading, spacing: theme.space("space_1")) {
                ForEach(Array(setup.checks.rows.enumerated()), id: \.offset) { _, row in
                    checkRow(row, setup: setup)
                }
            }
        }
    }

    private func checkRow(_ row: ConversionSetupModel.Checks.Row, setup: ConversionSetupModel) -> some View {
        let icon: FilmScanIcon
        let iconColor: String
        let textColor: String
        switch row.status {
        case "warn", "warning":
            icon = .warningTriangle
            iconColor = "status_warn_text"
            textColor = "status_warn_text"
        case "blocker", "error":
            icon = .errorCircle
            iconColor = "status_error_text"
            textColor = "status_error_text"
        default:
            icon = .checkCircle
            iconColor = "status_pass_text"
            textColor = "text_secondary"
        }
        return HStack(alignment: .top, spacing: theme.space("space_2")) {
            IconView(icon, colorKey: iconColor, size: theme.size("icon_sm"))
            Text(row.text)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color(textColor))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let action = row.actionText, !action.isEmpty {
                GhostIconButton(
                    action,
                    height: theme.size("control_h_sm"),
                    fontSize: .sizeSm,
                    accessibilityLabel: "\(action): \(row.text)"
                ) {
                    if let frame = row.frame {
                        store.send("convert.jump_to_frame", ["frame_num": .number(Double(frame))])
                    }
                }
            }
        }
    }

    private func checksStatusColor(_ kind: String) -> String {
        switch kind {
        case "warn": return "status_warn_text"
        case "error": return "status_error_text"
        default: return "text_muted"
        }
    }

    private func fieldNote(_ text: String, error: Bool) -> some View {
        Text(text)
            .font(theme.font(.sizeXs))
            .foregroundStyle(theme.color(error ? "status_error_text" : "text_muted"))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, theme.size("label_col_w") + theme.space("space_2"))
    }

    // MARK: - Footer

    private func footer(_ setup: ConversionSetupModel) -> some View {
        VStack(alignment: .leading, spacing: theme.space("space_2")) {
            if let note = setup.footer.note, !note.isEmpty {
                footerNote(note, status: setup.footer.noteStatus)
            }
            Button {
                store.send("convert.start_conversion", [:])
            } label: {
                Text(setup.footer.primaryLabel)
                    .font(theme.font(.sizeBase, weight: .medium))
            }
            .buttonStyle(FilmScanPrimaryButtonStyle(theme: theme, expand: true))
            .disabled(!setup.footer.primaryEnabled || setup.startWaiting)
            .accessibilityLabel(Text(setup.footer.primaryLabel))
        }
        .padding(.vertical, theme.space("space_3"))
    }

    @ViewBuilder
    private func footerNote(_ note: String, status: String?) -> some View {
        if status == "error" {
            HStack(alignment: .top, spacing: theme.space("space_2")) {
                IconView(.errorCircle, colorKey: "status_error_text", size: theme.size("icon_sm"))
                Text(note)
                    .font(theme.font(.sizeSm, weight: .medium))
                    .foregroundStyle(theme.color("status_error_text"))
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if status == "warn" {
            HStack(alignment: .top, spacing: theme.space("space_2")) {
                IconView(.warningTriangle, colorKey: "status_warn_text", size: theme.size("icon_sm"))
                Text(note)
                    .font(theme.font(.sizeSm, weight: .medium))
                    .foregroundStyle(theme.color("status_warn_text"))
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text(note)
                .font(theme.font(.sizeSm, weight: .medium))
                .foregroundStyle(theme.color("text_muted"))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Film family

enum FilmFamilyOptions {
    static func options(families: [String]) -> [(label: String, value: String)] {
        let labels = families.isEmpty ? ["Negative", "Reversal"] : families
        return labels.enumerated().map { index, label in
            let lowered = label.lowercased()
            let value: String
            if lowered == "negative" {
                value = "negative"
            } else if lowered == "reversal" {
                value = "reversal"
            } else {
                value = index == 0 ? "negative" : "reversal"
            }
            return (label, value)
        }
    }
}

/// Native two-segment Film control that can show no selected segment.
private struct FilmFamilySegmentedControl: NSViewRepresentable {
    let theme: Theme
    let options: [(label: String, value: String)]
    let selection: String?
    let onSelect: @MainActor (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelect: onSelect, values: options.map(\.value))
    }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.segmentStyle = .rounded
        control.trackingMode = .selectOne
        control.controlSize = .regular
        control.segmentDistribution = .fillEqually
        control.target = context.coordinator
        control.action = #selector(Coordinator.changed(_:))
        control.setAccessibilityLabel("Film")
        applyTheme(to: control)
        apply(options: options, selection: selection, to: control)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.onSelect = onSelect
        context.coordinator.values = options.map(\.value)
        applyTheme(to: control)
        apply(options: options, selection: selection, to: control)
    }

    private func applyTheme(to control: NSSegmentedControl) {
        control.font = NSFont.systemFont(
            ofSize: theme.fontSize("size_base"), weight: .regular)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: NSSegmentedControl,
        context: Context
    ) -> CGSize? {
        let intrinsic = nsView.intrinsicContentSize
        let proposed = proposal.width ?? intrinsic.width
        return CGSize(width: proposed.isFinite ? proposed : intrinsic.width, height: intrinsic.height)
    }

    private func apply(
        options: [(label: String, value: String)],
        selection: String?,
        to control: NSSegmentedControl
    ) {
        if control.segmentCount != options.count {
            control.segmentCount = options.count
        }
        for (index, option) in options.enumerated() {
            control.setLabel(option.label, forSegment: index)
            control.setWidth(0, forSegment: index)
        }
        control.selectedSegment = options.firstIndex(where: { $0.value == selection }) ?? -1
    }

    final class Coordinator: NSObject {
        var onSelect: @MainActor (String) -> Void
        var values: [String]

        init(onSelect: @escaping @MainActor (String) -> Void, values: [String]) {
            self.onSelect = onSelect
            self.values = values
        }

        @objc func changed(_ sender: NSSegmentedControl) {
            let index = sender.selectedSegment
            guard index >= 0, index < values.count else { return }
            let value = values[index]
            MainActor.assumeIsolated {
                onSelect(value)
            }
        }
    }
}
