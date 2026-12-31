import AppKit
import FilmScanCore
import UserNotifications

/// User notifications for finished jobs: authorization is requested once on the
/// first run, and notices are posted only while the app is not frontmost.
@MainActor
final class JobNotificationService: NSObject {
    private var center: UNUserNotificationCenter?

    /// `UNUserNotificationCenter` requires an app bundle with a bundle identifier.
    static var isBundledApp: Bool {
        Bundle.main.bundleIdentifier != nil
            && Bundle.main.bundleURL.pathExtension == "app"
    }

    /// Ask for notification permission once; `markPrompted` persists the flag.
    func requestAuthorizationIfNeeded(markPrompted: @escaping @MainActor () -> Void) {
        guard Self.isBundledApp else { return }
        let center = configuredCenter()
        markPrompted()
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Post the completion, failure or cancellation notice for a job that ended
    /// while Film Scan is in the background.
    func post(kind: JobKind, outcome: JobOutcome, facts: JobFacts) {
        guard Self.isBundledApp, !NSApplication.shared.isActive else { return }
        let center = configuredCenter()
        let (title, body) = Self.copy(kind: kind, outcome: outcome, facts: facts)
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        center.add(request)
    }

    static func copy(
        kind: JobKind,
        outcome: JobOutcome,
        facts: JobFacts
    ) -> (title: String, body: String) {
        let roll = facts.rollName.isEmpty ? "Roll" : facts.rollName
        switch (kind, outcome) {
        case (.conversion, .done):
            let frames = facts.frameCount ?? 0
            return (
                "Conversion complete",
                "\(roll) · \(frames) frames written."
            )
        case (.conversion, .failed):
            return ("Conversion failed", "\(roll) · Output unchanged.")
        case (.conversion, .cancelled):
            return ("Conversion cancelled", "\(roll) · Output unchanged.")
        case (.calibration, .done):
            let stock = facts.stockName ?? ""
            return (
                "Calibration complete",
                "\(roll) · \(stock) ready in Results."
            )
        case (.calibration, .failed):
            let step = facts.failedStep ?? 1
            return (
                "Calibration failed",
                "\(roll) · Stopped at step \(step)."
            )
        case (.calibration, .cancelled):
            return ("Calibration cancelled", "\(roll) · Results unchanged.")
        }
    }

    private func configuredCenter() -> UNUserNotificationCenter {
        if let center { return center }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        self.center = center
        return center
    }
}

extension JobNotificationService: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            completionHandler()
        }
    }
}
