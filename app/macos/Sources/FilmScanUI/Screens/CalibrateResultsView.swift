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
    @State private var scrollRequest: ResultsScrollRequest?
    @State private var logOpen = false
    @State private var appliedInitialState = false
    @State private var announcedCopyBlock = false
    @State private var strength: CalibrationStrengthController
    @State private var gamma: CalibrationStrengthController
    @State private var scanner: CalibrationScannerController

    @MainActor
    public init(store: AppStore) {
        self.store = store
        let results = CalibrationResultsState(store: store).results
        let saved = results.minilab?.strength.value ?? 1.0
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
        let savedScanner = results.minilab?.scanner?.value ?? "own"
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
                .onReceive(NotificationCenter.default.publisher(for: .filmScanShowResultsTab)) { note in
                    if let targetTab = note.userInfo?["tab"] as? Int {
                        tab = targetTab == 1 ? 1 : 0
                    }
                    if let target = note.userInfo?["target"] as? String {
                        tab = 1
                        scrollRequest = ResultsScrollRequest(
                            token: (scrollRequest?.token ?? 0) + 1,
                            target: target
                        )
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
            .disabled(!results.hasResult || results.copyBlocked != nil)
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
            strength.reset(to: results.minilab?.strength.value ?? 1.0)
            gamma.reset(to: results.gammaLink?.value ?? 1.0)
            scanner.reset(to: results.minilab?.scanner?.value ?? "own")
            copiedNames.removeAll()
        }
        .onChange(of: results.minilab?.strength.value) { _, value in
            if let value { strength.sync(from: value) }
        }
        .onChange(of: results.gammaLink?.value) { _, value in
            if let value { gamma.sync(from: value) }
        }
        .onChange(of: results.minilab?.scanner?.value) { old, new in
            scanner.sync(from: new ?? "own")
            guard old != new, new != nil else { return }
            let current = CalibrationResultsState(store: store).results
            copiedNames.removeAll()
            if let title = current.minilab?.matrix.title {
                let prefix = title + "\u{1F}"
                expandedFlags = expandedFlags.filter { !$0.hasPrefix(prefix) }
            }
        }
        .onChange(of: results.minilab?.strength.percent) { old, new in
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
            if action == .copyValues && current.copyBlocked != nil { return }
            store.send(action.rawValue, [:])
        }
        .onChange(of: results.copyBlocked, initial: true) { _, blocked in
            if blocked == nil {
                announcedCopyBlock = false
                return
            }
            if !announcedCopyBlock {
                announcedCopyBlock = true
                if let banner = results.banners.first {
                    let detail = results.bannerDetail(at: 0)
                    let text = detail.isEmpty ? banner.title : "\(banner.title). \(detail)"
                    Self.announce(text)
                } else if let blocked {
                    Self.announce(blocked)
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
        if let matrix = results.minilab?.matrix,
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

    private func resultsContent(_ results: CalibrationResultsModel) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            resultsNav(results)
            if tab == 1 {
                diagnosticsPage(results)
            } else {
                resolvePage(results)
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
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(results.banners.enumerated()), id: \.offset) { index, banner in
                StatusBannerView(
                    status: bannerStatus(banner.status),
                    title: banner.title,
                    detail: results.bannerDetail(at: index)
                )
            }
            if let minilab = results.minilab {
                minilabContent(results, minilab: minilab)
            } else {
                pluginCards(results)
            }
            if let note = results.minilab?.previewNote, !note.isEmpty {
                Text(note)
                    .font(theme.font(.sizeSm))
                    .foregroundStyle(theme.color("text_secondary"))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            BeforeAfterStripView(frames: results.rollFrames)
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

    @ViewBuilder
    private func pluginCards(_ results: CalibrationResultsModel) -> some View {
        let cards = results.plugins.map { plugin in
            DisplayedPlugin(
                plugin: plugin,
                rows: results.displayedRows(for: plugin, changedOnly: changedOnly),
                subtitle: results.cardSubtitle(for: plugin, changedOnly: changedOnly)
            )
        }
        let revision = feedbackRevision(results)
        if results.route == "c41", cards.count == 2, cards.allSatisfy({ !$0.rows.isEmpty }) {
            ResponsiveTwoPaneView(breakpoint: 700, firstFraction: 0.44, spacing: 12) {
                pluginCard(
                    cards[0],
                    copyBlocked: results.copyBlocked != nil,
                    feedbackRevision: revision,
                    gammaLink: gammaLink(for: cards[0].plugin, in: results),
                    gammaAdjustable: results.gammaAdjustable
                )
            } second: {
                pluginCard(
                    cards[1],
                    copyBlocked: results.copyBlocked != nil,
                    feedbackRevision: revision,
                    gammaLink: gammaLink(for: cards[1].plugin, in: results),
                    gammaAdjustable: results.gammaAdjustable
                )
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(cards, id: \.plugin.id) { card in
                    pluginCard(
                        card,
                        copyBlocked: results.copyBlocked != nil,
                        feedbackRevision: revision,
                        gammaLink: gammaLink(for: card.plugin, in: results),
                        gammaAdjustable: results.gammaAdjustable
                    )
                }
            }
        }
    }

    private func minilabContent(
        _ results: CalibrationResultsModel,
        minilab: CalibrationMinilabResults
    ) -> some View {
        let blocked = results.copyBlocked != nil
        let revision = feedbackRevision(results)
        return MinilabWidthReader { width in
            VStack(alignment: .leading, spacing: 12) {
                MinilabTableBandView(
                    width: width,
                    table: minilab.table,
                    scanner: minilab.scanner,
                    scannerController: scanner,
                    strengthController: strength,
                    gammaController: gamma
                )
                if results.plugins.count == 2 {
                    MinilabNodesView(
                        width: width,
                        results: results,
                        minilab: minilab,
                        changedOnly: changedOnly,
                        strengthController: strength,
                        gammaController: gamma,
                        feedbackRevision: revision,
                        expandedFlags: $expandedFlags,
                        copiedNames: copiedNames,
                        copiedHighlight: initialState.copiedControl,
                        onCopied: { key in _ = copiedNames.insert(key) }
                    )
                } else {
                    minilabFallbackCards(
                        results,
                        minilab: minilab,
                        blocked: blocked,
                        revision: revision
                    )
                }
            }
        }
    }

    private func minilabFallbackCards(
        _ results: CalibrationResultsModel,
        minilab: CalibrationMinilabResults,
        blocked: Bool,
        revision: Int
    ) -> some View {
        let cards = results.plugins.map { plugin in
            DisplayedPlugin(
                plugin: plugin,
                rows: results.displayedRows(for: plugin, changedOnly: changedOnly),
                subtitle: results.cardSubtitle(for: plugin, changedOnly: changedOnly)
            )
        }
        return VStack(alignment: .leading, spacing: 16) {
            ForEach(cards, id: \.plugin.id) { card in
                pluginCard(
                    card,
                    copyBlocked: blocked,
                    feedbackRevision: revision,
                    gammaLink: gammaLink(for: card.plugin, in: results),
                    gammaAdjustable: results.gammaAdjustable
                )
            }
            MinilabMatrixCardView(
                matrix: minilab.matrix,
                rows: minilab.matrix.displayedRows(changedOnly: changedOnly),
                subtitle: minilab.matrix.subtitle(changedOnly: changedOnly),
                strength: minilab.strength,
                strengthController: strength,
                strengthAdjustable: results.strengthAdjustable,
                copyBlocked: blocked,
                feedbackRevision: revision,
                compact: false,
                totalHeight: MinilabLayout.node3Height(compact: false),
                expandedFlags: $expandedFlags,
                copiedNames: copiedNames,
                copiedHighlight: initialState.copiedControl,
                onCopied: { key in _ = copiedNames.insert(key) }
            )
        }
    }

    private func feedbackRevision(_ results: CalibrationResultsModel) -> Int {
        let strengthPercent = results.minilab?.strength.percent ?? 0
        let gammaPercent = results.gammaLink.map { Int(($0.value * 100).rounded()) } ?? 100
        let scannerKey = results.minilab?.scanner?.value == "sp3000" ? 1 : 0
        return scannerKey * 1_000_000 + strengthPercent * 1000 + gammaPercent
    }

    /// The Gamma control data for the Print Adjustment card of greys and
    /// Minilab results; nil on every other result and on an old service.
    private func gammaLink(
        for plugin: CalibrationPlugin,
        in results: CalibrationResultsModel
    ) -> CalibrationGammaLink? {
        guard let link = results.gammaLink,
              plugin.rows.contains(where: { $0.control == link.label }) else { return nil }
        return link
    }

    private func pluginCard(
        _ card: DisplayedPlugin,
        copyBlocked: Bool,
        feedbackRevision: Int,
        gammaLink: CalibrationGammaLink?,
        gammaAdjustable: Bool
    ) -> some View {
        ResolvePluginCardView(
            nodeID: card.plugin.title,
            plugin: card.plugin,
            rows: card.rows,
            subtitle: card.subtitle,
            copyBlocked: copyBlocked,
            feedbackRevision: feedbackRevision,
            gammaLink: gammaLink,
            gammaController: gamma,
            gammaAdjustable: gammaAdjustable,
            expandedFlags: $expandedFlags,
            copiedNames: copiedNames,
            copiedHighlight: initialState.copiedControl,
            onCopied: { key in _ = copiedNames.insert(key) }
        )
    }

    private func diagnosticsPage(_ results: CalibrationResultsModel) -> some View {
        let diagnostics = results.diagnostics
        return VStack(alignment: .leading, spacing: 16) {
            if results.minilab != nil {
                Text(CalibrationMinilabResults.diagnosticsGroupTitle)
                    .font(theme.font(.sizeBase, weight: .semibold))
                    .foregroundStyle(theme.color("text_primary"))
                    .accessibilityAddTraits(.isHeader)
            }
            StagesTableView(stages: diagnostics.stages)
            PatchGridView(patches: diagnostics.patches)
            diagnosticsLower(diagnostics)
            if let notes = diagnostics.notes, !notes.items.isEmpty {
                NotesCardView(notes: notes)
                    .id("notes")
            }
        }
    }

    @ViewBuilder
    private func diagnosticsLower(_ diagnostics: CalibrationDiagnostics) -> some View {
        let light = diagnostics.lightRange
        let flags = diagnostics.flags
        if let light, let flags {
            ResponsiveTwoPaneView(breakpoint: 720, firstFraction: 0.43, spacing: 12) {
                LightRangeCardView(range: light)
            } second: {
                FlagsCardView(card: flags)
                    .id("flags")
            }
        } else if let light {
            LightRangeCardView(range: light)
        } else if let flags {
            FlagsCardView(card: flags)
                .id("flags")
        }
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

    var body: some View {
        let inspector = results.inspector
        InspectorPanelView {
            InspectorSectionView(title: "Result", last: true) {
                VStack(alignment: .leading, spacing: 0) {
                    CalibrationKeyValueRow(
                        label: "Recommended",
                        value: inspector.recommended,
                        bold: true
                    )
                    if let minilab = results.minilab {
                        minilabScores(minilab)
                    } else {
                        CalibrationKeyValueRow(
                            label: "Held-out \u{0394}E",
                            value: inspector.heldOut,
                            bold: true
                        )
                        if let note = inspector.metricNote, !note.isEmpty {
                            Text(note)
                                .font(theme.font(.sizeSm))
                                .foregroundStyle(theme.color("text_secondary"))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 3)
                                .accessibilityLabel(Text(note))
                        }
                    }
                    if let largest = inspector.largestError, !largest.isEmpty {
                        CalibrationKeyValueRow(
                            label: "Largest error",
                            value: largest
                        )
                    }
                    CalibrationKeyValueRow(
                        label: "Compiled check",
                        value: inspector.compiledCheck.label,
                        valueColorKey: inspector.compiledCheck.passed
                            ? "status_pass_text"
                            : "status_error_text"
                    )
                    if let link = inspector.flagLink {
                        flagLinkRow(link)
                    }
                    ForEach(Array(inspector.flagNotes.enumerated()), id: \.offset) { _, note in
                        FlagNoteToggle(note: note)
                    }
                    if let more = inspector.moreText, !more.isEmpty {
                        linkButton(more) { showDiagnostics("flags") }
                            .padding(.top, 4)
                    }
                }
            }
            caveatBox(inspector)
        } footer: {
            footer
        }
    }

    @ViewBuilder
    private func minilabScores(_ minilab: CalibrationMinilabResults) -> some View {
        let scores = minilab.scores
        VStack(alignment: .leading, spacing: 4) {
            Text(scores.heading(diagnostics: diagnostics))
                .font(theme.font(.sizeBase, weight: .semibold))
                .foregroundStyle(theme.color("text_primary"))
                .fixedSize(horizontal: false, vertical: true)
            Text(scores.subtitle)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_secondary"))
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: theme.space("space_2"), verticalSpacing: 3) {
                ForEach(scores.rows) { row in
                    GridRow {
                        Text(row.label)
                            .font(theme.font(.sizeSm))
                            .foregroundStyle(theme.color("text_secondary"))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(row.text)
                            .font(theme.font(.sizeBase, weight: .medium))
                            .foregroundStyle(theme.color("text_primary"))
                            .monospacedDigit()
                            .gridColumnAlignment(.trailing)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(row.label))
                    .accessibilityValue(Text("\(row.text) dE2000"))
                }
            }
            .padding(.vertical, 2)
            if let quiet = minilab.quietNote {
                VStack(alignment: .leading, spacing: 2) {
                    Text(quiet.title)
                        .font(theme.font(.sizeSm, weight: .semibold))
                        .foregroundStyle(theme.color("text_secondary"))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(quiet.text)
                        .font(theme.font(.sizeSm))
                        .foregroundStyle(theme.color("text_secondary"))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text(scores.note)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_secondary"))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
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
        .padding(.top, 4)
    }

    private func caveatBox(_ inspector: CalibrationInspectorModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 7) {
                IconView(.infoCircle, colorKey: "text_muted", size: 14)
                Text(inspector.standingNote)
                    .font(theme.font(.sizeSm))
                    .foregroundStyle(theme.color("text_secondary"))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let link = inspector.notesLink, !link.isEmpty {
                linkButton(link) { showDiagnostics("notes") }
            }
        }
        .padding(.top, 11)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) {
            Rectangle().fill(theme.color("border_subtle")).frame(height: 1)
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
            if let blocked = results.copyBlocked, !blocked.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    IconView(.warningTriangle, colorKey: "status_warn_text", size: 14)
                    Text(blocked)
                        .font(theme.font(.sizeSm, weight: .semibold))
                        .foregroundStyle(theme.color("status_warn_text"))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel(Text(blocked))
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
                .disabled(!footerModel.primary.enabled || results.copyBlocked != nil)
                .accessibilityLabel(Text(label))
                .accessibilityHint(Text(results.copyBlocked ?? ""))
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

/// Two panes side by side at or above `breakpoint`, stacked below it.
struct ResponsiveTwoPaneView<First: View, Second: View>: View {
    let breakpoint: CGFloat
    let firstFraction: CGFloat
    let spacing: CGFloat
    private let first: First
    private let second: Second
    @State private var measuredWidth: CGFloat = 0

    init(
        breakpoint: CGFloat,
        firstFraction: CGFloat,
        spacing: CGFloat,
        @ViewBuilder first: () -> First,
        @ViewBuilder second: () -> Second
    ) {
        self.breakpoint = breakpoint
        self.firstFraction = firstFraction
        self.spacing = spacing
        self.first = first()
        self.second = second()
    }

    var body: some View {
        Group {
            if measuredWidth >= breakpoint && measuredWidth > 0 {
                HStack(alignment: .top, spacing: spacing) {
                    first
                        .frame(
                            width: max(0, (measuredWidth - spacing) * firstFraction),
                            alignment: .topLeading
                        )
                    second
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            } else {
                VStack(alignment: .leading, spacing: spacing) {
                    first
                    second
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            measuredWidth = width
        }
    }
}

// MARK: - Resolve values

enum ResolveNodeKey {
    static func key(nodeID: String, control: String) -> String {
        "\(nodeID)\u{1F}\(control)"
    }
}

/// Right edge shared by every value shown in the Resolve cards.
enum ResolveValueLayout {
    static let trailingInset: CGFloat = 7
    static let copyFeedbackWidth: CGFloat = 40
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

private struct ResolvePluginCardView: View {
    @Environment(\.theme) private var theme
    let nodeID: String
    let plugin: CalibrationPlugin
    let rows: [CalibrationResolveRow]
    let subtitle: String
    let copyBlocked: Bool
    let feedbackRevision: Int
    let gammaLink: CalibrationGammaLink?
    let gammaController: CalibrationStrengthController
    let gammaAdjustable: Bool
    @Binding var expandedFlags: Set<String>
    let copiedNames: Set<String>
    let copiedHighlight: String?
    let onCopied: (String) -> Void

    private static let gainControls: Set<String> = ["Gain R", "Gain G", "Gain B"]

    private var visibleRows: [CalibrationResolveRow] {
        guard let link = gammaLink else { return rows }
        return rows.filter { $0.control != link.label }
    }

    private var noteAnchor: String? {
        if let gain = visibleRows.last(where: { Self.gainControls.contains($0.control) }) {
            return gain.control
        }
        return visibleRows.last?.control
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_lg"), style: .continuous)
        let visible = visibleRows
        let hasBody = !visible.isEmpty || !plugin.switches.isEmpty || gammaLink != nil
        VStack(alignment: .leading, spacing: 6) {
            ResolveCardHeaderView(title: plugin.title, subtitle: subtitle)
            if hasBody {
                Rectangle()
                    .fill(theme.color("border_subtle"))
                    .frame(height: 1)
                if let link = gammaLink {
                    ResolveGammaRowView(
                        link: link,
                        controller: gammaController,
                        isEnabled: gammaAdjustable,
                        feedbackRevision: feedbackRevision
                    )
                    if visible.isEmpty && gammaAdjustable {
                        gammaNote(link)
                    }
                }
                if !visible.isEmpty {
                    ForEach(visible, id: \.control) { row in
                        let key = ResolveNodeKey.key(nodeID: nodeID, control: row.control)
                        ResolveRowView(
                            row: row,
                            isFirst: gammaLink == nil && row.control == visible.first?.control,
                            expanded: expandedFlags.contains(key),
                            toggleExpanded: { toggle(key) },
                            marked: copiedNames.contains(key),
                            showCopiedInitially: copiedHighlight == row.control,
                            copyBlocked: copyBlocked,
                            feedbackRevision: feedbackRevision,
                            onCopied: { onCopied(key) }
                        )
                        .id(key)
                        if let link = gammaLink, gammaAdjustable, row.control == noteAnchor {
                            gammaNote(link)
                        }
                    }
                }
                ForEach(Array(plugin.switches.enumerated()), id: \.element.label) { index, item in
                    ResolveSwitchRowView(
                        item: item,
                        isFirst: gammaLink == nil && visible.isEmpty && index == 0
                    )
                }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(theme.color("bg_card")))
    }

    private func gammaNote(_ link: CalibrationGammaLink) -> some View {
        Text(link.note)
            .font(theme.font(.sizeSm))
            .foregroundStyle(theme.color("text_secondary"))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)
            .padding(.bottom, 2)
    }

    private func toggle(_ key: String) {
        if expandedFlags.contains(key) {
            expandedFlags.remove(key)
        } else {
            expandedFlags.insert(key)
        }
    }
}

/// The Gamma control row of the Print Adjustment card: slider, Reset and the
/// copyable chosen digits, driven by `gamma_link`.
private struct ResolveGammaRowView: View {
    @Environment(\.theme) private var theme
    let link: CalibrationGammaLink
    let controller: CalibrationStrengthController
    let isEnabled: Bool
    let feedbackRevision: Int
    @State private var showCopied = false
    @State private var marked = false
    @State private var resetTask: Task<Void, Never>?

    private var displayText: String {
        if abs(controller.value - link.value) <= 1e-9 {
            return link.text
        }
        return String(format: "%.2f", controller.value)
    }

    private var atFit: Bool {
        controller.isAt(link.fitted)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: theme.space("space_2")) {
                label
                slider
                resetButton
                valueArea
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: theme.space("space_2")) {
                    label
                    Spacer(minLength: 8)
                    resetButton
                    valueArea
                }
                slider
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 4)
        .onChange(of: displayText) { _, _ in clearFeedback() }
        .onChange(of: feedbackRevision) { _, _ in clearFeedback() }
    }

    private var label: some View {
        Text(link.label)
            .font(theme.font(.sizeSm))
            .foregroundStyle(theme.color("text_secondary"))
            .lineLimit(1)
            .accessibilityHidden(true)
    }

    private var slider: some View {
        ResolveSliderView(
            controller: controller,
            accessibilityLabel: link.label,
            valueText: displayText,
            help: link.help,
            isDisabled: !isEnabled
        )
    }

    private var resetButton: some View {
        Button("Reset") {
            clearFeedback()
            controller.restore(to: link.fitted)
        }
        .buttonStyle(ResolveSmallButtonStyle(theme: theme))
        .disabled(!isEnabled || atFit)
        .help("Restore fitted Gamma")
        .accessibilityLabel(Text("Restore fitted Gamma"))
    }

    private var valueArea: some View {
        HStack(spacing: 4) {
            Text(showCopied ? "Copied" : " ")
                .font(theme.font(.sizeXs, weight: showCopied ? .semibold : .regular))
                .foregroundStyle(theme.color(showCopied ? "status_pass_text" : "text_muted"))
                .lineLimit(1)
                .frame(width: ResolveValueLayout.copyFeedbackWidth, alignment: .trailing)
                .accessibilityHidden(true)
            Text(marked ? "\u{2713}" : " ")
                .font(theme.font(.sizeSm, weight: .semibold))
                .foregroundStyle(theme.color("status_pass_text"))
                .frame(width: 12, alignment: .center)
                .accessibilityHidden(true)
            if isEnabled {
                GammaValueButton(
                    value: displayText,
                    accessibilityLabel: "Copy \(link.label) value",
                    action: copy
                )
            } else {
                Text(displayText)
                    .font(theme.font(.sizeBase, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(theme.color("text_primary"))
                    .lineLimit(1)
                    .padding(.horizontal, ResolveValueLayout.trailingInset)
                    .frame(height: theme.size("control_h_sm"))
                    .accessibilityLabel(Text(link.label))
                    .accessibilityValue(Text(displayText))
            }
        }
    }

    private func clearFeedback() {
        showCopied = false
        marked = false
        resetTask?.cancel()
    }

    private func copy() {
        guard isEnabled else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(displayText, forType: .string)
        showCopied = true
        marked = true
        resetTask?.cancel()
        resetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled {
                showCopied = false
            }
        }
    }
}

struct GammaValueButton: View {
    @Environment(\.theme) private var theme
    let value: String
    let accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(value)
        }
        .buttonStyle(GammaValueButtonStyle(theme: theme))
        .help("Click to copy")
        .accessibilityLabel(Text(accessibilityLabel))
        .accessibilityValue(Text(value))
    }
}

private struct GammaValueButtonStyle: ButtonStyle {
    let theme: Theme

    func makeBody(configuration: Configuration) -> some View {
        GammaValueButtonBody(configuration: configuration, theme: theme)
    }
}

private struct GammaValueButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let theme: Theme
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_sm"), style: .continuous)
        let background: Color = configuration.isPressed
            ? theme.color("bg_control_pressed")
            : (hovering ? theme.color("bg_control_hover") : .clear)
        configuration.label
            .font(theme.font(.sizeBase, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(theme.color("text_primary"))
            .lineLimit(1)
            .padding(.horizontal, ResolveValueLayout.trailingInset)
            .frame(height: theme.size("control_h_sm"))
            .background(shape.fill(background))
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}

struct ResolveSmallButtonStyle: ButtonStyle {
    let theme: Theme
    var width: CGFloat? = nil

    func makeBody(configuration: Configuration) -> some View {
        ResolveSmallButtonBody(configuration: configuration, theme: theme, width: width)
    }
}

struct ResolveSmallButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let theme: Theme
    let width: CGFloat?
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_sm"), style: .continuous)
        let background: Color = !isEnabled
            ? theme.color("bg_panel")
            : (configuration.isPressed
                ? theme.color("bg_control_pressed")
                : (hovering ? theme.color("bg_control_hover") : theme.color("bg_control")))
        configuration.label
            .font(theme.font(.sizeSm))
            .foregroundStyle(isEnabled ? theme.color("text_primary") : theme.color("text_disabled"))
            .lineLimit(1)
            .padding(.horizontal, width == nil ? 8 : 0)
            .frame(width: width, height: theme.size("control_h_sm"))
            .background(shape.fill(background))
            .overlay(shape.strokeBorder(theme.color("border_default"), lineWidth: 1))
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}

private struct ResolveCardHeaderView: View {
    @Environment(\.theme) private var theme
    let title: String
    let subtitle: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                titleText
                Spacer(minLength: 8)
                subtitleText
            }
            VStack(alignment: .leading, spacing: 2) {
                titleText
                subtitleText
            }
        }
        .padding(.trailing, 8)
    }

    private var titleText: some View {
        Text(title)
            .font(theme.font(.sizeMd, weight: .semibold))
            .foregroundStyle(theme.color("text_primary"))
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
    }

    private var subtitleText: some View {
        Text(subtitle)
            .font(theme.font(.sizeSm))
            .foregroundStyle(theme.color("text_muted"))
            .lineLimit(1)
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
                .padding(.trailing, ResolveValueLayout.trailingInset)
        }
        .padding(.top, isFirst ? 4 : 6)
        .padding(.bottom, 4)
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

private struct ResolveRowView: View {
    @Environment(\.theme) private var theme
    let row: CalibrationResolveRow
    let isFirst: Bool
    let expanded: Bool
    let toggleExpanded: () -> Void
    let marked: Bool
    let showCopiedInitially: Bool
    let copyBlocked: Bool
    let feedbackRevision: Int
    let onCopied: () -> Void
    @State private var showCopied = false
    @State private var resetTask: Task<Void, Never>?

    private var strong: Bool { row.changed || row.isFlagged }

    private var noteText: String {
        showCopied ? "Copied" : row.defaultText
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                Text(row.control)
                    .font(theme.font(.sizeBase, weight: strong ? .medium : .regular))
                    .foregroundStyle(theme.color(strong ? "text_primary" : "text_muted"))
                    .lineLimit(1)
                if row.isFlagged {
                    FlagChipView(
                        text: row.flagChipText,
                        tooltip: row.flagTooltipText,
                        expanded: expanded,
                        accessibilityLabel: "\(row.control) flag: \(row.flagChipText)",
                        action: toggleExpanded
                    )
                }
                Spacer(minLength: 8)
                Text(noteText)
                    .font(theme.font(.sizeXs, weight: showCopied ? .semibold : .regular))
                    .foregroundStyle(theme.color(showCopied ? "status_pass_text" : "text_muted"))
                    .lineLimit(1)
                Text(marked ? "\u{2713}" : " ")
                    .font(theme.font(.sizeSm, weight: .semibold))
                    .foregroundStyle(theme.color("status_pass_text"))
                    .frame(width: 12, alignment: .center)
                    .accessibilityHidden(true)
                valueView
                    .frame(minWidth: 84, alignment: .trailing)
            }
            if row.isFlagged && expanded {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(row.flags.enumerated()), id: \.offset) { _, flag in
                        Text(flag.text)
                            .font(theme.font(.sizeXs))
                            .foregroundStyle(theme.color("text_secondary"))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 2)
                .padding(.bottom, 1)
            }
        }
        .padding(.top, isFirst ? 4 : 6)
        .padding(.bottom, 4)
        .overlay(alignment: .top) {
            if !isFirst {
                Rectangle().fill(theme.color("border_subtle")).frame(height: 1)
            }
        }
        .onAppear {
            if showCopiedInitially { showCopied = true }
        }
        .onChange(of: row.value) { _, _ in
            clearFeedback()
        }
        .onChange(of: feedbackRevision) { _, _ in
            clearFeedback()
        }
    }

    private func clearFeedback() {
        showCopied = false
        resetTask?.cancel()
    }

    @ViewBuilder
    private var valueView: some View {
        if row.numeric && copyBlocked {
            Text(row.value)
                .font(theme.font(strong ? .sizeVal : .sizeBase, weight: strong ? .semibold : .regular))
                .foregroundStyle(theme.color("text_primary"))
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
                .padding(.horizontal, ResolveValueLayout.trailingInset)
                .frame(height: theme.size("control_h_sm"))
                .accessibilityLabel(Text(row.control))
                .accessibilityValue(Text(row.value))
        } else if row.numeric {
            CopyValueButton(
                value: row.value,
                strong: strong,
                accessibilityLabel: "Copy \(row.control) value",
                action: copy
            )
        } else {
            Text(row.value)
                .font(theme.font(strong ? .sizeVal : .sizeBase, weight: strong ? .semibold : .regular))
                .foregroundStyle(theme.color(strong ? "text_primary" : "text_muted"))
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
                .padding(.horizontal, ResolveValueLayout.trailingInset)
        }
    }

    private func copy() {
        guard !copyBlocked else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(row.copyValue, forType: .string)
        showCopied = true
        onCopied()
        resetTask?.cancel()
        resetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled {
                showCopied = false
            }
        }
    }
}

/// A number that copies its plain value (no leading "+", ASCII "-") with a "Copied" note
/// for 1.5 s and a persistent tick.
struct CopyValueButton: View {
    @Environment(\.theme) private var theme
    let value: String
    let strong: Bool
    let accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(value)
        }
        .buttonStyle(CopyValueButtonStyle(theme: theme, strong: strong))
        .help("Click to copy")
        .accessibilityLabel(Text(accessibilityLabel))
    }
}

private struct CopyValueButtonStyle: ButtonStyle {
    let theme: Theme
    let strong: Bool

    func makeBody(configuration: Configuration) -> some View {
        CopyValueButtonBody(configuration: configuration, theme: theme, strong: strong)
    }
}

private struct CopyValueButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let theme: Theme
    let strong: Bool
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_sm"), style: .continuous)
        let background: Color = configuration.isPressed
            ? theme.color("bg_control_pressed")
            : (hovering ? theme.color("bg_control_hover") : .clear)
        let colorKey = (strong || hovering || configuration.isPressed)
            ? "text_primary"
            : "text_muted"
        configuration.label
            .font(theme.font(strong ? .sizeVal : .sizeBase, weight: strong ? .semibold : .regular))
            .foregroundStyle(theme.color(colorKey))
            .lineLimit(1)
            .padding(.horizontal, ResolveValueLayout.trailingInset)
            .frame(height: theme.size("control_h_sm"))
            .background(shape.fill(background))
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}

struct FlagChipView: View {
    @Environment(\.theme) private var theme
    let text: String
    let tooltip: String
    let expanded: Bool
    let accessibilityLabel: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_xs"), style: .continuous)
        Button(action: action) {
            HStack(spacing: 4) {
                IconView(.warningTriangle, colorKey: "status_warn_text", size: 11)
                Text(text)
                    .font(theme.font(.sizeXs, weight: .semibold))
                    .foregroundStyle(theme.color("status_warn_text"))
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .frame(height: 20)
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
        .help(tooltip)
        .accessibilityLabel(Text(accessibilityLabel))
        .accessibilityAddTraits(expanded ? .isSelected : [])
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
        .padding(.top, 3)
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
    @State private var cardWidth: CGFloat = 0

    private var title: String {
        guard !frames.isEmpty else { return "Roll preview" }
        return "Roll preview (\(frames.count) \(frames.count == 1 ? "frame" : "frames"))"
    }

    private var available: CGFloat {
        max(280, cardWidth - 52)
    }

    private func columnCount(_ available: CGFloat) -> Int {
        let count = frames.count
        if available < 620 || count <= 1 { return 1 }
        if available >= 1040 && count >= 3 && count != 4 { return 3 }
        return 2
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_lg"), style: .continuous)
        let wellShape = RoundedRectangle(cornerRadius: theme.radius("radius_md"), style: .continuous)
        let cols = columnCount(available)
        let colWidth = max(0, (available - CGFloat(max(0, cols - 1)) * 14) / CGFloat(max(1, cols)))
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title)
                    .font(theme.font(.sizeMd, weight: .semibold))
                    .foregroundStyle(theme.color("text_primary"))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("Before  |  After")
                    .font(theme.font(.sizeXs))
                    .foregroundStyle(theme.color("text_muted"))
                    .lineLimit(1)
            }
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
        .padding(.leading, 14)
        .padding(.trailing, 14)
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

// MARK: - Diagnostics

private struct StagesTableView: View {
    @Environment(\.theme) private var theme
    let stages: CalibrationStages

    private var tableHeight: CGFloat {
        CGFloat(32 + 25 * max(1, stages.displayRows.count)) + 4
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_lg"), style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(stages.title)
                    .font(theme.font(.sizeMd, weight: .semibold))
                    .foregroundStyle(theme.color("text_primary"))
                Spacer(minLength: 8)
                Text("\u{0394}E2000 (lower is better)")
                    .font(theme.font(.sizeXs))
                    .foregroundStyle(theme.color("text_muted"))
            }
            Table(stages.displayRows) {
                TableColumn("Stage") { row in
                    cell(row.name, row: row, trailing: false, accentWhenRecommended: true)
                }
                TableColumn("Params") { row in
                    cell(row.params, row: row, trailing: true, accentWhenRecommended: false)
                }
                TableColumn("Patches") { row in
                    cell(row.patches, row: row, trailing: true, accentWhenRecommended: false)
                }
                TableColumn("Mean \u{0394}E") { row in
                    cell(row.meanDE, row: row, trailing: true, accentWhenRecommended: false)
                }
                TableColumn("Held-out \u{0394}E") { row in
                    cell(row.heldOut, row: row, trailing: true, accentWhenRecommended: false)
                }
                TableColumn("Largest error") { row in
                    cell(row.largest, row: row, trailing: true, accentWhenRecommended: false)
                }
                TableColumn("Mark") { row in
                    markCell(row)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .width(min: 120, ideal: 200, max: .infinity)
            }
            .tableStyle(.inset(alternatesRowBackgrounds: true))
            .frame(height: tableHeight)
            if !stages.rule.isEmpty {
                Text(stages.rule)
                    .font(theme.font(.sizeXs))
                    .foregroundStyle(theme.color("text_muted"))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 14)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(theme.color("bg_card")))
    }

    private func cell(
        _ text: String,
        row: CalibrationStageDisplayRow,
        trailing: Bool,
        accentWhenRecommended: Bool
    ) -> some View {
        let colorKey: String
        if row.recommended {
            colorKey = accentWhenRecommended ? "accent_text" : "text_primary"
        } else {
            colorKey = "text_primary"
        }
        return Text(text)
            .font(theme.font(.sizeSm, weight: row.recommended ? .semibold : .regular))
            .foregroundStyle(theme.color(colorKey))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
            .background(row.recommended ? theme.color("accent_subtle_bg") : Color.clear)
            .help(row.tooltip)
    }

    private func markCell(_ row: CalibrationStageDisplayRow) -> some View {
        let colorKey: String
        if row.recommended {
            colorKey = "accent_text"
        } else if row.isUnderdetermined {
            colorKey = "status_warn_text"
        } else if !row.mark.isEmpty {
            colorKey = "text_muted"
        } else {
            colorKey = "text_primary"
        }
        return Text(row.mark)
            .font(theme.font(.sizeSm, weight: row.recommended ? .semibold : .regular))
            .foregroundStyle(theme.color(colorKey))
            .lineLimit(1)
            .help(row.tooltip)
    }
}

private struct PatchGridView: View {
    @Environment(\.theme) private var theme
    let patches: CalibrationPatches
    @State private var cardWidth: CGFloat = 0

    private var columns: Int {
        cardWidth > 0 && cardWidth < 740 ? 4 : 6
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_lg"), style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(patches.title)
                    .font(theme.font(.sizeMd, weight: .semibold))
                    .foregroundStyle(theme.color("text_primary"))
                Spacer(minLength: 8)
                Text(patches.subtitle)
                    .font(theme.font(.sizeXs))
                    .foregroundStyle(theme.color("text_muted"))
                    .lineLimit(1)
            }
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(minimum: 0), spacing: 5, alignment: .top),
                    count: columns
                ),
                alignment: .leading,
                spacing: 5
            ) {
                ForEach(patches.items) { item in
                    PatchSwatchCellView(patch: item)
                }
            }
            if let missing = patches.missingText, !missing.isEmpty {
                Text(missing)
                    .font(theme.font(.size2xs))
                    .foregroundStyle(theme.color("text_muted"))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 14)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(theme.color("bg_card")))
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            cardWidth = width
        }
    }
}

private struct PatchSwatchCellView: View {
    @Environment(\.theme) private var theme
    let patch: CalibrationPatchItem

    private var tokens: [String] { patch.flagTokens }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_xs"), style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 6) {
                swatch
                VStack(alignment: .leading, spacing: 0) {
                    Text(patch.numberLabel)
                        .font(theme.font(.sizeXs, weight: .semibold))
                        .foregroundStyle(theme.color("text_primary"))
                        .lineLimit(1)
                    Text(patch.deText)
                        .font(theme.font(.size2xs))
                        .foregroundStyle(theme.color("text_secondary"))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 5)
            .padding(.trailing, 5)
            .padding(.top, tokens.isEmpty ? 5 : 4)
            Spacer(minLength: 0)
            if !tokens.isEmpty {
                Text(tokens.joined(separator: " "))
                    .font(theme.font(.size2xs, weight: .semibold))
                    .foregroundStyle(theme.color(patch.isMutedFlag ? "text_muted" : "status_warn_text"))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 14)
                    .background(
                        RoundedRectangle(cornerRadius: theme.radius("radius_xs"), style: .continuous)
                            .fill(theme.color(patch.isMutedFlag ? "bg_card" : "status_warn_bg"))
                    )
                    .padding(.horizontal, 3)
                    .padding(.bottom, 3)
            }
        }
        .frame(minWidth: 88, maxWidth: .infinity, minHeight: 50, maxHeight: 50, alignment: .topLeading)
        .background(shape.fill(theme.color("bg_panel")))
        .overlay(shape.strokeBorder(
            theme.color(patch.isWarned ? "status_warn_border" : "border_subtle"),
            lineWidth: 1
        ))
        .help(patch.tooltip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(patch.numberLabel) \(patch.name) \(patch.deText)"))
    }

    @ViewBuilder
    private var swatch: some View {
        let swatchHeight: CGFloat = tokens.isEmpty ? 38 : 24
        Group {
            if let before = patch.before, let target = patch.target, let after = patch.after {
                HStack(spacing: 0) {
                    strip(before)
                    strip(target)
                    strip(after)
                }
            } else {
                theme.color("bg_input")
            }
        }
        .frame(width: 36, height: swatchHeight)
        .overlay(Rectangle().strokeBorder(theme.color("bg_window"), lineWidth: 0.8))
    }

    private func strip(_ colour: CalibrationSwatch) -> some View {
        Color(
            .sRGB,
            red: Double(colour.red) / 255.0,
            green: Double(colour.green) / 255.0,
            blue: Double(colour.blue) / 255.0,
            opacity: 1
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct LightRangeCardView: View {
    @Environment(\.theme) private var theme
    let range: CalibrationLightRange

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_lg"), style: .continuous)
        VStack(alignment: .leading, spacing: 4) {
            Text(range.title)
                .font(theme.font(.sizeMd, weight: .semibold))
                .foregroundStyle(theme.color("text_primary"))
                .lineLimit(1)
            ForEach(Array(range.rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 6) {
                    Text(row.key)
                        .font(theme.font(.sizeSm))
                        .foregroundStyle(theme.color("text_secondary"))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if row.marked {
                        IconView(.warningTriangle, colorKey: "status_warn_text", size: 11)
                    }
                    Text(row.text)
                        .font(theme.font(.sizeSm, weight: row.marked ? .medium : .regular))
                        .foregroundStyle(theme.color(row.marked ? "status_warn_text" : "text_primary"))
                        .multilineTextAlignment(.trailing)
                }
                .padding(.vertical, 1)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 14)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(shape.fill(theme.color("bg_card")))
    }
}

private struct FlagsCardView: View {
    @Environment(\.theme) private var theme
    let card: CalibrationFlagsCard

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_lg"), style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Text(card.title)
                .font(theme.font(.sizeMd, weight: .semibold))
                .foregroundStyle(theme.color("text_primary"))
                .padding(.bottom, 4)
            ForEach(Array(card.rows.enumerated()), id: \.offset) { index, row in
                HStack(alignment: .top, spacing: 7) {
                    IconView(
                        row.onStage ? .warningTriangle : .infoCircle,
                        colorKey: row.onStage ? "status_warn_text" : "status_info_text",
                        size: 12
                    )
                    .padding(.top, 1)
                    Text(row.text)
                        .font(theme.font(.sizeSm))
                        .foregroundStyle(theme.color(row.onStage ? "text_primary" : "text_secondary"))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 6)
                .overlay(alignment: .top) {
                    if index > 0 {
                        Rectangle().fill(theme.color("border_subtle")).frame(height: 1)
                    }
                }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 14)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(shape.fill(theme.color("bg_card")))
    }
}

private struct NotesCardView: View {
    @Environment(\.theme) private var theme
    let notes: CalibrationNotesCard

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_lg"), style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            Text(notes.title)
                .font(theme.font(.sizeMd, weight: .semibold))
                .foregroundStyle(theme.color("text_primary"))
            ForEach(Array(notes.items.enumerated()), id: \.offset) { _, item in
                Text(item)
                    .font(theme.font(.sizeSm))
                    .foregroundStyle(theme.color("text_secondary"))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 14)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(theme.color("bg_card")))
    }
}
