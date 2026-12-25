import AppKit
import FilmScanCore
import Observation

/// Drives the Dock tile, job notifications and the sleep assertion from the
/// store's app snapshots. The app entry calls `JobLifecycle.shared.attach(store)`.
@MainActor
final class JobLifecycle {
    static let shared = JobLifecycle()

    private var observer = JobObserver()
    private let dock = DockProgressController()
    private let notifications = JobNotificationService()
    private let sleep = SleepAssertionController()

    private weak var store: AppStore?
    private var observationToken = 0
    private var promptHandled = false

    private init() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.quit()
            }
        }
    }

    func attach(_ store: AppStore) {
        if self.store === store { return }
        self.store = store
        observer.reset()
        observationToken += 1
        storeChanged()
        armObservation()
    }

    /// Release the keep-awake assertion and clear the Dock tile (application quit).
    func quit() {
        sleep.end()
        dock.quit()
    }

    // MARK: - Observation

    private func armObservation() {
        guard let store else { return }
        observationToken += 1
        let token = observationToken
        withObservationTracking {
            _ = store.appSnapshot
            _ = store.convertSnapshot
            _ = store.calibrateSnapshot
            _ = store.settings
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.observationToken == token else { return }
                self.storeChanged()
                self.armObservation()
            }
        }
    }

    private func storeChanged() {
        guard let store else { return }
        let events = observer.feed(
            app: store.appSnapshot,
            convert: store.convertSnapshot,
            calibrate: store.calibrateSnapshot
        )
        for event in events {
            switch event {
            case .started(_):
                sleep.begin()
                promptNotificationsIfNeeded()
            case .progress(_, let progress):
                dock.show(progress)
            case .ended(let kind, let outcome, let facts):
                sleep.end()
                dock.jobEnded(outcome: outcome)
                notifications.post(kind: kind, outcome: outcome, facts: facts)
            }
        }
    }

    private func promptNotificationsIfNeeded() {
        guard !promptHandled, let store else { return }
        if store.settings["notification_prompted"]?.bool == true {
            promptHandled = true
            return
        }
        promptHandled = true
        notifications.requestAuthorizationIfNeeded { [weak self] in
            self?.store?.send(
                "settings.set",
                ["values": .object(["notification_prompted": .bool(true)])]
            )
        }
    }
}
