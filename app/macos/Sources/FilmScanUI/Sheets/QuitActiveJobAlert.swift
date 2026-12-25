import AppKit
import FilmScanCore

/// Screen 12c: NSAlert warning sheet shown when quitting while a job is running.
public enum QuitActiveJobAlert {
    public static let keepRunningTitle = "Keep running"
    public static let cancelAndQuitTitle = "Cancel job and quit"

    /// Presents the sheet on `window`. `completion` receives true when the user chose
    /// "Cancel job and quit" and false for "Keep running".
    @MainActor
    public static func present(
        on window: NSWindow?,
        info: QuitInfo,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        let alert = NSAlert()
        if let icon = FilmScanIcon.appIconImage() {
            alert.icon = icon
        }
        alert.alertStyle = .warning
        alert.messageText = info.alertTitle
        alert.informativeText = info.alertBody
        alert.addButton(withTitle: keepRunningTitle)
        alert.addButton(withTitle: cancelAndQuitTitle)
        if alert.buttons.count > 1 {
            alert.buttons[1].hasDestructiveAction = true
        }
        if let window, window.isVisible {
            alert.beginSheetModal(for: window) { response in
                let quit = response == .alertSecondButtonReturn
                Task { @MainActor in completion(quit) }
            }
        } else {
            let response = alert.runModal()
            completion(response == .alertSecondButtonReturn)
        }
    }
}
