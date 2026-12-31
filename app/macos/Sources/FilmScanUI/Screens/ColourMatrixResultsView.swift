import AppKit
import FilmScanCore
import SwiftUI

// MARK: - Width

/// Hands its content the width the page offers. The width comes from an empty
/// strip, so fixed-width content never feeds back into the measure.
struct ColourMatrixWidthReader<Content: View>: View {
    @ViewBuilder let content: (CGFloat) -> Content
    @State private var width = ColourMatrixLayout.minimumWidth

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 0)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.width
                } action: { value in
                    width = value
                }
            content(width)
        }
    }
}

// MARK: - Print table band

/// The Print table band: label, the print table choice (a picker for two
/// tables, static text for one) and the info button with the table file name.
struct ColourMatrixTableBandView: View {
    @Environment(\.theme) private var theme
    let width: CGFloat
    let table: CalibrationColourMatrixTable
    let tables: [CalibrationPrintTableEntry]
    let scanner: CalibrationColourMatrixScanner?
    let scannerController: CalibrationScannerController
    let strengthController: CalibrationStrengthController
    let gammaController: CalibrationStrengthController

    private var labelText: String {
        table.label.isEmpty ? "Print table" : table.label
    }

    private var options: [CalibrationColourMatrixScannerOption] {
        scanner?.options ?? []
    }

    private var hasPicker: Bool { options.count > 1 }

    private var pickerEnabled: Bool {
        scanner?.isEnabled ?? false
    }

    private var selectedToken: String {
        guard let scanner else { return "" }
        if pickerEnabled { return scannerController.selection }
        return scanner.options.first?.token ?? scanner.value
    }

    private var selectedLabel: String {
        guard let scanner else { return tables.first?.label ?? "" }
        return scanner.options.first { $0.token == selectedToken }?.label ?? selectedToken
    }

    private var staticTitle: String? {
        if hasPicker { return selectedLabel }
        if !options.isEmpty { return selectedLabel }
        if let first = tables.first, !first.label.isEmpty { return first.label }
        return nil
    }

    var body: some View {
        HStack(spacing: theme.space("space_2")) {
            Text(labelText)
                .font(theme.font(.sizeBase, weight: .medium))
                .foregroundStyle(theme.color("text_secondary"))
                .lineLimit(1)
                .frame(width: ColourMatrixLayout.tableLabelWidth, alignment: .leading)
                .accessibilityHidden(hasPicker || staticTitle != nil)
            slotView
                .frame(
                    width: hasPicker ? ColourMatrixLayout.tablePickerWidth : nil,
                    height: ColourMatrixLayout.tablePickerHeight,
                    alignment: .leading
                )
            ResultsInfoButton(label: "Print table file") {
                Text(table.file)
                    .font(theme.font(.sizeBase))
                    .foregroundStyle(theme.color("text_primary"))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .accessibilityValue(Text(table.file))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, ColourMatrixLayout.cardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: ColourMatrixLayout.tableBandHeight)
        .background(theme.color("bg_panel"))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var slotView: some View {
        if hasPicker, let scanner {
            Picker(scanner.label, selection: Binding(
                get: { selectedToken },
                set: { token in
                    guard token != scannerController.selection else { return }
                    gammaController.settle()
                    scannerController.choose(token, settling: strengthController)
                }
            )) {
                ForEach(options) { option in
                    Text(option.label).tag(option.token)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.regular)
            .font(theme.font(.sizeBase))
            .frame(
                width: ColourMatrixLayout.tablePickerWidth,
                height: ColourMatrixLayout.tablePickerHeight
            )
            .disabled(!pickerEnabled)
            .help(scanner.help)
            .accessibilityLabel(Text(scanner.label))
            .accessibilityValue(Text(selectedLabel))
            .accessibilityHint(Text(scanner.help))
        } else if let staticTitle {
            Text(staticTitle)
                .font(theme.font(.sizeMd, weight: .medium))
                .foregroundStyle(theme.color("text_primary"))
                .lineLimit(1)
                .frame(height: ColourMatrixLayout.tablePickerHeight, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(scanner?.label ?? labelText))
                .accessibilityValue(Text(staticTitle))
        }
    }
}

// MARK: - Node columns

/// The left stack of nodes 1 and 2 and the height-matched matrix card 3.
struct ColourMatrixNodesView: View {
    @Environment(\.theme) private var theme
    let width: CGFloat
    let results: CalibrationResultsModel
    let colourMatrix: CalibrationColourMatrix
    let changedOnly: Bool
    let strengthController: CalibrationStrengthController
    let gammaController: CalibrationStrengthController
    let feedbackRevision: Int
    @Binding var expandedFlags: Set<String>
    let copiedNames: Set<String>
    let copiedHighlight: String?
    let onCopied: (String) -> Void

    private var cards: [DisplayedPlugin] {
        results.plugins.map { plugin in
            DisplayedPlugin(
                plugin: plugin,
                rows: results.displayedRows(for: plugin, changedOnly: changedOnly),
                subtitle: results.cardSubtitle(for: plugin, changedOnly: changedOnly)
            )
        }
    }

    var body: some View {
        let base = ColourMatrixLayout.metrics(forWidth: width)
        let entries = cards
        if entries.count >= 2 {
            let first = entries[0]
            let second = entries[1]
            let matrix = colourMatrix.matrix
            let requirements = layoutRequirements(base: base, entries: entries, matrix: colourMatrix)
            let metrics = ColourMatrixLayout.metrics(forWidth: width, requirements: requirements)
            let revision = feedbackRevision
            let showsMatrixDetails = colourMatrix.unavailable == nil && !matrix.omitted
            let rollDetails = ResultsNodeDetails(
                count: first.subtitle,
                instruction: nil,
                rows: first.plugin.rows
            )
            let printNote = results.gammaLink?.note ?? ""
            let printDetails = ResultsNodeDetails(
                count: second.subtitle,
                instruction: printNote.isEmpty ? nil : printNote,
                rows: second.plugin.rows
            )
            let matrixDetails: ResultsNodeDetails? = showsMatrixDetails
                ? ResultsNodeDetails(
                    count: matrix.subtitle(changedOnly: changedOnly),
                    instruction: matrix.instruction.isEmpty ? nil : matrix.instruction,
                    rows: matrix.rows
                )
                : nil
            HStack(alignment: .top, spacing: ColourMatrixLayout.columnSpacing) {
                VStack(alignment: .leading, spacing: ColourMatrixLayout.columnSpacing) {
                    ColourMatrixRollCardView(
                        nodeID: first.plugin.title,
                        title: first.plugin.title,
                        details: rollDetails,
                        rows: first.rows,
                        switches: first.plugin.switches,
                        compact: metrics.compact,
                        headerHeight: metrics.headerHeight,
                        rowHeights: Array(metrics.leftRowHeights.prefix(3)),
                        feedbackRevision: revision,
                        expandedFlags: $expandedFlags,
                        copiedNames: copiedNames,
                        copiedHighlight: copiedHighlight,
                        onCopied: onCopied
                    )
                    ColourMatrixPrintCardView(
                        nodeID: second.plugin.title,
                        title: second.plugin.title,
                        details: printDetails,
                        rows: second.rows,
                        switches: second.plugin.switches,
                        gammaLink: results.gammaLink,
                        gammaController: gammaController,
                        gammaAdjustable: results.gammaAdjustable,
                        compact: metrics.compact,
                        headerHeight: metrics.headerHeight,
                        rowHeights: Array(metrics.leftRowHeights.suffix(3)),
                        stockFooterHeight: metrics.stockFooterHeight,
                        feedbackRevision: revision,
                        expandedFlags: $expandedFlags,
                        copiedNames: copiedNames,
                        copiedHighlight: copiedHighlight,
                        onCopied: onCopied
                    )
                }
                .frame(width: metrics.leftWidth, alignment: .topLeading)

                ColourMatrixCardView(
                    matrix: matrix,
                    unavailable: colourMatrix.unavailable,
                    details: matrixDetails,
                    rows: matrix.displayedRows(changedOnly: changedOnly),
                    strength: colourMatrix.strength,
                    strengthController: strengthController,
                    strengthAdjustable: results.strengthAdjustable,
                    feedbackRevision: revision,
                    compact: metrics.compact,
                    headerHeight: metrics.headerHeight,
                    totalHeight: metrics.node3Height,
                    rowHeights: metrics.matrixRowHeights,
                    expandedFlags: $expandedFlags,
                    copiedNames: copiedNames,
                    copiedHighlight: copiedHighlight,
                    onCopied: onCopied
                )
                .frame(width: metrics.rightWidth, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Wrapping requirements

    private func layoutRequirements(
        base: ColourMatrixLayout.Metrics,
        entries: [DisplayedPlugin],
        matrix colourMatrix: CalibrationColourMatrix
    ) -> ColourMatrixLayout.Requirements {
        let compact = base.compact
        let matrix = colourMatrix.matrix
        let titleFont = NSFont.systemFont(
            ofSize: theme.fontSize((compact ? Theme.FontStyle.sizeMd : .sizeTitleSm).rawValue),
            weight: .semibold
        )
        let titleHeight = ColourMatrixTextMeasure.lineHeight(titleFont)
        let titles: [(String, CGFloat)] = [
            (entries[0].plugin.title, base.leftWidth),
            (entries[1].plugin.title, base.leftWidth),
            (matrix.title, base.rightWidth),
        ]
        var titleLines = 1
        for (title, cardWidth) in titles {
            let available = ColourMatrixLayout.headerTitleWidth(cardWidth: cardWidth)
            titleLines = max(
                titleLines,
                ColourMatrixTextMeasure.lineCount(title, width: available, font: titleFont)
            )
        }
        let headerHeight = max(ColourMatrixLayout.headerHeight, CGFloat(titleLines) * titleHeight)

        let digitFont = NSFont.systemFont(
            ofSize: theme.fontSize((compact ? Theme.FontStyle.sizeHeading : .sizeXl).rawValue),
            weight: .semibold
        )
        var digitsWidth = ColourMatrixLayout.valueSlotWidth
        let allRows = entries.flatMap { $0.plugin.rows } + matrix.rows
        for row in allRows where row.numeric {
            let needed = ceil(
                ColourMatrixTextMeasure.lineWidth(row.value, font: digitFont)
                    + 2 * ColourMatrixLayout.copyHitInset
            )
            digitsWidth = max(digitsWidth, needed)
        }

        let labelFont = NSFont.systemFont(
            ofSize: theme.fontSize((compact ? Theme.FontStyle.sizeBase : .sizeMd).rawValue),
            weight: .regular
        )
        let chipFont = NSFont.systemFont(
            ofSize: theme.fontSize(Theme.FontStyle.sizeXs.rawValue),
            weight: .semibold
        )

        let leftRows = leftRowSamples(entries: entries)
        let leftRowHeight = rowRequirement(
            labels: leftRows.map(\.label),
            flagTexts: leftRows.map(\.flagText),
            cardWidth: base.leftWidth,
            compact: compact,
            digitsWidth: digitsWidth,
            labelFont: labelFont,
            chipFont: chipFont,
            digitFont: digitFont
        )
        let matrixFlags = Dictionary(
            matrix.rows.map { ($0.control, $0.flagChipText) },
            uniquingKeysWith: { first, _ in first }
        )
        let matrixLabels = ColourMatrixLayout.matrixControls
        let matrixFlagTexts = matrixLabels.map { control -> String? in
            guard let text = matrixFlags[control], !text.isEmpty else { return nil }
            return text
        }
        let matrixRowHeight = rowRequirement(
            labels: matrixLabels,
            flagTexts: matrixFlagTexts,
            cardWidth: base.rightWidth,
            compact: compact,
            digitsWidth: digitsWidth,
            labelFont: labelFont,
            chipFont: chipFont,
            digitFont: digitFont
        )

        let stockFooterHeight = stockFooterRequirement(
            switches: entries[1].plugin.switches,
            cardWidth: base.leftWidth,
            compact: compact
        )
        return ColourMatrixLayout.Requirements(
            headerHeight: headerHeight,
            leftRowHeight: leftRowHeight,
            matrixRowHeight: matrixRowHeight,
            stockFooterHeight: stockFooterHeight,
            digitsWidth: digitsWidth
        )
    }

    private func leftRowSamples(
        entries: [DisplayedPlugin]
    ) -> [(label: String, flagText: String?)] {
        let rollRows = entries[0].plugin.rows
        let printRows = entries[1].plugin.rows
        var samples: [(label: String, flagText: String?)] = []
        for control in ColourMatrixLayout.slopeControls {
            let row = rollRows.first { $0.control == control }
            samples.append((row?.control ?? control, flagText(for: row)))
        }
        for control in ColourMatrixLayout.gainControls {
            let row = printRows.first { $0.control == control }
            samples.append((row?.control ?? control, flagText(for: row)))
        }
        return samples
    }

    private func flagText(for row: CalibrationResolveRow?) -> String? {
        guard let row, row.isFlagged, !row.flagChipText.isEmpty else { return nil }
        return row.flagChipText
    }

    private func rowRequirement(
        labels: [String],
        flagTexts: [String?],
        cardWidth: CGFloat,
        compact: Bool,
        digitsWidth: CGFloat,
        labelFont: NSFont,
        chipFont: NSFont,
        digitFont: NSFont
    ) -> CGFloat {
        let area = ColourMatrixLayout.rowLabelWidth(
            cardWidth: cardWidth,
            digitsWidth: digitsWidth
        )
        let labelLineHeight = ColourMatrixTextMeasure.lineHeight(labelFont)
        let chipTextWidth = max(0, area - ColourMatrixLayout.flagChipTextInset())
        let digitsHeight = ColourMatrixTextMeasure.lineHeight(digitFont)
        var required = max(ColourMatrixLayout.minimumRowHeight, digitsHeight)
        for (index, label) in labels.enumerated() {
            let labelLines = ColourMatrixTextMeasure.lineCount(
                label,
                width: area,
                font: labelFont
            )
            let labelWidth = ColourMatrixTextMeasure.lineWidth(label, font: labelFont)
            let labelHeight = CGFloat(labelLines) * labelLineHeight
            var candidates = ["At limit"]
            if index < flagTexts.count, let text = flagTexts[index], !text.isEmpty,
               text != "At limit" {
                candidates.append(text)
            }
            for text in candidates {
                let chipLines = ColourMatrixTextMeasure.lineCount(
                    text,
                    width: chipTextWidth,
                    font: chipFont
                )
                let chipHeight = ColourMatrixLayout.flagChipHeight(lines: chipLines)
                let chipWidth = ColourMatrixLayout.flagChipWidth(
                    textWidth: ColourMatrixTextMeasure.lineWidth(text, font: chipFont)
                )
                let inline = !compact
                    && labelWidth + ColourMatrixLayout.flagChipGap + chipWidth <= area
                let needed: CGFloat
                if inline {
                    needed = max(
                        ColourMatrixLayout.minimumRowHeight,
                        max(labelHeight, max(chipHeight, digitsHeight))
                    )
                } else {
                    let stackedHeight = labelHeight + ColourMatrixLayout.stackedChipGap
                        + chipHeight
                    needed = max(ColourMatrixLayout.minimumRowHeight, stackedHeight)
                }
                required = max(required, needed)
            }
        }
        return ceil(required)
    }

    private func stockFooterRequirement(
        switches: [CalibrationSwitch],
        cardWidth: CGFloat,
        compact: Bool
    ) -> CGFloat {
        let nominal = ColourMatrixLayout.footerHeight(compact: compact)
        guard !switches.isEmpty else { return nominal }
        let inner = max(0, cardWidth - 2 * ColourMatrixLayout.cardInset)
        let labelFont = NSFont.systemFont(ofSize: theme.fontSize(Theme.FontStyle.sizeSm.rawValue), weight: .regular)
        let valueFont = NSFont.systemFont(ofSize: theme.fontSize(Theme.FontStyle.sizeSm.rawValue), weight: .semibold)
        let valueLineHeight = ColourMatrixTextMeasure.lineHeight(valueFont)
        func pairHeight(_ item: CalibrationSwitch) -> CGFloat {
            let labelWidth = ColourMatrixTextMeasure.lineWidth(item.label, font: labelFont)
            let valueWidth = max(
                0,
                inner - labelWidth - ColourMatrixLayout.footerPairTextGap
            )
            let lines = ColourMatrixTextMeasure.lineCount(
                item.value,
                width: valueWidth,
                font: valueFont
            )
            return max(
                ColourMatrixLayout.footerLineHeight,
                ceil(CGFloat(lines) * valueLineHeight)
            )
        }
        if compact {
            let stockHeight = pairHeight(switches[0])
            let othersHeight = switches.dropFirst().map(pairHeight).max()
                ?? ColourMatrixLayout.footerLineHeight
            let required = 2 * ColourMatrixLayout.footerVerticalPadding
                + stockHeight + ColourMatrixLayout.compactStockLineGap
                + max(ColourMatrixLayout.footerLineHeight, othersHeight)
            return max(nominal, ceil(required))
        } else {
            let tallest = switches.map(pairHeight).max()
                ?? ColourMatrixLayout.footerLineHeight
            let required = 2 * ColourMatrixLayout.footerVerticalPadding + tallest
            return max(nominal, ceil(required))
        }
    }
}

// MARK: - Node 1

private struct ColourMatrixRollCardView: View {
    @Environment(\.theme) private var theme
    let nodeID: String
    let title: String
    let details: ResultsNodeDetails?
    let rows: [CalibrationResolveRow]
    let switches: [CalibrationSwitch]
    let compact: Bool
    let headerHeight: CGFloat
    let rowHeights: [CGFloat]
    let feedbackRevision: Int
    @Binding var expandedFlags: Set<String>
    let copiedNames: Set<String>
    let copiedHighlight: String?
    let onCopied: (String) -> Void

    var body: some View {
        let shape = RoundedRectangle(
            cornerRadius: theme.radius("radius_lg"),
            style: .continuous
        )
        VStack(alignment: .leading, spacing: 0) {
            ResultsNodeHeaderView(title: title, compact: compact, details: details)
                .frame(height: headerHeight)
            ForEach(Array(ColourMatrixLayout.slopeControls.enumerated()), id: \.offset) {
                index, control in
                let row = rows.first { $0.control == control }
                slot(
                    row: row,
                    control: control,
                    height: index < rowHeights.count
                        ? rowHeights[index] : ColourMatrixLayout.minimumRowHeight
                )
            }
            ColourMatrixFixedFooter(switches: switches)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(theme.color("bg_card")))
        .accessibilityElement(children: .contain)
    }

    private func slot(row: CalibrationResolveRow?, control: String, height: CGFloat) -> some View {
        let key = ResolveNodeKey.key(nodeID: nodeID, control: control)
        return ZStack {
            if let row {
                ResultsValueRowView(
                    row: row,
                    compact: compact,
                    height: height,
                    expanded: expandedFlags.contains(key),
                    setExpanded: { expand in setExpanded(expand, key: key) },
                    marked: copiedNames.contains(key),
                    showCopiedInitially: copiedHighlight == row.control,
                    feedbackRevision: feedbackRevision,
                    onCopied: { onCopied(key) }
                )
                .id(key)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height, alignment: .center)
    }

    private func setExpanded(_ expand: Bool, key: String) {
        if expand {
            expandedFlags.insert(key)
        } else {
            expandedFlags.remove(key)
        }
    }
}

// MARK: - Node 2

private struct ColourMatrixPrintCardView: View {
    @Environment(\.theme) private var theme
    let nodeID: String
    let title: String
    let details: ResultsNodeDetails?
    let rows: [CalibrationResolveRow]
    let switches: [CalibrationSwitch]
    let gammaLink: CalibrationGammaLink?
    let gammaController: CalibrationStrengthController
    let gammaAdjustable: Bool
    let compact: Bool
    let headerHeight: CGFloat
    let rowHeights: [CGFloat]
    let stockFooterHeight: CGFloat
    let feedbackRevision: Int
    @Binding var expandedFlags: Set<String>
    let copiedNames: Set<String>
    let copiedHighlight: String?
    let onCopied: (String) -> Void

    private var gainRows: [CalibrationResolveRow] {
        guard let link = gammaLink else { return rows }
        return rows.filter { $0.control != link.label }
    }

    var body: some View {
        let shape = RoundedRectangle(
            cornerRadius: theme.radius("radius_lg"),
            style: .continuous
        )
        VStack(alignment: .leading, spacing: 0) {
            ResultsNodeHeaderView(title: title, compact: compact, details: details)
                .frame(height: headerHeight)
            if let link = gammaLink {
                ColourMatrixGammaStripView(
                    link: link,
                    controller: gammaController,
                    isEnabled: gammaAdjustable,
                    feedbackRevision: feedbackRevision,
                    compact: compact
                )
            } else {
                Color.clear
                    .frame(height: ColourMatrixLayout.gammaStripHeight(compact: compact))
            }
            ForEach(Array(ColourMatrixLayout.gainControls.enumerated()), id: \.offset) {
                index, control in
                let row = gainRows.first { $0.control == control }
                gainSlot(
                    row: row,
                    control: control,
                    height: index < rowHeights.count
                        ? rowHeights[index] : ColourMatrixLayout.minimumRowHeight
                )
            }
            ColourMatrixStockFooter(
                switches: switches,
                compact: compact,
                height: stockFooterHeight
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(theme.color("bg_card")))
        .accessibilityElement(children: .contain)
    }

    private func gainSlot(row: CalibrationResolveRow?, control: String, height: CGFloat) -> some View {
        let key = ResolveNodeKey.key(nodeID: nodeID, control: control)
        return ZStack {
            if let row {
                ResultsValueRowView(
                    row: row,
                    compact: compact,
                    height: height,
                    expanded: expandedFlags.contains(key),
                    setExpanded: { expand in setExpanded(expand, key: key) },
                    marked: copiedNames.contains(key),
                    showCopiedInitially: copiedHighlight == row.control,
                    feedbackRevision: feedbackRevision,
                    onCopied: { onCopied(key) }
                )
                .id(key)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height, alignment: .center)
    }

    private func setExpanded(_ expand: Bool, key: String) {
        if expand {
            expandedFlags.insert(key)
        } else {
            expandedFlags.remove(key)
        }
    }
}

// MARK: - Node 3: matrix card

struct ColourMatrixCardView: View {
    @Environment(\.theme) private var theme
    let matrix: CalibrationColourMatrixNode
    let unavailable: String?
    let details: ResultsNodeDetails?
    let rows: [CalibrationResolveRow]
    let strength: CalibrationColourMatrixStrength
    let strengthController: CalibrationStrengthController
    let strengthAdjustable: Bool
    let feedbackRevision: Int
    let compact: Bool
    let headerHeight: CGFloat
    let totalHeight: CGFloat
    let rowHeights: [CGFloat]
    @Binding var expandedFlags: Set<String>
    let copiedNames: Set<String>
    let copiedHighlight: String?
    let onCopied: (String) -> Void

    private var visibleControls: Set<String> {
        guard !matrix.omitted else { return [] }
        return Set(rows.map(\.control))
    }

    var body: some View {
        Group {
            if let reason = unavailable, !reason.isEmpty {
                unavailableBody(reason)
            } else {
                matrixBody
            }
        }
    }

    /// No matrix for the shown table: the heading and footprint stay, the
    /// whole body is the reason text, with no count, strength or copy targets.
    private func unavailableBody(_ reason: String) -> some View {
        let shape = RoundedRectangle(
            cornerRadius: theme.radius("radius_lg"),
            style: .continuous
        )
        let painted = VStack(alignment: .leading, spacing: 0) {
            ResultsNodeHeaderView(title: matrix.title, compact: compact, details: nil)
                .frame(height: headerHeight)
            Text(reason)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_secondary"))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, ColourMatrixLayout.cardInset)
                .padding(.vertical, 16)
        }
        .background(shape.fill(theme.color("bg_card")))
        return painted
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: totalHeight, alignment: .top)
            .accessibilityElement(children: .contain)
    }

    private var matrixBody: some View {
        let shape = RoundedRectangle(
            cornerRadius: theme.radius("radius_lg"),
            style: .continuous
        )
        let omitted = matrix.omitted
        let painted = VStack(alignment: .leading, spacing: 0) {
            ResultsNodeHeaderView(title: matrix.title, compact: compact, details: details)
                .frame(height: headerHeight)
            ColourMatrixStrengthRowView(
                strength: strength,
                controller: strengthController,
                isEnabled: strengthAdjustable
            )
            .overlay(alignment: .bottom) {
                if !omitted {
                    ColourMatrixHairline()
                }
            }
            if omitted {
                Text(matrix.instruction)
                    .font(theme.font(.sizeMd, weight: .medium))
                    .foregroundStyle(theme.color("text_primary"))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, ColourMatrixLayout.cardInset)
                    .padding(.vertical, 16)
            } else {
                ForEach(0..<ColourMatrixLayout.matrixSlotCount, id: \.self) { index in
                    let control = ColourMatrixLayout.slotControl(at: index) ?? ""
                    let row = rows.first { $0.control == control }
                    slot(
                        index: index,
                        control: control,
                        row: row,
                        slotHeight: index < rowHeights.count
                            ? rowHeights[index] : ColourMatrixLayout.minimumRowHeight,
                        omitted: omitted
                    )
                }
                ColourMatrixFixedFooter(switches: matrix.switches)
            }
        }
        .background(shape.fill(theme.color("bg_card")))
        return painted
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: totalHeight, alignment: .top)
            .accessibilityElement(children: .contain)
    }

    private func slot(
        index: Int,
        control: String,
        row: CalibrationResolveRow?,
        slotHeight: CGFloat,
        omitted: Bool
    ) -> some View {
        let key = ResolveNodeKey.key(nodeID: matrix.title, control: control)
        let showsDivider = !omitted
            && (index == 2 || index == 4)
            && visibleControls.contains(ColourMatrixLayout.slotControl(at: index - 1) ?? "")
            && visibleControls.contains(control)
        return ZStack {
            if let row {
                ResultsValueRowView(
                    row: row,
                    compact: compact,
                    height: slotHeight,
                    expanded: expandedFlags.contains(key),
                    setExpanded: { expand in setExpanded(expand, key: key) },
                    marked: copiedNames.contains(key),
                    showCopiedInitially: copiedHighlight == row.control,
                    feedbackRevision: feedbackRevision,
                    onCopied: { onCopied(key) }
                )
                .id(key)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: max(0, slotHeight), alignment: .center)
        .overlay(alignment: .top) {
            if showsDivider {
                ColourMatrixHairline("border_subtle")
            }
        }
    }

    private func setExpanded(_ expand: Bool, key: String) {
        if expand {
            expandedFlags.insert(key)
        } else {
            expandedFlags.remove(key)
        }
    }
}

// MARK: - Card parts

struct ColourMatrixHairline: View {
    @Environment(\.theme) private var theme
    let colorKey: String

    init(_ colorKey: String = "border_default") {
        self.colorKey = colorKey
    }

    var body: some View {
        Rectangle()
            .fill(theme.color(colorKey))
            .frame(height: 1)
            .padding(.horizontal, ColourMatrixLayout.cardInset)
    }
}

private struct ColourMatrixStaticPair: View {
    @Environment(\.theme) private var theme
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: ColourMatrixLayout.footerPairTextGap) {
            Text(label)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_secondary"))
                .lineLimit(1)
                .fixedSize()
            Text(value)
                .font(theme.font(.sizeSm, weight: .semibold))
                .foregroundStyle(theme.color("text_primary"))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(value))
    }
}

private struct ColourMatrixFixedFooter: View {
    @Environment(\.theme) private var theme
    let switches: [CalibrationSwitch]

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: ColourMatrixLayout.footerPairGap) {
                ForEach(Array(switches.enumerated()), id: \.offset) { _, item in
                    ColourMatrixStaticPair(label: item.label, value: item.value)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, ColourMatrixLayout.cardInset)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .frame(height: ColourMatrixLayout.settingsHeight)
        .overlay(alignment: .top) {
            ColourMatrixHairline()
        }
    }
}

private struct ColourMatrixStockFooter: View {
    @Environment(\.theme) private var theme
    let switches: [CalibrationSwitch]
    let compact: Bool
    let height: CGFloat

    var body: some View {
        Group {
            if compact {
                VStack(alignment: .leading, spacing: ColourMatrixLayout.compactStockLineGap) {
                    if let first = switches.first {
                        ColourMatrixStaticPair(label: first.label, value: first.value)
                            .frame(
                                maxWidth: .infinity,
                                minHeight: ColourMatrixLayout.footerLineHeight,
                                alignment: .leading
                            )
                    } else {
                        Color.clear.frame(height: ColourMatrixLayout.footerLineHeight)
                    }
                    line(Array(switches.dropFirst()))
                        .frame(
                            maxWidth: .infinity,
                            minHeight: ColourMatrixLayout.footerLineHeight,
                            alignment: .leading
                        )
                }
                .padding(.top, ColourMatrixLayout.footerVerticalPadding)
                .padding(.bottom, ColourMatrixLayout.footerVerticalPadding)
                .padding(.horizontal, ColourMatrixLayout.cardInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: height, alignment: .topLeading)
            } else {
                line(switches)
                    .padding(.horizontal, ColourMatrixLayout.cardInset)
                    .padding(.vertical, ColourMatrixLayout.footerVerticalPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: height, alignment: .center)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) {
            ColourMatrixHairline()
        }
    }

    private func line(_ items: [CalibrationSwitch]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: ColourMatrixLayout.footerPairGap) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                ColourMatrixStaticPair(label: item.label, value: item.value)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Gamma and strength controls

private struct ColourMatrixGammaStripView: View {
    @Environment(\.theme) private var theme
    let link: CalibrationGammaLink
    let controller: CalibrationStrengthController
    let isEnabled: Bool
    let feedbackRevision: Int
    let compact: Bool
    @State private var showCopied = false
    @State private var marked = false
    @State private var resetTask: Task<Void, Never>?

    private var displayText: String {
        if abs(controller.value - link.value) <= 1e-9 {
            return link.text
        }
        return String(format: "%.2f", controller.value)
    }

    private var atFit: Bool {
        controller.isAt(link.fitted)
    }

    private var strong: Bool {
        displayText != "1.00"
    }

    var body: some View {
        Group {
            if compact {
                compactBody
            } else {
                regularBody
            }
        }
        .overlay(alignment: .bottom) {
            ColourMatrixHairline()
        }
        .onChange(of: displayText) { _, _ in clearFeedback() }
        .onChange(of: feedbackRevision) { _, _ in clearFeedback() }
    }

    private var regularBody: some View {
        HStack(spacing: theme.space("space_2")) {
            label
                .frame(width: ColourMatrixLayout.gammaLabelWidth, alignment: .leading)
            slider
                .frame(maxWidth: .infinity)
            resetButton
                .frame(
                    width: ColourMatrixLayout.gammaResetWidth,
                    height: ColourMatrixLayout.gammaResetHeight
                )
            numericColumn
        }
        .padding(.horizontal, ColourMatrixLayout.cardInset)
        .frame(maxWidth: .infinity)
        .frame(height: ColourMatrixLayout.regularGammaStripHeight)
    }

    private var compactBody: some View {
        ZStack(alignment: .top) {
            slider
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .offset(y: ColourMatrixLayout.compactGammaSliderCenterY - 12)
            HStack(spacing: theme.space("space_2")) {
                label
                Spacer(minLength: theme.space("space_2"))
                resetButton
                    .frame(
                        width: ColourMatrixLayout.gammaResetWidth,
                        height: ColourMatrixLayout.gammaResetHeight
                    )
                numericColumn
            }
            .frame(maxWidth: .infinity)
            .frame(height: ColourMatrixLayout.compactGammaFirstLineHeight)
        }
        .padding(.horizontal, ColourMatrixLayout.cardInset)
        .frame(maxWidth: .infinity)
        .frame(height: ColourMatrixLayout.compactGammaStripHeight, alignment: .top)
    }

    private var label: some View {
        Text(link.label)
            .font(theme.font(.sizeBase, weight: .medium))
            .foregroundStyle(theme.color("text_primary"))
            .lineLimit(1)
            .accessibilityHidden(true)
    }

    private var slider: some View {
        ResolveSliderView(
            controller: controller,
            accessibilityLabel: link.label,
            valueText: displayText,
            help: link.help,
            isDisabled: !isEnabled
        )
    }

    private var resetButton: some View {
        Button("Reset") {
            clearFeedback()
            controller.restore(to: link.fitted)
        }
        .buttonStyle(ResolveSmallButtonStyle(theme: theme, width: ColourMatrixLayout.gammaResetWidth))
        .disabled(!isEnabled || atFit)
        .help("Restore fitted Gamma")
        .accessibilityLabel(Text("Restore fitted Gamma"))
    }

    private var numericColumn: some View {
        HStack(spacing: 0) {
            tick
                .frame(width: ColourMatrixLayout.tickWidth)
            Color.clear.frame(width: ColourMatrixLayout.tickGap)
            digitsBlock
                .frame(width: ColourMatrixLayout.valueSlotWidth, alignment: .trailing)
        }
    }

    private var digitsBlock: some View {
        ZStack(alignment: .trailing) {
            if isEnabled {
                CopyValueButton(
                    value: displayText,
                    strong: strong,
                    compact: compact,
                    accessibilityLabel: "Copy \(link.label) value",
                    action: copy
                )
                .offset(x: ColourMatrixLayout.copyHitInset)
            } else {
                Text(displayText)
                    .font(theme.font(
                        compact ? .sizeHeading : .sizeXl,
                        weight: strong ? .semibold : .regular
                    ))
                    .foregroundStyle(theme.color(strong ? "text_primary" : "text_muted"))
                    .lineLimit(1)
                    .accessibilityLabel(Text(link.label))
                    .accessibilityValue(Text(displayText))
            }
            Text("Copied")
                .font(theme.font(.sizeXs, weight: .semibold))
                .foregroundStyle(theme.color("status_pass_text"))
                .lineLimit(1)
                .opacity(showCopied ? 1 : 0)
                .offset(y: ColourMatrixLayout.feedbackBelowCentre)
                .accessibilityHidden(true)
        }
    }

    private var tick: some View {
        Text(marked ? "\u{2713}" : " ")
            .font(theme.font(.sizeSm, weight: .semibold))
            .foregroundStyle(theme.color("status_pass_text"))
            .frame(maxWidth: .infinity, alignment: .center)
            .accessibilityHidden(true)
    }

    private func clearFeedback() {
        showCopied = false
        marked = false
        resetTask?.cancel()
    }

    private func copy() {
        guard isEnabled else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(displayText, forType: .string)
        showCopied = true
        marked = true
        ColourMatrixAnnounce.copied()
        resetTask?.cancel()
        resetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled {
                showCopied = false
            }
        }
    }
}

private struct ColourMatrixStrengthRowView: View {
    @Environment(\.theme) private var theme
    let strength: CalibrationColourMatrixStrength
    let controller: CalibrationStrengthController
    let isEnabled: Bool

    private var valueText: String {
        if controller.units == strength.percent { return strength.text }
        return "\(controller.units)%"
    }

    var body: some View {
        HStack(spacing: theme.space("space_2")) {
            Text(strength.label)
                .font(theme.font(.sizeBase, weight: .medium))
                .foregroundStyle(theme.color("text_primary"))
                .lineLimit(1)
                .accessibilityHidden(true)
                .frame(width: ColourMatrixLayout.strengthLabelWidth, alignment: .leading)
            ResolveSliderView(
                controller: controller,
                accessibilityLabel: strength.label,
                valueText: valueText,
                help: strength.help,
                isDisabled: !isEnabled
            )
            .frame(maxWidth: .infinity)
            Text(valueText)
                .font(theme.font(.sizeVal, weight: .semibold))
                .foregroundStyle(theme.color("text_primary"))
                .lineLimit(1)
                .frame(width: ColourMatrixLayout.strengthPercentWidth, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, ColourMatrixLayout.cardInset)
        .frame(maxWidth: .infinity)
        .frame(height: ColourMatrixLayout.strengthHeight)
    }
}
