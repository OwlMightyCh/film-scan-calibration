import FilmScanCore
import SwiftUI

/// Screen 01b: Conversion Empty, shown when switching to Conversion with no raw scan open.
public struct ConvertEmptyView: View {
    @Environment(\.theme) private var theme
    private let state: AppState
    private let settings: SettingsStore
    private let logLines: [String]
    private let send: (String, [String: JSONValue]) -> Void
    @State private var logOpen = false

    public init(
        state: AppState,
        settings: SettingsStore,
        logLines: [String] = [],
        send: @escaping (String, [String: JSONValue]) -> Void
    ) {
        self.state = state
        self.settings = settings
        self.logLines = logLines
        self.send = send
    }

    public var body: some View {
        let model = state.empty.convert
        VStack(spacing: 0) {
            WorkbenchSurfaceView {
                StartEmptyPanelView(width: 420, padding: 28) {
                    VStack(spacing: theme.space("space_2")) {
                        IconView(.convert, colorKey: "text_secondary", size: 28)
                        Text(model.heading)
                            .font(theme.font(.sizeTitle, weight: .semibold))
                            .foregroundStyle(theme.color("text_primary"))
                            .multilineTextAlignment(.center)
                        Text(model.body)
                            .font(theme.font(.sizeBase))
                            .foregroundStyle(theme.color("text_secondary"))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        Color.clear.frame(height: 10)
                        Button {
                            chooseScanFolder()
                        } label: {
                            HStack(spacing: 6) {
                                IconView(.folder, size: 14)
                                Text(model.buttonLabel)
                                    .font(theme.font(.sizeBase, weight: .medium))
                            }
                        }
                        .buttonStyle(FilmScanPrimaryButtonStyle(theme: theme, height: 34))
                        .help(model.buttonTooltip)
                        .accessibilityLabel(Text(model.buttonName))
                    }
                }
            }
            if LogDrawerRules.showsStrip(hasBottomBar: true, isOpen: logOpen) {
                LogDrawerView(lines: logLines, isOpen: $logOpen, title: "Job log")
            }
            BottomCanvasBarView {
                BottomBarLogButton(isOpen: logOpen) { logOpen.toggle() }
            } trailing: {
                BottomBarHint(model.hint)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanPrimaryAction)) { _ in
            chooseScanFolder()
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanToggleJobLog)) { _ in
            logOpen.toggle()
        }
    }

    private func chooseScanFolder() {
        let start = settings.lastScanFolder.map { PathDisplay.expand($0) } ?? FileManager.default.homeDirectoryForCurrentUser.path
        FolderPicker.chooseFolder(title: "Open scan folder", prompt: "Open", startingAt: start) { path in
            send("app.open_scan_folder", ["path": .string(path)])
        }
    }
}

/// Inspector of screen 01b: Last raw scan folder and Recent conversions.
public struct ConvertEmptyInspectorView: View {
    @Environment(\.theme) private var theme
    private let state: AppState
    private let send: (String, [String: JSONValue]) -> Void
    private let openSettings: () -> Void

    public init(
        state: AppState,
        send: @escaping (String, [String: JSONValue]) -> Void,
        openSettings: @escaping () -> Void
    ) {
        self.state = state
        self.send = send
        self.openSettings = openSettings
    }

    public var body: some View {
        let model = state.empty.convert
        InspectorPanelView(pinFooter: true, footerHorizontalPadding: 0) {
            VStack(spacing: 0) {
                if let lastRaw = model.lastRaw, lastRaw.visible {
                    InspectorSectionView(
                        title: "Last raw scan folder",
                        right: {
                            GhostIconButton(
                                "Open",
                                help: "Open the last raw scan folder",
                                accessibilityLabel: "Open last raw scan folder",
                                action: { send("app.open_last_scan_folder", [:]) }
                            )
                        }
                    ) {
                        ElidedPathView(path: lastRaw.path, surface: .card)
                    }
                }
                InspectorSectionView(
                    title: model.recentTitle,
                    last: true,
                    right: {
                        if model.recent.clearVisible {
                            GhostIconButton(
                                "Clear",
                                help: "Clear recent history. Files on disk are not changed.",
                                accessibilityLabel: "Clear recent history",
                                action: { send("app.clear_history", [:]) }
                            )
                        }
                    }
                ) {
                    RecentRollsListView(
                        recent: model.recent,
                        showStatus: false,
                        contextActions: .convert,
                        onActivate: { reveal($0) },
                        onReveal: { reveal($0) },
                        onOpenInCalibration: { send("app.open_roll_folder", ["path": .string($0.path)]) }
                    )
                }
            }
        } footer: {
            PinnedInspectorFooterBar(
                settingsLabel: model.settingsLabel,
                onOpenSettings: openSettings
            ) {
                Text(model.footerWorkers ?? "")
                    .font(theme.font(.sizeXs))
                    .foregroundStyle(theme.color("text_muted"))
                    .lineLimit(1)
            }
        }
    }

    private func reveal(_ row: RecentRollRow) {
        send("app.reveal_in_finder", ["path": .string(row.path)])
    }
}
