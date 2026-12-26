import FilmScanCore
import SwiftUI

// MARK: - Section

/// Flat hairline-divided inspector section with a 13 pt SemiBold title and an optional trailing control.
public struct InspectorSectionView<Right: View, Content: View>: View {
    @Environment(\.theme) private var theme
    private let title: String
    private let icon: FilmScanIcon?
    private let iconColorKey: String
    private let last: Bool
    private let right: Right
    private let content: Content

    public init(
        title: String,
        icon: FilmScanIcon? = nil,
        iconColorKey: String = "text_primary",
        last: Bool = false,
        @ViewBuilder right: () -> Right,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.icon = icon
        self.iconColorKey = iconColorKey
        self.last = last
        self.right = right()
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                if let icon {
                    IconView(icon, colorKey: iconColorKey, size: 14)
                }
                Text(title)
                    .font(theme.font(.sizeBase, weight: .semibold))
                    .foregroundStyle(theme.color("text_primary"))
                    .lineLimit(1)
                Spacer(minLength: 4)
                right
            }
            content
        }
        .padding(.top, 11)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) {
            if !last {
                Rectangle().fill(theme.color("border_subtle")).frame(height: 1)
            }
        }
    }
}

public extension InspectorSectionView where Right == EmptyView {
    init(
        title: String,
        icon: FilmScanIcon? = nil,
        iconColorKey: String = "text_primary",
        last: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title,
            icon: icon,
            iconColorKey: iconColorKey,
            last: last,
            right: { EmptyView() },
            content: content
        )
    }
}

// MARK: - Form row

/// Fixed right-aligned quiet label and control, spacing 8 pt.
public struct FormRowView<Control: View>: View {
    @Environment(\.theme) private var theme
    private let label: String
    private let labelWidth: CGFloat?
    private let control: Control

    public init(_ label: String, labelWidth: CGFloat? = nil, @ViewBuilder control: () -> Control) {
        self.label = label
        self.labelWidth = labelWidth
        self.control = control()
    }

    public init(_ label: String, labelWidth: CGFloat? = nil, control: Control) {
        self.label = label
        self.labelWidth = labelWidth
        self.control = control
    }

    public var body: some View {
        HStack(spacing: theme.space("space_2")) {
            Text(label)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_muted"))
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
                .frame(width: labelWidth ?? theme.size("label_col_w"), alignment: .trailing)
            control
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Elided path

/// Read-only path that elides from the left so the folder name stays visible;
/// the full path is in the tooltip and accessibility value.
public struct ElidedPathView: View {
    public enum Surface: Equatable, Sendable {
        case card
        case panel
        case none
    }

    @Environment(\.theme) private var theme
    private let path: String
    private let surface: Surface
    private let error: Bool
    private let disabled: Bool

    public init(
        path: String,
        surface: Surface = .card,
        error: Bool = false,
        disabled: Bool = false
    ) {
        self.path = path
        self.surface = surface
        self.error = error
        self.disabled = disabled
    }

    private var backgroundKey: String {
        switch surface {
        case .card: return "bg_card"
        case .panel: return "bg_panel"
        case .none: return "bg_panel"
        }
    }

    private var foregroundKey: String {
        if disabled { return "text_disabled" }
        return error ? "status_error_text" : "text_primary"
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_sm"), style: .continuous)
        Text(path)
            .font(theme.font(.sizeBase))
            .foregroundStyle(theme.color(foregroundKey))
            .lineLimit(1)
            .truncationMode(.head)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, theme.space("space_2"))
            .frame(height: theme.size("control_h_md"))
            .background(shape.fill(error ? theme.color("status_error_bg") : (surface == .none ? Color.clear : theme.color(backgroundKey))))
            .overlay {
                if error {
                    shape.strokeBorder(theme.color("status_error_text"), lineWidth: 1)
                }
            }
            .help(path)
            .accessibilityLabel(Text("Path"))
            .accessibilityValue(Text(path))
    }
}

// MARK: - Status banner

/// Inline status callout combining icon, border/tint and copy.
public struct StatusBannerView: View {
    public enum Status: String, Equatable, Sendable {
        case pass
        case warn
        case error
        case info
    }

    @Environment(\.theme) private var theme
    private let status: Status
    private let title: String
    private let detail: String

    public init(status: Status, title: String, detail: String = "") {
        self.status = status
        self.title = title
        self.detail = detail
    }

    private var icon: FilmScanIcon {
        switch status {
        case .pass: return .checkCircle
        case .warn: return .warningTriangle
        case .error: return .errorCircle
        case .info: return .infoCircle
        }
    }

    private var colorKey: String {
        switch status {
        case .pass: return "status_pass_text"
        case .warn: return "status_warn_text"
        case .error: return "status_error_text"
        case .info: return "status_info_text"
        }
    }

    private var backgroundKey: String {
        switch status {
        case .pass: return "status_pass_bg"
        case .warn: return "status_warn_bg"
        case .error: return "status_error_bg"
        case .info: return "status_info_bg"
        }
    }

    private var borderKey: String {
        switch status {
        case .pass: return "status_pass_border"
        case .warn: return "status_warn_border"
        case .error: return "status_error_border"
        case .info: return "status_info_border"
        }
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_md"), style: .continuous)
        HStack(alignment: .top, spacing: theme.space("space_2")) {
            IconView(icon, colorKey: colorKey, size: 14)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(theme.font(.sizeBase, weight: .semibold))
                    .foregroundStyle(theme.color(status == .info ? "text_primary" : colorKey))
                    .fixedSize(horizontal: false, vertical: true)
                if !detail.isEmpty {
                    Text(detail)
                        .font(theme.font(.sizeSm))
                        .foregroundStyle(theme.color("text_secondary"))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(shape.fill(theme.color(backgroundKey)))
        .overlay(shape.strokeBorder(theme.color(borderKey), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Recent rolls list

public enum RecentContextActions: String, Equatable, Sendable {
    case start
    case convert
    case calibrate
}

/// Flat hairline-divided list of recent rolls with a reveal button and context menu.
public struct RecentRollsListView: View {
    @Environment(\.theme) private var theme
    private let recent: RecentRows
    private let showStatus: Bool
    private let contextActions: RecentContextActions
    private let onActivate: (RecentRollRow) -> Void
    private let onReveal: (RecentRollRow) -> Void
    private let onOpenInCalibration: (RecentRollRow) -> Void

    public init(
        recent: RecentRows,
        showStatus: Bool = true,
        contextActions: RecentContextActions = .start,
        onActivate: @escaping (RecentRollRow) -> Void = { _ in },
        onReveal: @escaping (RecentRollRow) -> Void = { _ in },
        onOpenInCalibration: @escaping (RecentRollRow) -> Void = { _ in }
    ) {
        self.recent = recent
        self.showStatus = showStatus
        self.contextActions = contextActions
        self.onActivate = onActivate
        self.onReveal = onReveal
        self.onOpenInCalibration = onOpenInCalibration
    }

    public var body: some View {
        if !recent.historyEnabled {
            emptyLabel("History is off.")
        } else if recent.rows.isEmpty {
            emptyLabel(recent.emptyText)
        } else {
            VStack(spacing: 0) {
                ForEach(Array(recent.rows.enumerated()), id: \.element.id) { index, row in
                    RecentRollRowView(
                        row: row,
                        showStatus: showStatus,
                        contextActions: contextActions,
                        isLast: index == recent.rows.count - 1,
                        onActivate: { onActivate(row) },
                        onReveal: { onReveal(row) },
                        onOpenInCalibration: { onOpenInCalibration(row) }
                    )
                }
            }
        }
    }

    private func emptyLabel(_ text: String) -> some View {
        Text(text)
            .font(theme.font(.sizeXs))
            .foregroundStyle(theme.color("text_muted"))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RecentRollRowView: View {
    @Environment(\.theme) private var theme
    let row: RecentRollRow
    let showStatus: Bool
    let contextActions: RecentContextActions
    let isLast: Bool
    let onActivate: () -> Void
    let onReveal: () -> Void
    let onOpenInCalibration: () -> Void

    private var statusColorKey: String {
        row.state == "Calibrated" ? "status_pass_text" : "text_muted"
    }

    private var rowHint: String {
        if row.isReversal {
            return contextActions == .convert
                ? "Reveal in Finder"
                : "Reveal in Finder (reversal rolls cannot be calibrated)"
        }
        switch contextActions {
        case .convert: return "Reveal in Finder"
        case .calibrate: return "Open in Calibration"
        case .start: return "Open in Calibration"
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onActivate) {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.name)
                            .font(theme.font(.sizeBase, weight: .medium))
                            .foregroundStyle(theme.color("text_primary"))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(row.meta)
                            .font(theme.font(.sizeXs))
                            .foregroundStyle(theme.color("text_muted"))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if showStatus && !row.state.isEmpty {
                        HStack(spacing: 3) {
                            IconView(.check, colorKey: statusColorKey, size: 11)
                            Text(row.state)
                                .font(theme.font(.sizeXs, weight: .medium))
                                .foregroundStyle(theme.color(statusColorKey))
                                .lineLimit(1)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(showStatus && !row.state.isEmpty ? "\(row.name), \(row.state)" : row.name))
            

            Button(action: onReveal) {
                IconView(.folder, colorKey: "text_muted", size: 13)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(RevealButtonStyle(theme: theme))
            .help("Reveal in Finder")
            .accessibilityLabel(Text("Reveal \(row.name) in Finder"))
        }
        .padding(.leading, 2)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(rowHint)
        .contextMenu {
            contextMenuItems
        }
        .overlay(alignment: .bottom) {
            if !isLast {
                Rectangle().fill(theme.color("border_subtle")).frame(height: 1)
            }
        }
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        if row.isReversal {
            Button("Reveal in Finder", action: onReveal)
        } else {
            switch contextActions {
            case .convert:
                Button("Reveal in Finder", action: onReveal)
                Divider()
                Button("Open in Calibration", action: onOpenInCalibration)
            case .start, .calibrate:
                Button("Open in Calibration", action: onOpenInCalibration)
                Button("Reveal in Finder", action: onReveal)
            }
        }
    }
}

private struct RevealButtonStyle: ButtonStyle {
    let theme: Theme

    func makeBody(configuration: Configuration) -> some View {
        RevealButtonBody(configuration: configuration, theme: theme)
    }
}

private struct RevealButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let theme: Theme
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_sm"), style: .continuous)
        let background: Color
        if configuration.isPressed {
            background = theme.color("bg_control_pressed")
        } else if hovering {
            background = theme.color("bg_control_hover")
        } else {
            background = .clear
        }
        return configuration.label
            .background(shape.fill(background))
            .overlay(shape.strokeBorder(hovering ? theme.color("border_default") : Color.clear, lineWidth: 1))
            .onHover { hovering = $0 }
    }
}

// MARK: - Pinned inspector footer (32 pt)

/// The always-pinned 32 pt inspector footer of the Start and empty screens.
public struct PinnedInspectorFooterBar<Leading: View>: View {
    @Environment(\.theme) private var theme
    private let settingsLabel: String
    private let showsSettings: Bool
    private let onOpenSettings: () -> Void
    private let leading: Leading

    public init(
        settingsLabel: String = "Settings\u{2026}",
        showsSettings: Bool = true,
        onOpenSettings: @escaping () -> Void = {},
        @ViewBuilder leading: () -> Leading
    ) {
        self.settingsLabel = settingsLabel
        self.showsSettings = showsSettings
        self.onOpenSettings = onOpenSettings
        self.leading = leading()
    }

    public var body: some View {
        HStack(spacing: theme.space("space_2")) {
            leading
            Spacer(minLength: 8)
            if showsSettings {
                GhostIconButton(
                    settingsLabel,
                    icon: .settings,
                    iconSize: 13,
                    height: 24,
                    fontSize: .sizeSm,
                    accessibilityLabel: "Open Settings",
                    action: onOpenSettings
                )
            }
        }
        .padding(.leading, theme.space("space_4"))
        .padding(.trailing, 10)
        .frame(height: theme.size("bottom_bar_h"))
        .background(theme.color("bg_panel"))
        .overlay(alignment: .top) {
            Rectangle().fill(theme.color("border_subtle")).frame(height: 1)
        }
    }
}
