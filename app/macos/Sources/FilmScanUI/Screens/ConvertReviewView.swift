import AppKit
import FilmScanCore
import SwiftUI

/// Screen 04, 04b-04d: anchor measurement review with the measured patch pictures,
/// the RGB value table and the converter's verbatim warnings.
public struct ConvertReviewView: View {
    @Environment(\.theme) private var theme
    private let store: AppStore
    @State private var logOpen = false

    public init(store: AppStore) {
        self.store = store
    }

    public var body: some View {
        let model = ConversionRunState(store: store).review
        VStack(spacing: 0) {
            Group {
                if let model {
                    content(model)
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if logOpen {
                LogDrawerView(lines: store.logLines, isOpen: $logOpen, title: "Conversion log")
            }
        }
        .background(theme.color("bg_panel"))
        .onReceive(NotificationCenter.default.publisher(for: .filmScanPrimaryAction)) { _ in
            guard let model = ConversionRunState(store: store).review else { return }
            if model.footer.primaryEnabled && !model.answered {
                send("review_answer", ["action": .string("bake")])
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanToggleJobLog)) { _ in
            logOpen.toggle()
        }
    }

    private func content(_ model: ConversionReviewState) -> some View {
        WorkbenchSurfaceView {
            VStack(alignment: .leading, spacing: 14) {
                Text(model.heading)
                    .font(theme.font(.sizeHeading, weight: .semibold))
                    .foregroundStyle(theme.color("text_primary"))
                if let blocked = model.blocked {
                    StatusBannerView(
                        status: .error,
                        title: "The anchor cannot be used",
                        detail: blocked
                    )
                }
                if let banner = model.errorBanner {
                    StatusBannerView(status: .error, title: banner.title, detail: banner.detail)
                }
                patches(model)
                ConversionRunUI.ChannelTable(
                    columns: model.channelTable.columns,
                    rows: model.channelTable.rows,
                    small: false
                )
                if !model.warnings.isEmpty {
                    ReviewWarningCard(warnings: model.warnings)
                }
            }
            .frame(maxWidth: CGFloat(model.columnMaxWidth), alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 26)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity)
        }
    }

    private func patches(_ model: ConversionReviewState) -> some View {
        HStack(alignment: .top, spacing: 16) {
            ForEach(model.patches) { patch in
                ReviewPatchView(patch: patch)
                    .frame(
                        minWidth: nil,
                        idealWidth: nil,
                        maxWidth: model.portrait ? 200 : .infinity,
                        alignment: .leading
                    )
            }
            if model.portrait && !model.patches.isEmpty {
                Spacer(minLength: 0)
            }
        }
        .padding(.bottom, 4)
    }

    private func send(_ op: String, _ args: [String: JSONValue] = [:]) {
        store.send("convert." + op, args)
    }
}

/// Inspector of screen 04: Output facts and the review actions.
public struct ConvertReviewInspector: View {
    @Environment(\.theme) private var theme
    private let store: AppStore

    public init(store: AppStore) {
        self.store = store
    }

    public var body: some View {
        let model = ConversionRunState(store: store).review
        InspectorPanelView {
            if let model {
                InspectorSectionView(title: "Output", last: true) {
                    VStack(alignment: .leading, spacing: 7) {
                        ConversionRunUI.PathValueRow(
                            label: "Folder",
                            path: model.output.folder
                        )
                        ConversionRunUI.KeyValueRow(
                            label: "Frames",
                            value: model.output.framesText
                        )
                        ConversionRunUI.KeyValueRow(
                            label: "Record",
                            value: model.output.record
                        )
                        if model.output.showOrientation {
                            ConversionRunUI.KeyValueRow(
                                label: "Orientation",
                                value: model.output.orientation.label
                            )
                        }
                    }
                }
            }
        } footer: {
            if let model {
                footer(model)
            }
        }
    }

    @ViewBuilder
    private func footer(_ model: ConversionReviewState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.ack.shown {
                Toggle(isOn: Binding(
                    get: { model.ack.checked },
                    set: { send("set_ack", ["checked": .bool($0)]) }
                )) {
                    Text(model.ack.label)
                        .font(theme.font(.sizeBase))
                        .foregroundStyle(theme.color("text_primary"))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(.checkbox)
                .disabled(!model.ack.enabled)
            }
            if let reason = model.footer.blockerReason, !reason.isEmpty {
                ConversionRunUI.BlockerNote(
                    text: reason,
                    isError: model.footer.blockerStatus == "error"
                )
            }
            ConversionRunUI.PrimaryButton(
                label: model.footer.primaryLabel,
                enabled: model.footer.primaryEnabled && !model.answered
            ) {
                send("review_answer", ["action": .string("bake")])
            }
            ForEach(
                Array(ConversionRunUI.chunks(model.footer.secondary).enumerated()),
                id: \.offset
            ) { _, row in
                HStack(spacing: 6) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, item in
                        ConversionRunUI.SecondaryButton(
                            label: item.label,
                            height: 28,
                            expand: true,
                            destructive: item.variant == "danger"
                        ) {
                            secondaryAction(item.label, model: model)
                        }
                    }
                }
            }
        }
        .padding(.top, 12)
        .padding(.bottom, 12)
    }

    private func secondaryAction(_ label: String, model: ConversionReviewState) {
        if label == model.footer.backLabel || label.hasPrefix("Back to ") {
            send("review_answer", ["action": .string("back")])
        } else {
            send("review_answer", ["action": .string("cancel")])
        }
    }

    private func send(_ op: String, _ args: [String: JSONValue] = [:]) {
        store.send("convert." + op, args)
    }
}

// MARK: - Review pieces

private struct ReviewPatchView: View {
    @Environment(\.theme) private var theme
    let patch: ConversionReviewPatch

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            picture
                .frame(maxWidth: .infinity)
                .frame(height: CGFloat(patch.tileHeight))
                .clipShape(
                    RoundedRectangle(cornerRadius: theme.radius("radius_xs"), style: .continuous)
                )
            HStack(spacing: 8) {
                Text(patch.title)
                    .font(theme.font(.sizeMd, weight: .semibold))
                    .foregroundStyle(theme.color("text_primary"))
                    .lineLimit(1)
                Spacer(minLength: 4)
                verdict
            }
            .padding(.top, 8)
            Text(patch.sizeText)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_muted"))
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var picture: some View {
        if patch.showsImage, let ref = patch.image,
           let image = CanvasImageCache.shared.nsImage(for: ref) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
        } else {
            ZStack {
                theme.color("bg_card")
                if !patch.message.isEmpty {
                    Text(patch.message)
                        .font(theme.font(.sizeXs))
                        .foregroundStyle(theme.color("text_muted"))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var verdict: some View {
        let icon: FilmScanIcon
        let key: String
        switch patch.verdictStatus {
        case "warn":
            icon = .warningTriangle
            key = "status_warn_text"
        case "pass":
            icon = .checkCircle
            key = "status_pass_text"
        case "error":
            icon = .errorCircle
            key = "status_error_text"
        default:
            icon = .infoCircle
            key = "text_muted"
        }
        return HStack(spacing: 5) {
            IconView(icon, colorKey: key, size: 13)
            Text(patch.verdictText)
                .font(theme.font(.sizeSm, weight: .medium))
                .foregroundStyle(theme.color(key))
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ReviewWarningCard: View {
    @Environment(\.theme) private var theme
    let warnings: [String]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_lg"), style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                IconView(.warningTriangle, colorKey: "status_warn_text", size: 15)
                Text("\(warnings.count) converter warning\(warnings.count == 1 ? "" : "s")")
                    .font(theme.font(.sizeMd, weight: .semibold))
                    .foregroundStyle(theme.color("status_warn_text"))
                Spacer(minLength: 0)
            }
            Color.clear.frame(height: 8)
            ForEach(Array(warnings.enumerated()), id: \.offset) { index, text in
                VStack(spacing: 0) {
                    if index > 0 {
                        Rectangle()
                            .fill(theme.color("border_subtle"))
                            .frame(height: 1)
                    }
                    Text(text)
                        .font(theme.font(.sizeSm))
                        .foregroundStyle(theme.color("text_primary"))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 7)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 13)
        .padding(.bottom, 12)
        .background(shape.fill(theme.color("bg_card")))
    }
}

// MARK: - Shared pieces for the conversion run screens (05, 06, 11)

struct ConversionRunUI {
    static func chunks<T>(_ items: [T]) -> [[T]] {
        stride(from: 0, to: items.count, by: 2).map { start in
            Array(items[start..<min(start + 2, items.count)])
        }
    }

    struct KeyValueRow: View {
        @Environment(\.theme) private var theme
        let label: String
        let value: String
        var mono: Bool = false
        var colorKey: String = "text_primary"

        var body: some View {
            HStack(alignment: .top, spacing: 8) {
                Text(label)
                    .font(theme.font(.sizeSm))
                    .foregroundStyle(theme.color("text_secondary"))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(value)
                    .font(mono ? theme.monoFont(.sizeSm) : theme.font(.sizeSm))
                    .foregroundStyle(theme.color(colorKey))
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    struct PathValueRow: View {
        @Environment(\.theme) private var theme
        let label: String
        let path: String

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label)
                    .font(theme.font(.sizeSm))
                    .foregroundStyle(theme.color("text_secondary"))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(path)
                    .font(theme.font(.sizeSm))
                    .foregroundStyle(theme.color("text_primary"))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(path)
                    .accessibilityLabel(Text(label))
                    .accessibilityValue(Text(path))
            }
        }
    }

    struct ChannelTable: View {
        @Environment(\.theme) private var theme
        let columns: [String]
        let rows: [[String]]
        let small: Bool

        private var columnWidth: CGFloat { small ? 104 : 150 }
        private var channelWidth: CGFloat { small ? 24 : 40 }

        var body: some View {
            VStack(alignment: .leading, spacing: small ? 5 : 8) {
                HStack(spacing: 0) {
                    Color.clear.frame(width: channelWidth, height: 1)
                    ForEach(Array(columns.enumerated()), id: \.offset) { _, name in
                        Text(name)
                            .font(theme.font(small ? .sizeSm : .sizeBase))
                            .foregroundStyle(theme.color("text_muted"))
                            .frame(minWidth: columnWidth, alignment: .trailing)
                    }
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 0) {
                        if let channel = row.first {
                            Text(channel)
                                .font(theme.font(small ? .sizeBase : .sizeLg, weight: .semibold))
                                .foregroundStyle(
                                    theme.color("channel_\(channel.lowercased())_text")
                                )
                                .frame(width: channelWidth, alignment: .leading)
                        }
                        ForEach(Array(columns.enumerated()), id: \.offset) { index, _ in
                            Text(index + 1 < row.count ? row[index + 1] : "-")
                                .font(theme.font(
                                    small ? .sizeBase : .sizeHeading,
                                    weight: small ? .regular : .medium
                                ))
                                .foregroundStyle(theme.color("text_primary"))
                                .frame(minWidth: columnWidth, alignment: .trailing)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    struct BlockerNote: View {
        @Environment(\.theme) private var theme
        let text: String
        let isError: Bool

        var body: some View {
            HStack(alignment: .top, spacing: 6) {
                IconView(
                    isError ? .errorCircle : .warningTriangle,
                    colorKey: isError ? "status_error_text" : "status_warn_text",
                    size: 14
                )
                Text(text)
                    .font(theme.font(.sizeSm, weight: .medium))
                    .foregroundStyle(
                        theme.color(isError ? "status_error_text" : "status_warn_text")
                    )
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    struct PrimaryButton: View {
        @Environment(\.theme) private var theme
        let label: String
        let enabled: Bool
        var height: CGFloat? = nil
        var expand: Bool = true
        var shortcut: KeyboardShortcut? = nil
        let action: () -> Void

        var body: some View {
            if let shortcut {
                base.keyboardShortcut(shortcut)
            } else {
                base
            }
        }

        private var base: some View {
            Button(action: action) {
                Text(label).lineLimit(1)
            }
            .buttonStyle(FilmScanPrimaryButtonStyle(
                theme: theme,
                height: height ?? theme.size("control_h_lg"),
                expand: expand
            ))
            .disabled(!enabled)
            .accessibilityLabel(Text(label))
        }
    }

    struct SecondaryButton: View {
        @Environment(\.theme) private var theme
        let label: String
        var height: CGFloat = 28
        var expand: Bool = true
        var destructive: Bool = false
        var shortcut: KeyboardShortcut? = nil
        let action: () -> Void

        var body: some View {
            if let shortcut {
                base.keyboardShortcut(shortcut)
            } else {
                base
            }
        }

        private var base: some View {
            Button(action: action) {
                Text(label).lineLimit(1)
            }
            .buttonStyle(ConversionSecondaryButtonStyle(
                theme: theme,
                height: height,
                expand: expand,
                destructive: destructive
            ))
            .accessibilityLabel(Text(label))
        }
    }

    struct DestructiveButton: View {
        @Environment(\.theme) private var theme
        let label: String
        var height: CGFloat = 28
        var shortcut: KeyboardShortcut? = nil
        let action: () -> Void

        var body: some View {
            if let shortcut {
                base.keyboardShortcut(shortcut)
            } else {
                base
            }
        }

        private var base: some View {
            Button(action: action) {
                Text(label).lineLimit(1)
            }
            .buttonStyle(ConversionSecondaryButtonStyle(
                theme: theme,
                height: height,
                expand: false,
                destructive: true
            ))
            .accessibilityLabel(Text(label))
        }
    }

    struct ContactSheet: View {
        let tiles: [ConversionRunTile]
        let loBase: Double

        var sheet: ContactSheetView {
            ContactSheetView(
                items: tiles.map { tile in
                    ContactSheetItem(
                        id: tile.id,
                        label: tile.label,
                        image: tile.image,
                        badge: tile.badge,
                        state: sheetState(tile.state)
                    )
                },
                layout: .fullField(loBase: loBase),
                onFrameChosen: { _ in },
                interactive: false
            )
        }

        var body: some View {
            sheet
        }

        private func sheetState(_ state: ConversionRunTileState) -> ContactSheetTileState {
            switch state {
            case .normal: return .normal
            case .queued: return .queued
            case .active: return .active
            case .failed: return .failed
            }
        }
    }
}

private struct ConversionSecondaryButtonStyle: ButtonStyle {
    let theme: Theme
    let height: CGFloat
    let expand: Bool
    let destructive: Bool

    func makeBody(configuration: Configuration) -> some View {
        ConversionSecondaryButtonBody(
            configuration: configuration,
            theme: theme,
            height: height,
            expand: expand,
            destructive: destructive
        )
    }
}

private struct ConversionSecondaryButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let theme: Theme
    let height: CGFloat
    let expand: Bool
    let destructive: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    private var fill: Color {
        if destructive {
            if !isEnabled { return theme.color("bg_card") }
            if configuration.isPressed { return theme.color("status_error_pressed_bg") }
            if hovering { return theme.color("status_error_hover_bg") }
            return theme.color("status_error_bg")
        }
        if !isEnabled { return theme.color("bg_panel") }
        if configuration.isPressed { return theme.color("bg_control_pressed") }
        if hovering { return theme.color("bg_control_hover") }
        return theme.color("bg_control")
    }

    private var border: Color {
        if destructive {
            if !isEnabled { return theme.color("border_subtle") }
            return hovering ? theme.color("status_error_text") : theme.color("status_error_border")
        }
        return theme.color("border_default")
    }

    private var foreground: Color {
        if !isEnabled { return theme.color("text_disabled") }
        return destructive ? theme.color("status_error_text") : theme.color("text_primary")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_sm"), style: .continuous)
        configuration.label
            .font(theme.font(.sizeBase, weight: .medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, 12)
            .frame(maxWidth: expand ? .infinity : nil)
            .frame(height: height)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(border, lineWidth: 1))
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}
