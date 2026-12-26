import Foundation

/// Pure geometry of the C-41 results layout: column widths, compact
/// switch and breakpoints, card heights, the six matrix slots and the
/// Print table band.
public enum ColourMatrixLayout {
    // MARK: Workbench and columns

    /// Narrowest workbench width the two columns keep (294 pt each).
    public static let minimumWidth: CGFloat = 600
    /// Cap of the centred workbench column.
    public static let maximumWidth: CGFloat = 1280
    /// Gap between the left stack and the matrix column, and between nodes.
    public static let columnSpacing: CGFloat = 12
    /// Compact layout below this width (left column under 460 pt).
    public static let compactBreakpoint: CGFloat = 932

    public struct Metrics: Equatable, Sendable {
        public let width: CGFloat
        public let leftWidth: CGFloat
        public let rightWidth: CGFloat
        public let compact: Bool
        public let bandCompact: Bool
        public let bandHeight: CGFloat
        public let node1Height: CGFloat
        public let node2Height: CGFloat
        public let node3Height: CGFloat
        public let leftColumnHeight: CGFloat
    }

    public static func clampedWidth(_ width: CGFloat) -> CGFloat {
        guard width.isFinite else { return maximumWidth }
        return min(max(width, minimumWidth), maximumWidth)
    }

    /// Left width `floor((A - 12) / 2)`, right the remainder; both columns
    /// end on the same line.
    public static func metrics(forWidth rawWidth: CGFloat) -> Metrics {
        let width = clampedWidth(rawWidth)
        let left = ((width - columnSpacing) / 2).rounded(.down)
        let right = width - columnSpacing - left
        let compact = width < compactBreakpoint
        let node1 = node1Height(compact: compact)
        let node2 = node2Height(compact: compact)
        return Metrics(
            width: width,
            leftWidth: left,
            rightWidth: right,
            compact: compact,
            bandCompact: width < bandCompactBreakpoint,
            bandHeight: bandHeight(forWidth: width),
            node1Height: node1,
            node2Height: node2,
            node3Height: node3Height(compact: compact),
            leftColumnHeight: node1 + columnSpacing + node2
        )
    }

    // MARK: Card geometry

    public static let cardInset: CGFloat = 16
    public static let regularHeaderHeight: CGFloat = 40
    public static let compactHeaderHeight: CGFloat = 56
    public static let compactHeaderTitleCenterY: CGFloat = 18
    public static let compactHeaderCountCenterY: CGFloat = 38
    public static let slopeSlotHeight: CGFloat = 48
    public static let regularFooterHeight: CGFloat = 44
    public static let compactStockFooterHeight: CGFloat = 64
    public static let compactStockFirstLineCenterY: CGFloat = 20
    public static let compactStockSecondLineCenterY: CGFloat = 42
    public static let regularGammaStripHeight: CGFloat = 44
    public static let compactGammaStripHeight: CGFloat = 64
    public static let compactGammaFirstLineCenterY: CGFloat = 17
    public static let compactGammaSliderCenterY: CGFloat = 45
    public static let gainAreaHeight: CGFloat = 112
    public static let gainSlotHeight: CGFloat = 32
    public static let gainInset: CGFloat = 8
    public static let trimsNoteHeight: CGFloat = 44
    public static let instructionHeight: CGFloat = 44
    public static let strengthHeight: CGFloat = 44
    public static let matrixFooterHeight: CGFloat = 44

    public static func headerHeight(compact: Bool) -> CGFloat {
        compact ? compactHeaderHeight : regularHeaderHeight
    }

    /// Height of node 3's instruction area for `lines` wrapped lines: the base
    /// 44 pt holds two lines; each further line is taken from the six slots.
    public static func instructionHeight(forLines lines: Int) -> CGFloat {
        instructionHeight + CGFloat(max(0, lines - 2)) * bandLineHeight
    }

    public static func gammaStripHeight(compact: Bool) -> CGFloat {
        compact ? compactGammaStripHeight : regularGammaStripHeight
    }

    public static func footerHeight(compact: Bool) -> CGFloat {
        compact ? compactStockFooterHeight : regularFooterHeight
    }

    /// Node 1: header, three 48 pt slopes and the 44 pt settings footer.
    public static func node1Height(compact: Bool) -> CGFloat {
        headerHeight(compact: compact) + 3 * slopeSlotHeight + regularFooterHeight
    }

    /// Node 2: header, Gamma strip, gain area, trims note and stock footer.
    public static func node2Height(compact: Bool) -> CGFloat {
        headerHeight(compact: compact)
            + gammaStripHeight(compact: compact)
            + gainAreaHeight
            + trimsNoteHeight
            + footerHeight(compact: compact)
    }

    /// Node 3 matches the left column: node 1 + 12 + node 2.
    public static func node3Height(compact: Bool) -> CGFloat {
        node1Height(compact: compact) + columnSpacing + node2Height(compact: compact)
    }

    public static let slopeControls = ["Cyan Slope", "Magenta Slope", "Yellow Slope"]
    public static let gainControls = ["Gain R", "Gain G", "Gain B"]
    public static let matrixControls = [
        "Cyan from Magenta",
        "Cyan from Yellow",
        "Magenta from Cyan",
        "Magenta from Yellow",
        "Yellow from Cyan",
        "Yellow from Magenta",
    ]
    public static let matrixSlotCount = 6

    /// Slot index of a matrix control by literal control name.
    public static func slotIndex(for control: String) -> Int? {
        matrixControls.firstIndex(of: control)
    }

    /// Literal control name of a matrix slot.
    public static func slotControl(at index: Int) -> String? {
        guard matrixControls.indices.contains(index) else { return nil }
        return matrixControls[index]
    }

    /// Compact rows apply to slopes and matrix rows only; gains stay on one line.
    public static func usesCompactRow(control: String) -> Bool {
        slopeControls.contains(control) || slotIndex(for: control) != nil
    }

    // MARK: Matrix slots

    /// Top of the six slots (header, instruction, strength) and bottom
    /// (before the 44 pt footer), relative to the matrix card's top.
    public static func matrixSlotStart(
        compact: Bool,
        instructionHeight: CGFloat = 44
    ) -> CGFloat {
        headerHeight(compact: compact) + instructionHeight + strengthHeight
    }

    public static func matrixSlotEnd(
        compact: Bool,
        totalHeight: CGFloat? = nil,
        instructionHeight: CGFloat = 44
    ) -> CGFloat {
        let total = totalHeight ?? node3Height(compact: compact)
        return max(
            matrixSlotStart(compact: compact, instructionHeight: instructionHeight),
            total - matrixFooterHeight
        )
    }

    /// Seven boundaries of the six equally divided slots, each interior
    /// boundary rounded to a device pixel from its exact position.
    public static func matrixSlotBoundaries(
        compact: Bool,
        scale: CGFloat = 1,
        totalHeight: CGFloat? = nil,
        instructionHeight: CGFloat = 44
    ) -> [CGFloat] {
        let deviceScale = scale.isFinite && scale > 0 ? scale : 1
        let start = matrixSlotStart(compact: compact, instructionHeight: instructionHeight)
        let end = matrixSlotEnd(
            compact: compact,
            totalHeight: totalHeight,
            instructionHeight: instructionHeight
        )
        let span = end - start
        var boundaries: [CGFloat] = [start]
        for index in 1..<matrixSlotCount {
            let raw = start + span * CGFloat(index) / CGFloat(matrixSlotCount)
            let rounded = (raw * deviceScale).rounded() / deviceScale
            boundaries.append(min(max(rounded, boundaries[index - 1]), end))
        }
        boundaries.append(end)
        return boundaries
    }

    // MARK: Print table band

    public static let bandCompactBreakpoint: CGFloat = 840
    public static let regularBandHeight: CGFloat = 56
    public static let bandCompactHeight: CGFloat = 80
    public static let bandNoteMinimumHeight: CGFloat = 20
    public static let bandLineHeight: CGFloat = 16
    public static let bandLabelWidth: CGFloat = 96
    public static let bandPickerWidth: CGFloat = 360
    public static let bandPickerHeight: CGFloat = 24
    public static let bandPickerGap: CGFloat = 20
    public static let bandLabelPickerCenterY: CGFloat = 28
    public static let bandCompactFileCenterY: CGFloat = 57

    /// Height of the band from the width and the wrapped line counts of the
    /// sizing file name and the missing-table note.
    public static func bandHeight(
        forWidth rawWidth: CGFloat,
        fileLines: Int = 1,
        noteLines: Int = 0
    ) -> CGFloat {
        let width = clampedWidth(rawWidth)
        let base: CGFloat = width < bandCompactBreakpoint ? bandCompactHeight : regularBandHeight
        let extraFile = CGFloat(max(0, fileLines - 1)) * bandLineHeight
        let note: CGFloat = noteLines > 0
            ? max(bandNoteMinimumHeight, CGFloat(noteLines) * bandLineHeight + 4)
            : 0
        return base + extraFile + note
    }

    /// Horizontal origin of the picker inside the band.
    public static var bandPickerX: CGFloat { cardInset + bandLabelWidth }
    /// Horizontal origin of the file name inside the band.
    public static func bandFileX(compact: Bool) -> CGFloat {
        compact ? bandPickerX : bandPickerX + bandPickerWidth + bandPickerGap
    }
    /// Width available to the file name for a band `width` wide.
    public static func bandFileWidth(forWidth rawWidth: CGFloat) -> CGFloat {
        let width = clampedWidth(rawWidth)
        let compact = width < bandCompactBreakpoint
        return max(0, width - bandFileX(compact: compact) - cardInset)
    }
    /// Width available to the note for a band `width` wide.
    public static func bandNoteWidth(forWidth rawWidth: CGFloat) -> CGFloat {
        max(0, clampedWidth(rawWidth) - bandPickerX - cardInset)
    }

    /// The longer SP-3000 form used only to size the band; a displayed name
    /// always comes from the service.
    public static func sizingFileName(_ file: String) -> String {
        guard let range = file.range(of: "Minilab_") else { return file }
        return file.replacingCharacters(in: range, with: "MinilabSP3000_")
    }

    // MARK: Row and control geometry

    public static let rowInset: CGFloat = 16
    public static let valueSlotWidth: CGFloat = 68
    public static let valueEdgeInset: CGFloat = 104
    public static let tickGap: CGFloat = 4
    public static let tickWidth: CGFloat = 12
    public static let noteGap: CGFloat = 8
    public static let noteWidth: CGFloat = 80
    public static let copyHitInset: CGFloat = 7
    public static let flagChipGap: CGFloat = 12
    public static let compactLineOffset: CGFloat = 9
    public static let compactRowHeight: CGFloat = 24

    public static let gammaLabelWidth: CGFloat = 56
    public static let gammaTrailingWidth: CGFloat = 164
    public static let gammaDigitsWidth: CGFloat = 60
    public static let gammaFeedbackWidth: CGFloat = 56
    public static let gammaTickWidth: CGFloat = 12
    public static let gammaTickGap: CGFloat = 4
    public static let gammaFeedbackTextWidth: CGFloat = 40
    public static let gammaResetWidth: CGFloat = 48
    public static let gammaResetHeight: CGFloat = 24

    public static let strengthLabelWidth: CGFloat = 100
    public static let strengthValueWidth: CGFloat = 50

    public static let popoverWidth: CGFloat = 360
    public static let popoverPadding: CGFloat = 12
    public static let popoverContentWidth: CGFloat = popoverWidth - 2 * popoverPadding
}
