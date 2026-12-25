import AppKit
import FilmScanCore
import SwiftUI

/// Screens 07 / 07b–07h: Calibration Setup workspace — the chart grid canvas,
/// the choose-frame contact sheet, the reversal-roll block and the film strip.
public struct CalibrateSetupView: View {
    @Environment(\.theme) private var theme
    private let store: AppStore
    @State private var logOpen = false
    @State private var zoom: CanvasZoom = .fit
    @State private var fitChartToken = 0
    @State private var canvasSize: CGSize = .zero

    public init(store: AppStore) {
        self.store = store
    }

    public var body: some View {
        let flow = CalibrationFlow(store: store)
        VStack(spacing: 0) {
            workspace(flow)
            if flow.chartChosen {
                FilmStripView(
                    items: filmStripItems(flow),
                    selectedID: flow.chartKey,
                    labelFormat: "{:04d}",
                    onFrameChosen: { chooseFrame($0) },
                    onStepRequested: { delta in stepFrame(delta) }
                )
            }
            if LogDrawerRules.showsStrip(hasBottomBar: true, isOpen: logOpen) {
                LogDrawerView(lines: store.logLines, isOpen: $logOpen, title: "Calibration log")
            }
            bottomBar(flow)
        }
        .background(theme.color("bg_panel"))
        .background(
            KeyMonitorView(handler: { event in handleKey(event, flow: flow) == nil })
                .frame(width: 0, height: 0)
        )
        .onChange(of: flow.chartKey) { _, _ in
            zoom = .fit
            fitChartToken = 0
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanPrimaryAction)) { _ in
            if flow.canRun { store.send("calibrate.run_clicked", [:]) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanToggleJobLog)) { _ in
            logOpen.toggle()
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanZoom)) { note in
            handleZoomNotification(note.object as? String, flow: flow)
        }
    }

    // MARK: - Workspace pages

    @ViewBuilder
    private func workspace(_ flow: CalibrationFlow) -> some View {
        if flow.reversalBlocked {
            reversalPage(flow)
        } else if flow.showsChooseFrame {
            chooseFramePage(flow)
        } else {
            chartPage(flow)
        }
    }

    private func reversalPage(_ flow: CalibrationFlow) -> some View {
        WorkbenchSurfaceView {
            StartEmptyPanelView(width: 440, padding: 28) {
                VStack(spacing: 10) {
                    IconView(.infoCircle, colorKey: "text_secondary", size: 24)
                    Text(CalibrationFlow.reversalHeading)
                        .font(theme.font(.sizeTitleSm, weight: .semibold))
                        .foregroundStyle(theme.color("text_primary"))
                        .multilineTextAlignment(.center)
                    Text(flow.reversalBody)
                        .font(theme.font(.sizeBase))
                        .foregroundStyle(theme.color("text_secondary"))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Color.clear.frame(height: 6)
                    Button {
                        chooseRollFolder(flow)
                    } label: {
                        Text(CalibrationFlow.reversalOpenLabel)
                            .font(theme.font(.sizeBase, weight: .medium))
                    }
                    .buttonStyle(FilmScanSecondaryButtonStyle(theme: theme, height: 32))
                    .accessibilityLabel(Text("Open another roll"))
                }
            }
        }
    }

    private func chooseFramePage(_ flow: CalibrationFlow) -> some View {
        VStack(spacing: 0) {
            if let banner = flow.rollError ?? flow.rollBlocker, !banner.isEmpty {
                StatusBannerView(status: .error, title: banner)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
            }
            HStack(spacing: 0) {
                Text(CalibrationFlow.sheetTitle)
                    .font(theme.font(.sizeBase, weight: .semibold))
                    .foregroundStyle(theme.color("text_primary"))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.top, 10)
            .padding(.bottom, 6)
            ContactSheetView(
                items: sheetItems(flow),
                selectedID: flow.chartKey,
                layout: .fullField(loBase: 140),
                onFrameChosen: { chooseFrame($0) }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.color("bg_strip"))
    }

    @ViewBuilder
    private func chartPage(_ flow: CalibrationFlow) -> some View {
        if let grid = flow.grid {
            ChartGridCanvasView(
                imageRef: flow.preview,
                frameSize: CGSize(width: max(1, flow.gridWidth), height: max(1, flow.gridHeight)),
                corners: grid.corners,
                rects: grid.rects,
                insideFlags: grid.inside,
                window: grid.window,
                excludedPatches: Set(flow.excluded),
                step: max(1, flow.previewStep),
                cropRect: flow.cropRect,
                cropImageRef: flow.cropImage,
                firstTimeCue: flow.gridHint,
                zoom: zoom,
                fitChartToken: fitChartToken,
                onCornersChanged: { corners in
                    store.send("calibrate.set_grid_corners", ["corners": Self.cornersJSON(corners)])
                },
                onPatchToggled: { patch in
                    store.send("calibrate.patch_toggled", ["patch": .number(Double(patch))])
                },
                onRotateRequested: {
                    store.send("calibrate.rotate_grid", [:])
                },
                onFlipRequested: {
                    store.send("calibrate.flip_grid", [:])
                },
                onZoomChanged: { state in
                    DispatchQueue.main.async {
                        if zoom != state.zoom { zoom = state.zoom }
                    }
                },
                onCropRequested: { rect in
                    sendCrop(rect)
                },
                onGridInteracted: {
                    store.send("calibrate.dismiss_grid_hint", [:])
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { size in
                if size != canvasSize { canvasSize = size }
            }
        } else {
            ZStack {
                theme.color("bg_panel")
                Text(flow.decodeError ?? "Decoding chart frame\u{2026}")
                    .font(theme.font(.sizeSm))
                    .foregroundStyle(theme.color("text_secondary"))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Bottom bar

    private func bottomBar(_ flow: CalibrationFlow) -> some View {
        BottomCanvasBarView {
            BottomBarLogButton(isOpen: logOpen) { logOpen.toggle() }
        } centre: {
            if flow.chartChosen, let label = flow.stepLabel {
                HStack(spacing: 4) {
                    stepButton(.chevronLeft, label: "Previous frame") { stepFrame(-1) }
                    Text(label)
                        .font(theme.font(.sizeSm, weight: .medium))
                        .foregroundStyle(theme.color("text_primary"))
                        .frame(width: 64, alignment: .center)
                    stepButton(.chevronRight, label: "Next frame") { stepFrame(1) }
                }
            }
        } trailing: {
            if flow.chartChosen {
                HStack(spacing: 6) {
                    GhostIconButton(
                        "Zoom to chart",
                        icon: nil,
                        height: theme.size("control_h_sm"),
                        fontSize: .sizeSm,
                        help: "Zoom to chart (C)",
                        accessibilityLabel: "Zoom to chart",
                        action: { zoomToChart() }
                    )
                    ZoomGroupView(
                        label: zoomText(flow, zoom: zoom),
                        isActual: zoom == .actual,
                        onOut: { zoomByStep(-1, flow: flow) },
                        onIn: { zoomByStep(1, flow: flow) },
                        onFit: { zoom = .fit },
                        onActual: {
                            if flow.preview != nil { zoom = .actual }
                        }
                    )
                }
            }
        }
    }

    private func stepButton(
        _ icon: FilmScanIcon,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            IconView(icon, size: 14)
        }
        .buttonStyle(FilmScanGhostButtonStyle(
            theme: theme,
            height: theme.size("control_h_sm"),
            horizontalPadding: 6,
            foregroundKey: "text_secondary"
        ))
        .accessibilityLabel(Text(label))
    }

    // MARK: - Zoom

    private var backingScale: Double {
        Double(NSScreen.main?.backingScaleFactor ?? 2.0)
    }

    private func chartGeometry(_ flow: CalibrationFlow, zoom: CanvasZoom) -> ChartCanvasGeometry {
        let frame = CGSize(width: max(1, flow.gridWidth), height: max(1, flow.gridHeight))
        let isActual = zoom == .actual
        let percent: Double?
        switch zoom {
        case .fit, .actual:
            percent = nil
        case .percent(let value):
            percent = value
        }
        return ChartCanvasGeometry(
            frameSize: frame,
            viewSize: canvasSize,
            zoom: isActual ? nil : percent,
            actual: isActual,
            backingScale: backingScale
        )
    }

    private func zoomText(_ flow: CalibrationFlow, zoom: CanvasZoom) -> String {
        guard flow.preview != nil, canvasSize.width > 1, canvasSize.height > 1 else { return "Fit" }
        return chartGeometry(flow, zoom: zoom).zoomLabel(hasImage: true)
    }

    private func zoomByStep(_ direction: Double, flow: CalibrationFlow) {
        let base = chartGeometry(flow, zoom: zoom).relativePercent
        let target = max(
            ChartCanvasSpec.zoomMin,
            min(ChartCanvasSpec.zoomMax, base + direction * ChartCanvasSpec.zoomStep)
        )
        zoom = .percent(target)
    }

    private func zoomToChart() {
        fitChartToken += 1
    }

    private func handleZoomNotification(_ action: String?, flow: CalibrationFlow) {
        guard flow.chartChosen else { return }
        switch action {
        case "in":
            zoomByStep(1, flow: flow)
        case "out":
            zoomByStep(-1, flow: flow)
        case "fit":
            zoom = .fit
        case "actual":
            if flow.preview != nil { zoom = .actual }
        default:
            break
        }
    }

    // MARK: - Intents

    private func chooseFrame(_ key: Int) {
        store.send("calibrate.frame_chosen", ["key": .number(Double(key))])
    }

    private func stepFrame(_ delta: Int) {
        store.send("calibrate.step_frame", ["delta": .number(Double(delta))])
    }

    private func sendCrop(_ rect: CGRect) {
        store.send("calibrate.crop_requested", [
            "x0": .number(Double(Int(rect.minX.rounded()))),
            "y0": .number(Double(Int(rect.minY.rounded()))),
            "x1": .number(Double(Int(rect.maxX.rounded()))),
            "y1": .number(Double(Int(rect.maxY.rounded()))),
        ])
    }

    private func chooseRollFolder(_ flow: CalibrationFlow) {
        let start: String
        if let folder = flow.folder, !folder.isEmpty {
            start = (folder as NSString).deletingLastPathComponent
        } else {
            start = PathDisplay.expand(SettingsStore(store: store).library)
        }
        FolderPicker.chooseFolder(
            title: "Open Roll for Calibration",
            prompt: "Open",
            startingAt: start
        ) { path in
            store.send("app.open_roll_folder", ["path": .string(path)])
        }
    }

    private static func cornersJSON(_ corners: [CGPoint]) -> JSONValue {
        .array(corners.map { corner in
            .array([.number(Double(corner.x)), .number(Double(corner.y))])
        })
    }

    private static func isInsidePicker(_ responder: NSResponder) -> Bool {
        var view = responder as? NSView
        while let current = view {
            if current is NSPopUpButton || current is NSSegmentedControl {
                return true
            }
            view = current.superview
        }
        return false
    }

    // MARK: - Items

    private func filmStripItems(_ flow: CalibrationFlow) -> [FilmStripItem] {
        flow.keys.map { key in
            FilmStripItem(
                id: key,
                image: flow.thumbs[key],
                badge: key == flow.chartKey ? flow.badgeName : nil,
                label: String(format: "%04d", key)
            )
        }
    }

    private func sheetItems(_ flow: CalibrationFlow) -> [ContactSheetItem] {
        flow.keys.enumerated().map { index, key in
            let label = index < flow.frameLabels.count ? flow.frameLabels[index] : String(key)
            let thumb = flow.thumbs[key]
            return ContactSheetItem(
                id: key,
                label: label,
                image: thumb,
                decoding: thumb == nil
            )
        }
    }

    // MARK: - Keyboard

    private func handleKey(_ event: NSEvent, flow: CalibrationFlow) -> NSEvent? {
        guard let window = event.window,
              window === NSApp.keyWindow,
              window.attachedSheet == nil else {
            return event
        }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers.intersection([.command, .control, .option]).isEmpty else { return event }
        if let responder = window.firstResponder, responder is NSText {
            return event
        }
        if let responder = window.firstResponder, Self.isInsidePicker(responder) {
            return event
        }
        if event.keyCode == 123 || event.keyCode == 124 {
            guard flow.chartChosen else { return event }
            if window.firstResponder is ChartGridNSView { return event }
            stepFrame(event.keyCode == 123 ? -1 : 1)
            return nil
        }
        guard let chars = event.charactersIgnoringModifiers?.lowercased(), chars.count == 1 else {
            return event
        }
        if modifiers.contains(.shift) {
            guard chars == "r", flow.gridActive else { return event }
            store.send("calibrate.reset_grid", [:])
            return nil
        }
        switch chars {
        case "r":
            guard flow.gridActive else { return event }
            store.send("calibrate.rotate_grid", [:])
            return nil
        case "f":
            guard flow.gridActive else { return event }
            store.send("calibrate.flip_grid", [:])
            return nil
        case "c":
            guard flow.chartChosen else { return event }
            zoomToChart()
            return nil
        case "z":
            guard flow.chartChosen, flow.preview != nil else { return event }
            zoom = .actual
            return nil
        default:
            return event
        }
    }
}

// MARK: - Inspector

/// Inspector of screen 07: Roll, Chart grid, Film & capture, Output, and the Run calibration footer.
public struct CalibrateSetupInspector: View {
    @Environment(\.theme) private var theme
    private let store: AppStore
    @State private var subfolderEdit = ""

    public init(store: AppStore) {
        self.store = store
    }

    public var body: some View {
        let flow = CalibrationFlow(store: store)
        InspectorPanelView {
            VStack(spacing: 0) {
                if flow.cancelled {
                    StatusBannerView(status: .info, title: "Calibration cancelled")
                        .padding(.top, 10)
                        .padding(.bottom, 2)
                }
                rollSection(flow)
                chartGridSection(flow)
                filmSection(flow)
                outputSection(flow)
            }
        } footer: {
            footer(flow)
        }
        .onChange(of: flow.outputSubfolder, initial: true) { _, newValue in
            if subfolderEdit != newValue { subfolderEdit = newValue }
        }
        .onChange(of: flow.blocker, initial: true) { _, blocker in
            guard let blocker, !blocker.isEmpty else { return }
            Self.announce(blocker)
        }
    }

    // MARK: - Roll

    private func rollSection(_ flow: CalibrationFlow) -> some View {
        InspectorSectionView(
            title: "Roll",
            right: {
                GhostIconButton(
                    "Change\u{2026}",
                    icon: nil,
                    height: theme.size("control_h_sm"),
                    fontSize: .sizeSm,
                    accessibilityLabel: "Change roll folder",
                    action: { chooseRollFolder(flow) }
                )
            }
        ) {
            VStack(alignment: .leading, spacing: theme.space("space_2")) {
                FormRowView("Folder") {
                    ElidedPathView(path: flow.folderDisplay)
                }
                FormRowView("Chart") {
                    Picker("Chart frame", selection: chartBinding(flow)) {
                        ForEach(flow.chartOptions) { option in
                            Text(option.title).tag(option.key ?? 0)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .disabled(!flow.chartPickerEnabled)
                    .accessibilityLabel(Text("Chart frame"))
                }
            }
        }
    }

    // MARK: - Chart grid

    private func chartGridSection(_ flow: CalibrationFlow) -> some View {
        let active = flow.gridActive
        return InspectorSectionView(
            title: "Chart grid",
            icon: .chartGrid,
            iconColorKey: active ? "text_primary" : "text_muted",
            right: {
                gridStateView(flow.gridState)
            }
        ) {
            VStack(alignment: .leading, spacing: theme.space("space_2")) {
                if active {
                    Text(CalibrationFlow.gridDragHint)
                        .font(theme.font(.sizeSm))
                        .foregroundStyle(theme.color("text_secondary"))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                gridActionBar(active: active)
                if active {
                    Text(CalibrationFlow.gridExcludeHint)
                        .font(theme.font(.sizeXs))
                        .foregroundStyle(theme.color("text_muted"))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let leftOut = flow.leftOutText {
                    HStack(spacing: theme.space("space_2")) {
                        Text("Left out")
                            .font(theme.font(.sizeSm))
                            .foregroundStyle(theme.color("text_secondary"))
                        Spacer(minLength: 4)
                        Text(leftOut)
                            .font(theme.font(.sizeSm))
                            .foregroundStyle(theme.color("text_primary"))
                            .multilineTextAlignment(.trailing)
                    }
                }
                if let warning = flow.exclusionWarning {
                    Text(warning)
                        .font(theme.font(.sizeXs))
                        .foregroundStyle(theme.color("status_warn_text"))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func gridStateView(_ state: ChartGridState) -> some View {
        let colorKey = gridStateColor(state.kind)
        return HStack(spacing: 4) {
            switch state.kind {
            case .pass:
                IconView(.checkCircle, colorKey: colorKey, size: 14)
            case .warn:
                IconView(.warningTriangle, colorKey: colorKey, size: 14)
            case .error:
                IconView(.errorCircle, colorKey: colorKey, size: 14)
            case .info:
                IconView(.infoCircle, colorKey: colorKey, size: 14)
            case .muted:
                EmptyView()
            }
            Text(state.text)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color(colorKey))
                .lineLimit(1)
        }
        .help(state.tooltip)
        .accessibilityElement(children: .combine)
    }

    private func gridStateColor(_ kind: ChartGridState.Kind) -> String {
        switch kind {
        case .pass: return "status_pass_text"
        case .warn: return "status_warn_text"
        case .error: return "status_error_text"
        case .info: return "status_info_text"
        case .muted: return "text_muted"
        }
    }

    private func gridActionBar(active: Bool) -> some View {
        ControlGroup {
            Button {
                store.send("calibrate.rotate_grid", [:])
            } label: {
                HStack(spacing: 4) {
                    IconView(.rotateRight, size: 14)
                    Text("Rotate 90\u{00B0}")
                        .font(theme.font(.sizeSm))
                }
                .frame(maxWidth: .infinity)
            }
            .help("Rotate grid 90\u{00B0} (R)")
            .accessibilityLabel(Text("Rotate 90\u{00B0}"))

            Button {
                store.send("calibrate.flip_grid", [:])
            } label: {
                HStack(spacing: 4) {
                    IconView(.flip, size: 14)
                    Text("Flip")
                        .font(theme.font(.sizeSm))
                }
                .frame(maxWidth: .infinity)
            }
            .help("Flip grid (F)")
            .accessibilityLabel(Text("Flip"))

            Button {
                store.send("calibrate.reset_grid", [:])
            } label: {
                HStack(spacing: 4) {
                    IconView(.reset, size: 14)
                    Text("Reset")
                        .font(theme.font(.sizeSm))
                }
                .frame(maxWidth: .infinity)
            }
            .help("Reset grid corners (\u{21E7}R)")
            .accessibilityLabel(Text("Reset"))
        }
        .controlSize(.regular)
        .frame(maxWidth: .infinity)
        .frame(height: theme.size("control_h_md"))
        .disabled(!active)
    }

    // MARK: - Film & capture

    private func filmSection(_ flow: CalibrationFlow) -> some View {
        InspectorSectionView(title: "Film & capture") {
            VStack(alignment: .leading, spacing: theme.space("space_2")) {
                FormRowView("Stock") {
                    Picker("Film stock", selection: stockBinding(flow)) {
                        ForEach(flow.stockGroups) { group in
                            ForEach(group.stocks) { stock in
                                Text(stock.menuText(groupLabel: group.label))
                                    .tag(stock.key)
                                    .disabled(!stock.available)
                            }
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .disabled(!flow.stockPickerEnabled)
                    .accessibilityLabel(Text("Film stock"))
                }
                if let note = flow.stockNote, !flow.reversalBlocked, !note.isEmpty {
                    inlineNote(note, colorKey: "text_muted")
                }
                FormRowView("Paper") {
                    Text(flow.paper)
                        .font(theme.font(.sizeBase))
                        .foregroundStyle(theme.color("text_primary"))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if flow.showsMethodPicker {
                    methodPicker(flow)
                }
                if flow.isEcn2 && !flow.reversalBlocked {
                    Toggle("Crosstalk stages (experimental)", isOn: Binding(
                        get: { flow.crosstalk },
                        set: { newValue in
                            store.send("calibrate.crosstalk_changed", ["checked": .bool(newValue)])
                        }
                    ))
                    .toggleStyle(.checkbox)
                    .font(theme.font(.sizeBase))
                    .foregroundStyle(theme.color("text_primary"))
                    .accessibilityLabel(Text("Crosstalk stages (experimental)"))
                }
                FormRowView("Camera") {
                    Picker("Camera", selection: cameraBinding(flow)) {
                        ForEach(flow.cameraOptions) { option in
                            Text(option.label)
                                .tag(option.key ?? "")
                                .disabled(!option.enabled)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .disabled(!flow.cameraPickerEnabled)
                    .accessibilityLabel(Text("Camera"))
                }
                if let note = flow.cameraNote {
                    inlineNote(note, colorKey: "text_muted")
                }
                FormRowView("Scan light") {
                    Text(flow.scanLightText)
                        .font(theme.font(.sizeBase))
                        .foregroundStyle(theme.color(scanLightColor(flow)))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(CalibrationFlow.scanLightTooltip)
                        .accessibilityLabel(Text("Scan light"))
                        .accessibilityValue(Text(flow.scanLightText))
                }
                FormRowView("Light") {
                    Picker("Light", selection: lightBinding(flow)) {
                        ForEach(flow.lights) { option in
                            Text(option.label).tag(option.token)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .disabled(!flow.lightPickerEnabled)
                    .accessibilityLabel(Text("Light"))
                }
            }
        }
    }

    private func methodPicker(_ flow: CalibrationFlow) -> some View {
        VStack(alignment: .leading, spacing: theme.space("space_2")) {
            Text(CalibrationFlow.methodLabel)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_secondary"))
                .accessibilityHidden(true)
            if flow.usesMethodMenu {
                Picker(CalibrationFlow.methodLabel, selection: methodBinding(flow)) {
                    ForEach(flow.methods) { option in
                        Text(flow.methodDisplayLabel(for: option)).tag(option.token)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.regular)
                .font(theme.font(.sizeBase))
                .frame(maxWidth: .infinity, alignment: .leading)
                .disabled(!flow.methodPickerEnabled)
                .help(flow.methodHelp)
                .accessibilityLabel(Text(CalibrationFlow.methodLabel))
                .accessibilityHint(Text(flow.methodHelp))
            } else {
                Picker(CalibrationFlow.methodLabel, selection: methodBinding(flow)) {
                    ForEach(flow.methods) { option in
                        Text(flow.methodDisplayLabel(for: option)).tag(option.token)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.regular)
                .font(theme.font(.sizeBase))
                .frame(maxWidth: .infinity)
                .disabled(!flow.methodPickerEnabled)
                .help(flow.methodHelp)
                .accessibilityLabel(Text(CalibrationFlow.methodLabel))
                .accessibilityHint(Text(flow.methodHelp))
            }
        }
    }

    private func inlineNote(_ text: String, colorKey: String) -> some View {
        Text(text)
            .font(theme.font(.sizeXs))
            .foregroundStyle(theme.color(colorKey))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func scanLightColor(_ flow: CalibrationFlow) -> String {
        if flow.scanLightWarning { return "status_warn_text" }
        return flow.reversalBlocked ? "text_muted" : "text_primary"
    }

    // MARK: - Output

    private func outputSection(_ flow: CalibrationFlow) -> some View {
        InspectorSectionView(
            title: "Output",
            last: true,
            right: {
                HStack(spacing: 2) {
                    if flow.outputResetVisible {
                        GhostIconButton(
                            "Roll folder",
                            icon: nil,
                            height: theme.size("control_h_sm"),
                            fontSize: .sizeSm,
                            accessibilityLabel: "Reset to roll folder",
                            action: { store.send("calibrate.output_reset_clicked", [:]) }
                        )
                        .disabled(flow.outputLocked)
                    }
                    GhostIconButton(
                        "Choose\u{2026}",
                        icon: nil,
                        height: theme.size("control_h_sm"),
                        fontSize: .sizeSm,
                        accessibilityLabel: "Choose calibration output folder",
                        action: { chooseOutputFolder(flow) }
                    )
                    .disabled(flow.outputLocked)
                }
            }
        ) {
            VStack(alignment: .leading, spacing: theme.space("space_2")) {
                FormRowView("Folder") {
                    ElidedPathView(
                        path: flow.outputFolderDisplay,
                        error: !flow.outputFolderError.isEmpty
                    )
                }
                if !flow.outputFolderError.isEmpty {
                    fieldError(flow.outputFolderError)
                }
                FormRowView("Subfolder") {
                    HStack(spacing: 6) {
                        Toggle("", isOn: Binding(
                            get: { flow.outputUseSubfolder },
                            set: { newValue in
                                if newValue {
                                    store.send("calibrate.output_widget_changed", [
                                        "subfolder": .string(flow.outputSubfolder),
                                    ])
                                } else {
                                    store.send("calibrate.output_widget_changed", [:])
                                }
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                        .disabled(flow.outputLocked)
                        .help("Write calibration results into a subfolder")
                        .accessibilityLabel(Text("Write calibration results into a subfolder"))

                        TextField(
                            "",
                            text: subfolderBinding(flow),
                            prompt: Text("Straight into the folder")
                        )
                        .textFieldStyle(FilmScanTextFieldStyle(
                            theme: theme,
                            error: !flow.outputSubfolderError.isEmpty
                        ))
                        .disabled(!flow.outputUseSubfolder || flow.outputLocked)
                        .accessibilityLabel(Text("Calibration subfolder name"))
                    }
                }
                if !flow.outputSubfolderError.isEmpty {
                    fieldError(flow.outputSubfolderError)
                }
            }
        }
    }

    private func fieldError(_ text: String) -> some View {
        Text(text)
            .font(theme.font(.sizeXs))
            .foregroundStyle(theme.color("status_error_text"))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, theme.size("label_col_w") + theme.space("space_2"))
    }

    // MARK: - Footer

    private func footer(_ flow: CalibrationFlow) -> some View {
        VStack(alignment: .leading, spacing: theme.space("space_2")) {
            if let blocker = flow.blocker, !blocker.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    IconView(.errorCircle, colorKey: "status_error_text", size: 14)
                    Text(blocker)
                        .font(theme.font(.sizeSm, weight: .medium))
                        .foregroundStyle(theme.color("status_error_text"))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if let hint = flow.hint, !hint.isEmpty {
                Text(hint)
                    .font(theme.font(.sizeSm, weight: .medium))
                    .foregroundStyle(theme.color("text_muted"))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button {
                if flow.canRun {
                    store.send("calibrate.run_clicked", [:])
                }
            } label: {
                Text("Run calibration")
                    .font(theme.font(.sizeBase, weight: .medium))
            }
            .buttonStyle(FilmScanPrimaryButtonStyle(
                theme: theme,
                height: theme.size("control_h_lg"),
                expand: true
            ))
            .disabled(!flow.canRun)
            .accessibilityLabel(Text("Run calibration"))
            .accessibilityHint(Text(flow.blocker ?? ""))

            if flow.showLastResults {
                Button {
                    store.send("calibrate.show_last_results", [:])
                } label: {
                    Text("Show last results")
                        .font(theme.font(.sizeBase, weight: .medium))
                }
                .buttonStyle(FilmScanSecondaryButtonStyle(
                    theme: theme,
                    height: theme.size("control_h_md"),
                    expand: true
                ))
                .accessibilityLabel(Text("Show last results"))
            }
        }
    }

    private static func announce(_ text: String) {
        let element: NSResponder = NSApp.mainWindow ?? NSApplication.shared
        NSAccessibility.post(
            element: element,
            notification: .announcementRequested,
            userInfo: [
                .announcement: text,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }

    // MARK: - Bindings

    private func methodBinding(_ flow: CalibrationFlow) -> Binding<String> {
        Binding(
            get: { flow.method },
            set: { newValue in
                guard newValue != flow.method else { return }
                store.send("calibrate.method_changed", ["method": .string(newValue)])
            }
        )
    }

    private func chartBinding(_ flow: CalibrationFlow) -> Binding<Int> {
        Binding(
            get: { flow.chartKey ?? 0 },
            set: { newValue in
                guard newValue != 0, newValue != flow.chartKey else { return }
                store.send("calibrate.frame_chosen", ["key": .number(Double(newValue))])
            }
        )
    }

    private func stockBinding(_ flow: CalibrationFlow) -> Binding<String> {
        Binding(
            get: { flow.stockKey ?? "" },
            set: { newValue in
                guard !newValue.isEmpty, newValue != flow.stockKey else { return }
                store.send("calibrate.stock_changed", ["key": .string(newValue)])
            }
        )
    }

    private func cameraBinding(_ flow: CalibrationFlow) -> Binding<String> {
        Binding(
            get: { flow.camera ?? "" },
            set: { newValue in
                guard !newValue.isEmpty, newValue != flow.camera else { return }
                store.send("calibrate.camera_changed", ["name": .string(newValue)])
            }
        )
    }

    private func lightBinding(_ flow: CalibrationFlow) -> Binding<String> {
        Binding(
            get: { flow.light ?? "" },
            set: { newValue in
                guard !newValue.isEmpty, newValue != flow.light else { return }
                store.send("calibrate.light_changed", ["token": .string(newValue)])
            }
        )
    }

    private func subfolderBinding(_ flow: CalibrationFlow) -> Binding<String> {
        Binding(
            get: { flow.outputUseSubfolder ? subfolderEdit : "" },
            set: { newValue in
                subfolderEdit = newValue
                store.send("calibrate.output_subfolder_edited", ["text": .string(newValue)])
            }
        )
    }

    // MARK: - Folder pickers

    private func chooseRollFolder(_ flow: CalibrationFlow) {
        let start: String
        if let folder = flow.folder, !folder.isEmpty {
            start = (folder as NSString).deletingLastPathComponent
        } else {
            start = PathDisplay.expand(SettingsStore(store: store).library)
        }
        FolderPicker.chooseFolder(
            title: "Open Roll for Calibration",
            prompt: "Open",
            startingAt: start
        ) { path in
            store.send("app.open_roll_folder", ["path": .string(path)])
        }
    }

    private func chooseOutputFolder(_ flow: CalibrationFlow) {
        let display = flow.outputFolderDisplay
        let start = display.isEmpty
            ? FileManager.default.homeDirectoryForCurrentUser.path
            : PathDisplay.expand(display)
        FolderPicker.chooseFolder(
            title: "Choose calibration output folder",
            prompt: "Choose",
            startingAt: start
        ) { path in
            store.send("calibrate.output_folder_chosen", ["path": .string(path)])
        }
    }
}

// MARK: - Local key monitor

/// Single-letter canvas shortcuts (R, F, ⇧R, C, Z) and frame stepping, active
/// unless a text field or modal sheet holds input.
private struct KeyMonitorView: NSViewRepresentable {
    var handler: @MainActor (NSEvent) -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(handler: handler)
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.install()
        return NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.handler = handler
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    final class Coordinator {
        var handler: @MainActor (NSEvent) -> Bool
        private var monitor: Any?

        init(handler: @escaping @MainActor (NSEvent) -> Bool) {
            self.handler = handler
        }

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                let handled = MainActor.assumeIsolated { self.handler(event) }
                return handled ? nil : event
            }
        }

        func uninstall() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
        }

        deinit {
            uninstall()
        }
    }
}
