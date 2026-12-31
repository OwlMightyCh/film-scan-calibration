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

    // MARK: Fixed dimensions

    /// Inset of a card's content and of the inset rules.
    public static let cardInset: CGFloat = 16
    /// Height of every node header.
    public static let headerHeight: CGFloat = 44
    /// Side of the square info button; its slot is always reserved.
    public static let infoButtonSize: CGFloat = 24
    /// Minimum gap between a header title and the info button.
    public static let headerSpacing: CGFloat = 8
    /// Height of the Print table band.
    public static let tableBandHeight: CGFloat = 44
    /// Width of the `Print table` label allocation.
    public static let tableLabelWidth: CGFloat = 96
    /// Width of the print table picker or static title slot.
    public static let tablePickerWidth: CGFloat = 360
    /// Height of the print table picker or static title slot.
    public static let tablePickerHeight: CGFloat = 24
    /// Minimum height of every numeric value row.
    public static let minimumRowHeight: CGFloat = 44
    /// Height of the settings footer and of the regular stock footer.
    public static let settingsHeight: CGFloat = 40
    /// Height of the compact stock footer with one-line stock.
    public static let compactStockFooterHeight: CGFloat = 60
    public static let compactStockFirstLineCenterY: CGFloat = 20
    public static let compactStockSecondLineCenterY: CGFloat = 40
    /// Height of the Gamma adjustment row.
    public static let regularGammaStripHeight: CGFloat = 48
    /// Height of the compact Gamma adjustment block.
    public static let compactGammaStripHeight: CGFloat = 68
    /// Height of the first line of the compact Gamma block.
    public static let compactGammaFirstLineHeight: CGFloat = 40
    /// Centre of the compact Gamma slider from the block top.
    public static let compactGammaSliderCenterY: CGFloat = 52
    /// Height of the matrix strength adjustment row.
    public static let strengthHeight: CGFloat = 48
    /// Width of the Gamma label allocation.
    public static let gammaLabelWidth: CGFloat = 56
    /// Size of the Reset button.
    public static let gammaResetWidth: CGFloat = 48
    public static let gammaResetHeight: CGFloat = 24
    /// Width of the matrix strength label allocation.
    public static let strengthLabelWidth: CGFloat = 104
    /// Width of the matrix strength percentage allocation.
    public static let strengthPercentWidth: CGFloat = 56
    /// Height of the numeric copy button.
    public static let numericButtonHeight: CGFloat = 28
    /// Width of the widest prose column.
    public static let proseWidth: CGFloat = 680

    // MARK: Settings footers

    public static let footerLineHeight: CGFloat = 16
    public static let footerVerticalPadding: CGFloat = 12
    public static let footerPairGap: CGFloat = 20
    public static let footerPairTextGap: CGFloat = 6
    public static let compactStockLineGap: CGFloat = 4

    // MARK: Row geometry

    public static let rowInset: CGFloat = 16
    /// Minimum width of the digits allocation.
    public static let valueSlotWidth: CGFloat = 88
    /// Horizontal hit inset of the numeric copy button inside the allocation.
    public static let copyHitInset: CGFloat = 7
    /// `Copied` sits this far below the digits' centre.
    public static let feedbackBelowCentre: CGFloat = 15
    public static let tickGap: CGFloat = 4
    public static let tickWidth: CGFloat = 14
    /// Gap between a label and its chip in one line.
    public static let flagChipGap: CGFloat = 12
    /// Gap between a label and a chip placed below it.
    public static let stackedChipGap: CGFloat = 2
    /// Minimum gap between the label area and the numeric group.
    public static let minimumFlexibleGap: CGFloat = 8

    // MARK: Flag chip

    public static let flagChipIconSize: CGFloat = 11
    public static let flagChipSpacing: CGFloat = 4
    public static let flagChipPadding: CGFloat = 6
    public static let flagChipLineHeight: CGFloat = 13
    public static let flagChipVerticalPadding: CGFloat = 3.5
    public static let flagChipMinHeight: CGFloat = 20

    // MARK: Info popovers

    public static let popoverWidth: CGFloat = 360
    public static let popoverPadding: CGFloat = 12
    public static let popoverContentWidth: CGFloat = popoverWidth - 2 * popoverPadding

    // MARK: Derived widths

    /// Width of the tick slot, its gap and the digits allocation.
    public static func numericGroupWidth(digitsWidth: CGFloat) -> CGFloat {
        tickWidth + tickGap + max(valueSlotWidth, digitsWidth)
    }

    /// Width left for a row's label and chip inside a card `cardWidth` wide.
    public static func rowLabelWidth(
        cardWidth: CGFloat,
        digitsWidth: CGFloat = valueSlotWidth
    ) -> CGFloat {
        max(
            0,
            cardWidth - 2 * rowInset - numericGroupWidth(digitsWidth: digitsWidth)
                - minimumFlexibleGap
        )
    }

    /// Width available to a header title inside a card `cardWidth` wide.
    public static func headerTitleWidth(cardWidth: CGFloat) -> CGFloat {
        max(0, cardWidth - 2 * cardInset - infoButtonSize - headerSpacing)
    }

    /// Width a chip adds around its text.
    public static func flagChipTextInset() -> CGFloat {
        flagChipIconSize + flagChipSpacing + 2 * flagChipPadding
    }

    /// Width of a chip whose text takes `textWidth` on one line.
    public static func flagChipWidth(textWidth: CGFloat) -> CGFloat {
        textWidth + flagChipTextInset()
    }

    /// Height of a chip whose text wraps to `lines` lines.
    public static func flagChipHeight(lines: Int) -> CGFloat {
        max(
            flagChipMinHeight,
            CGFloat(max(1, lines)) * flagChipLineHeight + 2 * flagChipVerticalPadding
        )
    }

    // MARK: Layout inputs and results

    /// Wrapping and value measurements made in the view; every field has the
    /// nominal minimum as its default.
    public struct Requirements: Equatable, Sendable {
        public var headerHeight: CGFloat
        public var leftRowHeight: CGFloat
        public var matrixRowHeight: CGFloat
        public var stockFooterHeight: CGFloat
        public var digitsWidth: CGFloat

        public init(
            headerHeight: CGFloat = ColourMatrixLayout.headerHeight,
            leftRowHeight: CGFloat = ColourMatrixLayout.minimumRowHeight,
            matrixRowHeight: CGFloat = ColourMatrixLayout.minimumRowHeight,
            stockFooterHeight: CGFloat = 0,
            digitsWidth: CGFloat = ColourMatrixLayout.valueSlotWidth
        ) {
            self.headerHeight = headerHeight
            self.leftRowHeight = leftRowHeight
            self.matrixRowHeight = matrixRowHeight
            self.stockFooterHeight = stockFooterHeight
            self.digitsWidth = digitsWidth
        }
    }

    public struct Metrics: Equatable, Sendable {
        public let width: CGFloat
        public let leftWidth: CGFloat
        public let rightWidth: CGFloat
        public let compact: Bool
        public let headerHeight: CGFloat
        public let digitsWidth: CGFloat
        public let leftRowLabelWidth: CGFloat
        public let rightRowLabelWidth: CGFloat
        public let stockFooterHeight: CGFloat
        public let node1Height: CGFloat
        public let node2Height: CGFloat
        public let node3Height: CGFloat
        public let leftColumnHeight: CGFloat
        /// Heights of the six left numeric rows: three slopes, then three gains.
        public let leftRowHeights: [CGFloat]
        /// Heights of the six matrix rows in report order.
        public let matrixRowHeights: [CGFloat]
    }

    public static func clampedWidth(_ width: CGFloat) -> CGFloat {
        guard width.isFinite else { return maximumWidth }
        return min(max(width, minimumWidth), maximumWidth)
    }

    public static func gammaStripHeight(compact: Bool) -> CGFloat {
        compact ? compactGammaStripHeight : regularGammaStripHeight
    }

    /// Nominal stock footer height before wrapping measurements.
    public static func footerHeight(compact: Bool) -> CGFloat {
        compact ? compactStockFooterHeight : settingsHeight
    }

    /// Nominal node 1: header, three 44 pt rows and the 40 pt settings footer.
    public static func node1Height(compact: Bool) -> CGFloat {
        headerHeight + 3 * minimumRowHeight + settingsHeight
    }

    /// Nominal node 2: header, Gamma, three 44 pt rows and the stock footer.
    public static func node2Height(compact: Bool) -> CGFloat {
        headerHeight + gammaStripHeight(compact: compact) + 3 * minimumRowHeight
            + footerHeight(compact: compact)
    }

    /// Nominal node 3 matches the left column: node 1 + 12 + node 2.
    public static func node3Height(compact: Bool) -> CGFloat {
        node1Height(compact: compact) + columnSpacing + node2Height(compact: compact)
    }

    /// Left width `floor((A - 12) / 2)`, right the remainder; wrapping
    /// requirements grow the shorter column so both columns end on one line.
    public static func metrics(
        forWidth rawWidth: CGFloat,
        requirements: Requirements = Requirements(),
        scale: CGFloat = 1
    ) -> Metrics {
        let width = clampedWidth(rawWidth)
        let left = ((width - columnSpacing) / 2).rounded(.down)
        let right = width - columnSpacing - left
        let compact = width < compactBreakpoint
        let header = max(headerHeight, requirements.headerHeight)
        let gamma = gammaStripHeight(compact: compact)
        let stockFooter = max(footerHeight(compact: compact), requirements.stockFooterHeight)
        let leftMinimumRow = max(minimumRowHeight, requirements.leftRowHeight)
        let matrixMinimumRow = max(minimumRowHeight, requirements.matrixRowHeight)
        let digits = max(valueSlotWidth, requirements.digitsWidth)

        let leftFixed = 2 * header + columnSpacing + gamma + settingsHeight + stockFooter
        let rightFixed = header + strengthHeight + settingsHeight
        let leftMinimum = leftFixed + 6 * leftMinimumRow
        let rightMinimum = rightFixed + 6 * matrixMinimumRow
        let total = max(leftMinimum, rightMinimum)

        let leftRowHeights = total > leftMinimum
            ? evenRowHeights(span: total - leftFixed, count: 6, scale: scale)
            : Array(repeating: leftMinimumRow, count: 6)
        let matrixRowHeights = total > rightMinimum
            ? matrixSlotRowHeights(
                headerHeight: header,
                totalHeight: total,
                scale: scale
            )
            : Array(repeating: matrixMinimumRow, count: 6)

        let node1 = header + leftRowHeights[0] + leftRowHeights[1] + leftRowHeights[2]
            + settingsHeight
        let node2 = header + gamma + leftRowHeights[3] + leftRowHeights[4] + leftRowHeights[5]
            + stockFooter
        let node3 = header + strengthHeight + matrixRowHeights.reduce(0, +) + settingsHeight
        return Metrics(
            width: width,
            leftWidth: left,
            rightWidth: right,
            compact: compact,
            headerHeight: header,
            digitsWidth: digits,
            leftRowLabelWidth: rowLabelWidth(cardWidth: left, digitsWidth: digits),
            rightRowLabelWidth: rowLabelWidth(cardWidth: right, digitsWidth: digits),
            stockFooterHeight: stockFooter,
            node1Height: node1,
            node2Height: node2,
            node3Height: node3,
            leftColumnHeight: node1 + columnSpacing + node2,
            leftRowHeights: leftRowHeights,
            matrixRowHeights: matrixRowHeights
        )
    }

    /// Equal row heights filling `span`, each interior boundary rounded to a
    /// device pixel from its exact position.
    private static func evenRowHeights(span: CGFloat, count: Int, scale: CGFloat) -> [CGFloat] {
        let deviceScale = scale.isFinite && scale > 0 ? scale : 1
        let end = max(0, span)
        var boundaries: [CGFloat] = [0]
        for index in 1..<count {
            let raw = end * CGFloat(index) / CGFloat(count)
            let rounded = (raw * deviceScale).rounded() / deviceScale
            boundaries.append(min(max(rounded, boundaries[index - 1]), end))
        }
        boundaries.append(end)
        return zip(boundaries.dropFirst(), boundaries).map { $0 - $1 }
    }

    // MARK: Controls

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

    // MARK: Matrix slots

    /// Top of the six slots: header plus the strength adjustment row.
    public static func matrixSlotStart(headerHeight: CGFloat = ColourMatrixLayout.headerHeight) -> CGFloat {
        headerHeight + strengthHeight
    }

    /// Bottom of the six slots: the settings footer above the card bottom.
    public static func matrixSlotEnd(totalHeight: CGFloat) -> CGFloat {
        max(matrixSlotStart(), totalHeight - settingsHeight)
    }

    /// Seven boundaries of the six equally divided slots, each interior
    /// boundary rounded to a device pixel from its exact position.
    public static func matrixSlotBoundaries(
        totalHeight: CGFloat,
        headerHeight: CGFloat = ColourMatrixLayout.headerHeight,
        scale: CGFloat = 1
    ) -> [CGFloat] {
        let deviceScale = scale.isFinite && scale > 0 ? scale : 1
        let start = matrixSlotStart(headerHeight: headerHeight)
        let end = max(start, totalHeight - settingsHeight)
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

    private static func matrixSlotRowHeights(
        headerHeight: CGFloat,
        totalHeight: CGFloat,
        scale: CGFloat
    ) -> [CGFloat] {
        let boundaries = matrixSlotBoundaries(
            totalHeight: totalHeight,
            headerHeight: headerHeight,
            scale: scale
        )
        return zip(boundaries.dropFirst(), boundaries).map { $0 - $1 }
    }
}
