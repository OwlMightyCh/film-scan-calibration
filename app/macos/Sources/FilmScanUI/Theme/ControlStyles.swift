import FilmScanCore
import SwiftUI

// MARK: - Buttons

private struct PrimaryButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let theme: Theme
    let height: CGFloat
    let horizontalPadding: CGFloat
    let expand: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    private var background: Color {
        if !isEnabled { return theme.color("bg_input") }
        if configuration.isPressed { return theme.color("accent_pressed") }
        if hovering { return theme.color("accent_hover") }
        return theme.color("accent_fill")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_sm"), style: .continuous)
        configuration.label
            .font(theme.font(.sizeBase, weight: .medium))
            .foregroundStyle(isEnabled ? theme.color("text_on_accent") : theme.color("text_disabled"))
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: expand ? .infinity : nil)
            .frame(height: height)
            .background(shape.fill(background))
            .overlay {
                if !isEnabled {
                    shape.strokeBorder(theme.color("border_subtle"), lineWidth: 1)
                }
            }
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}

public struct FilmScanPrimaryButtonStyle: ButtonStyle {
    private let theme: Theme
    private let height: CGFloat
    private let horizontalPadding: CGFloat
    private let expand: Bool

    public init(
        theme: Theme,
        height: CGFloat = 34,
        horizontalPadding: CGFloat = 14,
        expand: Bool = false
    ) {
        self.theme = theme
        self.height = height
        self.horizontalPadding = horizontalPadding
        self.expand = expand
    }

    public func makeBody(configuration: Configuration) -> some View {
        PrimaryButtonBody(
            configuration: configuration,
            theme: theme,
            height: height,
            horizontalPadding: horizontalPadding,
            expand: expand
        )
    }
}

private struct SecondaryButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let theme: Theme
    let height: CGFloat
    let horizontalPadding: CGFloat
    let expand: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    private var background: Color {
        if !isEnabled { return theme.color("bg_panel") }
        if configuration.isPressed { return theme.color("bg_control_pressed") }
        if hovering { return theme.color("bg_control_hover") }
        return theme.color("bg_control")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_sm"), style: .continuous)
        configuration.label
            .font(theme.font(.sizeBase, weight: .medium))
            .foregroundStyle(isEnabled ? theme.color("text_primary") : theme.color("text_disabled"))
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: expand ? .infinity : nil)
            .frame(height: height)
            .background(shape.fill(background))
            .overlay(shape.strokeBorder(theme.color("border_default"), lineWidth: 1))
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}

public struct FilmScanSecondaryButtonStyle: ButtonStyle {
    private let theme: Theme
    private let height: CGFloat
    private let horizontalPadding: CGFloat
    private let expand: Bool

    public init(
        theme: Theme,
        height: CGFloat = 32,
        horizontalPadding: CGFloat = 14,
        expand: Bool = false
    ) {
        self.theme = theme
        self.height = height
        self.horizontalPadding = horizontalPadding
        self.expand = expand
    }

    public func makeBody(configuration: Configuration) -> some View {
        SecondaryButtonBody(
            configuration: configuration,
            theme: theme,
            height: height,
            horizontalPadding: horizontalPadding,
            expand: expand
        )
    }
}

private struct GhostButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let theme: Theme
    let height: CGFloat
    let horizontalPadding: CGFloat
    let foregroundKey: String
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    private var background: Color {
        if !isEnabled { return .clear }
        if configuration.isPressed { return theme.color("bg_control_pressed") }
        if hovering { return theme.color("bg_control_hover") }
        return .clear
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_sm"), style: .continuous)
        configuration.label
            .font(theme.font(.sizeSm, weight: .medium))
            .foregroundStyle(isEnabled ? theme.color(hovering ? "text_primary" : foregroundKey) : theme.color("text_disabled"))
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(shape.fill(background))
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}

public struct FilmScanGhostButtonStyle: ButtonStyle {
    private let theme: Theme
    private let height: CGFloat
    private let horizontalPadding: CGFloat
    private let foregroundKey: String

    public init(
        theme: Theme,
        height: CGFloat = 24,
        horizontalPadding: CGFloat = 8,
        foregroundKey: String = "text_secondary"
    ) {
        self.theme = theme
        self.height = height
        self.horizontalPadding = horizontalPadding
        self.foregroundKey = foregroundKey
    }

    public func makeBody(configuration: Configuration) -> some View {
        GhostButtonBody(
            configuration: configuration,
            theme: theme,
            height: height,
            horizontalPadding: horizontalPadding,
            foregroundKey: foregroundKey
        )
    }
}

// MARK: - Text field

private struct FilmScanTextFieldBody: View {
    let configuration: TextField<FilmScanTextFieldStyle._Label>
    let theme: Theme
    let error: Bool
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_sm"), style: .continuous)
        configuration
            .textFieldStyle(.plain)
            .font(theme.font(.sizeBase))
            .foregroundStyle(theme.color("text_primary"))
            .focused($focused)
            .padding(.horizontal, theme.space("space_2"))
            .frame(height: theme.size("control_h_md"))
            .background(shape.fill(theme.color("bg_input")))
            .overlay(
                shape.strokeBorder(
                    error ? theme.color("status_error_text")
                        : (focused ? theme.color("border_focus") : theme.color("border_subtle")),
                    lineWidth: 1
                )
            )
    }
}

public struct FilmScanTextFieldStyle: TextFieldStyle {
    private let theme: Theme
    private let error: Bool

    public init(theme: Theme, error: Bool = false) {
        self.theme = theme
        self.error = error
    }

    public func _body(configuration: TextField<Self._Label>) -> some View {
        FilmScanTextFieldBody(configuration: configuration, theme: theme, error: error)
    }
}

// MARK: - Shared small controls

/// A ghost button with a leading icon, used for Settings…, Clear, Open and Copy log.
public struct GhostIconButton: View {
    @Environment(\.theme) private var theme
    private let label: String
    private let icon: FilmScanIcon?
    private let iconSize: CGFloat
    private let height: CGFloat
    private let fontSize: Theme.FontStyle
    private let helpText: String?
    private let accessibility: String?
    private let action: () -> Void

    public init(
        _ label: String,
        icon: FilmScanIcon? = nil,
        iconSize: CGFloat = 13,
        height: CGFloat = 24,
        fontSize: Theme.FontStyle = .sizeSm,
        help: String? = nil,
        accessibilityLabel: String? = nil,
        action: @escaping () -> Void
    ) {
        self.label = label
        self.icon = icon
        self.iconSize = iconSize
        self.height = height
        self.fontSize = fontSize
        self.helpText = help
        self.accessibility = accessibilityLabel
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: theme.space("space_1")) {
                if let icon { IconView(icon, size: iconSize) }
                Text(label).font(theme.font(fontSize, weight: .medium))
            }
        }
        .buttonStyle(FilmScanGhostButtonStyle(theme: theme, height: height))
        .help(helpText ?? "")
        .accessibilityLabel(accessibility ?? label)
    }
}

/// A hairline 1 pt rule in `border_subtle`.
public struct HairlineDivider: View {
    @Environment(\.theme) private var theme
    private let colorKey: String

    public init(colorKey: String = "border_subtle") {
        self.colorKey = colorKey
    }

    public var body: some View {
        Rectangle()
            .fill(theme.color(colorKey))
            .frame(height: 1)
    }
}
