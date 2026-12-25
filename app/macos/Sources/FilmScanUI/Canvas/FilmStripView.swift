import AppKit
import FilmScanCore
import SwiftUI

/// One frame of the Calibration Setup film strip.
public struct FilmStripItem: Identifiable {
    public let id: Int
    public let image: ImageRef?
    public let nsImage: NSImage?
    public let badge: String?
    public let label: String?

    public init(
        id: Int,
        image: ImageRef? = nil,
        nsImage: NSImage? = nil,
        badge: String? = nil,
        label: String? = nil
    ) {
        self.id = id
        self.image = image
        self.nsImage = nsImage
        self.badge = badge
        self.label = label
    }
}

/// Single-row frameless horizontal film strip:
/// 88 pt tall on `bg_strip`, showing the tiles that fit around the chosen frame.
public struct FilmStripView: View {
    public var items: [FilmStripItem]
    public var selectedID: Int?
    public var labelFormat: String
    public var onFrameChosen: (Int) -> Void
    public var onStepRequested: ((Int) -> Void)?
    public var onContextMenu: ((Int) -> [CanvasMenuItem])?

    @Environment(\.colorScheme) private var colorScheme
    @State private var viewWidth: CGFloat = 0
    @FocusState private var focused: Bool

    public init(
        items: [FilmStripItem],
        selectedID: Int? = nil,
        labelFormat: String = "{:04d}.exr",
        onFrameChosen: @escaping (Int) -> Void,
        onStepRequested: ((Int) -> Void)? = nil,
        onContextMenu: ((Int) -> [CanvasMenuItem])? = nil
    ) {
        self.items = items
        self.selectedID = selectedID
        self.labelFormat = labelFormat
        self.onFrameChosen = onFrameChosen
        self.onStepRequested = onStepRequested
        self.onContextMenu = onContextMenu
    }

    private func aspect(for item: FilmStripItem) -> Double {
        if let image = item.image, image.w > 0, image.h > 0 {
            return Double(image.w) / Double(image.h)
        }
        if let ns = item.nsImage, ns.size.width > 0, ns.size.height > 0 {
            return Double(ns.size.width / ns.size.height)
        }
        return ContactSheetGeometry.defaultAspect
    }

    public var body: some View {
        let theme = Theme.resolved(mode: Theme.Mode.from(colorScheme))
        let widths = items.map { ContactSheetGeometry.filmStripTileWidth(aspect: aspect(for: $0)) }
        let selectedIndex = items.firstIndex(where: { $0.id == selectedID }) ?? 0
        let slice = ContactSheetGeometry.filmStripSlice(
            tileWidths: widths,
            selectedIndex: selectedIndex,
            viewWidth: Double(max(viewWidth, 1))
        )
        ZStack(alignment: .topLeading) {
            theme.color("bg_strip")
            GeometryReader { proxy in
                HStack(alignment: .center, spacing: CGFloat(ContactSheetGeometry.filmStripSpacing)) {
                    if let slice {
                        ForEach(Array(slice), id: \.self) { index in
                            let item = items[index]
                            let tileWidth = CGFloat(widths[index])
                            let tileHeight = CGFloat(ContactSheetGeometry.filmStripTileHeight)
                            let selected = item.id == selectedID
                            let label = item.label
                                ?? ContactSheetGeometry.formatLabel(
                                    format: labelFormat,
                                    number: item.id
                                )
                            let tile = CanvasTileView(
                                image: item.image,
                                nsImage: item.nsImage,
                                label: label,
                                badge: item.badge,
                                warning: false,
                                decoding: false,
                                noPreview: false,
                                state: .normal,
                                selected: selected,
                                width: tileWidth,
                                height: tileHeight,
                                theme: theme,
                                onTap: { onFrameChosen(item.id) }
                            )
                            tileWithMenu(tile, itemID: item.id)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, CGFloat(ContactSheetGeometry.filmStripMargin))
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
            }
        }
        .frame(height: theme.size("filmstrip_h"))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(theme.color("border_subtle"))
                .frame(height: 1)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            if newWidth != viewWidth { viewWidth = newWidth }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) {
            onStepRequested?(-1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            onStepRequested?(1)
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Roll film strip")
    }

    @ViewBuilder
    private func tileWithMenu(_ tile: CanvasTileView, itemID: Int) -> some View {
        let menuItems = onContextMenu?(itemID) ?? []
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
}
