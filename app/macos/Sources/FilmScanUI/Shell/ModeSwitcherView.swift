import FilmScanCore
import SwiftUI

/// Custom 236 x 34 pt neutral function switch: Conversion | Calibration.
/// Locked while a job runs (inactive segment disabled, lock.fill shown beside the track).
public struct ModeSwitcherView: View {
    @Environment(\.theme) private var theme
    private let activeMode: String?
    private let locked: Bool
    private let showsLockIcon: Bool
    private let onSelect: (String) -> Void

    public init(
        activeMode: String?,
        locked: Bool,
        showsLockIcon: Bool = true,
        onSelect: @escaping (String) -> Void
    ) {
        self.activeMode = activeMode
        self.locked = locked
        self.showsLockIcon = showsLockIcon
        self.onSelect = onSelect
    }

    public var body: some View {
        HStack(spacing: 6) {
            if locked && showsLockIcon {
                IconView(.lock, colorKey: "text_secondary", size: 14)
                    .help("Function switch is locked while a job is running")
            }
            track
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Function"))
    }

    private var track: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_lg"), style: .continuous)
        return HStack(spacing: 2) {
            segment(key: "convert", label: "Conversion")
            segment(key: "calibrate", label: "Calibration")
        }
        .padding(3)
        .frame(width: theme.size("mode_switch_w"), height: theme.size("mode_switch_h"))
        .background(shape.fill(theme.color("bg_input")))
        .overlay(
            shape.strokeBorder(
                theme.color(locked ? "border_subtle" : "border_default"),
                lineWidth: 1
            )
        )
    }

    private func segment(key: String, label: String) -> some View {
        let isActive = activeMode == key
        let isEnabled = !locked || isActive
        return ModeSegmentButton(
            label: label,
            isActive: isActive,
            isLocked: locked,
            isEnabled: isEnabled,
            action: {
                if isEnabled && !isActive && activeMode != key {
                    onSelect(key)
                }
            }
        )
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }
}

private struct ModeSegmentButton: View {
    @Environment(\.theme) private var theme
    let label: String
    let isActive: Bool
    let isLocked: Bool
    let isEnabled: Bool
    let action: () -> Void
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(theme.font(.sizeBase, weight: isActive ? .semibold : .medium))
                .foregroundStyle(textColor)
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(ModeSegmentStyle(
            theme: theme,
            isActive: isActive,
            isEnabled: isEnabled,
            hovering: hovering,
            focused: focused
        ))
        .disabled(!isEnabled)
        .focusable(isEnabled)
        .focused($focused)
        .onHover { inside in
            hovering = inside && isEnabled
        }
    }

    private var textColor: Color {
        if isActive { return theme.color("text_primary") }
        if !isEnabled { return theme.color("text_disabled") }
        if hovering { return theme.color("text_primary") }
        return theme.color("text_secondary")
    }
}

private struct ModeSegmentStyle: ButtonStyle {
    let theme: Theme
    let isActive: Bool
    let isEnabled: Bool
    let hovering: Bool
    let focused: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_sm"), style: .continuous)
        let background: Color
        if isActive {
            background = theme.color("bg_mode_active")
        } else if configuration.isPressed && isEnabled {
            background = theme.color("bg_control_pressed")
        } else if hovering {
            background = theme.color("bg_card")
        } else {
            background = .clear
        }
        return configuration.label
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(background))
            .overlay {
                if isActive {
                    shape.strokeBorder(theme.color("border_mode_active"), lineWidth: 1)
                } else if focused {
                    shape.strokeBorder(theme.color("border_focus"), lineWidth: 1.5)
                }
            }
            .contentShape(shape)
    }
}
