import AppKit
import FilmScanCore
import FilmScanUI
import SwiftUI

/// Menu bar commands: Film Scan, File, View, Job and Help.
/// Enabled and checked states come from the app snapshot's `actions`.
public struct FilmScanCommands: Commands {
    private let store: AppStore
    @Environment(\.openWindow) private var openWindow

    public init(store: AppStore) {
        self.store = store
    }

    public var body: some Commands {
        let state = AppState(store: store)
        let menu = state.menu(calibrate: store.calibrateSnapshot)
        let settings = SettingsStore(store: store)

        CommandGroup(replacing: .appInfo) {
            Button("About Film Scan") {
                openWindow(id: "about")
                NSApp.activate(ignoringOtherApps: true)
            }
        }

        CommandGroup(replacing: .newItem) {
            Button("Open Raw Scan Folder…") {
                openScanFolder()
            }
            .keyboardShortcut("o", modifiers: [.command])
            .disabled(!menu.openScan)

            Button("Open EXR Roll for Calibration…") {
                openRollFolder()
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(!menu.openRoll)

            Menu("Open Recent") {
                ForEach(Array(state.recentMenu.enumerated()), id: \.offset) { _, item in
                    recentItem(item)
                }
            }
            .disabled(!menu.recentMenu)

            Divider()

            Button("Reveal Active Roll in Finder") {
                store.send("app.reveal_active_roll", [:])
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!menu.revealActiveRoll)
        }

        CommandGroup(replacing: .toolbar) {
            Button("Resolve Values") {
                NotificationCenter.default.post(
                    name: .filmScanShowResultsTab,
                    object: nil,
                    userInfo: ["tab": 0]
                )
            }
            .keyboardShortcut("1", modifiers: [.command])
            .disabled(!menu.resolveValues)

            Button("Diagnostics") {
                NotificationCenter.default.post(
                    name: .filmScanShowResultsTab,
                    object: nil,
                    userInfo: ["tab": 1]
                )
            }
            .keyboardShortcut("2", modifiers: [.command])
            .disabled(!menu.diagnostics)

            Divider()

            Button("Zoom In") {
                NotificationCenter.default.post(name: .filmScanZoom, object: "in")
            }
            .keyboardShortcut("=", modifiers: [.command])
            .disabled(!menu.zoomIn)

            Button("Zoom Out") {
                NotificationCenter.default.post(name: .filmScanZoom, object: "out")
            }
            .keyboardShortcut("-", modifiers: [.command])
            .disabled(!menu.zoomOut)

            Button("Fit to Window") {
                NotificationCenter.default.post(name: .filmScanZoom, object: "fit")
            }
            .keyboardShortcut("0", modifiers: [.command])
            .disabled(!menu.zoomFit)

            Button("Actual Size") {
                NotificationCenter.default.post(name: .filmScanZoom, object: "actual")
            }
            .keyboardShortcut("9", modifiers: [.command])
            .disabled(!menu.zoomActual)

            Divider()

            Button("Toggle Job Log") {
                NotificationCenter.default.post(name: .filmScanToggleJobLog, object: nil)
            }
            .keyboardShortcut("l", modifiers: [.command])
            .disabled(!menu.toggleJobLog)

            Divider()

            Menu("Appearance") {
                Picker("Appearance", selection: Binding(
                    get: { settings.appearance },
                    set: { value in
                        AppAppearance.apply(value)
                        store.send("settings.set", [
                            "values": .object(["appearance": .string(value)]),
                        ])
                    }
                )) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            .disabled(!menu.appearanceEnabled)
        }

        CommandMenu("Job") {
            Button("Start / Continue") {
                NotificationCenter.default.post(name: .filmScanPrimaryAction, object: nil)
            }
            .keyboardShortcut(.return, modifiers: [.command])
            .disabled(!menu.startContinue)

            Button("Cancel Running Job") {
                store.send("app.request_cancel", [:])
            }
            .keyboardShortcut(".", modifiers: [.command])
            .disabled(!menu.cancelJob)

            Divider()

            Button("Start Screen") {
                store.send("app.request_start", [:])
            }
            .keyboardShortcut("0", modifiers: [.command, .option])
            .disabled(!menu.startScreen)

            Toggle("Switch to Conversion", isOn: Binding(
                get: { menu.conversionChecked },
                set: { newValue in
                    if newValue { store.send("app.request_mode", ["mode": .string("convert")]) }
                }
            ))
            .keyboardShortcut("1", modifiers: [.command, .option])
            .disabled(!menu.switchToConversion)

            Toggle("Switch to Calibration", isOn: Binding(
                get: { menu.calibrationChecked },
                set: { newValue in
                    if newValue { store.send("app.request_mode", ["mode": .string("calibrate")]) }
                }
            ))
            .keyboardShortcut("2", modifiers: [.command, .option])
            .disabled(!menu.switchToCalibration)
        }

        CommandGroup(replacing: .help) {
            Button("Open Full HTML Report") {
                store.send("calibrate.open_report", [:])
            }
            .disabled(!menu.openHTMLReport)
        }
    }

    @ViewBuilder
    private func recentItem(_ item: RecentMenuItem) -> some View {
        switch item.kind {
        case "separator":
            Divider()
        case "header":
            Button(item.label) {}
                .disabled(true)
        case "disabled":
            Button(item.label) {}
                .disabled(true)
        case "item":
            Button(item.label) {
                performRecent(item)
            }
        default:
            EmptyView()
        }
    }

    private func performRecent(_ item: RecentMenuItem) {
        switch item.action {
        case "open_scan":
            if let path = item.path {
                store.send("app.open_scan_folder", ["path": .string(path)])
            }
        case "open_roll":
            if let path = item.path {
                store.send("app.open_roll_folder", ["path": .string(path)])
            }
        case "clear_history":
            store.send("app.clear_history", [:])
        default:
            break
        }
    }

    private func openScanFolder() {
        let settings = SettingsStore(store: store)
        let start = settings.lastScanFolder.map { PathDisplay.expand($0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.path
        FolderPicker.chooseFolder(title: "Open Scan Folder", prompt: "Open", startingAt: start) { path in
            store.send("app.open_scan_folder", ["path": .string(path)])
        }
    }

    private func openRollFolder() {
        let settings = SettingsStore(store: store)
        let start = PathDisplay.expand(settings.library)
        FolderPicker.chooseFolder(title: "Open Roll for Calibration", prompt: "Open", startingAt: start) { path in
            store.send("app.open_roll_folder", ["path": .string(path)])
        }
    }
}
