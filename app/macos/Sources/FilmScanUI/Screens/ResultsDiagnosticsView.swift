import AppKit
import FilmScanCore
import SwiftUI

/// A request from the page to move VoiceOver focus to a Diagnostics heading.
struct ResultsDiagnosticsFocusRequest: Equatable {
    let token: Int
    let target: String
}

private enum DiagnosticsMetrics {
    static let cardInset: CGFloat = 16
    static let cardVerticalPadding: CGFloat = 12
    static let tableGutter: CGFloat = 24
    static let markColumnMinimum: CGFloat = 120
    static let twoPaneBreakpoint: CGFloat = 720
    static let patchesBreakpoint: CGFloat = 740
    static let proseWidth: CGFloat = 680
    static let stageRowHeight: CGFloat = 25
    static let stageHeaderHeight: CGFloat = 32
}

private enum DiagnosticsTextMeasure {
    static func width(_ text: String, font: NSFont) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}

/// The Diagnostics tab of the Results screen.
struct ResultsDiagnosticsPage: View {
    @Environment(\.theme) private var theme
    let diagnostics: CalibrationDiagnostics
    @Binding var expanded: Set<String>
    let focusRequest: ResultsDiagnosticsFocusRequest?
    let onFocusHandled: (Int) -> Void
    @AccessibilityFocusState private var focusedHeading: String?
    @State private var lowerWidth: CGFloat = 0

    private func binding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { expanded.contains(key) },
            set: { open in
                if open {
                    expanded.insert(key)
                } else {
                    expanded.remove(key)
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StageComparisonCard(stages: diagnostics.stages, ruleExpanded: binding("selectionRule"))
            lowerSections
            if hasPatches {
                PatchesDisclosure(
                    patches: diagnostics.patches,
                    isExpanded: binding("patches")
                )
            }
            if let notes = diagnostics.notes, !notes.items.isEmpty {
                notesCard(notes)
            }
        }
        .onChange(of: focusRequest, initial: true) { _, request in
            guard let request else { return }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 80_000_000)
                guard focusRequest?.token == request.token else { return }
                focusedHeading = request.target
                onFocusHandled(request.token)
            }
        }
    }

    private var hasPatches: Bool {
        let patches = diagnostics.patches
        if !patches.items.isEmpty { return true }
        return !(patches.missingText ?? "").isEmpty
    }

    // MARK: - Light scenario range and Flags

    @ViewBuilder
    private var lowerSections: some View {
        let lightRange = diagnostics.lightRange
        let flagsModel = diagnostics.flags
        let light = (lightRange?.rows.isEmpty ?? true) ? nil : lightRange
        let flags = (flagsModel?.rows.isEmpty ?? true) ? nil : flagsModel
        if light != nil || flags != nil {
            Group {
                if let light, let flags {
                    if lowerWidth >= DiagnosticsMetrics.twoPaneBreakpoint {
                        HStack(alignment: .top, spacing: 12) {
                            lightCard(light)
                                .frame(
                                    width: max(0, (lowerWidth - 12) * 0.43),
                                    alignment: .topLeading
                                )
                            flagsCard(flags)
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            flagsCard(flags)
                            lightCard(light)
                        }
                    }
                } else if let flags {
                    flagsCard(flags)
                } else if let light {
                    lightCard(light)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                lowerWidth = width
            }
        }
    }

    private func lightCard(_ range: CalibrationLightRange) -> some View {
        disclosure("light", title: range.title) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(range.rows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(row.key)
                            .font(theme.font(.sizeBase))
                            .foregroundStyle(theme.color("text_secondary"))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if row.marked {
                            IconView(.warningTriangle, colorKey: "status_warn_text", size: 11)
                        }
                        Text(row.text)
                            .font(theme.font(.sizeBase, weight: row.marked ? .medium : .regular))
                            .foregroundStyle(theme.color(row.marked ? "status_warn_text" : "text_primary"))
                            .multilineTextAlignment(.trailing)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func flagsCard(_ card: CalibrationFlagsCard) -> some View {
        disclosure("flags", title: card.title) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(card.rows.enumerated()), id: \.offset) { index, row in
                    HStack(alignment: .top, spacing: 7) {
                        IconView(
                            row.onStage ? .warningTriangle : .infoCircle,
                            colorKey: row.onStage ? "status_warn_text" : "status_info_text",
                            size: 12
                        )
                        .padding(.top, 1)
                        Text(row.text)
                            .font(theme.font(.sizeBase))
                            .foregroundStyle(theme.color(row.onStage ? "text_primary" : "text_secondary"))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: DiagnosticsMetrics.proseWidth, alignment: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 6)
                    .overlay(alignment: .top) {
                        if index > 0 {
                            Rectangle().fill(theme.color("border_subtle")).frame(height: 1)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Model notes

    private func notesCard(_ notes: CalibrationNotesCard) -> some View {
        disclosure("notes", title: notes.title) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(notes.items.enumerated()), id: \.offset) { _, item in
                    Text(item)
                        .font(theme.font(.sizeBase))
                        .foregroundStyle(theme.color("text_secondary"))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: DiagnosticsMetrics.proseWidth, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: - Disclosure card

    private func disclosure<Content: View>(
        _ key: String,
        title: String,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        DisclosureGroup(isExpanded: binding(key)) {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text(title)
                .font(theme.font(.sizeTitleSm, weight: .semibold))
                .foregroundStyle(theme.color("text_primary"))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
        .diagnosticsCard()
        .id(key)
        .accessibilityFocused($focusedHeading, equals: key)
    }
}

// MARK: - Card surface

private struct DiagnosticsCardModifier: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_lg"), style: .continuous)
        content
            .padding(.horizontal, DiagnosticsMetrics.cardInset)
            .padding(.vertical, DiagnosticsMetrics.cardVerticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(theme.color("bg_card")))
    }
}

private extension View {
    func diagnosticsCard() -> some View {
        modifier(DiagnosticsCardModifier())
    }
}

// MARK: - Stage comparison

private struct StageComparisonCard: View {
    @Environment(\.theme) private var theme
    let stages: CalibrationStages
    @Binding var ruleExpanded: Bool
    @State private var availableWidth: CGFloat = 0

    private var headers: [String] {
        stages.headers.count == CalibrationStages.defaultHeaders.count
            ? stages.headers
            : CalibrationStages.defaultHeaders
    }

    private var tableHeight: CGFloat {
        DiagnosticsMetrics.stageHeaderHeight
            + DiagnosticsMetrics.stageRowHeight * CGFloat(max(1, stages.displayRows.count)) + 4
    }

    private var neededWidth: CGFloat {
        let regular = NSFont.systemFont(ofSize: 12)
        let semibold = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let columns = headers
        var total: CGFloat = 0
        for (index, header) in columns.enumerated() {
            var widest = DiagnosticsTextMeasure.width(header, font: semibold)
            for row in stages.displayRows {
                let values = [row.name, row.params, row.patches, row.meanDE, row.heldOut, row.largest, row.mark]
                guard values.indices.contains(index) else { continue }
                let font = row.recommended ? semibold : regular
                widest = max(widest, DiagnosticsTextMeasure.width(values[index], font: font))
            }
            var column = widest + DiagnosticsMetrics.tableGutter
            if index == columns.count - 1 {
                column = max(column, DiagnosticsMetrics.markColumnMinimum)
            }
            total += column
        }
        return total
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(stages.title)
                    .font(theme.font(.sizeTitleSm, weight: .semibold))
                    .foregroundStyle(theme.color("text_primary"))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Text("\u{0394}E2000 (lower is better)")
                    .font(theme.font(.sizeSm))
                    .foregroundStyle(theme.color("text_secondary"))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if availableWidth > 0 && neededWidth > availableWidth {
                fallbackLayout
            } else {
                nativeTable
            }
            if !stages.rule.isEmpty {
                DisclosureGroup(isExpanded: $ruleExpanded) {
                    Text(stages.rule)
                        .font(theme.font(.sizeBase))
                        .foregroundStyle(theme.color("text_secondary"))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: DiagnosticsMetrics.proseWidth, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("Selection rule")
                        .font(theme.font(.sizeBase, weight: .medium))
                        .foregroundStyle(theme.color("text_primary"))
                }
            }
        }
        .diagnosticsCard()
        .onGeometryChange(for: CGFloat.self) { proxy in
            max(0, proxy.size.width - 2 * DiagnosticsMetrics.cardInset)
        } action: { width in
            availableWidth = width
        }
    }

    private var nativeTable: some View {
        let columns = headers
        return Table(stages.displayRows) {
            TableColumn(columns[0]) { row in
                cell(row.name, row: row, trailing: false, accentWhenRecommended: true)
            }
            TableColumn(columns[1]) { row in
                cell(row.params, row: row, trailing: true, accentWhenRecommended: false)
            }
            TableColumn(columns[2]) { row in
                cell(row.patches, row: row, trailing: true, accentWhenRecommended: false)
            }
            TableColumn(columns[3]) { row in
                cell(row.meanDE, row: row, trailing: true, accentWhenRecommended: false)
            }
            TableColumn(columns[4]) { row in
                cell(row.heldOut, row: row, trailing: true, accentWhenRecommended: false)
            }
            TableColumn(columns[5]) { row in
                cell(row.largest, row: row, trailing: true, accentWhenRecommended: false)
            }
            TableColumn(columns[6]) { row in
                markCell(row)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .width(min: DiagnosticsMetrics.markColumnMinimum, ideal: 200, max: .infinity)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .frame(height: tableHeight)
    }

    private func cell(
        _ text: String,
        row: CalibrationStageDisplayRow,
        trailing: Bool,
        accentWhenRecommended: Bool
    ) -> some View {
        let colorKey: String
        if row.recommended {
            colorKey = accentWhenRecommended ? "accent_text" : "text_primary"
        } else {
            colorKey = "text_primary"
        }
        return Text(text)
            .font(theme.font(.sizeSm, weight: row.recommended ? .semibold : .regular))
            .foregroundStyle(theme.color(colorKey))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
            .help(row.tooltip)
    }

    private func markColorKey(_ row: CalibrationStageDisplayRow) -> String {
        if row.recommended {
            return "accent_text"
        } else if row.isUnderdetermined {
            return "status_warn_text"
        } else if !row.mark.isEmpty {
            return "text_muted"
        }
        return "text_primary"
    }

    private func markCell(_ row: CalibrationStageDisplayRow) -> some View {
        Text(row.mark)
            .font(theme.font(.sizeSm, weight: row.recommended ? .semibold : .regular))
            .foregroundStyle(theme.color(markColorKey(row)))
            .fixedSize(horizontal: false, vertical: true)
            .help(row.tooltip)
    }

    private var fallbackLayout: some View {
        let columns = headers
        return VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(stages.displayRows.enumerated()), id: \.element.id) { index, row in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(row.name)
                            .font(theme.font(.sizeSm, weight: row.recommended ? .semibold : .regular))
                            .foregroundStyle(theme.color(row.recommended ? "accent_text" : "text_primary"))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        markCell(row)
                            .multilineTextAlignment(.trailing)
                    }
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                        ForEach(Array(pairs(for: row, headers: columns).enumerated()), id: \.offset) { _, pair in
                            GridRow {
                                Text(pair.label)
                                    .font(theme.font(.sizeSm))
                                    .foregroundStyle(theme.color("text_secondary"))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(pair.value)
                                    .font(theme.font(.sizeSm, weight: row.recommended ? .semibold : .regular))
                                    .foregroundStyle(theme.color("text_primary"))
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .help(row.tooltip)
                            }
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                if index < stages.displayRows.count - 1 {
                    Rectangle().fill(theme.color("border_subtle")).frame(height: 1)
                }
            }
        }
    }

    private func pairs(
        for row: CalibrationStageDisplayRow,
        headers: [String]
    ) -> [(label: String, value: String)] {
        let values = [row.params, row.patches, row.meanDE, row.heldOut, row.largest]
        return values.enumerated().map { offset, value in
            (headers[offset + 1], value)
        }
    }
}

// MARK: - Patches

private struct PatchesDisclosure: View {
    @Environment(\.theme) private var theme
    let patches: CalibrationPatches
    @Binding var isExpanded: Bool
    @State private var cardWidth: CGFloat = 0

    private var columns: Int {
        cardWidth > 0 && cardWidth < DiagnosticsMetrics.patchesBreakpoint ? 4 : 6
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                if !patches.subtitle.isEmpty {
                    Text(patches.subtitle)
                        .font(theme.font(.sizeSm))
                        .foregroundStyle(theme.color("text_secondary"))
                        .fixedSize(horizontal: false, vertical: true)
                }
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.flexible(minimum: 0), spacing: 5, alignment: .top),
                        count: columns
                    ),
                    alignment: .leading,
                    spacing: 5
                ) {
                    ForEach(patches.items) { item in
                        PatchSwatchCellView(patch: item)
                    }
                }
                if let missing = patches.missingText, !missing.isEmpty {
                    Text(missing)
                        .font(theme.font(.size2xs))
                        .foregroundStyle(theme.color("text_muted"))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text(patches.title)
                .font(theme.font(.sizeTitleSm, weight: .semibold))
                .foregroundStyle(theme.color("text_primary"))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
        .diagnosticsCard()
        .id("patches")
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            cardWidth = width
        }
    }
}

private struct PatchSwatchCellView: View {
    @Environment(\.theme) private var theme
    let patch: CalibrationPatchItem

    private var tokens: [String] { patch.flagTokens }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_xs"), style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 6) {
                swatch
                VStack(alignment: .leading, spacing: 0) {
                    Text(patch.numberLabel)
                        .font(theme.font(.sizeXs, weight: .semibold))
                        .foregroundStyle(theme.color("text_primary"))
                    Text(patch.deText)
                        .font(theme.font(.size2xs))
                        .foregroundStyle(theme.color("text_secondary"))
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 5)
            .padding(.trailing, 5)
            .padding(.top, tokens.isEmpty ? 5 : 4)
            if !tokens.isEmpty {
                Text(tokens.joined(separator: " "))
                    .font(theme.font(.size2xs, weight: .semibold))
                    .foregroundStyle(theme.color(patch.isMutedFlag ? "text_muted" : "status_warn_text"))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: theme.radius("radius_xs"), style: .continuous)
                            .fill(theme.color(patch.isMutedFlag ? "bg_card" : "status_warn_bg"))
                    )
                    .padding(.horizontal, 3)
                    .padding(.top, 4)
                    .padding(.bottom, 3)
            }
        }
        .frame(minWidth: 88, maxWidth: .infinity, minHeight: 50, alignment: .topLeading)
        .background(shape.fill(theme.color("bg_panel")))
        .overlay(shape.strokeBorder(
            theme.color(patch.isWarned ? "status_warn_border" : "border_subtle"),
            lineWidth: 1
        ))
        .help(patch.tooltip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(patch.numberLabel) \(patch.name) \(patch.deText)"))
    }

    @ViewBuilder
    private var swatch: some View {
        let swatchHeight: CGFloat = tokens.isEmpty ? 38 : 24
        Group {
            if let before = patch.before, let target = patch.target, let after = patch.after {
                HStack(spacing: 0) {
                    strip(before)
                    strip(target)
                    strip(after)
                }
            } else {
                theme.color("bg_input")
            }
        }
        .frame(width: 36, height: swatchHeight)
        .overlay(Rectangle().strokeBorder(theme.color("bg_window"), lineWidth: 0.8))
    }

    private func strip(_ colour: CalibrationSwatch) -> some View {
        Color(
            .sRGB,
            red: Double(colour.red) / 255.0,
            green: Double(colour.green) / 255.0,
            blue: Double(colour.blue) / 255.0,
            opacity: 1
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
