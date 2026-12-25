import AppKit
import FilmScanCore
import FilmScanUI
import SwiftUI

@main
struct FilmScanApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = AppStore()

    init() {
        let arguments = CommandLine.arguments
        MainActor.assumeIsolated {
            ConversionRouter.install()
            CalibrationRouter.install()
            SheetRouter.install()
            if let outputDirectory = Shots.outputDirectory(from: arguments) {
                Shots.run(outputDirectory: outputDirectory)
            }
            NSWindow.allowsAutomaticWindowTabbing = false
        }
        if Shots.outputDirectory(from: arguments) != nil {
            exit(0)
        }
    }

    var body: some Scene {
        Window("Film Scan", id: "main") {
            AppShellView()
                .environment(store)
                .frame(minWidth: 1024, minHeight: 640)
                .task {
                    appDelegate.attach(store: store)
                    store.serviceEventHandler = { name, payload in
                        AppDelegate.handleServiceEvent(name: name, payload: payload)
                    }
                    JobLifecycle.shared.attach(store)
                    store.start()
                }
                .onReceive(
                    NotificationCenter.default.publisher(
                        for: NSApplication.willTerminateNotification
                    )
                ) { _ in
                    store.shutdown()
                }
        }
        .defaultSize(width: 1440, height: 900)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            FilmScanCommands(store: store)
        }

        Settings {
            SettingsView(store: store)
                .frame(width: 480)
                .fixedSize(horizontal: false, vertical: true)
        }

        Window("About Film Scan", id: "about") {
            AboutWindowView()
                .environment(store)
        }
        .defaultSize(width: 360, height: 260)
        .windowResizability(.contentSize)
    }
}

private struct AboutWindowView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        AboutView(version: FilmScanInfo.version, build: store.build)
    }
}
