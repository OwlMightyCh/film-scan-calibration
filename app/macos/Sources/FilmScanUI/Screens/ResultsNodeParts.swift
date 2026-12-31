import AppKit
import FilmScanCore
import SwiftUI

// Parts shared by the value cards of the Results screen.

// MARK: - Contract parts

struct ResultsNodeDetails {
    let count: String
    let instruction: String?
    let rows: [CalibrationResolveRow]
}

/// A 44 high card header: literal title, flexible gap and the info button.
struct ResultsNodeHeaderView: View {
    @Environment(\.theme) private var theme
    private let title: String
    private let compact: Bool
    private let details: ResultsNodeDetails?

    init(title: String, compact: Bool, details: ResultsNodeDetails?) {
        self.title = title
        self.compact = compact
        self.details = details
    }

    var body: some View {
        HStack(alignment: .center, spacing: ColourMatrixLayout.headerSpacing) {
            titleText
                .frame(maxWidth: .infinity, alignment: .leading)
            if let details {
                ResultsInfoButton(label: "\(title) details") {
                    ResultsNodeDetailsView(details: details)
                }
            }
        }
        .padding(.horizontal, ColourMatrixLayout.cardInset)
        .frame(maxWidth: .infinity, minHeight: ColourMatrixLayout.headerHeight, alignment: .center)
        .overlay(alignment: .bottom) {
            ColourMatrixHairline()
        }
    }

    @ViewBuilder
    private var titleText: some View {
        let text = Text(title)
            .font(theme.font(compact ? .sizeMd : .sizeTitleSm, weight: .semibold))
            .foregroundStyle(theme.color("text_primary"))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        if let details {
            text
                .accessibilityLabel(Text(title))
                .accessibilityValue(Text(details.count))
        } else {
            text
        }
    }
}

/// The info.circle button and its popover; `label` is both the help text and
/// the VoiceOver label.
struct ResultsInfoButton<Content: View>: View {
    @Environment(\.theme) private var theme
    private let label: String
    private let content: () -> Content
    @State private var presented = false

    init(label: String, @ViewBuilder content: @escaping () -> Content) {
        self.label = label
        self.content = content
    }

    var body: some View {
        Button {
            presented.toggle()
        } label: {
            IconView(.infoCircle, colorKey: "text_secondary", size: 14)
                .frame(
                    width: ColourMatrixLayout.infoButtonSize,
                    height: ColourMatrixLayout.infoButtonSize
                )
        }
        .buttonStyle(ResultsInfoButtonStyle(theme: theme))
        .help(label)
        .accessibilityLabel(Text(label))
        .popover(
            isPresented: $presented,
            attachmentAnchor: .rect(.bounds),
            arrowEdge: .bottom
        ) {
            ResultsPopoverBody { content() }
        }
    }
}

/// The body of a popover: 360 wide including 12 padding, elevated surface,
/// leading stack and vertical scroll when the content is taller than the room.
struct ResultsPopoverBody<Content: View>: View {
    @Environment(\.theme) private var theme
    private let content: () -> Content
    @State private var contentHeight: CGFloat = 0

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        let width = ColourMatrixLayout.popoverContentWidth
        let maxHeight = max(120, (NSScreen.main?.visibleFrame.height ?? 700) - 160)
        let stack = VStack(alignment: .leading, spacing: theme.space("space_2")) {
            content()
        }
        .frame(width: width, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { value in
            contentHeight = value
        }
        Group {
            if contentHeight > maxHeight {
                ScrollView(.vertical) {
                    stack
                }
                .frame(width: width, height: maxHeight, alignment: .topLeading)
            } else {
                stack
            }
        }
        .padding(ColourMatrixLayout.popoverPadding)
        .background(theme.color("bg_card_elevated"))
    }
}

/// One value row of a card: literal name, chip with popover, large copyable
/// digits, `Copied` under the digits and a tick.
struct ResultsValueRowView: View {
    @Environment(\.theme) private var theme
    private let row: CalibrationResolveRow
    private let compact: Bool
    private let height: CGFloat
    private let expanded: Bool
    private let setExpanded: (Bool) -> Void
    private let marked: Bool
    private let showCopiedInitially: Bool
    private let feedbackRevision: Int
    private let onCopied: () -> Void
    @State private var showCopied = false
    @State private var resetTask: Task<Void, Never>?

    init(
        row: CalibrationResolveRow,
        compact: Bool,
        height: CGFloat,
        expanded: Bool,
        setExpanded: @escaping (Bool) -> Void,
        marked: Bool,
        showCopiedInitially: Bool,
        feedbackRevision: Int,
        onCopied: @escaping () -> Void
    ) {
        self.row = row
        self.compact = compact
        self.height = height
        self.expanded = expanded
        self.setExpanded = setExpanded
        self.marked = marked
        self.showCopiedInitially = showCopiedInitially
        self.feedbackRevision = feedbackRevision
        self.onCopied = onCopied
    }

    private var strong: Bool { row.changed || row.isFlagged }

    private var labelNSFont: NSFont {
        NSFont.systemFont(ofSize: theme.fontSize((compact ? Theme.FontStyle.sizeBase : .sizeMd).rawValue), weight: .regular)
    }

    private var digitsNSFont: NSFont {
        NSFont.systemFont(ofSize: theme.fontSize((compact ? Theme.FontStyle.sizeHeading : .sizeXl).rawValue), weight: .semibold)
    }

    private var chipNSFont: NSFont {
        NSFont.systemFont(ofSize: theme.fontSize(Theme.FontStyle.sizeXs.rawValue), weight: .semibold)
    }

    var body: some View {
        Group {
            if row.numeric {
                numericBody
            } else {
                textBody
            }
        }
        .frame(height: height)
        .onAppear {
            if showCopiedInitially { showCopied = true }
        }
        .onChange(of: row.value) { _, _ in clearFeedback() }
        .onChange(of: feedbackRevision) { _, _ in clearFeedback() }
        .onDisappear {
            if expanded { setExpanded(false) }
        }
    }

    // MARK: Numeric row

    private var numericBody: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let digitsWidth = max(
                ColourMatrixLayout.valueSlotWidth,
                ceil(
                    ColourMatrixTextMeasure.lineWidth(row.value, font: digitsNSFont)
                        + 2 * ColourMatrixLayout.copyHitInset
                )
            )
            let groupWidth = ColourMatrixLayout.numericGroupWidth(digitsWidth: digitsWidth)
            let area = max(
                0,
                width - 2 * ColourMatrixLayout.rowInset - groupWidth
                    - ColourMatrixLayout.minimumFlexibleGap
            )
            let labelWidth = ColourMatrixTextMeasure.lineWidth(row.control, font: labelNSFont)
            let chipWidth = ColourMatrixLayout.flagChipWidth(
                textWidth: ColourMatrixTextMeasure.lineWidth(row.flagChipText, font: chipNSFont)
            )
            let inlineChip = row.isFlagged && !compact
                && labelWidth + ColourMatrixLayout.flagChipGap + chipWidth <= area
            let stackedChip = row.isFlagged && !inlineChip
            HStack(spacing: 0) {
                leftContent(area: area, inlineChip: inlineChip, stackedChip: stackedChip)
                Spacer(minLength: ColourMatrixLayout.minimumFlexibleGap)
                tick
                    .frame(width: ColourMatrixLayout.tickWidth)
                Color.clear.frame(width: ColourMatrixLayout.tickGap)
                valueZone(digitsWidth: digitsWidth)
            }
            .padding(.horizontal, ColourMatrixLayout.rowInset)
            .frame(width: width, height: height)
        }
        .frame(height: height)
    }

    private func leftContent(area: CGFloat, inlineChip: Bool, stackedChip: Bool) -> some View {
        Group {
            if stackedChip {
                VStack(alignment: .leading, spacing: ColourMatrixLayout.stackedChipGap) {
                    labelText
                        .fixedSize(horizontal: false, vertical: true)
                    flagChip
                }
                .frame(width: area, alignment: .leading)
            } else {
                HStack(alignment: .center, spacing: ColourMatrixLayout.flagChipGap) {
                    labelText
                        .fixedSize(horizontal: false, vertical: true)
                    if inlineChip {
                        flagChip
                    }
                }
                .frame(width: area, alignment: .leading)
            }
        }
    }

    private var labelText: some View {
        Text(row.control)
            .font(theme.font(compact ? .sizeBase : .sizeMd))
            .foregroundStyle(theme.color(strong ? "text_primary" : "text_muted"))
            .multilineTextAlignment(.leading)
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
            ResultsPopoverBody {
                ForEach(Array(row.flags.enumerated()), id: \.offset) { _, flag in
                    Text(flag.text)
                        .font(theme.font(.sizeSm))
                        .foregroundStyle(theme.color("text_secondary"))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func valueZone(digitsWidth: CGFloat) -> some View {
        ZStack(alignment: .trailing) {
            if row.numeric {
                CopyValueButton(
                    value: row.value,
                    strong: strong,
                    compact: compact,
                    accessibilityLabel: "Copy \(row.control) value",
                    action: copy
                )
                .offset(x: ColourMatrixLayout.copyHitInset)
                Text("Copied")
                    .font(theme.font(.sizeXs, weight: .semibold))
                    .foregroundStyle(theme.color("status_pass_text"))
                    .lineLimit(1)
                    .opacity(showCopied ? 1 : 0)
                    .offset(y: ColourMatrixLayout.feedbackBelowCentre)
                    .accessibilityHidden(true)
            } else {
                Text(row.value)
                    .font(theme.font(.sizeVal, weight: .medium))
                    .foregroundStyle(theme.color("text_primary"))
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: digitsWidth, alignment: .trailing)
    }

    private var tick: some View {
        Text(marked ? "\u{2713}" : " ")
            .font(theme.font(.sizeSm, weight: .semibold))
            .foregroundStyle(theme.color("status_pass_text"))
            .frame(maxWidth: .infinity, alignment: .center)
            .accessibilityHidden(true)
    }

    // MARK: Non-numeric row

    private var textBody: some View {
        GeometryReader { proxy in
            HStack(alignment: .firstTextBaseline, spacing: theme.space("space_2")) {
                Text(row.control)
                    .font(theme.font(compact ? .sizeBase : .sizeMd))
                    .foregroundStyle(theme.color(strong ? "text_primary" : "text_muted"))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(row.value)
                    .font(theme.font(.sizeVal, weight: .medium))
                    .foregroundStyle(theme.color("text_primary"))
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, ColourMatrixLayout.rowInset)
            .frame(width: proxy.size.width, height: height)
        }
        .frame(height: height)
    }

    private func clearFeedback() {
        showCopied = false
        resetTask?.cancel()
    }

    private func copy() {
        guard row.numeric else { return }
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

// MARK: - Details popover content

private struct ResultsNodeDetailsView: View {
    @Environment(\.theme) private var theme
    let details: ResultsNodeDetails

    var body: some View {
        Group {
            Text(details.count)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_secondary"))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if let instruction = details.instruction, !instruction.isEmpty {
                Text(instruction)
                    .font(theme.font(.sizeBase))
                    .foregroundStyle(theme.color("text_primary"))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                ForEach(Array(details.rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        Text(row.control)
                            .font(theme.font(.sizeBase))
                            .foregroundStyle(theme.color("text_primary"))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if !row.defaultText.isEmpty {
                            Text(row.defaultText)
                                .font(theme.font(.sizeSm))
                                .foregroundStyle(theme.color("text_secondary"))
                                .monospacedDigit()
                                .multilineTextAlignment(.trailing)
                                .fixedSize(horizontal: false, vertical: true)
                                .gridColumnAlignment(.trailing)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(row.control))
                    .accessibilityValue(Text(row.defaultText))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ResultsInfoButtonStyle: ButtonStyle {
    let theme: Theme

    func makeBody(configuration: Configuration) -> some View {
        ResultsInfoButtonBody(configuration: configuration, theme: theme)
    }
}

private struct ResultsInfoButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let theme: Theme
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_sm"), style: .continuous)
        let background: Color = configuration.isPressed
            ? theme.color("bg_control_pressed")
            : (hovering ? theme.color("bg_control_hover") : .clear)
        configuration.label
            .background(shape.fill(background))
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}

// MARK: - Shared value parts

struct ResolveSmallButtonStyle: ButtonStyle {
    let theme: Theme
    var width: CGFloat? = nil

    func makeBody(configuration: Configuration) -> some View {
        ResolveSmallButtonBody(configuration: configuration, theme: theme, width: width)
    }
}

struct ResolveSmallButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let theme: Theme
    let width: CGFloat?
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_sm"), style: .continuous)
        let background: Color = !isEnabled
            ? theme.color("bg_panel")
            : (configuration.isPressed
                ? theme.color("bg_control_pressed")
                : (hovering ? theme.color("bg_control_hover") : theme.color("bg_control")))
        configuration.label
            .font(theme.font(.sizeSm))
            .foregroundStyle(isEnabled ? theme.color("text_primary") : theme.color("text_disabled"))
            .lineLimit(1)
            .padding(.horizontal, width == nil ? 8 : 0)
            .frame(width: width, height: theme.size("control_h_sm"))
            .background(shape.fill(background))
            .overlay(shape.strokeBorder(theme.color("border_default"), lineWidth: 1))
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}

/// A number that copies its plain value (no leading "+", ASCII "-") with a
/// `Copied` note for 1.5 s and a persistent tick.
struct CopyValueButton: View {
    @Environment(\.theme) private var theme
    let value: String
    let strong: Bool
    let compact: Bool
    let accessibilityLabel: String
    let action: () -> Void

    init(
        value: String,
        strong: Bool,
        compact: Bool = false,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) {
        self.value = value
        self.strong = strong
        self.compact = compact
        self.accessibilityLabel = accessibilityLabel
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(value)
        }
        .buttonStyle(CopyValueButtonStyle(theme: theme, strong: strong, compact: compact))
        .help("Click to copy")
        .accessibilityLabel(Text(accessibilityLabel))
        .accessibilityValue(Text(value))
    }
}

private struct CopyValueButtonStyle: ButtonStyle {
    let theme: Theme
    let strong: Bool
    let compact: Bool

    func makeBody(configuration: Configuration) -> some View {
        CopyValueButtonBody(configuration: configuration, theme: theme, strong: strong, compact: compact)
    }
}

private struct CopyValueButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let theme: Theme
    let strong: Bool
    let compact: Bool
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_sm"), style: .continuous)
        let background: Color = configuration.isPressed
            ? theme.color("bg_control_pressed")
            : (hovering ? theme.color("bg_control_hover") : .clear)
        let colorKey = (strong || hovering || configuration.isPressed)
            ? "text_primary"
            : "text_muted"
        configuration.label
            .font(theme.font(
                compact ? .sizeHeading : .sizeXl,
                weight: strong ? .semibold : .regular
            ))
            .monospacedDigit()
            .foregroundStyle(theme.color(colorKey))
            .lineLimit(1)
            .padding(.horizontal, ColourMatrixLayout.copyHitInset)
            .frame(height: ColourMatrixLayout.numericButtonHeight)
            .background(shape.fill(background))
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}

struct FlagChipView: View {
    @Environment(\.theme) private var theme
    let text: String
    let tooltip: String
    let expanded: Bool
    let accessibilityLabel: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: ColourMatrixLayout.flagChipSpacing) {
                IconView(.warningTriangle, colorKey: "status_warn_text", size: ColourMatrixLayout.flagChipIconSize)
                Text(text)
                    .font(theme.font(.sizeXs, weight: .semibold))
                    .foregroundStyle(theme.color("status_warn_text"))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, ColourMatrixLayout.flagChipPadding)
            .padding(.vertical, ColourMatrixLayout.flagChipVerticalPadding)
            .frame(minHeight: ColourMatrixLayout.flagChipMinHeight)
        }
        .buttonStyle(FlagChipButtonStyle(theme: theme, hovering: hovering, expanded: expanded))
        .onHover { hovering = $0 }
        .help(tooltip)
        .accessibilityLabel(Text(accessibilityLabel))
        .accessibilityAddTraits(expanded ? .isSelected : [])
    }
}

private struct FlagChipButtonStyle: ButtonStyle {
    let theme: Theme
    let hovering: Bool
    let expanded: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_xs"), style: .continuous)
        let pressed = configuration.isPressed || expanded
        let background = pressed
            ? theme.color("status_warn_pressed_bg")
            : (hovering ? theme.color("status_warn_hover_bg") : theme.color("status_warn_bg"))
        let border = (pressed || hovering)
            ? theme.color("status_warn_text")
            : theme.color("status_warn_border")
        configuration.label
            .background(shape.fill(background))
            .overlay(shape.strokeBorder(border, lineWidth: 1))
            .contentShape(shape)
    }
}

// MARK: - Helpers

@MainActor
enum ColourMatrixAnnounce {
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
enum ColourMatrixTextMeasure {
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

    static func lineWidth(_ text: String, font: NSFont) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        return (text as NSString).size(withAttributes: [.font: font]).width
    }

    static func lineHeight(_ font: NSFont) -> CGFloat {
        max(1, font.ascender - font.descender + font.leading)
    }
}
