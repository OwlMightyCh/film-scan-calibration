import FilmScanCore
import SwiftUI

/// Screen 01c: Calibration Empty, shown when switching to Calibration with no EXR roll open.
public struct CalibrateEmptyView: View {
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
        let model = state.empty.calibrate
        VStack(spacing: 0) {
            WorkbenchSurfaceView {
                StartEmptyPanelView(width: 420, padding: 28) {
                    VStack(spacing: theme.space("space_2")) {
                        IconView(.calibrate, colorKey: "text_secondary", size: 28)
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
                            chooseRollFolder()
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
            chooseRollFolder()
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanToggleJobLog)) { _ in
            logOpen.toggle()
        }
    }

    private func chooseRollFolder() {
        let start = PathDisplay.expand(settings.library)
        FolderPicker.chooseFolder(title: "Open roll to calibrate", prompt: "Open", startingAt: start) { path in
            send("app.open_roll_folder", ["path": .string(path)])
        }
    }
}

/// Inspector of screen 01c: Recent negative rolls and the camera · scan light footer.
public struct CalibrateEmptyInspectorView: View {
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
        let model = state.empty.calibrate
        InspectorPanelView(pinFooter: true, footerHorizontalPadding: 0) {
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
                    showStatus: true,
                    contextActions: .calibrate,
                    onActivate: { open($0) },
                    onReveal: { reveal($0) },
                    onOpenInCalibration: { open($0) }
                )
            }
        } footer: {
            PinnedInspectorFooterBar(
                settingsLabel: model.settingsLabel,
                onOpenSettings: openSettings
            ) {
                Text(model.footerText ?? "")
                    .font(theme.font(.sizeXs))
                    .foregroundStyle(theme.color(model.footerColor ?? "text_muted"))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(model.footerText ?? "")
                    .accessibilityLabel(Text("Calibration camera and scan light"))
                    .accessibilityValue(Text(model.footerText ?? ""))
            }
        }
    }

    private func open(_ row: RecentRollRow) {
        send("app.open_roll_folder", ["path": .string(row.path)])
    }

    private func reveal(_ row: RecentRollRow) {
        send("app.reveal_in_finder", ["path": .string(row.path)])
    }
}
