import AppKit
import FilmScanCore
import SwiftUI
import UniformTypeIdentifiers

/// Toolbar slot rules: the principal slot keeps the flexible centre space while
/// the workflow rail is hidden so the function switch stays pinned trailing.
public enum ToolbarLayout {
    public static func showsPrincipalSpacer(stepsVisible: Bool) -> Bool { !stepsVisible }
}

public extension Notification.Name {
    static let filmScanPrimaryAction = Notification.Name("FilmScan.primaryAction")
    static let filmScanCancelJob = Notification.Name("FilmScan.cancelJob")
    static let filmScanToggleJobLog = Notification.Name("FilmScan.toggleJobLog")
    static let filmScanZoom = Notification.Name("FilmScan.zoom")
    static let filmScanShowResultsTab = Notification.Name("FilmScan.showResultsTab")
}

/// Applies the appearance preference to `NSApp` (`nil`, `.aqua`, `.darkAqua`).
@MainActor
public enum AppAppearance {
    public static func apply(_ preference: String) {
        switch preference {
        case "light":
            NSApp.appearance = NSAppearance(named: .aqua)
        case "dark":
            NSApp.appearance = NSAppearance(named: .darkAqua)
        default:
            NSApp.appearance = nil
        }
    }
}

/// Finds the main window for sheets, alerts and folder panels.
@MainActor
public enum ActiveWindow {
    public static var main: NSWindow? {
        let windows = NSApp.windows.filter { $0.isVisible && $0.contentView != nil }
        if let window = windows.first(where: { $0.identifier?.rawValue == "main" }) {
            return window
        }
        if let window = windows.first(where: { $0.title == "Film Scan" }) {
            return window
        }
        if let window = NSApp.mainWindow, window.isVisible { return window }
        if let window = NSApp.keyWindow, window.isVisible { return window }
        return windows.first
    }
}

/// Folder pickers backed by `NSOpenPanel.beginSheetModal(for:)`.
@MainActor
public enum FolderPicker {
    public static func chooseFolder(
        title: String,
        prompt: String = "Open",
        startingAt: String? = nil,
        completion: @escaping @MainActor (String) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = prompt
        panel.message = title
        panel.title = title
        if let startingAt, !startingAt.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: startingAt, isDirectory: true)
        }
        if let window = ActiveWindow.main {
            panel.beginSheetModal(for: window) { response in
                guard response == .OK, let url = panel.url else { return }
                let path = url.path
                Task { @MainActor in completion(path) }
            }
        } else if panel.runModal() == .OK, let url = panel.url {
            completion(url.path)
        }
    }
}

/// Extension point for window-modal sheets of the conversion and calibration screens.
@MainActor
public final class SheetRegistry {
    public static let shared = SheetRegistry()

    /// The sheet to present over the main window, or nil when no flow sheet is open.
    public var activeSheet: @MainActor (AppStore) -> AnyView? = { _ in nil }

    public init() {}
}

/// Root view of the main window: unified toolbar, workspace | inspector split, drop target,
/// alert host and sheet host.
public struct AppShellView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openSettings) private var openSettingsAction

    public init() {}

    public var body: some View {
        let theme = Theme.resolved(mode: Theme.Mode.from(colorScheme))
        let state = AppState(store: store)
        let settings = SettingsStore(store: store)
        let header = state.header(convert: store.convertSnapshot, calibrate: store.calibrateSnapshot)
        let workspace = ScreenRouter.workspace(store: store, openSettings: { openSettingsAction() })
        let inspector = ScreenRouter.inspector(store: store, openSettings: { openSettingsAction() })
        let showsInspector = state.screen?.showsInspector ?? true
        let content: AnyView
        if showsInspector {
            content = AnyView(
                WorkspaceSplitView(
                    workspace: workspace,
                    inspector: inspector,
                    persistedWidth: settings.inspectorWidth.map { Int($0.rounded()) },
                    onInspectorWidthChanged: { width in
                        store.send("settings.set", [
                            "values": .object(["inspector_width": .number(Double(width))]),
                        ])
                    }
                )
            )
        } else {
            content = workspace
        }

        return content
            .environment(\.theme, theme)
            .background(theme.color("bg_window"))
            .background(WindowConfigurator())
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    TitleBlockView(
                        title: header.title,
                        subtitle: header.subtitle,
                        compactSubtitle: header.compactSubtitle
                    )
                        .environment(\.theme, theme)
                        .environment(\.colorScheme, colorScheme)
                }
                ToolbarItem(placement: .principal) {
                    if ToolbarLayout.showsPrincipalSpacer(stepsVisible: state.steps.visible) {
                        Color.clear
                            .frame(minWidth: 1, maxWidth: .infinity)
                            .frame(height: 1)
                            .accessibilityHidden(true)
                    } else {
                        WorkflowStepperView(steps: state.steps)
                            .environment(\.theme, theme)
                            .environment(\.colorScheme, colorScheme)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    ModeSwitcherView(
                        activeMode: state.function,
                        locked: state.switchLocked || state.screen == .firstRun,
                        showsLockIcon: state.screen != .firstRun
                    ) { mode in
                        store.send("app.request_mode", ["mode": .string(mode)])
                    }
                    .environment(\.theme, theme)
                    .environment(\.colorScheme, colorScheme)
                }
            }
            .onChange(of: settings.appearance, initial: true) { _, preference in
                AppAppearance.apply(preference)
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard !urls.isEmpty else { return false }
                store.send("app.handle_drop", [
                    "paths": .array(urls.map { .string($0.path) }),
                ])
                return true
            }
            .alert("Film Scan", isPresented: messageBinding(state: state)) {
                Button("OK") { store.send("app.clear_message", [:]) }
            } message: {
                Text(state.message ?? "")
            }
            .sheet(isPresented: sheetBinding) {
                if let view = SheetRegistry.shared.activeSheet(store) {
                    view
                        .environment(\.theme, theme)
                        .environment(\.colorScheme, colorScheme)
                }
            }
    }

    private func messageBinding(state: AppState) -> Binding<Bool> {
        Binding(
            get: { state.message != nil },
            set: { presented in
                if !presented {
                    store.send("app.clear_message", [:])
                }
            }
        )
    }

    private var sheetBinding: Binding<Bool> {
        Binding(
            get: { SheetRegistry.shared.activeSheet(store) != nil },
            set: { _ in }
        )
    }
}
