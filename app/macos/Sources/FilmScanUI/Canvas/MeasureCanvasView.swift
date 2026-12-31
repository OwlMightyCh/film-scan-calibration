import AppKit
import CoreGraphics
import FilmScanCore
import SwiftUI

/// Anchor rectangle canvas: log-grey frame preview,
/// dimmed outside the ROI, 8-handle rectangle, size tag, resize and hand cursors.
public struct MeasureCanvasView: NSViewRepresentable {
    public var imageRef: ImageRef?
    public var nsImage: NSImage?
    public var previewSize: CGSize?
    public var imageSize: CGSize
    public var step: Int
    /// ROI corners (x0, y0, x1, y1) in full-resolution image pixels, as
    /// `CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)`.
    public var box: CGRect?
    public var errorOutline: Bool
    public var interactive: Bool
    public var zoom: CanvasZoom
    public var onBoxChanged: ((CGRect) -> Void)?
    public var onZoomChanged: ((CanvasZoomState) -> Void)?
    public var onConfirmRequested: (() -> Void)?
    public var onEditFinished: ((CGRect) -> Void)?

    public init(
        imageRef: ImageRef? = nil,
        nsImage: NSImage? = nil,
        previewSize: CGSize? = nil,
        imageSize: CGSize,
        step: Int = 1,
        box: CGRect? = nil,
        errorOutline: Bool = false,
        interactive: Bool = true,
        zoom: CanvasZoom = .fit,
        onBoxChanged: ((CGRect) -> Void)? = nil,
        onZoomChanged: ((CanvasZoomState) -> Void)? = nil,
        onConfirmRequested: (() -> Void)? = nil,
        onEditFinished: ((CGRect) -> Void)? = nil
    ) {
        self.imageRef = imageRef
        self.nsImage = nsImage
        self.previewSize = previewSize
        self.imageSize = imageSize
        self.step = step
        self.box = box
        self.errorOutline = errorOutline
        self.interactive = interactive
        self.zoom = zoom
        self.onBoxChanged = onBoxChanged
        self.onZoomChanged = onZoomChanged
        self.onConfirmRequested = onConfirmRequested
        self.onEditFinished = onEditFinished
    }

    public func makeNSView(context: Context) -> MeasureCanvasNSView {
        MeasureCanvasNSView()
    }

    public func updateNSView(_ view: MeasureCanvasNSView, context: Context) {
        let theme = Theme.resolved(mode: Theme.Mode.from(context.environment.colorScheme))
        view.apply(
            theme: theme,
            imageRef: imageRef,
            nsImageOverride: nsImage,
            previewSize: previewSize,
            imageSize: imageSize,
            step: step,
            box: box,
            errorOutline: errorOutline,
            interactive: interactive,
            inputZoom: zoom,
            onBoxChanged: onBoxChanged,
            onZoomChanged: onZoomChanged,
            onConfirmRequested: onConfirmRequested,
            onEditFinished: onEditFinished
        )
    }
}

public final class MeasureCanvasNSView: NSView {
    private var theme = Theme.resolved(mode: .dark)
    private var imageRef: ImageRef?
    private var nsImageOverride: NSImage?
    private var previewSize = CGSize(width: 1, height: 1)
    private var imageSize = CGSize(width: 1, height: 1)
    private var step = 1
    private var box: CGRect?
    private var lastExternalBox: CGRect?
    private var pendingReport: CGRect?
    private var errorOutline = false
    private var interactive = true

    private var zoomPercent: Double?
    private var isActual = false
    private var pan = CGPoint.zero
    private var spaceDown = false
    private var panning = false
    private var dragOriginWidget = CGPoint.zero
    private var dragPanStart = CGPoint.zero
    private var dragMode: MeasureGeometry.HitMode?
    private var dragOriginImage = CGPoint.zero
    private var dragStartBox: CGRect?
    private var lastExternalZoom: CanvasZoom?
    private var lastReportedZoom: CanvasZoomState?
    private var zoomReportScheduled = false
    private var trackingArea: NSTrackingArea?

    private var onBoxChanged: ((CGRect) -> Void)?
    private var onZoomChanged: ((CanvasZoomState) -> Void)?
    private var onConfirmRequested: (() -> Void)?
    private var onEditFinished: ((CGRect) -> Void)?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Anchor measurement canvas")
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }
    public override var isOpaque: Bool { true }

    func apply(
        theme: Theme,
        imageRef: ImageRef?,
        nsImageOverride: NSImage?,
        previewSize: CGSize?,
        imageSize: CGSize,
        step: Int,
        box: CGRect?,
        errorOutline: Bool,
        interactive: Bool,
        inputZoom: CanvasZoom,
        onBoxChanged: ((CGRect) -> Void)?,
        onZoomChanged: ((CanvasZoomState) -> Void)?,
        onConfirmRequested: (() -> Void)?,
        onEditFinished: ((CGRect) -> Void)?
    ) {
        self.theme = theme
        self.imageRef = imageRef
        self.nsImageOverride = nsImageOverride
        if let previewSize, previewSize.width > 0, previewSize.height > 0 {
            self.previewSize = previewSize
        } else if let imageRef {
            self.previewSize = CGSize(width: imageRef.w, height: imageRef.h)
        } else {
            self.previewSize = CGSize(width: 1, height: 1)
        }
        self.imageSize = CGSize(
            width: max(1, imageSize.width),
            height: max(1, imageSize.height)
        )
        self.step = max(1, step)
        self.errorOutline = errorOutline
        self.interactive = interactive
        self.onBoxChanged = onBoxChanged
        self.onZoomChanged = onZoomChanged
        self.onConfirmRequested = onConfirmRequested
        self.onEditFinished = onEditFinished

        if let newBox = box {
            if let previous = lastExternalBox, previous == newBox {
                if pendingReport == nil && dragMode == nil {
                    self.box = newBox
                }
            } else {
                lastExternalBox = newBox
                pendingReport = nil
                if dragMode == nil { self.box = newBox }
            }
        } else {
            lastExternalBox = nil
            pendingReport = nil
            if dragMode == nil { self.box = nil }
        }

        if lastExternalZoom != inputZoom {
            lastExternalZoom = inputZoom
            if !internalMatches(inputZoom) {
                applyZoom(inputZoom, emit: false)
            }
        }
        updateAccessibility()
        needsDisplay = true
        scheduleZoomReport()
    }

    private var currentCGImage: CGImage? {
        if let nsImageOverride {
            var rect = CGRect(origin: .zero, size: nsImageOverride.size)
            return nsImageOverride.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }
        guard let imageRef else { return nil }
        return CanvasImageCache.shared.image(for: imageRef)
    }

    private var backingScale: Double {
        Double(window?.backingScaleFactor ?? 1.0)
    }

    private var supportsActualSize: Bool {
        guard currentCGImage != nil, step == 1 else { return false }
        return Int(previewSize.width) == Int(imageSize.width)
            && Int(previewSize.height) == Int(imageSize.height)
    }

    private var displayGeometry: MeasureGeometry.Display {
        MeasureGeometry.displayGeometry(
            viewSize: bounds.size,
            previewSize: previewSize,
            zoom: zoomPercent ?? 100.0,
            pan: pan
        )
    }

    private var widgetRoi: CGRect? {
        guard let box else { return nil }
        return MeasureGeometry.widgetRoi(box: box, display: displayGeometry, step: step)
    }

    private func zoomState() -> CanvasZoomState {
        let effective = MeasureGeometry.effectivePercent(
            viewSize: bounds.size,
            previewSize: previewSize,
            zoomPercent: zoomPercent,
            backingScale: backingScale,
            step: step
        )
        let label = currentCGImage == nil ? "Fit" : "\(effective)%"
        let mode: CanvasZoom
        if isActual {
            mode = .actual
        } else if let pct = zoomPercent {
            mode = .percent(pct)
        } else {
            mode = .fit
        }
        return CanvasZoomState(
            zoom: mode,
            label: label,
            effectivePercent: effective,
            actual: isActual,
            isFit: zoomPercent == nil && !isActual
        )
    }

    private func scheduleZoomReport() {
        guard !zoomReportScheduled else { return }
        zoomReportScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.zoomReportScheduled = false
            let state = self.zoomState()
            if self.lastReportedZoom != state {
                self.lastReportedZoom = state
                self.onZoomChanged?(state)
            }
        }
    }

    private func internalMatches(_ mode: CanvasZoom) -> Bool {
        switch mode {
        case .fit:
            return zoomPercent == nil && !isActual
        case .actual:
            return isActual && supportsActualSize
        case .percent(let value):
            guard !isActual, let current = zoomPercent else { return false }
            return abs(current - value) < 0.5
        }
    }

    private func applyZoom(_ mode: CanvasZoom, emit: Bool) {
        switch mode {
        case .fit:
            zoomPercent = nil
            isActual = false
            pan = .zero
        case .actual:
            guard supportsActualSize else { return }
            zoomPercent = MeasureGeometry.actualZoomPercent(
                viewSize: bounds.size,
                previewSize: previewSize,
                backingScale: backingScale
            )
            isActual = true
            pan = .zero
        case .percent(let value):
            zoomPercent = max(MeasureGeometry.zoomMin, min(MeasureGeometry.zoomMax, value))
            isActual = false
        }
        needsDisplay = true
        if emit {
            let state = zoomState()
            lastReportedZoom = state
            onZoomChanged?(state)
        }
    }

    private func zoomBy(factor: Double) {
        guard factor > 0 else { return }
        let current: Double
        if isActual {
            current = MeasureGeometry.actualZoomPercent(
                viewSize: bounds.size,
                previewSize: previewSize,
                backingScale: backingScale
            )
        } else {
            current = zoomPercent ?? 100.0
        }
        let target = max(
            MeasureGeometry.zoomMin,
            min(MeasureGeometry.zoomMax, current * factor)
        )
        zoomPercent = target
        isActual = false
        needsDisplay = true
        let state = zoomState()
        lastReportedZoom = state
        onZoomChanged?(state)
    }

    // MARK: Accessibility

    private func screenRect(localRect: CGRect) -> CGRect {
        guard let window else { return localRect }
        let inWindow = convert(localRect, to: nil)
        return window.convertToScreen(inWindow)
    }

    private static let handleLabels = [
        "top left", "top", "top right", "right",
        "bottom right", "bottom", "bottom left", "left",
    ]

    private func updateAccessibility() {
        var elements: [NSAccessibilityElement] = []
        if let roi = widgetRoi {
            let points = MeasureGeometry.handlePoints(in: roi)
            for (index, point) in points.enumerated() {
                let element = NSAccessibilityElement()
                element.setAccessibilityParent(self)
                element.setAccessibilityRole(.button)
                element.setAccessibilityLabel(
                    "Resize handle \(MeasureCanvasNSView.handleLabels[index])"
                )
                let r: CGFloat = 8
                element.setAccessibilityFrame(screenRect(localRect: CGRect(
                    x: point.x - r,
                    y: point.y - r,
                    width: 2 * r,
                    height: 2 * r
                )))
                elements.append(element)
            }
        }
        setAccessibilityChildren(elements)
    }

    // MARK: Drawing

    private func grouped(_ value: Int) -> String {
        let negative = value < 0
        let digits = String(abs(value))
        var out = ""
        for (index, ch) in digits.enumerated() {
            if index > 0 && (digits.count - index) % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return (negative ? "-" : "") + out
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(theme.nsColor("bg_canvas").cgColor)
        ctx.fill(bounds)

        guard let image = currentCGImage else {
            let font = CanvasText.font(theme.fontSize("size_sm"))
            CanvasText.drawLine(
                "Decoding\u{2026}",
                x: 0,
                centerY: bounds.midY,
                width: bounds.width,
                font: font,
                color: theme.nsColor("text_on_canvas"),
                alignment: .center
            )
            return
        }

        let geo = displayGeometry
        CanvasDraw.drawImage(image, in: geo.rect, ctx: ctx, linear: true)

        guard let box = self.box, let roi = widgetRoi else { return }

        ctx.saveGState()
        ctx.addRect(geo.rect)
        ctx.addRect(roi)
        ctx.setFillColor(CanvasDraw.rgba(12, 12, 12, alpha: 72).cgColor)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        CanvasDraw.strokeRect(
            ctx,
            rect: roi,
            color: theme.nsColor("overlay_halo"),
            lineWidth: 3.0
        )
        let strokeColor = errorOutline
            ? theme.nsColor("status_error_text")
            : theme.nsColor("overlay_stroke")
        CanvasDraw.strokeRect(
            ctx,
            rect: roi,
            color: strokeColor,
            lineWidth: 1.5,
            dashed: errorOutline
        )

        if roi.width >= 36 && roi.height >= 36 {
            ctx.saveGState()
            ctx.setStrokeColor(CanvasDraw.rgba(242, 242, 242, alpha: 70).cgColor)
            ctx.setLineWidth(1.0)
            ctx.setLineDash(phase: 0, lengths: [4.0, 2.0])
            ctx.beginPath()
            ctx.move(to: CGPoint(x: roi.midX, y: roi.minY))
            ctx.addLine(to: CGPoint(x: roi.midX, y: roi.maxY))
            ctx.move(to: CGPoint(x: roi.minX, y: roi.midY))
            ctx.addLine(to: CGPoint(x: roi.maxX, y: roi.midY))
            ctx.strokePath()
            ctx.restoreGState()
        }

        let hs = CGFloat(MeasureGeometry.handleSize)
        for point in MeasureGeometry.handlePoints(in: roi) {
            let hr = CGRect(x: point.x - hs / 2.0, y: point.y - hs / 2.0, width: hs, height: hs)
            ctx.saveGState()
            ctx.setFillColor(theme.nsColor("overlay_stroke").cgColor)
            ctx.fill(hr)
            ctx.setStrokeColor(theme.nsColor("overlay_halo").cgColor)
            ctx.setLineWidth(1.5)
            ctx.stroke(hr)
            ctx.restoreGState()
        }

        let tagFont = CanvasText.font(theme.fontSize("size_xs"), weight: .medium)
        let tag = "\(grouped(Int(CanvasMath.roundHalfEven(Double(box.width))))) "
            + "\u{00D7} \(grouped(Int(CanvasMath.roundHalfEven(Double(box.height))))) px"
        let tagW = CanvasText.width(tag, font: tagFont) + 20.0
        let tagX = min(roi.minX, geo.rect.maxX - tagW - 6.0)
        let tagRect = CGRect(
            x: max(geo.rect.minX + 6.0, tagX),
            y: max(geo.rect.minY + 6.0, roi.minY - 28.0),
            width: tagW,
            height: 20.0
        )
        ctx.saveGState()
        ctx.setFillColor(CanvasDraw.token(theme, "overlay_badge_bg", alpha: 230.0 / 255.0).cgColor)
        ctx.addPath(CGPath(
            roundedRect: tagRect,
            cornerWidth: theme.radius("radius_xs"),
            cornerHeight: theme.radius("radius_xs"),
            transform: nil
        ))
        ctx.fillPath()
        ctx.setStrokeColor(
            theme.nsColor(errorOutline ? "status_error_border" : "border_strong").cgColor
        )
        ctx.setLineWidth(1.0)
        ctx.addPath(CGPath(
            roundedRect: tagRect,
            cornerWidth: theme.radius("radius_xs"),
            cornerHeight: theme.radius("radius_xs"),
            transform: nil
        ))
        ctx.strokePath()
        ctx.restoreGState()
        CanvasText.drawLine(
            tag,
            x: tagRect.minX,
            centerY: tagRect.midY,
            width: tagRect.width,
            font: tagFont,
            color: theme.nsColor(errorOutline ? "status_error_text" : "text_primary"),
            alignment: .center
        )
    }

    // MARK: Input

    private func localPoint(_ event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    private func imagePoint(_ point: CGPoint) -> CGPoint {
        MeasureGeometry.imagePoint(
            logicalPoint: point,
            viewSize: bounds.size,
            previewSize: previewSize,
            imageSize: imageSize,
            zoom: zoomPercent ?? 100.0,
            pan: pan,
            step: step
        )
    }

    private func applyBoxRaw(_ raw: CGRect) {
        let x0 = CanvasMath.roundHalfEven(min(Double(raw.minX), Double(raw.maxX)))
        let x1 = CanvasMath.roundHalfEven(max(Double(raw.minX), Double(raw.maxX)))
        let y0 = CanvasMath.roundHalfEven(min(Double(raw.minY), Double(raw.maxY)))
        let y1 = CanvasMath.roundHalfEven(max(Double(raw.minY), Double(raw.maxY)))
        let candidate = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        if candidate != box {
            box = candidate
            updateAccessibility()
            needsDisplay = true
            onBoxChanged?(candidate)
        }
    }

    private func updateHoverCursor(_ point: CGPoint) {
        guard currentCGImage != nil, dragMode == nil, !panning else { return }
        if spaceDown {
            NSCursor.openHand.set()
            return
        }
        let mode = MeasureGeometry.hitMode(point: point, roi: box != nil ? widgetRoi : nil)
        switch mode {
        case .handle(let handle):
            switch handle {
            case .nw, .se:
                NSCursor.frameResize(position: .topLeft, directions: .all).set()
            case .ne, .sw:
                NSCursor.frameResize(position: .topRight, directions: .all).set()
            case .n, .s:
                NSCursor.resizeUpDown.set()
            case .e, .w:
                NSCursor.resizeLeftRight.set()
            }
        case .move:
            NSCursor.openHand.set()
        case .new:
            NSCursor.arrow.set()
        }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard event.buttonNumber == 0 else {
            super.mouseDown(with: event)
            return
        }
        guard currentCGImage != nil else { return }
        let point = localPoint(event)
        if spaceDown {
            panning = true
            dragOriginWidget = point
            dragPanStart = pan
            NSCursor.closedHand.set()
            return
        }
        guard interactive else { return }
        let mode = MeasureGeometry.hitMode(point: point, roi: box != nil ? widgetRoi : nil)
        dragMode = mode
        dragOriginImage = imagePoint(point)
        dragStartBox = box
        if case .move = mode {
            NSCursor.closedHand.set()
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        let point = localPoint(event)
        if panning {
            pan = CGPoint(
                x: dragPanStart.x + (point.x - dragOriginWidget.x),
                y: dragPanStart.y + (point.y - dragOriginWidget.y)
            )
            needsDisplay = true
            return
        }
        guard let mode = dragMode else {
            super.mouseDragged(with: event)
            return
        }
        if dragStartBox == nil && mode != .new {
            super.mouseDragged(with: event)
            return
        }
        let ip = imagePoint(point)
        let ix = CanvasMath.roundHalfEven(Double(ip.x))
        let iy = CanvasMath.roundHalfEven(Double(ip.y))
        switch mode {
        case .new:
            let ox = CanvasMath.roundHalfEven(Double(dragOriginImage.x))
            let oy = CanvasMath.roundHalfEven(Double(dragOriginImage.y))
            applyBoxRaw(CGRect(x: ox, y: oy, width: ix - ox, height: iy - oy))
        case .move:
            guard let start = dragStartBox else { return }
            let ox = CanvasMath.roundHalfEven(Double(dragOriginImage.x))
            let oy = CanvasMath.roundHalfEven(Double(dragOriginImage.y))
            let dx = ix - ox
            let dy = iy - oy
            let w = Double(start.width)
            let h = Double(start.height)
            let nx0 = min(max(0.0, Double(start.minX) + dx), max(0.0, Double(imageSize.width) - w))
            let ny0 = min(max(0.0, Double(start.minY) + dy), max(0.0, Double(imageSize.height) - h))
            applyBoxRaw(CGRect(x: nx0, y: ny0, width: w, height: h))
        case .handle(let handle):
            guard let start = dragStartBox else { return }
            var x0 = Double(start.minX)
            var y0 = Double(start.minY)
            var x1 = Double(start.maxX)
            var y1 = Double(start.maxY)
            switch handle {
            case .nw:
                x0 = ix; y0 = iy
            case .n:
                y0 = iy
            case .ne:
                x1 = ix; y0 = iy
            case .e:
                x1 = ix
            case .se:
                x1 = ix; y1 = iy
            case .s:
                y1 = iy
            case .sw:
                x0 = ix; y1 = iy
            case .w:
                x0 = ix
            }
            applyBoxRaw(CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
        }
    }

    public override func mouseUp(with event: NSEvent) {
        guard event.buttonNumber == 0 else {
            super.mouseUp(with: event)
            return
        }
        if panning {
            panning = false
            if spaceDown {
                NSCursor.openHand.set()
            } else {
                NSCursor.arrow.set()
            }
            return
        }
        if dragMode != nil {
            dragMode = nil
            dragStartBox = nil
            updateHoverCursor(localPoint(event))
            if let box {
                pendingReport = box
                updateAccessibility()
                needsDisplay = true
                onEditFinished?(box)
            }
            return
        }
        super.mouseUp(with: event)
    }

    public override func mouseMoved(with event: NSEvent) {
        updateHoverCursor(localPoint(event))
        super.mouseMoved(with: event)
    }

    public override func mouseExited(with event: NSEvent) {
        if dragMode == nil && !panning { NSCursor.arrow.set() }
        super.mouseExited(with: event)
    }

    public override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 49:
            spaceDown = true
            NSCursor.openHand.set()
            return
        case 36, 76:
            if event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                onConfirmRequested?()
                return
            }
        case 123, 124, 125, 126:
            guard let box else { return }
            var dx = 0.0
            var dy = 0.0
            if event.keyCode == 123 { dx = -1.0 }
            if event.keyCode == 124 { dx = 1.0 }
            if event.keyCode == 125 { dy = 1.0 }
            if event.keyCode == 126 { dy = -1.0 }
            let stepPx = event.modifierFlags.contains(.shift) ? 10.0 : 1.0
            let w = Double(box.width)
            let h = Double(box.height)
            let nx0 = min(
                max(0.0, Double(box.minX) + dx * stepPx),
                max(0.0, Double(imageSize.width) - w)
            )
            let ny0 = min(
                max(0.0, Double(box.minY) + dy * stepPx),
                max(0.0, Double(imageSize.height) - h)
            )
            let moved = CGRect(x: nx0, y: ny0, width: w, height: h)
            if moved != box {
                self.box = moved
                pendingReport = moved
                updateAccessibility()
                needsDisplay = true
                onBoxChanged?(moved)
            }
            return
        default:
            break
        }
        super.keyDown(with: event)
    }

    public override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 && !event.isARepeat {
            spaceDown = false
            if !panning { NSCursor.arrow.set() }
            return
        }
        super.keyUp(with: event)
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        scheduleZoomReport()
    }

    public override func magnify(with event: NSEvent) {
        zoomBy(factor: 1.0 + Double(event.magnification))
    }

    public override func scrollWheel(with event: NSEvent) {
        let delta = Double(event.scrollingDeltaY)
        guard delta != 0 else {
            super.scrollWheel(with: event)
            return
        }
        let sensitivity = event.hasPreciseScrollingDeltas ? 0.01 : 0.08
        zoomBy(factor: exp(delta * sensitivity))
    }
}
