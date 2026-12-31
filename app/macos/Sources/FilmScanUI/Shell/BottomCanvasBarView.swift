import FilmScanCore
import SwiftUI

/// Fixed 32 pt bar below the workspace: `bg_strip` with a 1 pt top hairline.
public struct BottomCanvasBarView<Leading: View, Centre: View, Trailing: View>: View {
    @Environment(\.theme) private var theme
    private let leading: Leading
    private let centre: Centre
    private let trailing: Trailing

    public init(
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder centre: () -> Centre,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.leading = leading()
        self.centre = centre()
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: theme.space("space_2")) {
            leading
            Spacer(minLength: 0)
            centre
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, 10)
        .frame(height: theme.size("bottom_bar_h"))
        .frame(maxWidth: .infinity)
        .background(theme.color("bg_strip"))
        .overlay(alignment: .top) {
            Rectangle().fill(theme.color("border_subtle")).frame(height: 1)
        }
    }
}

public extension BottomCanvasBarView where Centre == EmptyView {
    init(
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.init(leading: leading, centre: { EmptyView() }, trailing: trailing)
    }
}

public extension BottomCanvasBarView where Leading == EmptyView, Centre == EmptyView {
    init(@ViewBuilder trailing: () -> Trailing) {
        self.init(leading: { EmptyView() }, centre: { EmptyView() }, trailing: trailing)
    }
}

/// The `Log` toggle of the bottom bar: ghost when closed, accent-tinted when open.
public struct BottomBarLogButton: View {
    @Environment(\.theme) private var theme
    private let isOpen: Bool
    private let action: () -> Void

    public init(isOpen: Bool, action: @escaping () -> Void) {
        self.isOpen = isOpen
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: theme.space("space_1")) {
                IconView(.log, size: theme.size("icon_sm"))
                Text("Log")
                    .font(theme.font(.sizeSm, weight: .medium))
            }
        }
        .buttonStyle(FilmScanGhostButtonStyle(
            theme: theme,
            height: theme.size("control_h_sm"),
            horizontalPadding: 8,
            foregroundKey: isOpen ? "accent_text" : "text_secondary"
        ))
        .accessibilityLabel(Text("Toggle job log"))
    }
}

/// A small shortcut hint label for the trailing side of the bottom bar.
public struct BottomBarHint: View {
    @Environment(\.theme) private var theme
    private let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Text(text)
            .font(theme.font(.sizeXs))
            .foregroundStyle(theme.color("text_muted"))
            .lineLimit(1)
    }
}

/// Shared zoom group of screens 02, 03 and 07: minus, percentage, plus, Fit / 1:1
/// with a neutral bordered toggle highlight on the active button.
struct ZoomGroupView: View {
    @Environment(\.theme) private var theme
    let label: String
    let isActual: Bool
    let onOut: () -> Void
    let onIn: () -> Void
    let onFit: () -> Void
    let onActual: () -> Void

    var body: some View {
        HStack(spacing: 3) {
            Button(action: onOut) {
                IconView(.zoomOut, size: 14)
            }
            .buttonStyle(FilmScanGhostButtonStyle(
                theme: theme,
                height: theme.size("control_h_sm"),
                horizontalPadding: 5,
                foregroundKey: "text_secondary"
            ))
            .help("Zoom out")
            .accessibilityLabel(Text("Zoom out"))

            Text(label)
                .font(theme.font(.sizeXs))
                .foregroundStyle(theme.color("text_secondary"))
                .frame(width: 40, alignment: .center)

            Button(action: onIn) {
                IconView(.zoomIn, size: 14)
            }
            .buttonStyle(FilmScanGhostButtonStyle(
                theme: theme,
                height: theme.size("control_h_sm"),
                horizontalPadding: 5,
                foregroundKey: "text_secondary"
            ))
            .help("Zoom in")
            .accessibilityLabel(Text("Zoom in"))

            Button("Fit", action: onFit)
                .buttonStyle(ToolbarToggleButtonStyle(theme: theme, active: !isActual))
                .help("Fit to window (\u{2318}0)")
                .accessibilityLabel(Text("Fit to window"))

            Button("1:1", action: onActual)
                .buttonStyle(ToolbarToggleButtonStyle(theme: theme, active: isActual))
                .help("Actual size")
                .accessibilityLabel(Text("Actual size"))
        }
    }
}

struct ToolbarToggleButtonStyle: ButtonStyle {
    let theme: Theme
    let active: Bool

    func makeBody(configuration: Configuration) -> some View {
        ToolbarToggleButtonBody(configuration: configuration, theme: theme, active: active)
    }
}

private struct ToolbarToggleButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let theme: Theme
    let active: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_sm"), style: .continuous)
        let fill: Color
        if active {
            fill = theme.color("bg_segment_active")
        } else if hovering {
            fill = theme.color("bg_control")
        } else {
            fill = .clear
        }
        let foreground: String
        if !isEnabled {
            foreground = "text_disabled"
        } else if active || hovering {
            foreground = "text_primary"
        } else {
            foreground = "text_secondary"
        }
        return configuration.label
            .font(theme.font(.sizeSm, weight: active ? .semibold : .regular))
            .foregroundStyle(theme.color(foreground))
            .padding(.horizontal, 8)
            .frame(height: theme.size("control_h_sm"))
            .background(shape.fill(fill))
            .overlay(
                shape.strokeBorder(
                    active ? theme.color("border_toggle_active") : Color.clear,
                    lineWidth: 1
                )
            )
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}
