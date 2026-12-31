import AppKit
import FilmScanCore
import SwiftUI

/// Screen 03, 03b–03d: Measure the anchor rectangles on the log-scale canvas.
public struct ConvertMeasureView: View {
    @Environment(\.theme) private var theme
    private let store: AppStore
    @State private var logOpen = false
    @State private var zoomMode: CanvasZoom = .fit
    @State private var zoomState: CanvasZoomState?
    @State private var keyMonitor: Any?

    public init(store: AppStore) {
        self.store = store
    }

    private var flow: ConversionFlow { ConversionFlow(store: store) }

    public var body: some View {
        let measure = flow.measure
        VStack(spacing: 0) {
            canvas(measure)
            if LogDrawerRules.showsStrip(hasBottomBar: true, isOpen: logOpen) {
                LogDrawerView(lines: store.logLines, isOpen: $logOpen)
            }
            BottomCanvasBarView {
                BottomBarLogButton(isOpen: logOpen) { logOpen.toggle() }
            } trailing: {
                zoomControls
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanPrimaryAction)) { _ in
            let current = flow.measure
            if current.canConfirm && !current.answered {
                store.send("convert.confirm_current", [:])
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

    // MARK: - Canvas

    private func canvas(_ measure: ConversionMeasureModel) -> some View {
        let current = measure.current
        let imageSize = CGSize(
            width: max(1, current.frameWidth),
            height: max(1, current.frameHeight)
        )
        return MeasureCanvasView(
            imageRef: current.image,
            previewSize: current.previewSize,
            imageSize: imageSize,
            step: max(1, current.step),
            box: current.box?.cgRect,
            errorOutline: measure.errorOutline,
            interactive: current.loaded && !measure.answered,
            zoom: zoomMode,
            onBoxChanged: { rect in
                guard let box = ConversionMeasureModel.Box(rect: rect) else { return }
                store.send("convert.set_box", ["box": .array(box.corners)])
            },
            onZoomChanged: { state in
                zoomMode = state.zoom
                zoomState = state
                sendZoom(state.zoom)
            },
            onConfirmRequested: {
                let latest = flow.measure
                if latest.canConfirm && !latest.answered {
                    store.send("convert.confirm_current", [:])
                }
            }
        )
    }

    // MARK: - Zoom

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
            let delta = Double(action == "in" ? MeasureGeometry.zoomStep : -MeasureGeometry.zoomStep)
            let target = max(
                MeasureGeometry.zoomMin,
                min(MeasureGeometry.zoomMax, base + delta)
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
        if event.modifierFlags.contains(.shift) { return false }
        guard let chars = event.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty else {
            return false
        }
        let measure = flow.measure
        if measure.answered { return false }
        if chars == "c" {
            store.send("convert.apply_central", [:])
            return true
        }
        if chars == "p" {
            if measure.canReuse {
                store.send("convert.apply_reuse", [:])
                return true
            }
            return false
        }
        return false
    }
}

/// Inspector of Measure: Anchors, Distribution (histogram and verdict), Rectangle and footer.
public struct ConvertMeasureInspector: View {
    @Environment(\.theme) private var theme
    private let store: AppStore

    public init(store: AppStore) {
        self.store = store
    }

    public var body: some View {
        let measure = ConversionFlow(store: store).measure
        InspectorPanelView {
            VStack(spacing: 0) {
                anchorsSection(measure)
                distributionSection(measure)
                rectangleSection(measure)
            }
        } footer: {
            footer(measure)
        }
    }

    // MARK: - Anchors

    private func anchorsSection(_ measure: ConversionMeasureModel) -> some View {
        InspectorSectionView(title: "Anchors") {
            VStack(alignment: .leading, spacing: theme.space("space_2")) {
                ForEach(Array(measure.anchors.enumerated()), id: \.offset) { _, anchor in
                    anchorRow(anchor)
                }
            }
        }
    }

    private func anchorRow(_ anchor: ConversionMeasureModel.Anchor) -> some View {
        let nameColor: String
        switch anchor.state {
        case "done": nameColor = "text_secondary"
        case "now": nameColor = "text_primary"
        default: nameColor = "text_muted"
        }
        let accessibleName = [anchor.displayName, anchor.filename]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return HStack(spacing: theme.space("space_2")) {
            if anchor.state == "done" {
                IconView(.checkCircle, colorKey: "status_pass_text", size: theme.size("icon_md"))
            } else if anchor.state == "now" {
                IconView(.roi, colorKey: "accent_text", size: theme.size("icon_md"))
            } else {
                IconView(.roi, colorKey: "text_disabled", size: theme.size("icon_md"))
            }
            Text(anchor.displayName)
                .font(theme.font(.sizeBase, weight: anchor.state == "now" ? .semibold : .regular))
                .foregroundStyle(theme.color(nameColor))
                .lineLimit(1)
            Text(anchor.filename)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_muted"))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            if anchor.editable {
                GhostIconButton(
                    "Edit",
                    height: theme.size("control_h_sm"),
                    fontSize: .sizeSm,
                    accessibilityLabel: anchor.editAccessibleName
                ) {
                    store.send("convert.go_to_index", ["index": .number(Double(anchor.index))])
                }
            }
        }
        .frame(minHeight: theme.size("row_h"))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(accessibleName))
    }

    // MARK: - Distribution

    private func distributionSection(_ measure: ConversionMeasureModel) -> some View {
        InspectorSectionView(title: "Distribution") {
            VStack(alignment: .leading, spacing: theme.space("space_2")) {
                RgbHistogramView(
                    result: measure.histogramResult,
                    pending: measure.histogramPending
                )
                StatusBannerView(
                    status: bannerStatus(measure.banner.status),
                    title: measure.banner.title,
                    detail: measure.banner.detail
                )
            }
        }
    }

    private func bannerStatus(_ raw: String) -> StatusBannerView.Status {
        switch raw {
        case "pass": return .pass
        case "warn": return .warn
        case "error": return .error
        default: return .info
        }
    }

    // MARK: - Rectangle

    private func rectangleSection(_ measure: ConversionMeasureModel) -> some View {
        InspectorSectionView(title: "Rectangle", last: true) {
            VStack(alignment: .leading, spacing: theme.space("space_2")) {
                Text(measure.geometry.sizeText)
                    .font(theme.font(.sizeBase, weight: .medium))
                    .foregroundStyle(theme.color("text_primary"))
                    .fixedSize(horizontal: false, vertical: true)
                Text(originLabel(measure.geometry.originText))
                    .font(theme.font(.sizeSm))
                    .foregroundStyle(theme.color("text_muted"))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: theme.space("space_2")) {
                    Button {
                        store.send("convert.apply_central", [:])
                    } label: {
                        Text(measure.footer.centralLabel)
                            .font(theme.font(.sizeBase, weight: .medium))
                    }
                    .buttonStyle(FilmScanSecondaryButtonStyle(
                        theme: theme,
                        height: theme.size("control_h_md"),
                        expand: true
                    ))
                    .help("Central 50% (C)")
                    .accessibilityLabel(Text("Central 50 percent"))

                    if measure.footer.reuseVisible {
                        Button {
                            if measure.canReuse {
                                store.send("convert.apply_reuse", [:])
                            }
                        } label: {
                            Text(measure.footer.reuseLabel)
                                .font(theme.font(.sizeBase, weight: .medium))
                        }
                        .buttonStyle(FilmScanSecondaryButtonStyle(
                            theme: theme,
                            height: theme.size("control_h_md"),
                            expand: true
                        ))
                        .help("Reuse previous (P)")
                        .accessibilityLabel(Text("Reuse previous rectangle"))
                        .disabled(!measure.footer.reuseEnabled)
                    }
                }
            }
        }
    }

    private func originLabel(_ text: String) -> String {
        if text.isEmpty || text == "-" || text.hasSuffix(" px") { return text }
        return text + " px"
    }

    // MARK: - Footer

    private func footer(_ measure: ConversionMeasureModel) -> some View {
        VStack(alignment: .leading, spacing: theme.space("space_2")) {
            if let note = measure.footer.note, !note.isEmpty {
                footerNote(note, status: measure.footer.noteStatus)
            }
            Button {
                store.send("convert.confirm_current", [:])
            } label: {
                Text(measure.footer.primaryLabel)
                    .font(theme.font(.sizeBase, weight: .medium))
            }
            .buttonStyle(FilmScanPrimaryButtonStyle(theme: theme, expand: true))
            .disabled(!measure.footer.primaryEnabled || measure.answered)
            .accessibilityLabel(Text(measure.footer.primaryLabel))

            if !measure.footer.secondary.isEmpty {
                HStack(spacing: theme.space("space_1")) {
                    ForEach(Array(measure.footer.secondary.enumerated()), id: \.offset) { _, item in
                        Button {
                            secondaryAction(item.label)
                        } label: {
                            Text(item.label)
                                .font(theme.font(.sizeBase, weight: .medium))
                        }
                        .buttonStyle(FilmScanSecondaryButtonStyle(
                            theme: theme,
                            height: theme.size("control_h_md"),
                            expand: true
                        ))
                        .accessibilityLabel(Text(item.label))
                    }
                }
            }
        }
        .padding(.vertical, theme.space("space_3"))
    }

    private func secondaryAction(_ label: String) {
        if label == "Back" {
            store.send("convert.back_anchor", [:])
        } else {
            store.send("convert.cancel_conversion", [:])
        }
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
