import AppKit
import Combine
import Darwin
import FilmScanCore
import FilmScanUI

/// Application delegate: quit confirmation while a job runs, dock badge clearing on activation,
/// and the service-event handlers for `reveal`, `quit` and `clipboard`.
@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    public static weak var shared: AppDelegate?

    public weak var store: AppStore?

    private var terminationPending = false
    private var terminatedByService = false
    private var alertPresent: NSAlert?
    private var signalSource: DispatchSourceSignal?

    public override init() {
        super.init()
    }

    public func attach(store: AppStore) {
        self.store = store
        Self.shared = self
    }

    // MARK: - Service events

    /// Entry point for `ServiceEvent.other` events from `AppStore`: returns true when handled.
    @MainActor
    @discardableResult
    public static func handleServiceEvent(name: String, payload: JSONValue) -> Bool {
        switch name {
        case "reveal":
            if let path = payload["path"]?.string, !path.isEmpty {
                revealInFinder(path: path)
            }
            return true
        case "quit":
            serviceDidEmitQuit()
            return true
        case "clipboard":
            if let text = payload["text"]?.string {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
            }
            return true
        default:
            return false
        }
    }

    /// Opens Finder with the item selected.
    @MainActor
    public static func revealInFinder(path: String) {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @MainActor
    private static func serviceDidEmitQuit() {
        shared?.serviceDidEmitQuit()
    }

    private func serviceDidEmitQuit() {
        if terminationPending {
            terminationPending = false
            terminatedByService = true
            NSApp.reply(toApplicationShouldTerminate: true)
        } else {
            terminatedByService = true
            NSApp.terminate(nil)
        }
    }

    // MARK: - NSApplicationDelegate

    public func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        NSWindow.allowsAutomaticWindowTabbing = false
        if Bundle.main.bundleURL.pathExtension != "app",
           let icon = FilmScanIcon.appIconImage() {
            NSApp.applicationIconImage = icon
        }
        installTerminationSignalHandler()
    }

    private func installTerminationSignalHandler() {
        guard signalSource == nil else { return }
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in
            self?.store?.shutdown()
            exit(0)
        }
        source.resume()
        signalSource = source
    }

    public func applicationDidBecomeActive(_ notification: Notification) {
        NSApp.dockTile.badgeLabel = nil
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminatedByService {
            return .terminateNow
        }
        guard let store else { return .terminateNow }
        let state = AppState(store: store)
        if state.canQuit && !state.quit.active {
            store.shutdown()
            return .terminateNow
        }
        if alertPresent != nil {
            return .terminateCancel
        }
        let info = state.quit
        terminationPending = true
        let window = ActiveWindow.main
        if window == nil {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = info.alertTitle
            alert.informativeText = info.alertBody
            alert.addButton(withTitle: QuitActiveJobAlert.keepRunningTitle)
            alert.addButton(withTitle: QuitActiveJobAlert.cancelAndQuitTitle)
            let response = alert.runModal()
            if response == .alertSecondButtonReturn {
                store.send("app.cancel_job_and_quit", [:])
                return .terminateLater
            }
            terminationPending = false
            return .terminateCancel
        }
        QuitActiveJobAlert.present(on: window, info: info) { [weak self] cancelAndQuit in
            guard let self else { return }
            if cancelAndQuit {
                self.store?.send("app.cancel_job_and_quit", [:])
            } else {
                self.terminationPending = false
                NSApp.reply(toApplicationShouldTerminate: false)
            }
        }
        return .terminateLater
    }

    public func applicationWillTerminate(_ notification: Notification) {
        store?.shutdown()
    }
}
