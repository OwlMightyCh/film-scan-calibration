import AppKit
import FilmScanCore

/// Custom Dock tile content view: the app icon with a 12 pt progress bar
/// inset 8 pt from the bottom and sides.
@MainActor
private final class DockTileView: NSView {
    static let barHeight: CGFloat = 12
    static let inset: CGFloat = 8

    let imageView = NSImageView()
    let indicator = NSProgressIndicator()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        imageView.image = NSApp.applicationIconImage
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.frame = bounds
        imageView.autoresizingMask = [.width, .height]
        addSubview(imageView)

        indicator.style = .bar
        indicator.controlSize = .small
        indicator.minValue = 0
        indicator.maxValue = 1
        indicator.doubleValue = 0
        indicator.isDisplayedWhenStopped = true
        indicator.usesThreadedAnimation = true
        indicator.frame = indicatorFrame()
        indicator.autoresizingMask = [.width, .minYMargin]
        addSubview(indicator)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    private func indicatorFrame() -> NSRect {
        let width = max(bounds.width - 2 * Self.inset, 0)
        return NSRect(
            x: Self.inset,
            y: Self.inset,
            width: width,
            height: Self.barHeight
        )
    }
}

/// Drives the Dock tile progress bar, the failure badge and the attention bounce.
@MainActor
final class DockProgressController {
    private static let minimumDisplayInterval: TimeInterval = 0.25

    private var tileView: DockTileView?
    private var lastDisplay: TimeInterval = 0
    private var pendingDisplay: DispatchWorkItem?
    private var indicatorIndeterminate = false

    init() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.clearBadge()
            }
        }
    }

    func show(_ progress: JobProgress) {
        let view = tileView ?? makeTileView()
        tileView = view
        if NSApp.dockTile.badgeLabel != nil {
            NSApp.dockTile.badgeLabel = nil
        }
        switch progress {
        case .indeterminate:
            if !indicatorIndeterminate {
                view.indicator.isIndeterminate = true
                view.indicator.startAnimation(nil)
                indicatorIndeterminate = true
            }
        case .determinate(let completed, let total):
            if indicatorIndeterminate {
                view.indicator.stopAnimation(nil)
                indicatorIndeterminate = false
            }
            view.indicator.isIndeterminate = false
            let bound = max(total, 1)
            view.indicator.minValue = 0
            view.indicator.maxValue = Double(bound)
            view.indicator.doubleValue = Double(max(0, min(completed, bound)))
        }
        if NSApp.dockTile.contentView !== view {
            NSApp.dockTile.contentView = view
        }
        requestDisplay()
    }

    /// Clear the tile for the job outcome and request attention when backgrounded.
    func jobEnded(outcome: JobOutcome) {
        removeProgress()
        switch outcome {
        case .done:
            if !NSApp.isActive {
                NSApp.requestUserAttention(.informationalRequest)
            }
        case .failed:
            if !NSApp.isActive {
                NSApp.dockTile.badgeLabel = "!"
                NSApp.dockTile.display()
                NSApp.requestUserAttention(.criticalRequest)
            }
        case .cancelled:
            clearBadge()
        }
    }

    /// Clear progress and badge unconditionally (application quit).
    func quit() {
        pendingDisplay?.cancel()
        pendingDisplay = nil
        indicatorIndeterminate = false
        tileView = nil
        if NSApp.dockTile.contentView != nil {
            NSApp.dockTile.contentView = nil
        }
        if NSApp.dockTile.badgeLabel != nil {
            NSApp.dockTile.badgeLabel = nil
        }
        displayNow()
    }

    // MARK: - Tile helpers

    private func makeTileView() -> DockTileView {
        var size = NSApp.applicationIconImage?.size ?? .zero
        if size.width <= 0 || size.height <= 0 {
            size = NSSize(width: 128, height: 128)
        }
        return DockTileView(frame: NSRect(origin: .zero, size: size))
    }

    private func removeProgress() {
        pendingDisplay?.cancel()
        pendingDisplay = nil
        indicatorIndeterminate = false
        tileView = nil
        if NSApp.dockTile.contentView != nil {
            NSApp.dockTile.contentView = nil
        }
        displayNow()
    }

    private func clearBadge() {
        guard NSApp.dockTile.badgeLabel != nil else { return }
        NSApp.dockTile.badgeLabel = nil
        NSApp.dockTile.display()
    }

    // MARK: - Throttled display (at most 4 Hz)

    private func requestDisplay() {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastDisplay
        if elapsed >= Self.minimumDisplayInterval {
            displayNow()
            return
        }
        guard pendingDisplay == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.pendingDisplay = nil
                self?.displayNow()
            }
        }
        pendingDisplay = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + (Self.minimumDisplayInterval - elapsed),
            execute: work
        )
    }

    private func displayNow() {
        pendingDisplay?.cancel()
        pendingDisplay = nil
        lastDisplay = ProcessInfo.processInfo.systemUptime
        NSApp.dockTile.display()
    }
}
