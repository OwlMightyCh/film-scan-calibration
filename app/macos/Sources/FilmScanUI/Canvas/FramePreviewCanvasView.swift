import AppKit
import CoreGraphics
import FilmScanCore
import ImageIO
import SwiftUI

// MARK: - Shared canvas support (internal to FilmScanUI)

/// Loads a PNG published by the service once per path and keeps a small sRGB copy.
final class CanvasImageCache {
    static let shared = CanvasImageCache()

    private final class Entry {
        let image: CGImage
        let nsImage: NSImage

        init(image: CGImage) {
            self.image = image
            self.nsImage = NSImage(
                cgImage: image,
                size: NSSize(width: image.width, height: image.height)
            )
        }
    }

    private let cache = NSCache<NSString, Entry>()

    private init() {
        cache.countLimit = 48
        cache.totalCostLimit = 256 * 1024 * 1024
    }

    func image(for ref: ImageRef) -> CGImage? {
        entry(for: ref)?.image
    }

    func nsImage(for ref: ImageRef) -> NSImage? {
        entry(for: ref)?.nsImage
    }

    private func entry(for ref: ImageRef) -> Entry? {
        let key = ref.png as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let url = URL(fileURLWithPath: ref.png)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let raw = CGImageSourceCreateImageAtIndex(
                  source,
                  0,
                  [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
              ) else {
            return nil
        }
        let image = CanvasImageCache.srgbCopy(raw)
        let entry = Entry(image: image)
        let cost = image.bytesPerRow * image.height
        cache.setObject(entry, forKey: key, cost: cost)
        return entry
    }

    private static func srgbCopy(_ raw: CGImage) -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: raw.width,
                  height: raw.height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return raw
        }
        ctx.draw(raw, in: CGRect(x: 0, y: 0, width: raw.width, height: raw.height))
        return ctx.makeImage() ?? raw
    }
}

enum CanvasDraw {
    static func token(_ theme: Theme, _ key: String, alpha: CGFloat = 1.0) -> NSColor {
        let color = theme.nsColor(key)
        return alpha >= 1.0 ? color : color.withAlphaComponent(alpha)
    }

    static func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, alpha: CGFloat) -> NSColor {
        NSColor(
            srgbRed: r / 255.0,
            green: g / 255.0,
            blue: b / 255.0,
            alpha: alpha / 255.0
        )
    }

    static func drawImage(_ image: CGImage, in rect: CGRect, ctx: CGContext, linear: Bool) {
        guard rect.width > 0, rect.height > 0 else { return }
        ctx.saveGState()
        ctx.interpolationQuality = linear ? .high : .none
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        ctx.restoreGState()
    }

    static func strokePolygon(
        _ ctx: CGContext,
        points: [CGPoint],
        color: NSColor,
        lineWidth: CGFloat,
        dashed: Bool = false
    ) {
        guard points.count >= 2 else { return }
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(lineWidth)
        if dashed {
            ctx.setLineDash(phase: 0, lengths: [lineWidth * 4.0, lineWidth * 2.0])
        }
        ctx.beginPath()
        ctx.move(to: points[0])
        for p in points.dropFirst() { ctx.addLine(to: p) }
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func strokeRect(
        _ ctx: CGContext,
        rect: CGRect,
        color: NSColor,
        lineWidth: CGFloat,
        dashed: Bool = false
    ) {
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(lineWidth)
        if dashed {
            ctx.setLineDash(phase: 0, lengths: [lineWidth * 4.0, lineWidth * 2.0])
        }
        ctx.stroke(rect)
        ctx.restoreGState()
    }
}

enum CanvasText {
    enum ElideMode {
        case head
        case tail
        case middle
    }

    static func font(
        _ size: CGFloat,
        weight: NSFont.Weight = .regular,
        tabular: Bool = false
    ) -> NSFont {
        if tabular {
            return NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        }
        return NSFont.systemFont(ofSize: size, weight: weight)
    }

    static func width(_ text: String, font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    static func elided(
        _ text: String,
        font: NSFont,
        maxWidth: CGFloat,
        mode: ElideMode
    ) -> String {
        guard !text.isEmpty else { return text }
        if width(text, font: font) <= maxWidth { return text }
        let ellipsis = "\u{2026}"
        guard width(ellipsis, font: font) <= maxWidth else { return "" }
        let chars = Array(text)
        switch mode {
        case .tail:
            var lo = 0
            var hi = chars.count
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                let candidate = String(chars[0..<mid]) + ellipsis
                if width(candidate, font: font) <= maxWidth { lo = mid } else { hi = mid - 1 }
            }
            return String(chars[0..<lo]) + ellipsis
        case .head:
            var lo = 0
            var hi = chars.count
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                let candidate = ellipsis + String(chars[(chars.count - mid)..<chars.count])
                if width(candidate, font: font) <= maxWidth { lo = mid } else { hi = mid - 1 }
            }
            return ellipsis + String(chars[(chars.count - lo)..<chars.count])
        case .middle:
            var lo = 0
            var hi = chars.count
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                let left = (mid + 1) / 2
                let right = mid - left
                let candidate = String(chars[0..<left]) + ellipsis
                    + String(chars[(chars.count - right)..<chars.count])
                if width(candidate, font: font) <= maxWidth { lo = mid } else { hi = mid - 1 }
            }
            let left = (lo + 1) / 2
            let right = lo - left
            return String(chars[0..<left]) + ellipsis
                + String(chars[(chars.count - right)..<chars.count])
        }
    }

    /// Draws one line of text centred on `centerY` inside the horizontal span
    /// `x ..< x + width`, honouring `alignment`.
    static func drawLine(
        _ text: String,
        x: CGFloat,
        centerY: CGFloat,
        width: CGFloat,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment = .left
    ) {
        guard !text.isEmpty, width > 0 else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byClipping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let rect = CGRect(
            x: x,
            y: centerY - size.height / 2.0,
            width: width,
            height: size.height
        )
        NSAttributedString(string: text, attributes: attrs).draw(in: rect)
    }
}

enum CanvasMenu {
    static func build(_ items: [CanvasMenuItem]) -> NSMenu? {
        guard !items.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for entry in items {
            if entry.isSeparator {
                menu.addItem(.separator())
            } else {
                menu.addItem(
                    ClosureMenuItem.make(
                        title: entry.title,
                        isEnabled: entry.isEnabled,
                        handler: entry.action
                    )
                )
            }
        }
        return menu
    }
}

private final class ClosureMenuItem: NSMenuItem {
    private var handler: (() -> Void)?

    static func make(
        title: String,
        isEnabled: Bool,
        handler: @escaping () -> Void
    ) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, action: nil, keyEquivalent: "")
        item.handler = handler
        item.target = item
        item.action = #selector(fire)
        item.isEnabled = isEnabled
        return item
    }

    @objc private func fire() {
        handler?()
    }
}

enum CanvasIcons {
    static func designDirectory() -> String? {
        FilmScanIcon.designDirectory()
    }

    /// A bundled template SVG (design folder at run time), tinted and sized.
    static func template(named name: String, color: NSColor, size: CGFloat) -> NSImage? {
        guard let dir = designDirectory() else { return nil }
        let url = URL(fileURLWithPath: dir + "/icons/" + name + ".svg")
        guard let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        guard let tinted = image.copy() as? NSImage else { return nil }
        tinted.isTemplate = true
        tinted.lockFocus()
        color.set()
        NSRect(origin: .zero, size: tinted.size).fill(using: .sourceAtop)
        tinted.unlockFocus()
        tinted.isTemplate = false
        tinted.size = NSSize(width: size, height: size)
        return tinted
    }
}

// MARK: - Frame preview

/// Large colour frame preview: sRGB picture on the
/// neutral canvas surround, caption strip, Fit/1:1, pinch and wheel zoom,
/// Space-drag pan and a context menu built by the owning view.
public struct FramePreviewCanvasView: NSViewRepresentable {
    public var imageRef: ImageRef?
    public var nsImage: NSImage?
    public var fullSize: CGSize?
    public var zoom: CanvasZoom
    public var captionLeft: String
    public var captionRight: String
    public var captionRightWarn: Bool
    public var previewStatus: String
    public var emptyMessage: String
    public var contextMenu: (() -> [CanvasMenuItem])?
    public var onPreviousFrame: (() -> Void)?
    public var onNextFrame: (() -> Void)?
    public var onZoomChanged: ((CanvasZoomState) -> Void)?

    public init(
        imageRef: ImageRef? = nil,
        nsImage: NSImage? = nil,
        fullSize: CGSize? = nil,
        zoom: CanvasZoom = .fit,
        captionLeft: String = "",
        captionRight: String = "",
        captionRightWarn: Bool = false,
        previewStatus: String = "",
        emptyMessage: String = "Decoding\u{2026}",
        contextMenu: (() -> [CanvasMenuItem])? = nil,
        onPreviousFrame: (() -> Void)? = nil,
        onNextFrame: (() -> Void)? = nil,
        onZoomChanged: ((CanvasZoomState) -> Void)? = nil
    ) {
        self.imageRef = imageRef
        self.nsImage = nsImage
        self.fullSize = fullSize
        self.zoom = zoom
        self.captionLeft = captionLeft
        self.captionRight = captionRight
        self.captionRightWarn = captionRightWarn
        self.previewStatus = previewStatus
        self.emptyMessage = emptyMessage
        self.contextMenu = contextMenu
        self.onPreviousFrame = onPreviousFrame
        self.onNextFrame = onNextFrame
        self.onZoomChanged = onZoomChanged
    }

    public func makeNSView(context: Context) -> FramePreviewNSView {
        FramePreviewNSView()
    }

    public func updateNSView(_ view: FramePreviewNSView, context: Context) {
        let theme = Theme.resolved(mode: Theme.Mode.from(context.environment.colorScheme))
        view.apply(
            theme: theme,
            imageRef: imageRef,
            nsImageOverride: nsImage,
            fullSize: fullSize,
            inputZoom: zoom,
            captionLeft: captionLeft,
            captionRight: captionRight,
            captionRightWarn: captionRightWarn,
            previewStatus: previewStatus,
            emptyMessage: emptyMessage,
            contextMenu: contextMenu,
            onPreviousFrame: onPreviousFrame,
            onNextFrame: onNextFrame,
            onZoomChanged: onZoomChanged
        )
    }
}

public final class FramePreviewNSView: NSView {
    private var theme = Theme.resolved(mode: .dark)
    private var imageRef: ImageRef?
    private var nsImageOverride: NSImage?
    private var fullSize: CGSize?
    private var captionLeft = ""
    private var captionRight = ""
    private var captionRightWarn = false
    private var previewStatus = ""
    private var emptyMessage = "Decoding\u{2026}"
    private var contextMenuProvider: (() -> [CanvasMenuItem])?
    private var onPreviousFrame: (() -> Void)?
    private var onNextFrame: (() -> Void)?
    private var onZoomChanged: ((CanvasZoomState) -> Void)?

    private var zoomPercent: Int?
    private var actual = false
    private var pan = CGPoint.zero
    private var spaceDown = false
    private var dragging = false
    private var dragOrigin = CGPoint.zero
    private var dragPanStart = CGPoint.zero
    private var lastExternalZoom: CanvasZoom?
    private var loadedPath: String?
    private var lastReportedZoom: CanvasZoomState?
    private var zoomReportScheduled = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Frame preview")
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
        fullSize: CGSize?,
        inputZoom: CanvasZoom,
        captionLeft: String,
        captionRight: String,
        captionRightWarn: Bool,
        previewStatus: String,
        emptyMessage: String,
        contextMenu: (() -> [CanvasMenuItem])?,
        onPreviousFrame: (() -> Void)?,
        onNextFrame: (() -> Void)?,
        onZoomChanged: ((CanvasZoomState) -> Void)?
    ) {
        self.theme = theme
        self.nsImageOverride = nsImageOverride
        self.fullSize = fullSize
        self.captionLeft = captionLeft
        self.captionRight = captionRight
        self.captionRightWarn = captionRightWarn
        self.previewStatus = previewStatus
        self.emptyMessage = emptyMessage
        self.contextMenuProvider = contextMenu
        self.onPreviousFrame = onPreviousFrame
        self.onNextFrame = onNextFrame
        self.onZoomChanged = onZoomChanged

        let newPath = nsImageOverride != nil ? "nsimage" : imageRef?.png
        if newPath != loadedPath {
            loadedPath = newPath
            pan = .zero
        }
        self.imageRef = imageRef
        if lastExternalZoom != inputZoom {
            lastExternalZoom = inputZoom
            if !internalMatches(inputZoom) {
                applyZoom(inputZoom, resetPanIfMode: false, emit: false)
            }
        }
        needsDisplay = true
        scheduleZoomReport()
    }

    private func internalMatches(_ zoom: CanvasZoom) -> Bool {
        switch zoom {
        case .fit:
            return zoomPercent == nil && !actual
        case .actual:
            return actual
        case .percent(let percent):
            guard !actual, let current = zoomPercent else { return false }
            return abs(Double(current) - percent) < 0.5
        }
    }

    private var currentCGImage: CGImage? {
        if let nsImageOverride {
            var rect = CGRect(origin: .zero, size: nsImageOverride.size)
            return nsImageOverride.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }
        guard let imageRef else { return nil }
        return CanvasImageCache.shared.image(for: imageRef)
    }

    private var imagePixelSize: CGSize {
        if let cg = currentCGImage {
            return CGSize(width: cg.width, height: cg.height)
        }
        if let imageRef { return CGSize(width: imageRef.w, height: imageRef.h) }
        return .zero
    }

    private var backingScale: Double {
        Double(window?.backingScaleFactor ?? 1.0)
    }

    private var geometry: FramePreviewGeometry {
        FramePreviewGeometry(
            viewSize: bounds.size,
            imageSize: imagePixelSize,
            fullSize: fullSize,
            zoom: zoomPercent,
            actual: actual,
            pan: pan,
            backingScale: backingScale
        )
    }

    private var zoomState: CanvasZoomState {
        let geo = geometry
        let mode: CanvasZoom
        if actual {
            mode = .actual
        } else if let pct = zoomPercent {
            mode = .percent(Double(pct))
        } else {
            mode = .fit
        }
        return CanvasZoomState(
            zoom: mode,
            label: geo.zoomLabel,
            effectivePercent: geo.effectivePercent,
            actual: actual,
            isFit: !actual && zoomPercent == nil
        )
    }

    private func scheduleZoomReport() {
        guard !zoomReportScheduled else { return }
        zoomReportScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.zoomReportScheduled = false
            let state = self.zoomState
            if self.lastReportedZoom != state {
                self.lastReportedZoom = state
                self.onZoomChanged?(state)
            }
        }
    }

    private func applyZoom(_ mode: CanvasZoom, resetPanIfMode: Bool, emit: Bool) {
        let oldZoom = zoomPercent
        let oldActual = actual
        var changed = false
        switch mode {
        case .fit:
            zoomPercent = nil
            actual = false
            pan = .zero
            changed = true
        case .actual:
            actual = true
            zoomPercent = 100
            pan = .zero
            changed = true
        case .percent(let value):
            let pct = max(FramePreviewGeometry.zoomMin, min(FramePreviewGeometry.zoomMax, Int(CanvasMath.roundHalfEven(value))))
            if zoomPercent != pct || actual { changed = true }
            zoomPercent = pct
            actual = false
        }
        if changed || oldZoom != zoomPercent || oldActual != actual {
            needsDisplay = true
            if emit {
                let state = zoomState
                lastReportedZoom = state
                onZoomChanged?(state)
            }
        }
    }

    private func currentRelativePercent() -> Double {
        if actual { return 100.0 }
        return Double(zoomPercent ?? 100)
    }

    private func zoomBy(factor: Double) {
        guard factor > 0 else { return }
        let target = currentRelativePercent() * factor
        let clamped = max(
            Double(FramePreviewGeometry.zoomMin),
            min(Double(FramePreviewGeometry.zoomMax), target)
        )
        let pct = Int(CanvasMath.roundHalfEven(clamped))
        if !actual && zoomPercent == pct { return }
        zoomPercent = pct
        actual = false
        needsDisplay = true
        let state = zoomState
        lastReportedZoom = state
        onZoomChanged?(state)
    }

    // MARK: Drawing

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(theme.nsColor("bg_canvas").cgColor)
        ctx.fill(bounds)

        let geo = geometry
        if let cg = currentCGImage {
            let target = geo.targetRect
            let avail = geo.availRect
            ctx.saveGState()
            ctx.clip(to: avail)
            CanvasDraw.drawImage(cg, in: target, ctx: ctx, linear: true)
            ctx.setStrokeColor(CanvasDraw.token(theme, "bg_window", alpha: 160.0 / 255.0).cgColor)
            ctx.setLineWidth(1.0)
            ctx.stroke(target)
            ctx.restoreGState()
        } else {
            let font = CanvasText.font(theme.fontSize("size_base"))
            CanvasText.drawLine(
                emptyMessage,
                x: geo.availRect.minX,
                centerY: geo.availRect.midY,
                width: geo.availRect.width,
                font: font,
                color: theme.nsColor("text_on_canvas"),
                alignment: .center
            )
        }
        drawCaptionStrip()
    }

    private func drawCaptionStrip() {
        let barH = CGFloat(FramePreviewGeometry.barHeight)
        let barRect = CGRect(x: 0, y: bounds.height - barH, width: bounds.width, height: barH)
        CanvasDraw.token(theme, "bg_window", alpha: 215.0 / 255.0).setFill()
        barRect.fill()
        let inner = barRect.insetBy(dx: 14, dy: 0)
        let leftFont = CanvasText.font(theme.fontSize("size_xs"), weight: .medium, tabular: true)
        let rightFont = CanvasText.font(theme.fontSize("size_xs"), tabular: true)

        let rightW = captionRight.isEmpty ? 0 : CanvasText.width(captionRight, font: rightFont)
        let statusTxt = previewStatus.isEmpty ? "" : "\u{00B7}  \(previewStatus)"
        let statusW = statusTxt.isEmpty ? 0 : CanvasText.width(statusTxt, font: rightFont) + 10.0
        let maxRightW = rightW > 0 ? min(rightW, inner.width * 0.56) : 0
        let maxLeftW = max(
            60.0,
            inner.width - maxRightW - statusW - (rightW > 0 ? 16.0 : 0.0)
        )
        let shownLeft = CanvasText.elided(
            captionLeft,
            font: leftFont,
            maxWidth: maxLeftW,
            mode: .middle
        )
        CanvasText.drawLine(
            shownLeft,
            x: inner.minX,
            centerY: inner.midY,
            width: maxLeftW,
            font: leftFont,
            color: theme.nsColor("text_primary")
        )
        if !statusTxt.isEmpty {
            let offset = CanvasText.width(shownLeft, font: leftFont) + 10.0
            CanvasText.drawLine(
                statusTxt,
                x: inner.minX + offset,
                centerY: inner.midY,
                width: statusW,
                font: rightFont,
                color: theme.nsColor("text_muted")
            )
        }
        if !captionRight.isEmpty {
            let shownRight = CanvasText.elided(
                captionRight,
                font: rightFont,
                maxWidth: maxRightW + 2.0,
                mode: .tail
            )
            CanvasText.drawLine(
                shownRight,
                x: inner.maxX - maxRightW,
                centerY: inner.midY,
                width: maxRightW,
                font: rightFont,
                color: theme.nsColor(captionRightWarn ? "status_warn_text" : "text_secondary"),
                alignment: .right
            )
        }
    }

    // MARK: Context menu

    public override func menu(for event: NSEvent) -> NSMenu? {
        if let provider = contextMenuProvider {
            return CanvasMenu.build(provider())
        }
        return super.menu(for: event)
    }

    // MARK: Input

    public override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123:
            onPreviousFrame?()
            return
        case 124:
            onNextFrame?()
            return
        case 49:
            spaceDown = true
            NSCursor.openHand.set()
            return
        default:
            break
        }
        if event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           event.charactersIgnoringModifiers?.lowercased() == "z" {
            if actual {
                applyZoom(.fit, resetPanIfMode: true, emit: true)
            } else {
                applyZoom(.actual, resetPanIfMode: true, emit: true)
            }
            return
        }
        super.keyDown(with: event)
    }

    public override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 && !event.isARepeat {
            spaceDown = false
            if !dragging { NSCursor.arrow.set() }
            return
        }
        super.keyUp(with: event)
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if spaceDown && event.buttonNumber == 0 {
            dragging = true
            dragOrigin = point
            dragPanStart = pan
            NSCursor.closedHand.set()
            return
        }
        super.mouseDown(with: event)
    }

    public override func mouseDragged(with event: NSEvent) {
        guard dragging else {
            super.mouseDragged(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        pan = CGPoint(
            x: dragPanStart.x + (point.x - dragOrigin.x),
            y: dragPanStart.y + (point.y - dragOrigin.y)
        )
        needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        guard dragging, event.buttonNumber == 0 else {
            super.mouseUp(with: event)
            return
        }
        dragging = false
        if spaceDown {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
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
