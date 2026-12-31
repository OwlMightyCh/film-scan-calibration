import AppKit
import FilmScanCore
import SwiftUI

/// Preview above contact sheet: a vertical
/// AppKit NSSplitView with a 1 pt hairline divider, preview minimum 200 pt,
/// sheet minimum 124 pt, an automatic sheet height until the user drags the
/// divider, and the dragged ratio persisted through `sheetRatio`.
public struct AdaptivePreviewSheetSplitView<Preview: View, Sheet: View>: NSViewRepresentable {
    public var sheetRatio: Binding<Double?>
    public var sheetIdealHeight: (CGFloat) -> CGFloat
    private let preview: Preview
    private let sheet: Sheet

    public init(
        sheetRatio: Binding<Double?>,
        sheetIdealHeight: @escaping (CGFloat) -> CGFloat,
        @ViewBuilder preview: () -> Preview,
        @ViewBuilder sheet: () -> Sheet
    ) {
        self.sheetRatio = sheetRatio
        self.sheetIdealHeight = sheetIdealHeight
        self.preview = preview()
        self.sheet = sheet()
    }

    public func makeNSView(context: Context) -> AdaptiveSplitNSView {
        AdaptiveSplitNSView()
    }

    public func updateNSView(_ view: AdaptiveSplitNSView, context: Context) {
        let theme = Theme.resolved(mode: Theme.Mode.from(context.environment.colorScheme))
        view.update(
            theme: theme,
            idealHeight: sheetIdealHeight,
            sheetRatio: sheetRatio,
            preview: AnyView(preview),
            sheet: AnyView(sheet)
        )
    }
}

public final class AdaptiveSplitNSView: NSSplitView, NSSplitViewDelegate {
    let previewHost = NSHostingView(rootView: AnyView(EmptyView()))
    let sheetHost = NSHostingView(rootView: AnyView(EmptyView()))

    private var theme = Theme.resolved(mode: .dark)
    private var idealHeight: ((CGFloat) -> CGFloat)?
    private var sheetRatio: Binding<Double?>?
    private var userDragged = false
    private var storedRatio: Double?
    private var applying = false
    private var resizing = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        isVertical = false
        dividerStyle = .thin
        addArrangedSubview(previewHost)
        addArrangedSubview(sheetHost)
        previewHost.translatesAutoresizingMaskIntoConstraints = true
        sheetHost.translatesAutoresizingMaskIntoConstraints = true
        setHoldingPriority(.defaultLow, forSubviewAt: 0)
        setHoldingPriority(.defaultHigh, forSubviewAt: 1)
        delegate = self
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Preview and contact sheet split")
    }

    public override var isOpaque: Bool { true }

    func update(
        theme: Theme,
        idealHeight: @escaping (CGFloat) -> CGFloat,
        sheetRatio: Binding<Double?>,
        preview: AnyView,
        sheet: AnyView
    ) {
        self.theme = theme
        self.idealHeight = idealHeight
        self.sheetRatio = sheetRatio
        previewHost.rootView = preview
        sheetHost.rootView = sheet
        if let ratio = sheetRatio.wrappedValue {
            if !userDragged || storedRatio == nil || abs((storedRatio ?? 0) - ratio) > 1e-9 {
                storedRatio = ratio
                userDragged = true
            }
        } else if userDragged {
            userDragged = false
            storedRatio = nil
        }
        applySizes()
        needsDisplay = true
    }

    private func applySizes() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let whole = bounds.height
        let minSheet = CGFloat(ContactSheetGeometry.sheetMinHeight)
        let minPreview = CGFloat(ContactSheetGeometry.previewMinHeight)
        var sheetHeight: CGFloat
        if userDragged, let ratio = sheetRatio?.wrappedValue ?? storedRatio {
            sheetHeight = CGFloat(ratio) * whole
        } else {
            let ideal = idealHeight?(bounds.width)
                ?? CGFloat(ContactSheetGeometry.defaultSheetMinHeight)
            let upper = min(
                whole - minPreview,
                CGFloat(CanvasMath.roundHalfEven(0.38 * Double(whole)))
            )
            sheetHeight = max(
                CGFloat(ContactSheetGeometry.defaultSheetMinHeight),
                min(ideal, upper)
            )
        }
        sheetHeight = min(max(sheetHeight, min(minSheet, whole)), whole)
        if whole - sheetHeight < minPreview {
            sheetHeight = max(minSheet, whole - minPreview)
        }
        if sheetHeight > whole { sheetHeight = whole }
        let previewHeight = whole - sheetHeight
        let currentPreview = previewHost.frame.height
        let currentSheet = sheetHost.frame.height
        if abs(currentPreview - previewHeight) <= 0.5 && abs(currentSheet - sheetHeight) <= 0.5 {
            return
        }
        applying = true
        let position: CGFloat = isFlipped ? previewHeight : sheetHeight
        setPosition(position, ofDividerAt: 0)
        applying = false
    }

    public override func setFrameSize(_ newSize: NSSize) {
        resizing = true
        super.setFrameSize(newSize)
        resizing = false
        applySizes()
    }

    public override func layout() {
        super.layout()
        if !applying && !resizing {
            applySizes()
        }
    }

    public override func drawDivider(in rect: NSRect) {
        theme.nsColor("border_subtle").setFill()
        rect.fill()
    }

    // MARK: NSSplitViewDelegate

    public func splitView(
        _ splitView: NSSplitView,
        canCollapseSubview subview: NSView
    ) -> Bool {
        false
    }

    public func splitView(
        _ splitView: NSSplitView,
        shouldCollapseSubview subview: NSView,
        forDoubleClickOnDividerAt dividerIndex: Int
    ) -> Bool {
        false
    }

    public func splitView(
        _ splitView: NSSplitView,
        shouldAdjustSizeOfSubview view: NSView
    ) -> Bool {
        view === previewHost
    }

    public func splitView(
        _ splitView: NSSplitView,
        constrainMinCoordinate proposedMinimumPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        if isFlipped { return CGFloat(ContactSheetGeometry.previewMinHeight) }
        return CGFloat(ContactSheetGeometry.sheetMinHeight)
    }

    public func splitView(
        _ splitView: NSSplitView,
        constrainMaxCoordinate proposedMaximumPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        if isFlipped {
            return splitView.bounds.height - CGFloat(ContactSheetGeometry.sheetMinHeight)
        }
        return splitView.bounds.height - CGFloat(ContactSheetGeometry.previewMinHeight)
    }

    public func splitViewDidResizeSubviews(_ notification: Notification) {
        guard !applying, !resizing else { return }
        guard let event = NSApp.currentEvent,
              event.type == .leftMouseDragged || event.type == .leftMouseUp else {
            return
        }
        let whole = bounds.height
        guard whole > 0 else { return }
        let sheetHeight = max(0, min(whole, sheetHost.frame.height))
        userDragged = true
        storedRatio = Double(sheetHeight / whole)
        sheetRatio?.wrappedValue = storedRatio
    }
}
