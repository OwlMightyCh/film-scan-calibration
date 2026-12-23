import AppKit
import SwiftUI

/// Tags the hosting window sRGB, enables full screen without window tabbing, and holds the minimum size.
public struct WindowConfigurator: NSViewRepresentable {
    public init() {}

    public func makeNSView(context: Context) -> NSView {
        WindowAttachmentView()
    }

    public func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class WindowAttachmentView: NSView {
    private var observer: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        guard let window else { return }
        Self.configure(window)
        observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            if let window = self?.window {
                Self.configure(window)
            }
        }
    }

    private static func configure(_ window: NSWindow) {
        window.colorSpace = .sRGB
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 1024, height: 640)
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}
