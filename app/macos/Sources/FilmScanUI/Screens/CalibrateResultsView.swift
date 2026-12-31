import AppKit
import FilmScanCore
import SwiftUI

/// Initial interaction state of the Results screen, used by the shot fixtures.
struct ResultsInitialState: Equatable {
    var tab: Int = 0
    var changedOnly: Bool = true
    var copiedControl: String? = nil
    var expandedFlagControl: String? = nil
}

struct ResultsInitialStateKey: EnvironmentKey {
    static let defaultValue = ResultsInitialState()
}

extension EnvironmentValues {
    var resultsInitialState: ResultsInitialState {
        get { self[ResultsInitialStateKey.self] }
        set { self[ResultsInitialStateKey.self] = newValue }
    }
}

/// Screens 09, 09b-09e and 10: Calibration Results with the Resolve values and Diagnostics tabs.
public struct CalibrateResultsView: View {
    @Environment(\.theme) private var theme
    @Environment(\.resultsInitialState) private var initialState
    private let store: AppStore
    @State private var tab = 0
    @State private var changedOnly = true
    @State private var expandedFlags: Set<String> = []
    @State private var copiedNames: Set<String> = []
    @State private var expandedDiagnostics: Set<String> = []
    @State private var diagnosticsFocus: ResultsDiagnosticsFocusRequest?
    @State private var scrollRequest: ResultsScrollRequest?
    @State private var logOpen = false
    @State private var appliedInitialState = false
    @State private var announcedCopyWarning = false
    @State private var strength: CalibrationStrengthController
    @State private var gamma: CalibrationStrengthController
    @State private var scanner: CalibrationScannerController

    @MainActor
    public init(store: AppStore) {
        self.store = store
        let results = CalibrationResultsState(store: store).results
        let saved = results.colourMatrix?.strength.value ?? 1.0
        _strength = State(initialValue: CalibrationStrengthController(savedValue: saved) { op, argument, value, live, done in
            store.send(
                op,
                [argument: .number(value), "live": .bool(live)],
                completion: done
            )
        })
        let link = results.gammaLink
        _gamma = State(initialValue: CalibrationStrengthController.gamma(link: link) { op, argument, value, live, done in
            store.send(
                op,
                [argument: .number(value), "live": .bool(live)],
                completion: done
            )
        })
        let savedScanner = results.colourMatrix?.scanner?.value ?? "own"
        _scanner = State(initialValue: CalibrationScannerController(savedValue: savedScanner) { op, token, done in
            store.send(
                op,
                ["scanner": .string(token)],
                reply: { done($0?.string) }
            )
        })
    }

    private struct ResultsScrollRequest: Equatable {
        let token: Int
        let target: String
    }

    public var body: some View {
        let results = CalibrationResultsState(store: store).results
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    Group {
                        if results.hasResult {
                            resultsContent(results)
                        } else {
                            loadingView(results)
                        }
                    }
                    .frame(maxWidth: 1280, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 20)
                    .frame(maxWidth: .infinity)
                }
                .background(theme.color("bg_panel"))
                .onChange(of: resultIdentity(results)) { _, _ in
                    proxy.scrollTo("resultsTop", anchor: .top)
                }
                .onReceive(NotificationCenter.default.publisher(for: .filmScanShowResultsTab)) { note in
                    guard !CalibrationResultsState(store: store).results.legacy else { return }
                    if let targetTab = note.userInfo?["tab"] as? Int {
                        tab = targetTab == 1 ? 1 : 0
                    }
                    if let target = note.userInfo?["target"] as? String {
                        tab = 1
                        expandedDiagnostics.insert(target)
                        let token = (scrollRequest?.token ?? 0) + 1
                        scrollRequest = ResultsScrollRequest(token: token, target: target)
                        diagnosticsFocus = ResultsDiagnosticsFocusRequest(token: token, target: target)
                    }
                }
                .onChange(of: scrollRequest) { _, request in
                    guard let request else { return }
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 60_000_000)
                        withAnimation {
                            proxy.scrollTo(request.target, anchor: .top)
                        }
                    }
                }
            }
            if logOpen {
                LogDrawerView(lines: store.logLines, isOpen: $logOpen, title: "Calibration log")
            }
        }
        .background {
            Button("") {
                store.send("calibrate.copy_from_shortcut", [:])
            }
            .keyboardShortcut("c", modifiers: .command)
            .opacity(0)
            .frame(width: 0, height: 0)
            .disabled(!results.hasResult || results.legacy)
            .accessibilityHidden(true)
        }
        .onAppear {
            applyInitialState()
            store.resultsTab = tab
        }
        .onChange(of: tab) { _, value in
            store.resultsTab = value
        }
        .onChange(of: resultIdentity(results)) { _, _ in
            strength.reset(to: results.colourMatrix?.strength.value ?? 1.0)
            gamma.reset(to: results.gammaLink?.value ?? 1.0)
            scanner.reset(to: results.colourMatrix?.scanner?.value ?? "own")
            copiedNames.removeAll()
            expandedDiagnostics.removeAll()
            diagnosticsFocus = nil
        }
        .onChange(of: results.colourMatrix?.strength.value) { _, value in
            if let value { strength.sync(from: value) }
        }
        .onChange(of: results.gammaLink?.value) { _, value in
            if let value { gamma.sync(from: value) }
        }
        .onChange(of: results.colourMatrix?.scanner?.value) { old, new in
            scanner.sync(from: new ?? "own")
            guard old != new, new != nil else { return }
            let current = CalibrationResultsState(store: store).results
            copiedNames.removeAll()
            if let title = current.colourMatrix?.matrix.title {
                let prefix = title + "\u{1F}"
                expandedFlags = expandedFlags.filter { !$0.hasPrefix(prefix) }
            }
        }
        .onChange(of: results.colourMatrix?.strength.percent) { old, new in
            guard let old, let new, old != new else { return }
            copiedNames.removeAll()
        }
        .onChange(of: results.gammaLink?.text) { old, new in
            guard let old, let new, old != new else { return }
            copiedNames.removeAll()
        }
        .onDisappear {
            strength.cancel()
            gamma.cancel()
            store.resultsTab = 0
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanPrimaryAction)) { _ in
            let current = CalibrationResultsState(store: store).results
            guard current.hasResult,
                  current.footer.primary.enabled,
                  let action = current.footer.primary.action else { return }
            store.send(action.rawValue, [:])
        }
        .onChange(of: results.copyWarning, initial: true) { _, warning in
            if warning == nil {
                announcedCopyWarning = false
                return
            }
            if !announcedCopyWarning {
                announcedCopyWarning = true
                if let banner = results.banners.first {
                    let detail = banner.detail
                    let text = detail.isEmpty ? banner.title : "\(banner.title). \(detail)"
                    Self.announce(text)
                } else if let warning {
                    Self.announce(warning)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanToggleJobLog)) { _ in
            logOpen.toggle()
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

    private func resultIdentity(_ results: CalibrationResultsModel) -> String {
        "\(results.hasResult)|\(results.reportPath)"
    }

    private func applyInitialState() {
        guard !appliedInitialState else { return }
        appliedInitialState = true
        if initialState.tab == 1 { tab = 1 }
        if !initialState.changedOnly { changedOnly = false }
        if let control = initialState.copiedControl {
            _ = copiedNames.insert(rowKey(for: control))
        }
        if let control = initialState.expandedFlagControl {
            expandedFlags.insert(rowKey(for: control))
        }
    }

    private func rowKey(for control: String) -> String {
        let results = CalibrationResultsState(store: store).results
        for plugin in results.plugins where plugin.rows.contains(where: { $0.control == control }) {
            return ResolveNodeKey.key(nodeID: plugin.title, control: control)
        }
        if let matrix = results.colourMatrix?.matrix,
           matrix.rows.contains(where: { $0.control == control }) {
            return ResolveNodeKey.key(nodeID: matrix.title, control: control)
        }
        return control
    }

    private func loadingView(_ results: CalibrationResultsModel) -> some View {
        Text(results.displayLoadingText)
            .font(theme.font(.sizeSm))
            .foregroundStyle(theme.color("text_secondary"))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 260)
    }

    @ViewBuilder
    private func resultsContent(_ results: CalibrationResultsModel) -> some View {
        if results.legacy {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 16) {
                resultsNav(results)
                    .id("resultsTop")
                if tab == 1 {
                    diagnosticsPage(results)
                } else {
                    resolvePage(results)
                }
            }
        }
    }

    private func resultsNav(_ results: CalibrationResultsModel) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 10) {
                UnderlineTabBarView(tabs: results.tabs, selection: $tab)
                Spacer(minLength: 10)
                if tab == 0 && results.showsFilterPicker {
                    filterPicker(results)
                }
            }
            .frame(height: 38)
            Rectangle()
                .fill(theme.color("border_default"))
                .frame(height: 1)
        }
    }

    @ViewBuilder
    private func filterPicker(_ results: CalibrationResultsModel) -> some View {
        if results.filterLabels.count >= 2 {
            Picker("", selection: $changedOnly) {
                Text(results.filterLabels[0]).tag(true)
                Text(results.filterLabels[1]).tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 196)
            .padding(.bottom, 8)
            .accessibilityLabel(Text("Controls shown"))
        }
    }

    private func resolvePage(_ results: CalibrationResultsModel) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(results.banners.enumerated()), id: \.offset) { index, banner in
                if results.copyWarning != nil, banner.title == "Slope limit reached" {
                    SlopeLimitStrip(title: banner.title, detail: banner.detail)
                } else {
                    StatusBannerView(
                        status: bannerStatus(banner.status),
                        title: banner.title,
                        detail: results.bannerDetail(at: index)
                    )
                }
            }
            if let colourMatrix = results.colourMatrix {
                colourMatrixContent(results, colourMatrix: colourMatrix)
            } else {
                pluginCards(results)
            }
            BeforeAfterStripView(frames: results.rollFrames, note: results.colourMatrix?.previewNote)
                .padding(.top, 4)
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

    private func pluginCards(_ results: CalibrationResultsModel) -> some View {
        let cards = results.plugins.map { plugin in
            DisplayedPlugin(
                plugin: plugin,
                rows: results.displayedRows(for: plugin, changedOnly: changedOnly),
                subtitle: results.cardSubtitle(for: plugin, changedOnly: changedOnly)
            )
        }
        let revision = feedbackRevision(results)
        return ResultsWidthReader { width in
            let compact = width < ResultsMetrics.pluginCompactBreakpoint
            VStack(alignment: .leading, spacing: 12) {
                ForEach(cards, id: \.plugin.id) { card in
                    ResolvePluginCardView(
                        nodeID: card.plugin.title,
                        plugin: card.plugin,
                        rows: card.rows,
                        subtitle: card.subtitle,
                        compact: compact,
                        feedbackRevision: revision,
                        expandedFlags: $expandedFlags,
                        copiedNames: copiedNames,
                        copiedHighlight: initialState.copiedControl,
                        onCopied: { key in _ = copiedNames.insert(key) }
                    )
                }
            }
        }
    }

    private func colourMatrixContent(
        _ results: CalibrationResultsModel,
        colourMatrix: CalibrationColourMatrix
    ) -> some View {
        let revision = feedbackRevision(results)
        return ColourMatrixWidthReader { width in
            VStack(alignment: .leading, spacing: 12) {
                ColourMatrixTableBandView(
                    width: width,
                    table: colourMatrix.table,
                    tables: colourMatrix.tables,
                    scanner: colourMatrix.scanner,
                    scannerController: scanner,
                    strengthController: strength,
                    gammaController: gamma
                )
                ColourMatrixNodesView(
                    width: width,
                    results: results,
                    colourMatrix: colourMatrix,
                    changedOnly: changedOnly,
                    strengthController: strength,
                    gammaController: gamma,
                    feedbackRevision: revision,
                    expandedFlags: $expandedFlags,
                    copiedNames: copiedNames,
                    copiedHighlight: initialState.copiedControl,
                    onCopied: { key in _ = copiedNames.insert(key) }
                )
            }
        }
    }

    private func feedbackRevision(_ results: CalibrationResultsModel) -> Int {
        let strengthPercent = results.colourMatrix?.strength.percent ?? 0
        let gammaPercent = results.gammaLink.map { Int(($0.value * 100).rounded()) } ?? 100
        let scannerToken = results.colourMatrix?.scanner?.value ?? "own"
        let scannerKey = CalibrationScannerController.tokens.firstIndex(of: scannerToken) ?? 0
        return scannerKey * 1_000_000 + strengthPercent * 1000 + gammaPercent
    }

    private func diagnosticsPage(_ results: CalibrationResultsModel) -> some View {
        ResultsDiagnosticsPage(
            diagnostics: results.diagnostics,
            expanded: $expandedDiagnostics,
            focusRequest: diagnosticsFocus,
            onFocusHandled: { token in
                if diagnosticsFocus?.token == token { diagnosticsFocus = nil }
            }
        )
    }
}

struct DisplayedPlugin {
    let plugin: CalibrationPlugin
    let rows: [CalibrationResolveRow]
    let subtitle: String
}

// MARK: - Inspector

/// Inspector of screens 09 and 10: Result metrics, flags link, stern caveat and footer actions.
public struct CalibrateResultsInspector: View {
    private let store: AppStore

    @MainActor
    public init(store: AppStore) {
        self.store = store
    }

    public var body: some View {
        let results = CalibrationResultsState(store: store).results
        if results.hasResult {
            ResultsInspectorContent(
                results: results,
                diagnostics: store.resultsTab == 1,
                send: { op, args in store.send(op, args) }
            )
        } else {
            InspectorPanelView {
                EmptyView()
            }
        }
    }
}

private struct ResultsInspectorContent: View {
    @Environment(\.theme) private var theme
    let results: CalibrationResultsModel
    let diagnostics: Bool
    let send: (String, [String: JSONValue]) -> Void
    @State private var fitDetailsOpen = false

    private struct Heading {
        let text: String
        let icon: FilmScanIcon?
        let colorKey: String
        let isStage: Bool
    }

    private var resultIdentity: String {
        "\(results.hasResult)|\(results.reportPath)"
    }

    private var hasSwitchableTables: Bool {
        guard let colourMatrix = results.colourMatrix else { return false }
        if colourMatrix.tables.count > 1 { return true }
        return (colourMatrix.scanner?.options.count ?? 0) > 1
    }

    var body: some View {
        Group {
            if results.legacy {
                InspectorPanelView {
                    InspectorSectionView(title: "Result", last: true) {
                        Text(results.legacyNote ?? "")
                            .font(theme.font(.sizeBase))
                            .foregroundStyle(theme.color("text_primary"))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } footer: {
                    footer
                }
            } else {
                standardBody
            }
        }
        .onChange(of: resultIdentity) { _, _ in
            fitDetailsOpen = false
        }
    }

    private var standardBody: some View {
        let inspector = results.inspector
        return InspectorPanelView(pinFooter: true) {
            VStack(alignment: .leading, spacing: 0) {
                headingArea
                    .padding(.bottom, 12)
                compiledCheckRow(inspector.compiledCheck)
                flagLinkArea(inspector)
                Rectangle()
                    .fill(theme.color("border_subtle"))
                    .frame(height: 1)
                    .padding(.top, 12)
                comparisonArea
                    .padding(.top, 12)
                fitDetails(inspector)
                    .padding(.top, 12)
            }
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Result"))
        } footer: {
            footer
        }
    }

    // MARK: Heading

    private var headingCandidates: [Heading] {
        if results.compiledFailed {
            return [Heading(
                text: "Compiled check failed",
                icon: .errorCircle,
                colorKey: "status_error_text",
                isStage: false
            )]
        }
        if results.copyWarning != nil {
            return [Heading(
                text: "Check the chart",
                icon: .warningTriangle,
                colorKey: "status_warn_text",
                isStage: false
            )]
        }
        if results.noImprovement {
            return [Heading(
                text: "No supported improvement",
                icon: .infoCircle,
                colorKey: "status_info_text",
                isStage: false
            )]
        }
        if results.colourMatrix != nil {
            return [
                Heading(text: "Greys only", icon: nil, colorKey: "text_primary", isStage: false),
                Heading(
                    text: "Greys with optional matrix",
                    icon: nil,
                    colorKey: "text_primary",
                    isStage: false
                ),
            ]
        }
        return [Heading(
            text: results.inspector.recommended,
            icon: nil,
            colorKey: "text_primary",
            isStage: true
        )]
    }

    private var activeHeading: Heading {
        let candidates = headingCandidates
        if candidates.count == 1 { return candidates[0] }
        guard let colourMatrix = results.colourMatrix else { return candidates[0] }
        let greysOnly = colourMatrix.unavailable != nil || colourMatrix.matrix.omitted
        return greysOnly ? candidates[0] : candidates[1]
    }

    private var headingArea: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(headingCandidates.enumerated()), id: \.offset) { _, candidate in
                headingView(candidate)
                    .hidden()
                    .accessibilityHidden(true)
            }
            headingView(activeHeading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func headingView(_ heading: Heading) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if heading.isStage {
                Text("Recommended")
                    .font(theme.font(.sizeBase))
                    .foregroundStyle(theme.color("text_secondary"))
                    .fixedSize(horizontal: false, vertical: true)
                headingTitle(heading)
            } else {
                headingTitle(heading)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("Recommended")
                        .font(theme.font(.sizeBase))
                        .foregroundStyle(theme.color("text_secondary"))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(results.inspector.recommended)
                        .font(theme.font(.sizeBase, weight: .semibold))
                        .foregroundStyle(theme.color("text_primary"))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func headingTitle(_ heading: Heading) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if let icon = heading.icon {
                IconView(icon, colorKey: heading.colorKey, size: 16)
                    .padding(.top, 3)
            }
            Text(heading.text)
                .font(theme.font(.sizeHeading, weight: .semibold))
                .foregroundStyle(theme.color(heading.colorKey))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Compiled check and flag link

    private func compiledCheckRow(_ check: CalibrationCompiledCheck) -> some View {
        let colorKey = check.passed ? "status_pass_text" : "status_error_text"
        let icon: FilmScanIcon = check.passed ? .checkCircle : .errorCircle
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Compiled check")
                .font(theme.font(.sizeBase))
                .foregroundStyle(theme.color("text_primary"))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                IconView(icon, colorKey: colorKey, size: 14)
                Text(check.label)
                    .font(theme.font(.sizeBase, weight: .medium))
                    .foregroundStyle(theme.color(colorKey))
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func flagLinkArea(_ inspector: CalibrationInspectorModel) -> some View {
        if let link = inspector.flagLink {
            flagLinkRow(link)
                .padding(.top, 4)
        } else if hasSwitchableTables {
            Text(" ")
                .font(theme.font(.sizeSm, weight: .medium))
                .hidden()
                .accessibilityHidden(true)
                .padding(.top, 4)
        }
    }

    private func flagLinkRow(_ link: CalibrationFlagLink) -> some View {
        HStack(alignment: .top, spacing: 6) {
            IconView(
                link.warning ? .warningTriangle : .infoCircle,
                colorKey: link.warning ? "status_warn_text" : "status_info_text",
                size: 13
            )
            linkButton(link.text) {
                showDiagnostics(link.target)
            }
        }
    }

    // MARK: Comparison

    @ViewBuilder
    private var comparisonArea: some View {
        if let colourMatrix = results.colourMatrix {
            colourMatrixComparison(colourMatrix)
        } else {
            ecn2Comparison
        }
    }

    private func colourMatrixComparison(_ colourMatrix: CalibrationColourMatrix) -> some View {
        let scores = colourMatrix.scores
        let hasFit = !scores.rows.isEmpty
        let reserve = hasSwitchableTables
        return ZStack(alignment: .topLeading) {
            if reserve {
                comparisonReserveExemplar
                    .hidden()
                    .accessibilityHidden(true)
            }
            if hasFit {
                VStack(alignment: .leading, spacing: 6) {
                    Text(scores.subtitle)
                        .font(theme.font(.sizeSm))
                        .foregroundStyle(theme.color("text_secondary"))
                        .fixedSize(horizontal: false, vertical: true)
                    scoreGrid(scores.rows)
                    if let quiet = colourMatrix.quietNote, !quiet.title.isEmpty {
                        Text(quiet.title)
                            .font(theme.font(.sizeBase, weight: .semibold))
                            .foregroundStyle(theme.color("text_secondary"))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Matrix comparison unavailable.")
                        .font(theme.font(.sizeBase))
                        .foregroundStyle(theme.color("text_secondary"))
                        .fixedSize(horizontal: false, vertical: true)
                    if diagnostics, let reason = colourMatrix.unavailable, !reason.isEmpty {
                        Text(reason)
                            .font(theme.font(.sizeBase))
                            .foregroundStyle(theme.color("text_secondary"))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func scoreGrid(_ rows: [CalibrationColourMatrixScoreRow]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
            ForEach(rows) { row in
                GridRow {
                    comparisonLabel(row.label)
                    comparisonValue(row.text)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(row.label))
                .accessibilityValue(Text("\(row.text) dE2000"))
            }
        }
    }

    private var comparisonReserveExemplar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Mean dE2000 at 100% strength")
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_secondary"))
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                ForEach(["Plain table", "With matrix", "With matrix, left-out patches"], id: \.self) { label in
                    GridRow {
                        comparisonLabel(label)
                        comparisonValue("88.8")
                    }
                }
            }
            Text("No clear gain")
                .font(theme.font(.sizeBase, weight: .semibold))
                .foregroundStyle(theme.color("text_secondary"))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func comparisonLabel(_ text: String) -> some View {
        Text(text)
            .font(theme.font(.sizeBase))
            .foregroundStyle(theme.color("text_secondary"))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func comparisonValue(_ text: String) -> some View {
        Text(text)
            .font(theme.font(.sizeTitleSm, weight: .semibold))
            .foregroundStyle(theme.color("text_primary"))
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
            .gridColumnAlignment(.trailing)
    }

    private var ecn2Comparison: some View {
        let inspector = results.inspector
        return Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
            GridRow {
                comparisonLabel("Held-out \u{0394}E")
                comparisonValue(inspector.heldOut)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Held-out \u{0394}E"))
            .accessibilityValue(Text(inspector.heldOut))
            if let note = inspector.metricNote, !note.isEmpty {
                GridRow {
                    Text(note)
                        .font(theme.font(.sizeSm))
                        .foregroundStyle(theme.color("text_secondary"))
                        .fixedSize(horizontal: false, vertical: true)
                        .gridCellColumns(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel(Text(note))
                }
            }
            if let largest = inspector.largestError, !largest.isEmpty {
                GridRow {
                    comparisonLabel("Largest error")
                    comparisonValue(largest)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Largest error"))
                .accessibilityValue(Text(largest))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Fit details

    private func fitDetails(_ inspector: CalibrationInspectorModel) -> some View {
        DisclosureGroup(isExpanded: $fitDetailsOpen) {
            VStack(alignment: .leading, spacing: 8) {
                if let link = inspector.notesLink, !link.isEmpty {
                    linkButton(link) { showDiagnostics("notes") }
                }
                flagNotesArea(inspector)
                overflowLinkArea(inspector)
                if let colourMatrix = results.colourMatrix {
                    Text(colourMatrix.scores.heading(diagnostics: diagnostics))
                        .font(theme.font(.sizeBase, weight: .semibold))
                        .foregroundStyle(theme.color("text_primary"))
                        .fixedSize(horizontal: false, vertical: true)
                    if let quiet = colourMatrix.quietNote, !quiet.text.isEmpty {
                        Text(quiet.text)
                            .font(theme.font(.sizeBase))
                            .foregroundStyle(theme.color("text_secondary"))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !colourMatrix.scores.note.isEmpty {
                        Text(colourMatrix.scores.note)
                            .font(theme.font(.sizeBase))
                            .foregroundStyle(theme.color("text_secondary"))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text(inspector.standingNote)
                    .font(theme.font(.sizeBase))
                    .foregroundStyle(theme.color("text_secondary"))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("Fit details")
                .font(theme.font(.sizeBase, weight: .medium))
                .foregroundStyle(theme.color("text_primary"))
        }
    }

    @ViewBuilder
    private func overflowLinkArea(_ inspector: CalibrationInspectorModel) -> some View {
        if let more = inspector.moreText, !more.isEmpty {
            linkButton(more) { showDiagnostics("flags") }
        }
    }

    @ViewBuilder
    private func flagNotesArea(_ inspector: CalibrationInspectorModel) -> some View {
        if !inspector.flagNotes.isEmpty {
            ForEach(Array(inspector.flagNotes.enumerated()), id: \.offset) { _, note in
                FlagNoteToggle(note: note)
            }
        } else if hasSwitchableTables {
            Color.clear
                .frame(height: 22)
                .hidden()
                .accessibilityHidden(true)
        }
    }

    private func linkButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(theme.font(.sizeSm, weight: .medium))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(LinkButtonStyle(theme: theme))
        .accessibilityLabel(Text(title))
    }

    private func showDiagnostics(_ target: String) {
        NotificationCenter.default.post(
            name: .filmScanShowResultsTab,
            object: nil,
            userInfo: ["tab": 1, "target": target]
        )
    }

    @ViewBuilder
    private var footer: some View {
        let footerModel = results.footer
        let rows = secondaryRows(footerModel.secondary)
        VStack(alignment: .leading, spacing: 8) {
            if let warning = results.copyWarning, !warning.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    IconView(.warningTriangle, colorKey: "status_warn_text", size: 14)
                    Text(warning)
                        .font(theme.font(.sizeSm, weight: .semibold))
                        .foregroundStyle(theme.color("status_warn_text"))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel(Text(warning))
                }
                .accessibilityElement(children: .combine)
            }
            if let label = footerModel.primary.label, !label.isEmpty {
                Button(label) {
                    if let action = footerModel.primary.action {
                        send(action.rawValue, [:])
                    }
                }
                .buttonStyle(FilmScanPrimaryButtonStyle(
                    theme: theme,
                    height: theme.size("control_h_lg"),
                    expand: true
                ))
                .disabled(!footerModel.primary.enabled)
                .accessibilityLabel(Text(label))
                .accessibilityHint(Text(results.copyWarning ?? ""))
            }
            if !rows.isEmpty {
                VStack(spacing: 6) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 6) {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, item in
                                secondaryButton(item)
                            }
                        }
                    }
                }
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func secondaryRows(_ items: [CalibrationFooterSecondary]) -> [[CalibrationFooterSecondary]] {
        var rows: [[CalibrationFooterSecondary]] = []
        var index = 0
        while index < items.count {
            let end = min(index + 2, items.count)
            rows.append(Array(items[index..<end]))
            index += 2
        }
        return rows
    }

    @ViewBuilder
    private func secondaryButton(_ item: CalibrationFooterSecondary) -> some View {
        if item.variant == "ghost" {
            Button(item.label) {
                if let action = item.action {
                    send(action.rawValue, [:])
                }
            }
            .buttonStyle(FooterGhostButtonStyle(theme: theme, height: theme.size("control_h_md")))
            .accessibilityLabel(Text(item.label))
        } else {
            Button(item.label) {
                if let action = item.action {
                    send(action.rawValue, [:])
                }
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

// MARK: - Shared controls

/// Underlined tab bar of the Results screen.
struct UnderlineTabBarView: View {
    @Environment(\.theme) private var theme
    let tabs: [String]
    @Binding var selection: Int

    var body: some View {
        HStack(spacing: 22) {
            ForEach(Array(tabs.enumerated()), id: \.offset) { index, title in
                let active = index == selection
                Button {
                    selection = index
                } label: {
                    Text(title)
                        .font(theme.font(.sizeMd, weight: active ? .semibold : .medium))
                        .foregroundStyle(theme.color(active ? "text_primary" : "text_muted"))
                        .padding(.top, 2)
                        .padding(.horizontal, 1)
                        .frame(height: 38, alignment: .bottom)
                        .overlay(alignment: .bottom) {
                            if active {
                                Rectangle()
                                    .fill(theme.color("text_primary"))
                                    .frame(height: 2)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(title))
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }
}

// MARK: - Resolve values

private enum ResultsMetrics {
    static let slotHeight: CGFloat = 44
    static let cardInset: CGFloat = 16
    static let pluginCompactBreakpoint: CGFloat = 460
    static let minimumPageWidth: CGFloat = 600
    static let valueTrailingInset: CGFloat = 7
}

enum ResolveNodeKey {
    static func key(nodeID: String, control: String) -> String {
        "\(nodeID)\u{1F}\(control)"
    }
}

/// Keeps a focused Resolve slider's arrow keys at one step and ends a keyboard
/// change on the arrow key's release.
struct ResolveSliderKeyMonitor: NSViewRepresentable {
    var isFocused: @MainActor () -> Bool
    var onStep: @MainActor (Int) -> Void
    var onEnd: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.install()
        return NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.parent = self
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    final class Coordinator {
        var parent: ResolveSliderKeyMonitor
        private var downMonitor: Any?
        private var upMonitor: Any?
        private static let modifiers: NSEvent.ModifierFlags = [.shift, .control, .option, .command]

        init(_ parent: ResolveSliderKeyMonitor) {
            self.parent = parent
        }

        func install() {
            guard downMonitor == nil else { return }
            downMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                guard event.keyCode == 123 || event.keyCode == 124,
                      event.modifierFlags.intersection(Self.modifiers).isEmpty else {
                    return event
                }
                guard MainActor.assumeIsolated({ self.parent.isFocused() }) else { return event }
                let delta = event.keyCode == 123 ? -1 : 1
                MainActor.assumeIsolated { self.parent.onStep(delta) }
                return nil
            }
            upMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
                guard let self else { return event }
                if event.keyCode == 123 || event.keyCode == 124 {
                    MainActor.assumeIsolated { self.parent.onEnd() }
                }
                return event
            }
        }

        func uninstall() {
            if let downMonitor {
                NSEvent.removeMonitor(downMonitor)
            }
            if let upMonitor {
                NSEvent.removeMonitor(upMonitor)
            }
            downMonitor = nil
            upMonitor = nil
        }

        deinit {
            uninstall()
        }
    }
}

/// The continuous Resolve slider: no tick marks, positions snapped to unit
/// steps in code, arrow keys and VoiceOver adjustments stepping by one unit.
struct ResolveSliderView: View {
    let controller: CalibrationStrengthController
    let accessibilityLabel: String
    let valueText: String
    let help: String
    let isDisabled: Bool
    @FocusState private var sliderFocus: Bool

    var body: some View {
        Slider(
            value: Binding(
                get: { Double(controller.units) },
                set: { raw in
                    let next = Int(raw.rounded())
                    guard next != controller.units else { return }
                    controller.sliderChanged(to: next)
                }
            ),
            in: Double(controller.lower)...Double(controller.upper),
            onEditingChanged: { editing in
                if editing {
                    controller.beginInteraction()
                } else {
                    controller.sliderEnded()
                }
            }
        )
        .labelsHidden()
        .controlSize(.regular)
        .disabled(isDisabled)
        .focused($sliderFocus)
        .accessibilityLabel(Text(accessibilityLabel))
        .accessibilityValue(Text(valueText))
        .accessibilityHint(Text(help))
        .help(help)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                adjust(by: 1)
                controller.sliderEnded()
            case .decrement:
                adjust(by: -1)
                controller.sliderEnded()
            @unknown default:
                break
            }
        }
        .background(
            ResolveSliderKeyMonitor(
                isFocused: { sliderFocus },
                onStep: { delta in adjust(by: delta) },
                onEnd: { controller.sliderEnded() }
            )
            .frame(width: 0, height: 0)
        )
    }

    private func adjust(by delta: Int) {
        let next = min(max(controller.units + delta, controller.lower), controller.upper)
        guard next != controller.units else { return }
        controller.beginInteraction()
        controller.sliderChanged(to: next)
    }
}

/// Hands its content the width the page offers, measured from an empty strip.
private struct ResultsWidthReader<Content: View>: View {
    @ViewBuilder let content: (CGFloat) -> Content
    @State private var width: CGFloat = ResultsMetrics.minimumPageWidth

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 0)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.width
                } action: { value in
                    width = value
                }
            content(width)
        }
    }
}

private struct ResolvePluginCardView: View {
    @Environment(\.theme) private var theme
    let nodeID: String
    let plugin: CalibrationPlugin
    let rows: [CalibrationResolveRow]
    let subtitle: String
    let compact: Bool
    let feedbackRevision: Int
    @Binding var expandedFlags: Set<String>
    let copiedNames: Set<String>
    let copiedHighlight: String?
    let onCopied: (String) -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_lg"), style: .continuous)
        let details = ResultsNodeDetails(count: subtitle, instruction: nil, rows: plugin.rows)
        VStack(alignment: .leading, spacing: 0) {
            ResultsNodeHeaderView(title: plugin.title, compact: compact, details: details)
            ForEach(Array(rows.enumerated()), id: \.element.control) { _, row in
                let key = ResolveNodeKey.key(nodeID: nodeID, control: row.control)
                ResultsValueRowView(
                    row: row,
                    compact: compact,
                    height: ResultsMetrics.slotHeight,
                    expanded: expandedFlags.contains(key),
                    setExpanded: { expanded in setExpanded(expanded, key: key) },
                    marked: copiedNames.contains(key),
                    showCopiedInitially: copiedHighlight == row.control,
                    feedbackRevision: feedbackRevision,
                    onCopied: { onCopied(key) }
                )
                .id(key)
            }
            ForEach(Array(plugin.switches.enumerated()), id: \.element.label) { index, item in
                ResolveSwitchRowView(
                    item: item,
                    isFirst: rows.isEmpty && index == 0
                )
            }
        }
        .padding(.bottom, plugin.switches.isEmpty ? 8 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(theme.color("bg_card")))
        .accessibilityElement(children: .contain)
    }

    private func setExpanded(_ expanded: Bool, key: String) {
        if expanded {
            expandedFlags.insert(key)
        } else {
            expandedFlags.remove(key)
        }
    }
}

private struct ResolveSwitchRowView: View {
    @Environment(\.theme) private var theme
    let item: CalibrationSwitch
    let isFirst: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(item.label)
                .font(theme.font(.sizeBase))
                .foregroundStyle(theme.color("text_secondary"))
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(item.value)
                .font(theme.font(.sizeBase, weight: .medium))
                .foregroundStyle(theme.color("text_primary"))
                .lineLimit(1)
                .padding(.trailing, ResultsMetrics.valueTrailingInset)
        }
        .padding(.horizontal, ResultsMetrics.cardInset)
        .padding(.vertical, 10)
        .overlay(alignment: .top) {
            if !isFirst {
                Rectangle().fill(theme.color("border_subtle")).frame(height: 1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(item.label))
        .accessibilityValue(Text(item.value))
    }
}

private struct FlagNoteToggle: View {
    @Environment(\.theme) private var theme
    let note: CalibrationFlagNote
    @State private var expanded = false
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_sm"), style: .continuous)
        VStack(alignment: .leading, spacing: 3) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 5) {
                    IconView(.warningTriangle, colorKey: "status_warn_text", size: 11)
                    Text(note.label)
                        .font(theme.font(.sizeXs, weight: .medium))
                        .foregroundStyle(theme.color("status_warn_text"))
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .frame(minHeight: 22, alignment: .leading)
                .background(shape.fill(theme.color(
                    expanded ? "status_warn_pressed_bg"
                        : (hovering ? "status_warn_hover_bg" : "status_warn_bg")
                )))
                .overlay(shape.strokeBorder(
                    theme.color(expanded || hovering ? "status_warn_text" : "status_warn_border"),
                    lineWidth: 1
                ))
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(note.detail)
            .accessibilityLabel(Text(note.label))
            .accessibilityAddTraits(expanded ? .isSelected : [])
            if expanded {
                Text(note.detail)
                    .font(theme.font(.sizeXs))
                    .foregroundStyle(theme.color("text_secondary"))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct LinkButtonStyle: ButtonStyle {
    let theme: Theme

    func makeBody(configuration: Configuration) -> some View {
        LinkButtonBody(configuration: configuration, theme: theme)
    }
}

private struct LinkButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let theme: Theme
    @State private var hovering = false

    var body: some View {
        configuration.label
            .foregroundStyle(theme.color(hovering ? "text_primary" : "accent_text"))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

private struct FooterGhostButtonStyle: ButtonStyle {
    let theme: Theme
    let height: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        FooterGhostButtonBody(configuration: configuration, theme: theme, height: height)
    }
}

private struct FooterGhostButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let theme: Theme
    let height: CGFloat
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_sm"), style: .continuous)
        let background: Color = configuration.isPressed
            ? theme.color("bg_control_pressed")
            : (hovering ? theme.color("bg_control_hover") : .clear)
        configuration.label
            .font(theme.font(.sizeSm, weight: .medium))
            .foregroundStyle(theme.color(hovering ? "text_primary" : "text_secondary"))
            .padding(.horizontal, 7)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(shape.fill(background))
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}

// MARK: - Roll preview strip

struct BeforeAfterStripView: View {
    @Environment(\.theme) private var theme
    let frames: [CalibrationRollFrame]
    var note: String? = nil
    @State private var cardWidth: CGFloat = 0

    private var title: String {
        guard !frames.isEmpty else { return "Roll preview" }
        return "Roll preview (\(frames.count) \(frames.count == 1 ? "frame" : "frames"))"
    }

    private var available: CGFloat {
        max(280, cardWidth - 2 * ResultsMetrics.cardInset - 24)
    }

    private func columnCount(_ available: CGFloat) -> Int {
        let count = frames.count
        if available < 620 || count <= 1 { return 1 }
        if available >= 1040 && count >= 3 && count != 4 { return 3 }
        return 2
    }

    private var headerTitle: some View {
        Text(title)
            .font(theme.font(.sizeMd, weight: .semibold))
            .foregroundStyle(theme.color("text_primary"))
            .lineLimit(1)
    }

    @ViewBuilder
    private var headerNote: some View {
        if let note, !note.isEmpty {
            Text(note)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_secondary"))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var beforeAfterCaption: some View {
        Text("Before  |  After")
            .font(theme.font(.sizeXs))
            .foregroundStyle(theme.color("text_muted"))
            .lineLimit(1)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_lg"), style: .continuous)
        let wellShape = RoundedRectangle(cornerRadius: theme.radius("radius_md"), style: .continuous)
        let cols = columnCount(available)
        let colWidth = max(0, (available - CGFloat(max(0, cols - 1)) * 14) / CGFloat(max(1, cols)))
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    headerTitle
                    headerNote
                    Spacer(minLength: 12)
                    beforeAfterCaption
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 12) {
                        headerTitle
                        Spacer(minLength: 12)
                        beforeAfterCaption
                    }
                    headerNote
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !frames.isEmpty {
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.flexible(minimum: 0), spacing: 14, alignment: .top),
                        count: cols
                    ),
                    alignment: .leading,
                    spacing: 12
                ) {
                    ForEach(frames) { frame in
                        BeforeAfterPairView(frame: frame, columnWidth: colWidth)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(wellShape.fill(theme.color("bg_canvas")))
            }
        }
        .padding(.horizontal, ResultsMetrics.cardInset)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(theme.color("bg_card")))
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            cardWidth = width
        }
    }
}

/// The compact slope-limit warning strip of the Resolve values page; its
/// popover carries the banner's full detail.
struct SlopeLimitStrip: View {
    @Environment(\.theme) private var theme
    let title: String
    let detail: String
    @State private var showDetail = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_md"), style: .continuous)
        HStack(alignment: .center, spacing: 8) {
            IconView(.warningTriangle, colorKey: "status_warn_text", size: 16)
            Text(title)
                .font(theme.font(.sizeVal, weight: .semibold))
                .foregroundStyle(theme.color("status_warn_text"))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                showDetail.toggle()
            } label: {
                Text("Why?")
                    .font(theme.font(.sizeBase, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(LinkButtonStyle(theme: theme))
            .popover(isPresented: $showDetail, arrowEdge: .bottom) {
                ResultsPopoverBody {
                    Text(detail)
                        .font(theme.font(.sizeBase))
                        .foregroundStyle(theme.color("text_primary"))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityLabel(Text("Why?"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(theme.color("status_warn_bg")))
        .overlay(shape.strokeBorder(theme.color("status_warn_border"), lineWidth: 1))
    }
}

private struct BeforeAfterPairView: View {
    @Environment(\.theme) private var theme
    let frame: CalibrationRollFrame
    let columnWidth: CGFloat

    private var aspect: CGFloat {
        if let before = frame.before, before.h > 0 {
            return CGFloat(before.w) / CGFloat(before.h)
        }
        if let after = frame.after, after.h > 0 {
            return CGFloat(after.w) / CGFloat(after.h)
        }
        return 1.5
    }

    var body: some View {
        let thumbWidth = max(100, (columnWidth - 3) / 2)
        let height = max(68, min(190, (thumbWidth / aspect).rounded()))
        VStack(spacing: 5) {
            HStack(alignment: .top, spacing: 3) {
                FrameThumbnail(ref: frame.before, side: "Before", width: thumbWidth, height: height)
                FrameThumbnail(ref: frame.after, side: "After", width: thumbWidth, height: height)
            }
            Text(frame.label)
                .font(theme.font(.sizeXs))
                .foregroundStyle(theme.color("text_on_canvas"))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}

private struct FrameThumbnail: View {
    @Environment(\.theme) private var theme
    let ref: ImageRef?
    let side: String
    let width: CGFloat
    let height: CGFloat
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .overlay(Rectangle().strokeBorder(theme.color("bg_window"), lineWidth: 1))
                    .frame(width: width, height: height)
            } else {
                Rectangle()
                    .strokeBorder(theme.color("bg_window"), lineWidth: 1)
                    .frame(width: width, height: height)
            }
        }
        .task(id: ref?.png) {
            if let path = ref?.png, let loaded = NSImage(contentsOfFile: path) {
                image = loaded
            } else {
                image = nil
            }
        }
        .accessibilityLabel(Text(image == nil ? "No preview" : side))
    }
}
