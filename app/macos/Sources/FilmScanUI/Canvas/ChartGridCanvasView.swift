import AppKit
import CoreGraphics
import FilmScanCore
import SwiftUI

/// Calibration Setup chart grid canvas:
/// 24-patch perspective grid from four corner handles, Option-click patch
/// exclusion, Space-drag pan and the first-time cue pill.
public struct ChartGridCanvasView: NSViewRepresentable {
    public var imageRef: ImageRef?
    public var nsImage: NSImage?
    public var frameSize: CGSize
    public var corners: [CGPoint]
    public var rects: [CGRect]
    public var insideFlags: [Bool]
    public var window: Double
    public var excludedPatches: Set<Int>
    public var step: Int
    public var cropRect: CGRect?
    public var cropImageRef: ImageRef?
    public var cropNSImage: NSImage?
    public var firstTimeCue: Bool
    public var zoom: CanvasZoom
    public var fitChartToken: Int
    public var onCornersChanged: (([CGPoint]) -> Void)?
    public var onPatchToggled: ((Int) -> Void)?
    public var onRotateRequested: (() -> Void)?
    public var onFlipRequested: (() -> Void)?
    public var onZoomChanged: ((CanvasZoomState) -> Void)?
    public var onCropRequested: ((CGRect) -> Void)?
    public var onGridInteracted: (() -> Void)?

    public init(
        imageRef: ImageRef? = nil,
        nsImage: NSImage? = nil,
        frameSize: CGSize,
        corners: [CGPoint] = [],
        rects: [CGRect] = [],
        insideFlags: [Bool] = [],
        window: Double = ChartCanvasSpec.defaultWindow,
        excludedPatches: Set<Int> = [],
        step: Int = 1,
        cropRect: CGRect? = nil,
        cropImageRef: ImageRef? = nil,
        cropNSImage: NSImage? = nil,
        firstTimeCue: Bool = false,
        zoom: CanvasZoom = .fit,
        fitChartToken: Int = 0,
        onCornersChanged: (([CGPoint]) -> Void)? = nil,
        onPatchToggled: ((Int) -> Void)? = nil,
        onRotateRequested: (() -> Void)? = nil,
        onFlipRequested: (() -> Void)? = nil,
        onZoomChanged: ((CanvasZoomState) -> Void)? = nil,
        onCropRequested: ((CGRect) -> Void)? = nil,
        onGridInteracted: (() -> Void)? = nil
    ) {
        self.imageRef = imageRef
        self.nsImage = nsImage
        self.frameSize = frameSize
        self.corners = corners
        self.rects = rects
        self.insideFlags = insideFlags
        self.window = window
        self.excludedPatches = excludedPatches
        self.step = step
        self.cropRect = cropRect
        self.cropImageRef = cropImageRef
        self.cropNSImage = cropNSImage
        self.firstTimeCue = firstTimeCue
        self.zoom = zoom
        self.fitChartToken = fitChartToken
        self.onCornersChanged = onCornersChanged
        self.onPatchToggled = onPatchToggled
        self.onRotateRequested = onRotateRequested
        self.onFlipRequested = onFlipRequested
        self.onZoomChanged = onZoomChanged
        self.onCropRequested = onCropRequested
        self.onGridInteracted = onGridInteracted
    }

    public func makeNSView(context: Context) -> ChartGridNSView {
        ChartGridNSView()
    }

    public func updateNSView(_ view: ChartGridNSView, context: Context) {
        let theme = Theme.resolved(mode: Theme.Mode.from(context.environment.colorScheme))
        view.apply(
            theme: theme,
            imageRef: imageRef,
            nsImageOverride: nsImage,
            frameSize: frameSize,
            corners: corners,
            rects: rects,
            insideFlags: insideFlags,
            window: window,
            excludedPatches: excludedPatches,
            step: step,
            cropRect: cropRect,
            cropImageRef: cropImageRef,
            cropNSImage: cropNSImage,
            firstTimeCue: firstTimeCue,
            inputZoom: zoom,
            fitChartToken: fitChartToken,
            onCornersChanged: onCornersChanged,
            onPatchToggled: onPatchToggled,
            onRotateRequested: onRotateRequested,
            onFlipRequested: onFlipRequested,
            onZoomChanged: onZoomChanged,
            onCropRequested: onCropRequested,
            onGridInteracted: onGridInteracted
        )
    }
}

public final class ChartGridNSView: NSView {
    private var theme = Theme.resolved(mode: .dark)
    private var imageRef: ImageRef?
    private var nsImageOverride: NSImage?
    private var frameSize = CGSize(width: 1, height: 1)
    private var corners: [CGPoint] = []
    private var lastExternalCorners: [CGPoint]?
    private var pendingReport: [CGPoint]?
    private var rects: [CGRect] = []
    private var gridWindow = ChartCanvasSpec.defaultWindow
    private var excludedPatches: Set<Int> = []
    private var step = 1
    private var cropRect: CGRect?
    private var cropImageRef: ImageRef?
    private var cropNSImage: NSImage?
    private var pendingCrop: CGRect?
    private var externalFirstTimeCue = false
    private var cueDismissed = false
    private var lastFitToken: Int?
    private var pendingFitChart = false

    private var zoom: Double?
    private var actual = false
    private var pan = CGPoint.zero
    private var selectedHandle = 0
    private var hoverHandle: Int?
    private var dragIndex: Int?
    private var dragGrab = CGPoint.zero
    private var spaceDown = false
    private var panning = false
    private var panOrigin = CGPoint.zero
    private var panStart = CGPoint.zero
    private var lastExternalZoom: CanvasZoom?
    private var lastReportedZoom: CanvasZoomState?
    private var zoomReportScheduled = false
    private var trackingArea: NSTrackingArea?

    private var onCornersChanged: (([CGPoint]) -> Void)?
    private var onPatchToggled: ((Int) -> Void)?
    private var onRotateRequested: (() -> Void)?
    private var onFlipRequested: (() -> Void)?
    private var onZoomChanged: ((CanvasZoomState) -> Void)?
    private var onCropRequested: ((CGRect) -> Void)?
    private var onGridInteracted: (() -> Void)?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Chart grid canvas")
        setAccessibilityHelp(
            "Drag corner handles 1, 6, 19 and 24 to align the 24-patch grid, or use Tab and Arrow keys. "
            + "Option-click a patch to leave it out."
        )
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }
    public override var isOpaque: Bool { true }

    // MARK: Configuration

    func apply(
        theme: Theme,
        imageRef: ImageRef?,
        nsImageOverride: NSImage?,
        frameSize: CGSize,
        corners: [CGPoint],
        rects: [CGRect],
        insideFlags: [Bool],
        window: Double,
        excludedPatches: Set<Int>,
        step: Int,
        cropRect: CGRect?,
        cropImageRef: ImageRef?,
        cropNSImage: NSImage?,
        firstTimeCue: Bool,
        inputZoom: CanvasZoom,
        fitChartToken: Int,
        onCornersChanged: (([CGPoint]) -> Void)?,
        onPatchToggled: ((Int) -> Void)?,
        onRotateRequested: (() -> Void)?,
        onFlipRequested: (() -> Void)?,
        onZoomChanged: ((CanvasZoomState) -> Void)?,
        onCropRequested: ((CGRect) -> Void)?,
        onGridInteracted: (() -> Void)?
    ) {
        self.theme = theme
        self.imageRef = imageRef
        self.nsImageOverride = nsImageOverride
        self.frameSize = CGSize(
            width: max(1, frameSize.width),
            height: max(1, frameSize.height)
        )
        self.rects = rects
        self.gridWindow = max(1e-6, window)
        self.excludedPatches = excludedPatches
        self.step = max(1, step)
        self.cropRect = cropRect
        self.cropImageRef = cropImageRef
        self.cropNSImage = cropNSImage
        self.onCornersChanged = onCornersChanged
        self.onPatchToggled = onPatchToggled
        self.onRotateRequested = onRotateRequested
        self.onFlipRequested = onFlipRequested
        self.onZoomChanged = onZoomChanged
        self.onCropRequested = onCropRequested
        self.onGridInteracted = onGridInteracted

        if !firstTimeCue { cueDismissed = false }
        externalFirstTimeCue = firstTimeCue

        if self.corners.count != 4 {
            self.corners = corners
            lastExternalCorners = corners
            pendingReport = nil
        } else if let previous = lastExternalCorners, !CanvasGrid.equal(previous, corners) {
            lastExternalCorners = corners
            pendingReport = nil
            if dragIndex == nil { self.corners = corners }
        } else if lastExternalCorners == nil {
            lastExternalCorners = corners
            if dragIndex == nil { self.corners = corners }
        } else if pendingReport == nil && dragIndex == nil {
            self.corners = corners
        }

        if let pending = pendingCrop {
            if let cr = cropRect, let size = cropImageSize,
               cr.minX <= pending.minX, cr.minY <= pending.minY,
               cr.maxX >= pending.maxX, cr.maxY >= pending.maxY,
               size.width > 0, size.height > 0 {
                pendingCrop = nil
            }
        }

        if lastExternalZoom != inputZoom {
            lastExternalZoom = inputZoom
            if !internalMatches(inputZoom) {
                applyZoom(inputZoom, emit: false)
            }
        }
        if fitChartToken != lastFitToken {
            lastFitToken = fitChartToken
            if fitChartToken != 0 {
                if bounds.width > 1 && bounds.height > 1 {
                    performFitChart()
                } else {
                    pendingFitChart = true
                }
            }
        }
        updateAccessibility()
        needsDisplay = true
        scheduleZoomReport()
    }

    private var cropImageSize: CGSize? {
        if let cropNSImage { return cropNSImage.size }
        if let cropImageRef { return CGSize(width: cropImageRef.w, height: cropImageRef.h) }
        return nil
    }

    private var currentCGImage: CGImage? {
        if let nsImageOverride {
            var rect = CGRect(origin: .zero, size: nsImageOverride.size)
            return nsImageOverride.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }
        guard let imageRef else { return nil }
        return CanvasImageCache.shared.image(for: imageRef)
    }

    private var currentCropCGImage: CGImage? {
        if let cropNSImage {
            var rect = CGRect(origin: .zero, size: cropNSImage.size)
            return cropNSImage.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }
        guard let cropImageRef else { return nil }
        return CanvasImageCache.shared.image(for: cropImageRef)
    }

    private var backingScale: Double {
        Double(window?.backingScaleFactor ?? 1.0)
    }

    private var geometry: ChartCanvasGeometry {
        ChartCanvasGeometry(
            frameSize: frameSize,
            viewSize: bounds.size,
            zoom: zoom,
            actual: actual,
            pan: pan,
            backingScale: backingScale
        )
    }

    private var showCue: Bool {
        externalFirstTimeCue && !cueDismissed
    }

    private var hasFocus: Bool {
        window?.firstResponder === self
    }

    private var localHomography: Homography? {
        Homography.chartGrid(corners: corners)
    }

    private func zoomState() -> CanvasZoomState {
        let geo = geometry
        let mode: CanvasZoom
        if actual {
            mode = .actual
        } else if let z = zoom {
            mode = .percent(z)
        } else {
            mode = .fit
        }
        return CanvasZoomState(
            zoom: mode,
            label: geo.zoomLabel(hasImage: currentCGImage != nil),
            effectivePercent: geo.effectivePercent,
            actual: actual,
            isFit: zoom == nil && !actual
        )
    }

    private func emitZoomChanged() {
        let state = zoomState()
        lastReportedZoom = state
        onZoomChanged?(state)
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
            return zoom == nil && !actual
        case .actual:
            return actual
        case .percent(let value):
            guard !actual, let current = zoom else { return false }
            return abs(current - value) < 1e-6
        }
    }

    private func applyZoom(_ mode: CanvasZoom, emit: Bool) {
        switch mode {
        case .fit:
            actual = false
            zoom = nil
            pan = .zero
        case .actual:
            guard currentCGImage != nil else { return }
            let geo = ChartCanvasGeometry(
                frameSize: frameSize,
                viewSize: bounds.size,
                backingScale: backingScale
            )
            actual = true
            zoom = geo.actualZoomPercent
            pan = .zero
        case .percent(let value):
            let pct = max(ChartCanvasSpec.zoomMin, min(ChartCanvasSpec.zoomMax, value))
            let oldPct: Double
            if zoom == nil {
                oldPct = 100.0
            } else if actual {
                oldPct = geometry.actualZoomPercent
            } else {
                oldPct = zoom ?? 100.0
            }
            let ratio = pct / max(oldPct, 1e-6)
            if zoom != nil {
                pan = CGPoint(x: pan.x * ratio, y: pan.y * ratio)
            } else {
                pan = .zero
            }
            actual = false
            zoom = pct
        }
        pendingCrop = nil
        updateAccessibility()
        needsDisplay = true
        if emit {
            emitZoomChanged()
        }
    }

    private func zoomBy(factor: Double) {
        guard factor > 0 else { return }
        let current = geometry.relativePercent
        let target = max(ChartCanvasSpec.zoomMin, min(ChartCanvasSpec.zoomMax, current * factor))
        applyZoom(.percent(target), emit: true)
    }

    private func performFitChart() {
        pendingFitChart = false
        if let fit = ChartCanvasGeometry.fitChart(
            viewSize: bounds.size,
            frameSize: frameSize,
            rects: rects,
            corners: corners
        ) {
            actual = false
            zoom = fit.zoom
            pan = fit.pan
            pendingCrop = nil
            updateAccessibility()
            needsDisplay = true
            emitZoomChanged()
        } else {
            applyZoom(.fit, emit: true)
        }
    }

    private func dismissFirstTimeCue() {
        guard showCue else { return }
        cueDismissed = true
        needsDisplay = true
        onGridInteracted?()
        updateAccessibility()
    }

    // MARK: Accessibility

    private func screenRect(localRect: CGRect) -> CGRect {
        guard let window else { return localRect }
        let inWindow = convert(localRect, to: nil)
        return window.convertToScreen(inWindow)
    }

    private func updateAccessibility() {
        var elements: [NSAccessibilityElement] = []
        guard corners.count == 4, let h = localHomography else {
            setAccessibilityChildren(elements)
            return
        }
        let geo = geometry
        let handles = geo.screenHandles(corners: corners)
        let r = CGFloat(ChartCanvasSpec.handleRadius)
        for (index, point) in handles.enumerated() {
            let element = NSAccessibilityElement()
            element.setAccessibilityParent(self)
            element.setAccessibilityRole(.button)
            element.setAccessibilityLabel("Corner handle \(ChartCanvasSpec.handlePatches[index])")
            element.setAccessibilityFrame(
                screenRect(localRect: CGRect(x: point.x - r, y: point.y - r, width: 2 * r, height: 2 * r))
            )
            elements.append(element)
        }
        for index in 0..<24 {
            let col = index % 6
            let row = index / 6
            let rect = h.windowRect(column: col, row: row, window: gridWindow)
            let a = geo.toScreen(CGPoint(x: rect.minX, y: rect.minY))
            let b = geo.toScreen(CGPoint(x: rect.maxX, y: rect.maxY))
            let local = CGRect(
                x: min(a.x, b.x),
                y: min(a.y, b.y),
                width: abs(b.x - a.x),
                height: abs(b.y - a.y)
            )
            let pnum = index + 1
            let element = NSAccessibilityElement()
            element.setAccessibilityParent(self)
            element.setAccessibilityRole(.button)
            element.setAccessibilityLabel("Patch \(pnum)")
            var help: [String] = []
            if !h.windowInside(column: col, row: row, rect: rect) {
                help.append("Outside its patch")
            }
            if excludedPatches.contains(pnum) { help.append("Left out") }
            if !help.isEmpty { element.setAccessibilityHelp(help.joined(separator: ", ")) }
            element.setAccessibilityFrame(screenRect(localRect: local))
            elements.append(element)
        }
        setAccessibilityChildren(elements)
    }

    // MARK: Drawing

    private func fillEllipse(_ ctx: CGContext, centre: CGPoint, radius: CGFloat, color: NSColor) {
        ctx.saveGState()
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: CGRect(
            x: centre.x - radius,
            y: centre.y - radius,
            width: 2 * radius,
            height: 2 * radius
        ))
        ctx.restoreGState()
    }

    private func strokeEllipse(_ ctx: CGContext, centre: CGPoint, radius: CGFloat, color: NSColor, lineWidth: CGFloat) {
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.strokeEllipse(in: CGRect(
            x: centre.x - radius,
            y: centre.y - radius,
            width: 2 * radius,
            height: 2 * radius
        ))
        ctx.restoreGState()
    }

    private func fillPolygon(_ ctx: CGContext, points: [CGPoint], color: NSColor) {
        guard points.count >= 3 else { return }
        ctx.saveGState()
        ctx.setFillColor(color.cgColor)
        ctx.beginPath()
        ctx.move(to: points[0])
        for p in points.dropFirst() { ctx.addLine(to: p) }
        ctx.closePath()
        ctx.fillPath()
        ctx.restoreGState()
    }

    private func strokePolygon(_ ctx: CGContext, points: [CGPoint], color: NSColor, lineWidth: CGFloat, dashed: Bool) {
        guard points.count >= 3 else { return }
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(lineWidth)
        if dashed {
            ctx.setLineDash(phase: 0, lengths: [lineWidth * 4.0, lineWidth * 2.0])
        }
        ctx.beginPath()
        ctx.move(to: points[0])
        for p in points.dropFirst() { ctx.addLine(to: p) }
        ctx.closePath()
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func strokeLine(_ ctx: CGContext, from: CGPoint, to: CGPoint, color: NSColor, lineWidth: CGFloat) {
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.beginPath()
        ctx.move(to: from)
        ctx.addLine(to: to)
        ctx.strokePath()
        ctx.restoreGState()
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if pendingFitChart && bounds.width > 1 && bounds.height > 1 {
            pendingFitChart = false
            DispatchQueue.main.async { [weak self] in self?.performFitChart() }
        }
        ctx.setFillColor(theme.nsColor("bg_canvas").cgColor)
        ctx.fill(bounds)

        let geo = geometry
        let image = currentCGImage
        if let image {
            CanvasDraw.drawImage(image, in: geo.imageRect, ctx: ctx, linear: !actual)
            if let crop = currentCropCGImage, let cr = cropRect {
                let a = geo.toScreen(CGPoint(x: cr.minX, y: cr.minY))
                let b = geo.toScreen(CGPoint(x: cr.maxX, y: cr.maxY))
                let target = CGRect(
                    x: a.x,
                    y: a.y,
                    width: max(1.0, b.x - a.x),
                    height: max(1.0, b.y - a.y)
                )
                CanvasDraw.drawImage(crop, in: target, ctx: ctx, linear: !actual)
            }
            requestCropIfNeeded(geo, hasImage: true)
        }

        guard corners.count == 4, let homography = localHomography else { return }
        let handles = geo.screenHandles(corners: corners)
        ctx.saveGState()
        ctx.clip(to: bounds)

        let quad = [handles[0], handles[1], handles[3], handles[2]]
        strokePolygon(
            ctx,
            points: quad,
            color: CanvasDraw.rgba(20, 20, 20, alpha: 140),
            lineWidth: 2.5,
            dashed: false
        )
        strokePolygon(
            ctx,
            points: quad,
            color: CanvasDraw.rgba(242, 242, 242, alpha: 140),
            lineWidth: 1.0,
            dashed: true
        )

        let badgeFont = CanvasText.font(theme.fontSize("size_2xs"), weight: .semibold)
        for p in 0..<24 {
            let pnum = p + 1
            let col = p % 6
            let row = p / 6
            let r = homography.windowRect(column: col, row: row, window: gridWindow)
            let screen = [
                geo.toScreen(CGPoint(x: r.minX, y: r.minY)),
                geo.toScreen(CGPoint(x: r.maxX, y: r.minY)),
                geo.toScreen(CGPoint(x: r.maxX, y: r.maxY)),
                geo.toScreen(CGPoint(x: r.minX, y: r.maxY)),
            ]
            let isExcluded = excludedPatches.contains(pnum)
            let isOutside = !homography.windowInside(column: col, row: row, rect: r)

            if isExcluded {
                fillPolygon(ctx, points: screen, color: CanvasDraw.rgba(20, 20, 20, alpha: 120))
            }
            strokePolygon(
                ctx,
                points: screen,
                color: theme.nsColor("overlay_halo"),
                lineWidth: 3.0,
                dashed: false
            )
            if isOutside {
                strokePolygon(
                    ctx,
                    points: screen,
                    color: theme.nsColor("status_warn_text"),
                    lineWidth: 1.8,
                    dashed: true
                )
            } else if isExcluded {
                strokePolygon(
                    ctx,
                    points: screen,
                    color: theme.nsColor("text_muted"),
                    lineWidth: 1.3,
                    dashed: true
                )
            } else {
                strokePolygon(
                    ctx,
                    points: screen,
                    color: theme.nsColor("overlay_stroke"),
                    lineWidth: 1.4,
                    dashed: false
                )
            }
            if isExcluded {
                // Diagonal cross in the last pen.
                let crossColor: NSColor
                let crossWidth: CGFloat
                if isOutside {
                    crossColor = theme.nsColor("status_warn_text")
                    crossWidth = 1.8
                } else {
                    crossColor = theme.nsColor("text_muted")
                    crossWidth = 1.3
                }
                ctx.saveGState()
                ctx.setStrokeColor(crossColor.cgColor)
                ctx.setLineWidth(crossWidth)
                if isOutside {
                    ctx.setLineDash(phase: 0, lengths: [crossWidth * 4.0, crossWidth * 2.0])
                }
                ctx.beginPath()
                ctx.move(to: screen[0])
                ctx.addLine(to: screen[2])
                ctx.move(to: screen[1])
                ctx.addLine(to: screen[3])
                ctx.strokePath()
                ctx.restoreGState()
            }

            let cx = (screen[0].x + screen[1].x + screen[2].x + screen[3].x) / 4.0
            var cy = (screen[0].y + screen[1].y + screen[2].y + screen[3].y) / 4.0
            if ChartCanvasSpec.handlePatches.contains(pnum) {
                cy -= CGFloat(ChartCanvasSpec.handleBadgeOffset)
            }
            let badge = CGRect(x: cx - 12.0, y: cy - 8.0, width: 24.0, height: 16.0)
            ctx.saveGState()
            ctx.setFillColor(CanvasDraw.token(theme, "overlay_badge_bg", alpha: 220.0 / 255.0).cgColor)
            ctx.addPath(CGPath(
                roundedRect: badge,
                cornerWidth: theme.radius("radius_xs"),
                cornerHeight: theme.radius("radius_xs"),
                transform: nil
            ))
            ctx.fillPath()
            ctx.restoreGState()
            let textColor: NSColor
            if isOutside {
                textColor = theme.nsColor("status_warn_text")
            } else if isExcluded {
                textColor = theme.nsColor("text_muted")
            } else {
                textColor = theme.nsColor("text_primary")
            }
            CanvasText.drawLine(
                "\(pnum)",
                x: badge.minX,
                centerY: badge.midY,
                width: badge.width,
                font: badgeFont,
                color: textColor,
                alignment: .center
            )
        }

        for (index, point) in handles.enumerated() {
            let isHover = index == hoverHandle
            let isDrag = index == dragIndex
            let radius = CGFloat(
                (isHover || isDrag)
                    ? ChartCanvasSpec.handleHoverRadius
                    : ChartCanvasSpec.handleRadius
            )
            if isHover && !isDrag {
                strokeEllipse(
                    ctx,
                    centre: point,
                    radius: radius + 4.0,
                    color: CanvasDraw.token(theme, "overlay_stroke", alpha: 140.0 / 255.0),
                    lineWidth: 1.5
                )
            } else if showCue && !isDrag {
                strokeEllipse(
                    ctx,
                    centre: point,
                    radius: radius + 4.0,
                    color: CanvasDraw.token(theme, "overlay_stroke", alpha: 110.0 / 255.0),
                    lineWidth: 1.25
                )
            }
            if index == selectedHandle && hasFocus {
                strokeEllipse(
                    ctx,
                    centre: point,
                    radius: radius + 4.0,
                    color: theme.nsColor("border_focus"),
                    lineWidth: 1.75
                )
            }
            if isDrag {
                for (dx, dy) in [(1.0, 0.0), (-1.0, 0.0), (0.0, 1.0), (0.0, -1.0)] {
                    let a = CGPoint(x: point.x + dx * radius, y: point.y + dy * radius)
                    let b = CGPoint(x: point.x + dx * (radius + 6.0), y: point.y + dy * (radius + 6.0))
                    strokeLine(ctx, from: a, to: b, color: theme.nsColor("overlay_halo"), lineWidth: 4.0)
                    strokeLine(ctx, from: a, to: b, color: theme.nsColor("overlay_stroke"), lineWidth: 1.5)
                }
            }
            let fillKey: String
            if isDrag {
                fillKey = "accent_pressed"
            } else if isHover {
                fillKey = "accent_hover"
            } else {
                fillKey = "accent_fill"
            }
            fillEllipse(ctx, centre: point, radius: radius, color: theme.nsColor(fillKey))
            strokeEllipse(ctx, centre: point, radius: radius, color: theme.nsColor("overlay_halo"), lineWidth: 3.2)
            strokeEllipse(ctx, centre: point, radius: radius, color: theme.nsColor("overlay_stroke"), lineWidth: 2.0)
            fillEllipse(ctx, centre: point, radius: 2.2, color: theme.nsColor("overlay_stroke"))
        }

        if showCue {
            drawCuePill(ctx)
        }
        ctx.restoreGState()
    }

    private func drawCuePill(_ ctx: CGContext) {
        let textFont = CanvasText.font(theme.fontSize("size_sm"), weight: .medium)
        let text = ChartCanvasSpec.firstTimeCueText
        let tw = CanvasText.width(text, font: textFont)
        let iconSize: CGFloat = 14.0
        let pillW = 12.0 + iconSize + 6.0 + tw + 12.0
        let pillH: CGFloat = 28.0
        let pillX = (bounds.width - pillW) / 2.0
        let pillY: CGFloat = 10.0
        let pill = CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
        ctx.saveGState()
        ctx.setFillColor(CanvasDraw.token(theme, "overlay_badge_bg", alpha: 235.0 / 255.0).cgColor)
        ctx.addPath(CGPath(
            roundedRect: pill,
            cornerWidth: theme.radius("radius_md"),
            cornerHeight: theme.radius("radius_md"),
            transform: nil
        ))
        ctx.fillPath()
        ctx.setStrokeColor(theme.nsColor("border_default").cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(CGPath(
            roundedRect: pill.insetBy(dx: 0.5, dy: 0.5),
            cornerWidth: theme.radius("radius_md"),
            cornerHeight: theme.radius("radius_md"),
            transform: nil
        ))
        ctx.strokePath()
        ctx.restoreGState()
        if let icon = CanvasIcons.template(
            named: "chart_grid",
            color: theme.nsColor("text_secondary"),
            size: iconSize
        ) {
            icon.draw(
                in: CGRect(
                    x: pillX + 12.0,
                    y: pillY + (pillH - iconSize) / 2.0,
                    width: iconSize,
                    height: iconSize
                ),
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0,
                respectFlipped: true,
                hints: nil
            )
        }
        CanvasText.drawLine(
            text,
            x: pillX + 12.0 + iconSize + 6.0,
            centerY: pillY + pillH / 2.0,
            width: tw + 4.0,
            font: textFont,
            color: theme.nsColor("text_primary")
        )
    }

    // MARK: Full-resolution crop

    private func requestCropIfNeeded(_ geo: ChartCanvasGeometry, hasImage: Bool) {
        guard hasImage, step > 1 else { return }
        guard let required = geo.cropRequest(
            step: step,
            cropRect: cropRect,
            cropImageSize: cropImageSize,
            pendingCrop: pendingCrop
        ) else { return }
        pendingCrop = required
        DispatchQueue.main.async { [weak self] in
            self?.onCropRequested?(required)
        }
    }

    // MARK: Mouse and keyboard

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

    private func localPoint(_ event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    public override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        needsDisplay = true
        return ok
    }

    public override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        needsDisplay = true
        return ok
    }

    public override func mouseDown(with event: NSEvent) {
        let point = localPoint(event)
        if event.buttonNumber == 0 && spaceDown {
            beginPan(point)
            return
        }
        guard corners.count == 4 else {
            super.mouseDown(with: event)
            return
        }
        if event.buttonNumber != 0 {
            super.mouseDown(with: event)
            return
        }
        window?.makeFirstResponder(self)
        let geo = geometry
        if event.modifierFlags.contains(.option) {
            if let patch = geo.patch(at: point, corners: corners) {
                onPatchToggled?(patch)
            }
            return
        }
        if let index = geo.handle(at: point, corners: corners) {
            dragIndex = index
            selectedHandle = index
            let framePoint = geo.toFrame(point)
            let corner = corners[index]
            dragGrab = CGPoint(
                x: corner.x - framePoint.x,
                y: corner.y - framePoint.y
            )
            NSCursor.closedHand.set()
            updateAccessibility()
            needsDisplay = true
            return
        }
        super.mouseDown(with: event)
    }

    private func beginPan(_ point: CGPoint) {
        panning = true
        panOrigin = point
        panStart = pan
        window?.makeFirstResponder(self)
        NSCursor.closedHand.set()
    }

    public override func otherMouseDown(with event: NSEvent) {
        guard corners.count == 4 else {
            super.otherMouseDown(with: event)
            return
        }
        beginPan(localPoint(event))
    }

    public override func otherMouseDragged(with event: NSEvent) {
        if panning {
            dragPan(localPoint(event))
        } else {
            super.otherMouseDragged(with: event)
        }
    }

    public override func otherMouseUp(with event: NSEvent) {
        if panning {
            endPan()
        } else {
            super.otherMouseUp(with: event)
        }
    }

    private func dragPan(_ point: CGPoint) {
        pan = CGPoint(
            x: panStart.x + (point.x - panOrigin.x),
            y: panStart.y + (point.y - panOrigin.y)
        )
        if zoom == nil {
            zoom = 100.0
            actual = false
            pendingCrop = nil
            emitZoomChanged()
        }
        pendingCrop = nil
        needsDisplay = true
    }

    private func endPan() {
        panning = false
        if spaceDown {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
        pendingCrop = nil
        needsDisplay = true
    }

    public override func mouseDragged(with event: NSEvent) {
        let point = localPoint(event)
        if panning {
            dragPan(point)
            return
        }
        guard let index = dragIndex, index < corners.count else { return }
        let framePoint = geometry.toFrame(point)
        corners[index] = CGPoint(
            x: framePoint.x + dragGrab.x,
            y: framePoint.y + dragGrab.y
        )
        needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        let point = localPoint(event)
        if panning && event.buttonNumber == 0 {
            endPan()
            return
        }
        if dragIndex != nil {
            dragIndex = nil
            let over = geometry.handle(at: point, corners: corners)
            hoverHandle = over
            if over != nil {
                NSCursor.openHand.set()
            } else {
                NSCursor.arrow.set()
            }
            dismissFirstTimeCue()
            pendingReport = corners
            updateAccessibility()
            needsDisplay = true
            onCornersChanged?(corners)
            return
        }
        super.mouseUp(with: event)
    }

    public override func mouseMoved(with event: NSEvent) {
        guard corners.count == 4, dragIndex == nil, !panning else {
            super.mouseMoved(with: event)
            return
        }
        let point = localPoint(event)
        let index = geometry.handle(at: point, corners: corners)
        if index != hoverHandle {
            hoverHandle = index
            needsDisplay = true
        }
        if index != nil || spaceDown {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    public override func mouseExited(with event: NSEvent) {
        hoverHandle = nil
        if dragIndex == nil && !panning {
            if spaceDown {
                NSCursor.openHand.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        needsDisplay = true
        super.mouseExited(with: event)
    }

    public override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags
        switch event.keyCode {
        case 49:
            spaceDown = true
            NSCursor.openHand.set()
            return
        case 36, 76:
            super.keyDown(with: event)
            return
        case 48:
            let step = (event.modifierFlags.contains(.shift)) ? -1 : 1
            selectedHandle = (selectedHandle + step + 4) % 4
            updateAccessibility()
            needsDisplay = true
            return
        case 123, 124, 125, 126:
            guard corners.count == 4, selectedHandle < corners.count else { return }
            var dx = 0.0
            var dy = 0.0
            if event.keyCode == 123 { dx = -1.0 }
            if event.keyCode == 124 { dx = 1.0 }
            if event.keyCode == 125 { dy = 1.0 }
            if event.keyCode == 126 { dy = -1.0 }
            let stepPx = modifiers.contains(.shift) ? 10.0 : 1.0
            corners[selectedHandle] = CGPoint(
                x: corners[selectedHandle].x + dx * stepPx,
                y: corners[selectedHandle].y + dy * stepPx
            )
            dismissFirstTimeCue()
            pendingReport = corners
            updateAccessibility()
            needsDisplay = true
            onCornersChanged?(corners)
            return
        default:
            break
        }
        if modifiers.intersection([.control, .command, .option]).isEmpty,
           !modifiers.contains(.shift),
           let chars = event.charactersIgnoringModifiers?.lowercased() {
            if chars == "r" {
                dismissFirstTimeCue()
                onRotateRequested?()
                return
            }
            if chars == "f" {
                dismissFirstTimeCue()
                onFlipRequested?()
                return
            }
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

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if pendingFitChart && newSize.width > 1 && newSize.height > 1 {
            pendingFitChart = false
            DispatchQueue.main.async { [weak self] in self?.performFitChart() }
        }
        updateAccessibility()
        scheduleZoomReport()
    }
}

enum CanvasGrid {
    static func equal(_ a: [CGPoint], _ b: [CGPoint]) -> Bool {
        guard a.count == b.count else { return false }
        for (p, q) in zip(a, b) {
            if abs(Double(p.x - q.x)) > 1e-9 || abs(Double(p.y - q.y)) > 1e-9 {
                return false
            }
        }
        return true
    }
}
