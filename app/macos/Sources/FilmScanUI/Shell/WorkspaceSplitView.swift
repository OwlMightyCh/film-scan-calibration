import AppKit
import FilmScanCore
import SwiftUI

/// Workspace | Inspector split backed by an AppKit `NSSplitView` (1 pt hairline
/// divider, workspace min 640 pt, inspector 280...420 pt, width persisted on drag).
public struct WorkspaceSplitView: NSViewControllerRepresentable {
    private let workspace: AnyView
    private let inspector: AnyView
    private let persistedWidth: Int?
    private let onInspectorWidthChanged: (Int) -> Void
    @Environment(\.theme) private var theme

    public init(
        workspace: AnyView,
        inspector: AnyView,
        persistedWidth: Int? = nil,
        onInspectorWidthChanged: @escaping (Int) -> Void = { _ in }
    ) {
        self.workspace = workspace
        self.inspector = inspector
        self.persistedWidth = persistedWidth
        self.onInspectorWidthChanged = onInspectorWidthChanged
    }

    public func makeNSViewController(context: Context) -> WorkspaceSplitController {
        let controller = WorkspaceSplitController()
        controller.configure(
            workspace: workspace,
            inspector: inspector,
            theme: theme,
            persistedWidth: persistedWidth,
            onWidthChanged: onInspectorWidthChanged
        )
        return controller
    }

    public func updateNSViewController(_ controller: WorkspaceSplitController, context: Context) {
        controller.configure(
            workspace: workspace,
            inspector: inspector,
            theme: theme,
            persistedWidth: persistedWidth,
            onWidthChanged: onInspectorWidthChanged
        )
    }
}

private final class TokenSplitView: NSSplitView {
    var tokenDividerColor: NSColor = .separatorColor

    override var dividerThickness: CGFloat { 1 }

    override func drawDivider(in rect: NSRect) {
        tokenDividerColor.setFill()
        rect.fill()
    }
}

@MainActor
public final class WorkspaceSplitController: NSViewController, NSSplitViewDelegate {
    private static let dividerThickness: CGFloat = 1
    private static let workspaceMin: CGFloat = 640
    private static let inspectorMin: CGFloat = 280
    private static let inspectorMax: CGFloat = 420
    private static let inspectorDefaultMin: CGFloat = 308
    private static let inspectorDefaultMax: CGFloat = 380

    private let workspaceHosting = NSHostingController(rootView: AnyView(EmptyView()))
    private let inspectorHosting = NSHostingController(rootView: AnyView(EmptyView()))
    private var persistedWidth: Int?
    private var onWidthChanged: ((Int) -> Void)?
    private var userWidth: CGFloat?
    private var applying = false
    private var lastLayoutWidth: CGFloat = 0
    private var lastLayoutHeight: CGFloat = 0
    private var lastAppliedInspectorWidth: CGFloat = 0
    private var configured = false

    private var splitView: TokenSplitView {
        view as! TokenSplitView
    }

    public override func loadView() {
        let split = TokenSplitView(frame: NSRect(x: 0, y: 0, width: 1024, height: 640))
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.autoresizingMask = [.width, .height]
        split.setAccessibilityLabel("Workspace and inspector split")
        self.view = split
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        addChild(workspaceHosting)
        addChild(inspectorHosting)
        workspaceHosting.view.autoresizingMask = [.height]
        inspectorHosting.view.autoresizingMask = [.height]
        splitView.addArrangedSubview(workspaceHosting.view)
        splitView.addArrangedSubview(inspectorHosting.view)
        configured = true
    }

    public override func viewDidLayout() {
        super.viewDidLayout()
        let total = view.bounds.width
        guard total > 0 else { return }
        if abs(total - lastLayoutWidth) > 0.5 || abs(view.bounds.height - lastLayoutHeight) > 0.5 {
            lastLayoutWidth = total
            lastLayoutHeight = view.bounds.height
            applyWidth()
        }
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
        view.layoutSubtreeIfNeeded()
        applyWidth()
    }

    func configure(
        workspace: AnyView,
        inspector: AnyView,
        theme: Theme,
        persistedWidth: Int?,
        onWidthChanged: @escaping (Int) -> Void
    ) {
        let themed: (AnyView) -> AnyView = { view in
            AnyView(view.environment(\.theme, theme))
        }
        workspaceHosting.rootView = themed(workspace)
        inspectorHosting.rootView = themed(inspector)
        splitView.tokenDividerColor = theme.nsColor("border_subtle")
        self.persistedWidth = persistedWidth
        self.onWidthChanged = onWidthChanged
        if let persistedWidth {
            let clamped = CGFloat(max(Int(Self.inspectorMin), min(Int(Self.inspectorMax), persistedWidth)))
            if let userWidth, Int(userWidth.rounded()) == Int(clamped) {
                // already in sync
            } else {
                userWidth = clamped
                applyWidth()
            }
        }
    }

    private func applyWidth() {
        let bounds = view.bounds
        let total = bounds.width
        guard total > 0, configured else { return }
        let divider = Self.dividerThickness
        let maxInspector = max(Self.inspectorMin, min(Self.inspectorMax, total - Self.workspaceMin - divider))
        let desired: CGFloat
        if let userWidth {
            desired = userWidth
        } else {
            desired = max(Self.inspectorDefaultMin, min(Self.inspectorDefaultMax, (total * 0.24).rounded()))
        }
        let inspectorWidth = max(Self.inspectorMin, min(desired, maxInspector))
        let workspaceWidth = max(0, total - divider - inspectorWidth)
        applying = true
        workspaceHosting.view.frame = NSRect(
            x: 0,
            y: 0,
            width: workspaceWidth,
            height: bounds.height
        )
        inspectorHosting.view.frame = NSRect(
            x: workspaceWidth + divider,
            y: 0,
            width: inspectorWidth,
            height: bounds.height
        )
        splitView.setPosition(workspaceWidth, ofDividerAt: 0)
        lastAppliedInspectorWidth = inspectorWidth
        applying = false
    }

    public func splitView(
        _ splitView: NSSplitView,
        constrainMinCoordinate proposedMinimumPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        let total = splitView.bounds.width
        return max(Self.workspaceMin, total - Self.dividerThickness - Self.inspectorMax)
    }

    public func splitView(
        _ splitView: NSSplitView,
        constrainMaxCoordinate proposedMaximumPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        let total = splitView.bounds.width
        let minCoordinate = max(Self.workspaceMin, total - Self.dividerThickness - Self.inspectorMax)
        return max(minCoordinate, total - Self.dividerThickness - Self.inspectorMin)
    }

    public func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool {
        view === workspaceHosting.view
    }

    public func splitViewDidResizeSubviews(_ notification: Notification) {
        guard !applying, configured else { return }
        let current = inspectorHosting.view.frame.width
        guard current > 0 else { return }
        if abs(current - lastAppliedInspectorWidth) < 0.75 { return }
        let clamped = max(Self.inspectorMin, min(Self.inspectorMax, current.rounded()))
        lastAppliedInspectorWidth = clamped
        userWidth = clamped
        onWidthChanged?(Int(clamped))
    }
}
