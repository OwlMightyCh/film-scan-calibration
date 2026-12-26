import AppKit
import FilmScanCore
import SwiftUI

public enum ContactSheetTileState: String, Sendable {
    case normal = ""
    case queued
    case active
    case failed
}

/// One frame on the light table or in the film strip: the picture fills the
/// tile, the caption below carries label, warning, badge and state.
public struct ContactSheetItem: Identifiable {
    public let id: Int
    public let image: ImageRef?
    public let nsImage: NSImage?
    public let label: String
    public let badge: String?
    public let warning: Bool
    public let decoding: Bool
    public let noPreview: Bool
    public let state: ContactSheetTileState

    public init(
        id: Int,
        label: String,
        image: ImageRef? = nil,
        nsImage: NSImage? = nil,
        badge: String? = nil,
        warning: Bool = false,
        decoding: Bool = false,
        noPreview: Bool = false,
        state: ContactSheetTileState = .normal
    ) {
        self.id = id
        self.label = label
        self.image = image
        self.nsImage = nsImage
        self.badge = badge
        self.warning = warning
        self.decoding = decoding
        self.noPreview = noPreview
        self.state = state
    }
}

public func canvasTileAccessibleName(
    label: String,
    badge: String?,
    warning: Bool,
    state: ContactSheetTileState,
    selected: Bool
) -> String {
    var text = label
    if !label.isEmpty, label.allSatisfy(\.isNumber) {
        text = "Frame \(label)"
    }
    if let badge, !badge.isEmpty { text += ", \(badge)" }
    if warning { text += ", warning" }
    if !state.rawValue.isEmpty { text += ", \(state.rawValue)" }
    if selected { text += ", selected" }
    return text
}

/// Shared tile drawing for the contact sheet and the film strip.
struct CanvasTileView: View {
    let image: ImageRef?
    let nsImage: NSImage?
    let label: String
    let badge: String?
    let warning: Bool
    let decoding: Bool
    let noPreview: Bool
    let state: ContactSheetTileState
    let selected: Bool
    let width: CGFloat
    let height: CGFloat
    let theme: Theme
    let onTap: (() -> Void)?

    var body: some View {
        let pad = CGFloat(ContactSheetGeometry.pad)
        let capH = CGFloat(ContactSheetGeometry.captionHeight)
        let imgRect = CGRect(
            x: pad,
            y: pad,
            width: max(0, width - 2 * pad),
            height: max(0, height - capH - 2 * pad)
        )
        let captionRect = CGRect(
            x: pad,
            y: height - capH,
            width: max(0, width - 2 * pad),
            height: capH
        )
        let resolved = resolveImage()
        let fit: CGRect = {
            guard !decoding, let resolved else { return imgRect }
            return CanvasMath.fitRect(
                well: imgRect,
                sourceWidth: Double(resolved.size.width),
                sourceHeight: Double(resolved.size.height)
            )
        }()
        let strong = selected || state == .failed
        let labelColor: Color = {
            if state == .failed { return theme.color("status_error_text") }
            if strong { return theme.color("text_primary") }
            if state == .queued { return theme.color("text_muted") }
            return theme.color("text_secondary")
        }()
        let card = ZStack(alignment: .topLeading) {
            if let resolved, !decoding {
                Image(nsImage: resolved)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: fit.width, height: fit.height)
                    .position(x: fit.midX, y: fit.midY)
                    .opacity(opacityForState)
            } else {
                Rectangle()
                    .fill(theme.color("bg_card"))
                    .frame(width: imgRect.width, height: imgRect.height)
                    .position(x: imgRect.midX, y: imgRect.midY)
                if noPreview && !decoding {
                    Text("No preview")
                        .font(.system(size: theme.fontSize("size_xs")))
                        .foregroundStyle(theme.color("text_muted"))
                        .frame(width: imgRect.width, height: imgRect.height)
                        .position(x: imgRect.midX, y: imgRect.midY)
                }
            }
            if state == .active {
                Rectangle()
                    .fill(theme.color("accent_text"))
                    .frame(width: fit.width, height: 2)
                    .position(x: fit.midX, y: fit.maxY + 2)
            }
            if selected || state == .failed {
                RoundedRectangle(cornerRadius: 2)
                    .stroke(
                        state == .failed
                            ? theme.color("status_error_text")
                            : theme.color("border_selection"),
                        lineWidth: 2
                    )
                    .frame(width: fit.width + 4, height: fit.height + 4)
                    .position(x: fit.midX, y: fit.midY)
            }
            caption(strong: strong, labelColor: labelColor)
                .frame(width: captionRect.width, height: captionRect.height)
                .position(x: captionRect.midX, y: captionRect.midY)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        Group {
            if let onTap {
                card
                    .contentShape(Rectangle())
                    .onTapGesture { onTap() }
                    .onHover { hovering in
                        if hovering {
                            NSCursor.pointingHand.set()
                        } else {
                            NSCursor.arrow.set()
                        }
                    }
            } else {
                card
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            Text(canvasTileAccessibleName(
                label: label,
                badge: badge,
                warning: warning,
                state: state,
                selected: selected
            ))
        )
        .accessibilityAddTraits(selected ? .isSelected : AccessibilityTraits())
    }

    private var opacityForState: Double {
        switch state {
        case .queued: return 0.28
        case .active: return 0.55
        default: return 1.0
        }
    }

    private func resolveImage() -> NSImage? {
        if let nsImage { return nsImage }
        guard let image else { return nil }
        return CanvasImageCache.shared.nsImage(for: image)
    }

    @ViewBuilder
    private func caption(strong: Bool, labelColor: Color) -> some View {
        let labelFont = Font.system(
            size: theme.fontSize("size_xs"),
            weight: strong ? .semibold : .regular
        ).monospacedDigit()
        HStack(spacing: 0) {
            Text(label)
                .font(labelFont)
                .foregroundStyle(labelColor)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            if state == .failed {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.color("status_error_text"))
                    .padding(.trailing, 5)
            } else if warning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.color("status_warn_text"))
                    .padding(.trailing, 5)
            }
            if let badge, !badge.isEmpty {
                Text(badge)
                    .font(.system(size: theme.fontSize("size_xs"), weight: .semibold))
                    .foregroundStyle(theme.color("text_primary"))
                    .lineLimit(1)
            }
        }
    }
}

/// Fluid contact sheet: full-field
/// sheets for Convert running, Done, Choose ColorChecker frame and failure;
/// split sheet below the preview on Conversion Setup.
public struct ContactSheetView: View {
    public enum Layout: Equatable, Sendable {
        case splitSheet
        case fullField(loBase: Double)
    }

    public var items: [ContactSheetItem]
    public var selectedID: Int?
    public var layout: Layout
    public var aspectOverride: Double?
    public var onFrameChosen: (Int) -> Void
    public var onContextMenu: ((Int) -> [CanvasMenuItem])?
    public var onTilePixelsChanged: ((Int) -> Void)?
    public var interactive: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @State private var viewSize: CGSize = .zero
    @FocusState private var focused: Bool

    public init(
        items: [ContactSheetItem],
        selectedID: Int? = nil,
        layout: Layout = .splitSheet,
        aspectOverride: Double? = nil,
        onFrameChosen: @escaping (Int) -> Void,
        onContextMenu: ((Int) -> [CanvasMenuItem])? = nil,
        onTilePixelsChanged: ((Int) -> Void)? = nil,
        interactive: Bool = true
    ) {
        self.items = items
        self.selectedID = selectedID
        self.layout = layout
        self.aspectOverride = aspectOverride
        self.onFrameChosen = onFrameChosen
        self.onContextMenu = onContextMenu
        self.onTilePixelsChanged = onTilePixelsChanged
        self.interactive = interactive
    }

    private var aspect: Double {
        if let aspectOverride, aspectOverride > 0 { return aspectOverride }
        for item in items {
            if let image = item.image, image.w > 0, image.h > 0 {
                return Double(image.w) / Double(image.h)
            }
            if let ns = item.nsImage, ns.size.width > 0, ns.size.height > 0 {
                return Double(ns.size.width / ns.size.height)
            }
        }
        return ContactSheetGeometry.defaultAspect
    }

    private func columns(for size: CGSize) -> ContactSheetGeometry.Columns {
        let fieldWidth = max(0.0, Double(size.width) - ContactSheetGeometry.horizontalInset)
        switch layout {
        case .splitSheet:
            return ContactSheetGeometry.splitSheet(fieldWidth: fieldWidth, aspect: aspect)
        case .fullField(let loBase):
            return ContactSheetGeometry.fullField(
                fieldWidth: fieldWidth,
                fieldHeight: max(0.0, Double(size.height) - ContactSheetGeometry.verticalInset),
                count: items.count,
                aspect: aspect,
                loBase: loBase
            )
        }
    }

    public var body: some View {
        let theme = Theme.resolved(mode: Theme.Mode.from(colorScheme))
        let cols = columns(for: viewSize)
        let tileWidth = CGFloat(max(0, cols.tileWidth))
        let tileHeight = CGFloat(ContactSheetGeometry.tileHeight(tileWidth: Double(tileWidth), aspect: aspect))
        let pixels = ContactSheetGeometry.tilePixels(
            tileWidth: Double(tileWidth),
            aspect: aspect,
            backingScale: Double(displayScale)
        )
        ZStack(alignment: .top) {
            theme.color("bg_strip")
            if viewSize.width > 1 && tileWidth > 0 {
                sheetScroll(theme: theme, cols: cols, tileWidth: tileWidth, tileHeight: tileHeight)
            }
        }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(theme.color("border_subtle"))
                .frame(height: 1)
        }
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { newSize in
            if newSize != viewSize { viewSize = newSize }
        }
        .onChange(of: pixels, initial: true) { _, value in
            onTilePixelsChanged?(value)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Contact sheet")
    }

    private func sheetScroll(
        theme: Theme,
        cols: ContactSheetGeometry.Columns,
        tileWidth: CGFloat,
        tileHeight: CGFloat
    ) -> some View {
        ScrollViewReader { proxy in
            if interactive {
                scrollView(
                    theme: theme,
                    cols: cols,
                    tileWidth: tileWidth,
                    tileHeight: tileHeight
                )
                .onChange(of: selectedID) { _, newValue in
                    guard let newValue else { return }
                    proxy.scrollTo(newValue, anchor: .center)
                }
                .focusable()
                .focused($focused)
                .focusEffectDisabled()
                .onKeyPress(.leftArrow) {
                    moveSelection(delta: -1)
                    return .handled
                }
                .onKeyPress(.rightArrow) {
                    moveSelection(delta: 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    moveSelection(delta: -max(1, cols.cols))
                    return .handled
                }
                .onKeyPress(.downArrow) {
                    moveSelection(delta: max(1, cols.cols))
                    return .handled
                }
            } else {
                scrollView(
                    theme: theme,
                    cols: cols,
                    tileWidth: tileWidth,
                    tileHeight: tileHeight
                )
            }
        }
    }

    private func scrollView(
        theme: Theme,
        cols: ContactSheetGeometry.Columns,
        tileWidth: CGFloat,
        tileHeight: CGFloat
    ) -> some View {
        ScrollView(.vertical) {
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.fixed(tileWidth), spacing: CGFloat(ContactSheetGeometry.gap), alignment: .top),
                    count: max(1, cols.cols)
                ),
                alignment: .leading,
                spacing: CGFloat(ContactSheetGeometry.vgap)
            ) {
                ForEach(items) { item in
                    sheetTile(item, theme: theme, tileWidth: tileWidth, tileHeight: tileHeight)
                }
            }
            .padding(.horizontal, CGFloat(ContactSheetGeometry.horizontalInset / 2.0))
            .padding(.vertical, CGFloat(ContactSheetGeometry.verticalInset / 2.0))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .focusEffectDisabled()
    }

    private func sheetTile(
        _ item: ContactSheetItem,
        theme: Theme,
        tileWidth: CGFloat,
        tileHeight: CGFloat
    ) -> some View {
        let tap: (() -> Void)? = interactive ? { onFrameChosen(item.id) } : nil
        let tile = CanvasTileView(
            image: item.image,
            nsImage: item.nsImage,
            label: item.label,
            badge: item.badge,
            warning: item.warning,
            decoding: item.decoding,
            noPreview: item.noPreview,
            state: item.state,
            selected: interactive && item.id == selectedID,
            width: tileWidth,
            height: tileHeight,
            theme: theme,
            onTap: tap
        )
        return tileWithMenu(tile, itemID: item.id)
            .id(item.id)
    }

    @ViewBuilder
    private func tileWithMenu(_ tile: CanvasTileView, itemID: Int) -> some View {
        let menuItems = interactive ? (onContextMenu?(itemID) ?? []) : []
        if menuItems.isEmpty {
            tile
        } else {
            tile.contextMenu {
                ForEach(Array(menuItems.enumerated()), id: \.offset) { _, entry in
                    if entry.isSeparator {
                        Divider()
                    } else {
                        Button(entry.title) { entry.action() }
                            .disabled(!entry.isEnabled)
                    }
                }
            }
        }
    }

    private func moveSelection(delta: Int) {
        guard !items.isEmpty else { return }
        let count = items.count
        let current: Int
        if let selectedID, let idx = items.firstIndex(where: { $0.id == selectedID }) {
            current = idx
        } else {
            current = 0
        }
        let target = min(max(0, current + delta), count - 1)
        if target != current || selectedID == nil {
            onFrameChosen(items[target].id)
        }
    }
}
