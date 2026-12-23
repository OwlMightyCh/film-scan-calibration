import FilmScanCore
import SwiftUI

/// The workbench surface behind Start, the empty screens and First Run: `bg_panel`, centred content.
public struct WorkbenchSurfaceView<Content: View>: View {
    @Environment(\.theme) private var theme
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        GeometryReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                content
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: proxy.size.height)
            }
        }
        .background(theme.color("bg_panel"))
    }
}

/// Centred card panel on the workbench surface (`StartEmptyPanel`).
public struct StartEmptyPanelView<Content: View>: View {
    @Environment(\.theme) private var theme
    private let width: CGFloat
    private let padding: CGFloat
    private let content: Content

    public init(width: CGFloat = 420, padding: CGFloat = 28, @ViewBuilder content: () -> Content) {
        self.width = width
        self.padding = padding
        self.content = content()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_lg"), style: .continuous)
        content
            .padding(padding)
            .frame(width: width)
            .background(shape.fill(theme.color("bg_card")))
            .overlay(shape.strokeBorder(theme.color("border_subtle"), lineWidth: 1))
    }
}

/// One function card of the shared Start screen.
public struct StartFunctionCardView: View {
    @Environment(\.theme) private var theme
    private let card: StartCard
    private let action: () -> Void

    public init(card: StartCard, action: @escaping () -> Void) {
        self.card = card
        self.action = action
    }

    private var icon: FilmScanIcon {
        switch card.icon {
        case "calibrate": return .calibrate
        case "chart_grid": return .chartGrid
        case "roi": return .roi
        default: return .convert
        }
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_lg"), style: .continuous)
        VStack(alignment: .leading, spacing: theme.space("space_3")) {
            HStack(spacing: theme.space("space_2")) {
                IconView(icon, colorKey: card.primary ? "text_primary" : "text_secondary", size: 16)
                Text(card.title)
                    .font(theme.font(.sizeMd, weight: .semibold))
                    .foregroundStyle(theme.color("text_primary"))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(card.tag)
                    .font(theme.font(.sizeXs, weight: .medium))
                    .foregroundStyle(theme.color("text_muted"))
                    .lineLimit(1)
            }
            VStack(alignment: .leading, spacing: 6) {
                specRow(label: "In", value: card.inText)
                specRow(label: "Out", value: card.outText)
            }
            Spacer(minLength: 0)
            button
        }
        .padding(.horizontal, theme.space("space_5"))
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(shape.fill(theme.color("bg_card")))
        .overlay(shape.strokeBorder(theme.color("border_subtle"), lineWidth: 1))
    }

    private func specRow(label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: theme.space("space_2")) {
            Text(label)
                .font(theme.font(.sizeXs, weight: .medium))
                .foregroundStyle(theme.color("text_muted"))
                .frame(width: 26, alignment: .leading)
            Text(value)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_primary"))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var button: some View {
        let label = HStack(spacing: 6) {
            IconView(.folder, size: 14)
            Text(card.buttonLabel)
                .font(theme.font(.sizeBase, weight: .medium))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        if card.primary {
            Button(action: action) { label }
                .buttonStyle(FilmScanPrimaryButtonStyle(theme: theme, height: 34, expand: true))
                .help(card.tooltip)
                .accessibilityLabel(Text(card.accessibleName))
        } else {
            Button(action: action) { label }
                .buttonStyle(FilmScanSecondaryButtonStyle(theme: theme, height: 34, expand: true))
                .help(card.tooltip)
                .accessibilityLabel(Text(card.accessibleName))
        }
    }
}

/// Screen 01: shared Start with the two function cards and the rollout shortcut hint.
public struct StartView: View {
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
        let model = state.start
        VStack(spacing: 0) {
            WorkbenchSurfaceView {
                VStack(spacing: 0) {
                    AppIconView(size: 44)
                    Spacer().frame(height: 10)
                    Text(model.title)
                        .font(theme.font(.sizeHeading, weight: .semibold))
                        .foregroundStyle(theme.color("text_primary"))
                    Spacer().frame(height: 20)
                    if !model.cards.isEmpty {
                        HStack(alignment: .top, spacing: theme.space("space_4")) {
                            ForEach(Array(model.cards.enumerated()), id: \.offset) { _, card in
                                StartFunctionCardView(card: card) {
                                    perform(card.action)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: 744)
                .padding(.horizontal, theme.space("space_6"))
                .padding(.vertical, theme.space("space_6"))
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
            openScanFolder()
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanToggleJobLog)) { _ in
            logOpen.toggle()
        }
    }

    private func perform(_ action: String) {
        if action == "open_roll" {
            openRollFolder()
        } else {
            openScanFolder()
        }
    }

    private func openScanFolder() {
        let start = settings.lastScanFolder.map { PathDisplay.expand($0) } ?? FileManager.default.homeDirectoryForCurrentUser.path
        FolderPicker.chooseFolder(title: "Open scan folder", prompt: "Open", startingAt: start) { path in
            send("app.open_scan_folder", ["path": .string(path)])
        }
    }

    private func openRollFolder() {
        let start = PathDisplay.expand(settings.library)
        FolderPicker.chooseFolder(title: "Open roll to calibrate", prompt: "Open", startingAt: start) { path in
            send("app.open_roll_folder", ["path": .string(path)])
        }
    }
}

/// Inspector of screen 01: Recent rolls and the pinned library footer.
public struct StartInspectorView: View {
    @Environment(\.theme) private var theme
    private let state: AppState
    private let settings: SettingsStore
    private let send: (String, [String: JSONValue]) -> Void
    private let openSettings: () -> Void

    public init(
        state: AppState,
        settings: SettingsStore,
        send: @escaping (String, [String: JSONValue]) -> Void,
        openSettings: @escaping () -> Void
    ) {
        self.state = state
        self.settings = settings
        self.send = send
        self.openSettings = openSettings
    }

    public var body: some View {
        let model = state.start
        InspectorPanelView(pinFooter: true, footerHorizontalPadding: 0) {
            InspectorSectionView(
                title: "Recent rolls",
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
                    contextActions: .start,
                    onActivate: { row in
                        if row.isReversal {
                            reveal(row)
                        } else {
                            send("app.open_roll_folder", ["path": .string(row.path)])
                        }
                    },
                    onReveal: { reveal($0) },
                    onOpenInCalibration: { send("app.open_roll_folder", ["path": .string($0.path)]) }
                )
            }
        } footer: {
            PinnedInspectorFooterBar(
                settingsLabel: model.settingsLabel,
                onOpenSettings: openSettings
            ) {
                Text(PathDisplay.abbreviate(model.library))
                    .font(theme.font(.sizeXs))
                    .foregroundStyle(theme.color("text_muted"))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(model.library)
                    .accessibilityLabel(Text("Library folder"))
                    .accessibilityValue(Text(model.library))
            }
        }
    }

    private func reveal(_ row: RecentRollRow) {
        send("app.reveal_in_finder", ["path": .string(row.path)])
    }
}
