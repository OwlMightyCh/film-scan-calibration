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
/// tables, static text for one) and the exact basename of the shown table.
struct ColourMatrixTableBandView: View {
    @Environment(\.theme) private var theme
    let width: CGFloat
    let table: CalibrationColourMatrixTable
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

    private var hasTableChoice: Bool { !options.isEmpty }

    private var pickerEnabled: Bool {
        scanner?.isEnabled ?? false
    }

    private var selectedToken: String {
        guard let scanner else { return "" }
        if pickerEnabled { return scannerController.selection }
        return scanner.options.first?.token ?? scanner.value
    }

    private var selectedLabel: String {
        guard let scanner else { return "" }
        return scanner.options.first { $0.token == selectedToken }?.label ?? selectedToken
    }

    var body: some View {
        let workbench = ColourMatrixLayout.clampedWidth(width)
        let compactBand = workbench < ColourMatrixLayout.bandCompactBreakpoint
        let fileX = hasTableChoice
            ? ColourMatrixLayout.bandFileX(compact: compactBand)
            : ColourMatrixLayout.bandPickerX
        let fileWidth = max(0, workbench - fileX - ColourMatrixLayout.cardInset)
        let sizingFile = ColourMatrixLayout.sizingFileName(table.file)
        let fileLines = ColourMatrixTextMeasure.lineCount(
            sizingFile,
            width: fileWidth,
            font: NSFont.systemFont(ofSize: 13),
            characterWrap: true
        )
        let height = ColourMatrixLayout.bandHeight(
            forWidth: workbench,
            fileLines: fileLines
        )
        let fileCenterY = compactBand
            ? ColourMatrixLayout.bandCompactFileCenterY
            : ColourMatrixLayout.bandLabelPickerCenterY
        let shape = RoundedRectangle(
            cornerRadius: theme.radius("radius_lg"),
            style: .continuous
        )
        ZStack(alignment: .topLeading) {
            Text(labelText)
                .font(theme.font(.sizeTitleSm, weight: .semibold))
                .foregroundStyle(theme.color("text_primary"))
                .lineLimit(1)
                .frame(width: ColourMatrixLayout.bandLabelWidth, height: 24, alignment: .leading)
                .offset(x: ColourMatrixLayout.cardInset, y: ColourMatrixLayout.bandLabelPickerCenterY - 12)
                .accessibilityHidden(hasTableChoice)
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
                    width: ColourMatrixLayout.bandPickerWidth,
                    height: ColourMatrixLayout.bandPickerHeight
                )
                .offset(
                    x: ColourMatrixLayout.bandPickerX,
                    y: ColourMatrixLayout.bandLabelPickerCenterY
                        - ColourMatrixLayout.bandPickerHeight / 2
                )
                .disabled(!pickerEnabled)
                .help(scanner.help)
                .accessibilityLabel(Text(scanner.label))
                .accessibilityValue(Text(selectedLabel))
                .accessibilityHint(Text(scanner.help))
            } else if hasTableChoice {
                Text(selectedLabel)
                    .font(theme.font(.sizeBase))
                    .foregroundStyle(theme.color("text_primary"))
                    .lineLimit(1)
                    .frame(
                        width: ColourMatrixLayout.bandPickerWidth,
                        height: ColourMatrixLayout.bandPickerHeight,
                        alignment: .leading
                    )
                    .offset(
                        x: ColourMatrixLayout.bandPickerX,
                        y: ColourMatrixLayout.bandLabelPickerCenterY
                            - ColourMatrixLayout.bandPickerHeight / 2
                    )
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(labelText))
                    .accessibilityValue(Text(selectedLabel))
            }
            Text(table.file)
                .font(theme.font(.sizeBase))
                .foregroundStyle(theme.color("text_primary"))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: fileWidth, alignment: .leading)
                .offset(
                    x: fileX,
                    y: fileCenterY - ColourMatrixLayout.bandLineHeight / 2
                )
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: height, alignment: .topLeading)
        .background(shape.fill(theme.color("bg_card")))
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Node columns

/// The left stack of nodes 1 and 2 and the height-matched matrix card 3.
struct ColourMatrixNodesView: View {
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
    @State private var leftHeight: CGFloat = 0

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
        let metrics = ColourMatrixLayout.metrics(forWidth: width)
        let entries = cards
        if entries.count >= 2 {
            let first = entries[0]
            let second = entries[1]
            let blocked = results.copyBlocked != nil
            let revision = feedbackRevision
            let totalHeight = leftHeight > 0 ? leftHeight : metrics.node3Height
            let innerWidth = max(0, metrics.rightWidth - 2 * ColourMatrixLayout.cardInset)
            let instructionLines = ColourMatrixTextMeasure.lineCount(
                colourMatrix.matrix.instruction,
                width: innerWidth,
                font: NSFont.systemFont(ofSize: 12)
            )
            let instructionHeight = ColourMatrixLayout.instructionHeight(
                forLines: instructionLines
            )
            HStack(alignment: .top, spacing: ColourMatrixLayout.columnSpacing) {
                VStack(alignment: .leading, spacing: ColourMatrixLayout.columnSpacing) {
                    ColourMatrixRollCardView(
                        nodeID: first.plugin.title,
                        title: first.plugin.title,
                        subtitle: first.subtitle,
                        rows: first.rows,
                        switches: first.plugin.switches,
                        compact: metrics.compact,
                        copyBlocked: blocked,
                        feedbackRevision: revision,
                        expandedFlags: $expandedFlags,
                        copiedNames: copiedNames,
                        copiedHighlight: copiedHighlight,
                        onCopied: onCopied
                    )
                    ColourMatrixPrintCardView(
                        nodeID: second.plugin.title,
                        title: second.plugin.title,
                        subtitle: second.subtitle,
                        rows: second.rows,
                        switches: second.plugin.switches,
                        gammaLink: results.gammaLink,
                        gammaController: gammaController,
                        gammaAdjustable: results.gammaAdjustable,
                        compact: metrics.compact,
                        copyBlocked: blocked,
                        feedbackRevision: revision,
                        expandedFlags: $expandedFlags,
                        copiedNames: copiedNames,
                        copiedHighlight: copiedHighlight,
                        onCopied: onCopied
                    )
                }
                .frame(width: metrics.leftWidth, alignment: .topLeading)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { value in
                    leftHeight = value
                }

                ColourMatrixCardView(
                    matrix: colourMatrix.matrix,
                    unavailable: colourMatrix.unavailable,
                    rows: colourMatrix.matrix.displayedRows(changedOnly: changedOnly),
                    subtitle: colourMatrix.matrix.subtitle(changedOnly: changedOnly),
                    strength: colourMatrix.strength,
                    strengthController: strengthController,
                    strengthAdjustable: results.strengthAdjustable,
                    copyBlocked: blocked,
                    feedbackRevision: revision,
                    compact: metrics.compact,
                    totalHeight: totalHeight,
                    instructionHeight: instructionHeight,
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
}

// MARK: - Node 1

private struct ColourMatrixRollCardView: View {
    @Environment(\.theme) private var theme
    let nodeID: String
    let title: String
    let subtitle: String
    let rows: [CalibrationResolveRow]
    let switches: [CalibrationSwitch]
    let compact: Bool
    let copyBlocked: Bool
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
            ColourMatrixNodeHeaderView(title: title, subtitle: subtitle, compact: compact)
            ForEach(Array(ColourMatrixLayout.slopeControls.enumerated()), id: \.offset) { _, control in
                let row = rows.first { $0.control == control }
                slot(row: row, control: control)
            }
            ColourMatrixFixedFooter(switches: switches)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(theme.color("bg_card")))
        .accessibilityElement(children: .contain)
    }

    private func slot(row: CalibrationResolveRow?, control: String) -> some View {
        let key = ResolveNodeKey.key(nodeID: nodeID, control: control)
        return ZStack {
            if let row {
                ColourMatrixValueRowView(
                    row: row,
                    compact: compact,
                    expanded: expandedFlags.contains(key),
                    setExpanded: { expand in setExpanded(expand, key: key) },
                    marked: copiedNames.contains(key),
                    showCopiedInitially: copiedHighlight == row.control,
                    copyBlocked: copyBlocked,
                    feedbackRevision: feedbackRevision,
                    onCopied: { onCopied(key) }
                )
                .id(key)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: ColourMatrixLayout.slopeSlotHeight, alignment: .center)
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
    let subtitle: String
    let rows: [CalibrationResolveRow]
    let switches: [CalibrationSwitch]
    let gammaLink: CalibrationGammaLink?
    let gammaController: CalibrationStrengthController
    let gammaAdjustable: Bool
    let compact: Bool
    let copyBlocked: Bool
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
            ColourMatrixNodeHeaderView(title: title, subtitle: subtitle, compact: compact)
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
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: ColourMatrixLayout.gainInset)
                ForEach(Array(ColourMatrixLayout.gainControls.enumerated()), id: \.offset) { _, control in
                    let row = gainRows.first { $0.control == control }
                    gainSlot(row: row, control: control)
                }
                Color.clear.frame(height: ColourMatrixLayout.gainInset)
            }
            .frame(height: ColourMatrixLayout.gainAreaHeight)
            if let link = gammaLink, gammaAdjustable {
                Text(link.note)
                    .font(theme.font(.sizeSm))
                    .foregroundStyle(theme.color("text_secondary"))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, ColourMatrixLayout.cardInset)
                    .frame(height: ColourMatrixLayout.trimsNoteHeight, alignment: .center)
            } else {
                Color.clear
                    .frame(height: ColourMatrixLayout.trimsNoteHeight)
            }
            ColourMatrixStockFooter(switches: switches, compact: compact)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(theme.color("bg_card")))
        .accessibilityElement(children: .contain)
    }

    private func gainSlot(row: CalibrationResolveRow?, control: String) -> some View {
        let key = ResolveNodeKey.key(nodeID: nodeID, control: control)
        return ZStack {
            if let row {
                ColourMatrixValueRowView(
                    row: row,
                    compact: compact,
                    expanded: expandedFlags.contains(key),
                    setExpanded: { expand in setExpanded(expand, key: key) },
                    marked: copiedNames.contains(key),
                    showCopiedInitially: copiedHighlight == row.control,
                    copyBlocked: copyBlocked,
                    feedbackRevision: feedbackRevision,
                    onCopied: { onCopied(key) }
                )
                .id(key)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: ColourMatrixLayout.gainSlotHeight, alignment: .center)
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
    @Environment(\.displayScale) private var displayScale
    let matrix: CalibrationColourMatrixNode
    let unavailable: String?
    let rows: [CalibrationResolveRow]
    let subtitle: String
    let strength: CalibrationColourMatrixStrength
    let strengthController: CalibrationStrengthController
    let strengthAdjustable: Bool
    let copyBlocked: Bool
    let feedbackRevision: Int
    let compact: Bool
    let totalHeight: CGFloat
    let instructionHeight: CGFloat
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
        return VStack(alignment: .leading, spacing: 0) {
            ColourMatrixNodeHeaderView(title: matrix.title, subtitle: "", compact: compact)
            Text(reason)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_secondary"))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, ColourMatrixLayout.cardInset)
                .padding(.top, 12)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: totalHeight, alignment: .top)
        .background(shape.fill(theme.color("bg_card")))
        .accessibilityElement(children: .contain)
    }

    private var matrixBody: some View {
        let shape = RoundedRectangle(
            cornerRadius: theme.radius("radius_lg"),
            style: .continuous
        )
        let boundaries = ColourMatrixLayout.matrixSlotBoundaries(
            compact: compact,
            scale: displayScale > 0 ? displayScale : 1,
            totalHeight: totalHeight,
            instructionHeight: instructionHeight
        )
        let omitted = matrix.omitted
        return VStack(alignment: .leading, spacing: 0) {
            ColourMatrixNodeHeaderView(title: matrix.title, subtitle: subtitle, compact: compact)
            Text(matrix.instruction)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_secondary"))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, ColourMatrixLayout.cardInset)
                .frame(height: instructionHeight, alignment: .center)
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
            ForEach(0..<ColourMatrixLayout.matrixSlotCount, id: \.self) { index in
                let control = ColourMatrixLayout.slotControl(at: index) ?? ""
                let row = omitted ? nil : rows.first { $0.control == control }
                let slotHeight = boundaries[index + 1] - boundaries[index]
                slot(
                    index: index,
                    control: control,
                    row: row,
                    slotHeight: slotHeight,
                    omitted: omitted
                )
            }
            if omitted {
                Color.clear
                    .frame(height: ColourMatrixLayout.matrixFooterHeight)
            } else {
                ColourMatrixFixedFooter(switches: matrix.switches)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: totalHeight, alignment: .top)
        .background(shape.fill(theme.color("bg_card")))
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
                ColourMatrixValueRowView(
                    row: row,
                    compact: compact,
                    expanded: expandedFlags.contains(key),
                    setExpanded: { expand in setExpanded(expand, key: key) },
                    marked: copiedNames.contains(key),
                    showCopiedInitially: copiedHighlight == row.control,
                    copyBlocked: copyBlocked,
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

// MARK: - Card header and footers

private struct ColourMatrixNodeHeaderView: View {
    @Environment(\.theme) private var theme
    let title: String
    let subtitle: String
    let compact: Bool

    var body: some View {
        Group {
            if compact {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(theme.font(.sizeMd, weight: .semibold))
                        .foregroundStyle(theme.color("text_primary"))
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                        .frame(height: 18, alignment: .center)
                    if subtitle.isEmpty {
                        Color.clear.frame(height: 18)
                    } else {
                        Text(subtitle)
                            .font(theme.font(.sizeSm))
                            .foregroundStyle(theme.color("text_muted"))
                            .lineLimit(1)
                            .frame(height: 18, alignment: .center)
                    }
                }
                .padding(.top, 9)
                .padding(.horizontal, ColourMatrixLayout.cardInset)
                .frame(
                    maxWidth: .infinity,
                    minHeight: ColourMatrixLayout.compactHeaderHeight,
                    maxHeight: ColourMatrixLayout.compactHeaderHeight,
                    alignment: .topLeading
                )
            } else {
                HStack(alignment: .center, spacing: 8) {
                    Text(title)
                        .font(theme.font(.sizeMd, weight: .semibold))
                        .foregroundStyle(theme.color("text_primary"))
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(theme.font(.sizeSm))
                            .foregroundStyle(theme.color("text_muted"))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, ColourMatrixLayout.cardInset)
                .frame(
                    maxWidth: .infinity,
                    minHeight: ColourMatrixLayout.regularHeaderHeight,
                    maxHeight: ColourMatrixLayout.regularHeaderHeight,
                    alignment: .center
                )
            }
        }
        .overlay(alignment: .bottom) {
            ColourMatrixHairline()
        }
    }
}

private struct ColourMatrixHairline: View {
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
        HStack(alignment: .firstTextBaseline, spacing: 6) {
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
            HStack(alignment: .firstTextBaseline, spacing: 24) {
                ForEach(Array(switches.enumerated()), id: \.offset) { _, item in
                    ColourMatrixStaticPair(label: item.label, value: item.value)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, ColourMatrixLayout.cardInset)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .frame(height: ColourMatrixLayout.regularFooterHeight)
        .overlay(alignment: .top) {
            ColourMatrixHairline()
        }
    }
}

private struct ColourMatrixStockFooter: View {
    @Environment(\.theme) private var theme
    let switches: [CalibrationSwitch]
    let compact: Bool

    var body: some View {
        Group {
            if compact {
                VStack(alignment: .leading, spacing: 6) {
                    if let first = switches.first {
                        line([first])
                            .frame(minHeight: ColourMatrixLayout.bandLineHeight, alignment: .center)
                    } else {
                        Color.clear.frame(height: ColourMatrixLayout.bandLineHeight)
                    }
                    if switches.count > 1 {
                        line(Array(switches.dropFirst()))
                            .frame(minHeight: ColourMatrixLayout.bandLineHeight, alignment: .center)
                    } else {
                        Color.clear.frame(height: ColourMatrixLayout.bandLineHeight)
                    }
                }
                .padding(.top, ColourMatrixLayout.compactStockFirstLineCenterY - 8)
                .padding(
                    .bottom,
                    ColourMatrixLayout.compactStockFooterHeight
                        - ColourMatrixLayout.compactStockSecondLineCenterY
                        - 8
                )
                .padding(.horizontal, ColourMatrixLayout.cardInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(
                    minHeight: ColourMatrixLayout.compactStockFooterHeight,
                    alignment: .topLeading
                )
            } else {
                line(switches)
                    .padding(.horizontal, ColourMatrixLayout.cardInset)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(
                        minHeight: ColourMatrixLayout.regularFooterHeight,
                        alignment: .center
                    )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) {
            ColourMatrixHairline()
        }
    }

    private func line(_ items: [CalibrationSwitch]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 24) {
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
        HStack(spacing: 0) {
            label
                .frame(width: ColourMatrixLayout.gammaLabelWidth, alignment: .leading)
            ResolveSliderView(
                controller: controller,
                accessibilityLabel: link.label,
                valueText: displayText,
                help: link.help,
                isDisabled: !isEnabled
            )
            .frame(maxWidth: .infinity)
            trailingBlock
        }
        .padding(.horizontal, ColourMatrixLayout.cardInset)
        .frame(maxWidth: .infinity)
        .frame(height: ColourMatrixLayout.regularGammaStripHeight)
    }

    private var compactBody: some View {
        ZStack(alignment: .top) {
            ResolveSliderView(
                controller: controller,
                accessibilityLabel: link.label,
                valueText: displayText,
                help: link.help,
                isDisabled: !isEnabled
            )
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .offset(y: 33)
            HStack(spacing: 0) {
                label
                Spacer(minLength: 8)
                trailingBlock
            }
            .frame(maxWidth: .infinity)
            .frame(height: 34, alignment: .center)
        }
        .padding(.horizontal, ColourMatrixLayout.cardInset)
        .frame(maxWidth: .infinity)
        .frame(height: ColourMatrixLayout.compactGammaStripHeight, alignment: .top)
    }

    private var label: some View {
        Text(link.label)
            .font(theme.font(.sizeSm, weight: .medium))
            .foregroundStyle(theme.color("text_primary"))
            .lineLimit(1)
            .accessibilityHidden(true)
    }

    private var trailingBlock: some View {
        HStack(spacing: 0) {
            digitsArea
                .frame(width: ColourMatrixLayout.gammaDigitsWidth, alignment: .trailing)
            feedbackArea
                .frame(width: ColourMatrixLayout.gammaFeedbackWidth)
            resetButton
                .frame(
                    width: ColourMatrixLayout.gammaResetWidth,
                    height: ColourMatrixLayout.gammaResetHeight
                )
        }
        .frame(width: ColourMatrixLayout.gammaTrailingWidth)
    }

    @ViewBuilder
    private var digitsArea: some View {
        if isEnabled {
            GammaValueButton(
                value: displayText,
                accessibilityLabel: "Copy \(link.label) value",
                action: copy
            )
            .offset(x: ResolveValueLayout.trailingInset)
            .frame(width: ColourMatrixLayout.gammaDigitsWidth, alignment: .trailing)
        } else {
            Text(displayText)
                .font(theme.font(.sizeBase, weight: .medium))
                .foregroundStyle(theme.color("text_primary"))
                .lineLimit(1)
                .accessibilityLabel(Text(link.label))
                .accessibilityValue(Text(displayText))
                .frame(width: ColourMatrixLayout.gammaDigitsWidth, alignment: .trailing)
        }
    }

    private var feedbackArea: some View {
        HStack(spacing: 0) {
            Text(marked ? "\u{2713}" : " ")
                .font(theme.font(.sizeSm, weight: .semibold))
                .foregroundStyle(theme.color("status_pass_text"))
                .frame(width: ColourMatrixLayout.gammaTickWidth, alignment: .center)
                .accessibilityHidden(true)
            Color.clear.frame(width: ColourMatrixLayout.gammaTickGap)
            Text(showCopied ? "Copied" : " ")
                .font(theme.font(.sizeXs, weight: showCopied ? .semibold : .regular))
                .foregroundStyle(theme.color(showCopied ? "status_pass_text" : "text_muted"))
                .lineLimit(1)
                .frame(width: ColourMatrixLayout.gammaFeedbackTextWidth, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .frame(width: ColourMatrixLayout.gammaFeedbackWidth)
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
        HStack(spacing: 0) {
            Text(strength.label)
                .font(theme.font(.sizeSm, weight: .medium))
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
                .font(theme.font(.sizeBase, weight: .medium))
                .foregroundStyle(theme.color("text_primary"))
                .lineLimit(1)
                .frame(width: ColourMatrixLayout.strengthValueWidth, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, ColourMatrixLayout.cardInset)
        .frame(maxWidth: .infinity)
        .frame(height: ColourMatrixLayout.strengthHeight)
    }
}

// MARK: - Value row

/// One value slot of a C-41 node: literal label, flag chip with popover,
/// copyable digits, tick and default note.
struct ColourMatrixValueRowView: View {
    @Environment(\.theme) private var theme
    let row: CalibrationResolveRow
    let compact: Bool
    let expanded: Bool
    let setExpanded: (Bool) -> Void
    let marked: Bool
    let showCopiedInitially: Bool
    let copyBlocked: Bool
    let feedbackRevision: Int
    let onCopied: () -> Void
    @State private var showCopied = false
    @State private var resetTask: Task<Void, Never>?

    private var strong: Bool { row.changed || row.isFlagged }

    private var displayNote: String {
        showCopied ? "Copied" : row.defaultText
    }

    private var compactRow: Bool {
        compact && ColourMatrixLayout.usesCompactRow(control: row.control)
    }

    var body: some View {
        Group {
            if compactRow {
                compactBody
            } else {
                regularBody
            }
        }
        .frame(height: ColourMatrixLayout.compactRowHeight)
        .onAppear {
            if showCopiedInitially { showCopied = true }
        }
        .onChange(of: row.value) { _, _ in clearFeedback() }
        .onChange(of: feedbackRevision) { _, _ in clearFeedback() }
        .onDisappear {
            if expanded { setExpanded(false) }
        }
    }

    private var regularBody: some View {
        HStack(spacing: 0) {
            labelText
            if row.isFlagged {
                Color.clear.frame(width: ColourMatrixLayout.flagChipGap)
                flagChip
            }
            Spacer(minLength: 8)
            valueSlot(width: ColourMatrixLayout.valueSlotWidth)
            Color.clear.frame(width: ColourMatrixLayout.tickGap)
            tick
            Color.clear.frame(width: ColourMatrixLayout.noteGap)
            noteLabel(displayNote)
                .font(theme.font(.sizeXs, weight: showCopied ? .semibold : .regular))
                .foregroundStyle(theme.color(showCopied ? "status_pass_text" : "text_muted"))
                .lineLimit(1)
                .frame(width: ColourMatrixLayout.noteWidth, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, ColourMatrixLayout.rowInset)
        .frame(maxWidth: .infinity)
        .frame(height: ColourMatrixLayout.compactRowHeight)
    }

    private var compactBody: some View {
        ZStack(alignment: .leading) {
            HStack(spacing: 0) {
                labelText
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .offset(y: -ColourMatrixLayout.compactLineOffset)

            HStack(alignment: .center, spacing: ColourMatrixLayout.flagChipGap) {
                compactNote
                if row.isFlagged {
                    flagChip
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .offset(y: ColourMatrixLayout.compactLineOffset)

            HStack(spacing: ColourMatrixLayout.tickGap) {
                tick
                valueSlot(width: ColourMatrixLayout.valueSlotWidth)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, ColourMatrixLayout.rowInset)
        .frame(maxWidth: .infinity)
        .frame(height: ColourMatrixLayout.compactRowHeight)
    }

    private var labelText: some View {
        Text(row.control)
            .font(theme.font(.sizeBase, weight: strong ? .medium : .regular))
            .foregroundStyle(theme.color(strong ? "text_primary" : "text_muted"))
            .lineLimit(1)
    }

    private var tick: some View {
        Text(marked ? "\u{2713}" : " ")
            .font(theme.font(.sizeSm, weight: .semibold))
            .foregroundStyle(theme.color("status_pass_text"))
            .frame(width: ColourMatrixLayout.tickWidth, alignment: .center)
            .accessibilityHidden(true)
    }

    private var compactNote: some View {
        ZStack(alignment: .leading) {
            Text("Copied")
                .font(theme.font(.sizeXs, weight: .semibold))
                .hidden()
                .accessibilityHidden(true)
            noteLabel(row.defaultText)
                .font(theme.font(.sizeXs))
                .hidden()
                .accessibilityHidden(true)
            noteLabel(displayNote)
                .font(theme.font(.sizeXs, weight: showCopied ? .semibold : .regular))
                .foregroundStyle(theme.color(showCopied ? "status_pass_text" : "text_muted"))
                .lineLimit(1)
                .accessibilityHidden(true)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func noteLabel(_ text: String) -> some View {
        Text(text)
    }

    private var flagChip: some View {
        FlagChipView(
            text: row.flagChipText,
            tooltip: row.flagTooltipText,
            expanded: expanded,
            accessibilityLabel: "\(row.control): \(row.flagChipText)",
            action: { setExpanded(!expanded) }
        )
        .popover(isPresented: Binding(
            get: { expanded },
            set: { presented in
                if !presented, expanded {
                    setExpanded(false)
                }
            }
        ), attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            ColourMatrixFlagPopoverView(flags: row.flags)
        }
    }

    private func valueSlot(width: CGFloat) -> some View {
        ZStack(alignment: .trailing) {
            if row.numeric && copyBlocked {
                Text(row.value)
                    .font(theme.font(
                        strong ? .sizeVal : .sizeBase,
                        weight: strong ? .semibold : .regular
                    ))
                    .foregroundStyle(theme.color("text_primary"))
                    .lineLimit(1)
                    .accessibilityLabel(Text(row.control))
                    .accessibilityValue(Text(row.value))
            } else if row.numeric {
                CopyValueButton(
                    value: row.value,
                    strong: strong,
                    accessibilityLabel: "Copy \(row.control) value",
                    action: copy
                )
                .accessibilityValue(Text(row.value))
                .offset(x: ResolveValueLayout.trailingInset)
            } else {
                Text(row.value)
                    .font(theme.font(
                        strong ? .sizeVal : .sizeBase,
                        weight: strong ? .semibold : .regular
                    ))
                    .foregroundStyle(theme.color(strong ? "text_primary" : "text_muted"))
                    .lineLimit(1)
                    .accessibilityLabel(Text(row.control))
                    .accessibilityValue(Text(row.value))
            }
        }
        .frame(width: width, alignment: .trailing)
    }

    private func clearFeedback() {
        showCopied = false
        resetTask?.cancel()
    }

    private func copy() {
        guard !copyBlocked, row.numeric else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(row.copyValue, forType: .string)
        showCopied = true
        onCopied()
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

// MARK: - Flag popover

private struct ColourMatrixFlagPopoverView: View {
    @Environment(\.theme) private var theme
    let flags: [CalibrationControlFlag]

    var body: some View {
        let width = ColourMatrixLayout.popoverContentWidth
        let font = NSFont.systemFont(ofSize: 12)
        let lines = flags.reduce(0) { count, flag in
            count + ColourMatrixTextMeasure.lineCount(flag.text, width: width, font: font)
        }
        let contentHeight = CGFloat(lines) * ColourMatrixLayout.bandLineHeight
            + CGFloat(max(0, flags.count - 1)) * 4
        let maxHeight = max(120, (NSScreen.main?.visibleFrame.height ?? 700) - 160)
        Group {
            if contentHeight > maxHeight {
                ScrollView(.vertical) {
                    flagList
                }
                .frame(height: maxHeight)
            } else {
                flagList
            }
        }
        .frame(width: width, alignment: .leading)
        .padding(ColourMatrixLayout.popoverPadding)
        .background(theme.color("bg_card_elevated"))
    }

    private var flagList: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(flags.enumerated()), id: \.offset) { _, flag in
                Text(flag.text)
                    .font(theme.font(.sizeSm))
                    .foregroundStyle(theme.color("text_secondary"))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

// MARK: - Helpers

@MainActor
private enum ColourMatrixAnnounce {
    static func copied() {
        let element: NSResponder = NSApp.mainWindow ?? NSApplication.shared
        NSAccessibility.post(
            element: element,
            notification: .announcementRequested,
            userInfo: [
                .announcement: "Copied",
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }
}

@MainActor
private enum ColourMatrixTextMeasure {
    static func lineCount(
        _ text: String,
        width: CGFloat,
        font: NSFont,
        characterWrap: Bool = false
    ) -> Int {
        guard width > 0, !text.isEmpty else { return 1 }
        let storage = NSTextStorage(string: text, attributes: [.font: font])
        let layout = NSLayoutManager()
        let container = NSTextContainer(
            size: CGSize(width: width, height: .greatestFiniteMagnitude)
        )
        container.lineFragmentPadding = 0
        container.lineBreakMode = characterWrap ? .byCharWrapping : .byWordWrapping
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        var lines = 0
        var glyphIndex = 0
        let glyphCount = layout.numberOfGlyphs
        while glyphIndex < glyphCount {
            var range = NSRange()
            layout.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &range)
            lines += 1
            let next = NSMaxRange(range)
            if next <= glyphIndex { break }
            glyphIndex = next
        }
        return max(1, lines)
    }
}
