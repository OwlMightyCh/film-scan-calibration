import FilmScanCore
import SwiftUI

/// Screen 02c: the conversion job is merging the anchor frames before measurement.
public struct ConvertAnchorMergeView: View {
    @Environment(\.theme) private var theme
    private let store: AppStore
    @State private var logOpen = false

    public init(store: AppStore) {
        self.store = store
    }

    public var body: some View {
        let model = ConversionFlow(store: store).anchorMerge
        VStack(spacing: 0) {
            WorkbenchSurfaceView {
                VStack(alignment: .leading, spacing: theme.space("space_4")) {
                    HStack(alignment: .bottom, spacing: theme.space("space_3")) {
                        Text("Preparing the anchor frames")
                            .font(theme.font(.sizeHeading, weight: .semibold))
                            .foregroundStyle(theme.color("text_primary"))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Text(model.elapsedText)
                            .font(theme.font(.sizeBase))
                            .foregroundStyle(theme.color("text_secondary"))
                    }
                    pipeline(model.steps)
                }
                .frame(maxWidth: 640)
                .padding(.horizontal, theme.space("space_6"))
                .padding(.top, theme.space("space_6"))
                .padding(.bottom, theme.space("space_5"))
            }
            if LogDrawerRules.showsStrip(hasBottomBar: true, isOpen: logOpen) {
                LogDrawerView(lines: store.logLines, isOpen: $logOpen)
            }
            BottomCanvasBarView {
                BottomBarLogButton(isOpen: logOpen) { logOpen.toggle() }
            } trailing: {
                EmptyView()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanToggleJobLog)) { _ in
            logOpen.toggle()
        }
    }

    private func pipeline(_ steps: [ConversionAnchorMergeModel.Step]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                if index > 0 {
                    Rectangle()
                        .fill(theme.color("border_subtle"))
                        .frame(height: 1)
                }
                stepRow(step)
            }
        }
    }

    private func stepRow(_ step: ConversionAnchorMergeModel.Step) -> some View {
        let active = step.status == "active"
        let done = step.status == "done"
        let titleColor = active ? "text_primary" : (done ? "text_primary" : "text_muted")
        let detailColor = active ? "accent_text" : (done ? "text_secondary" : "text_muted")
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_md"), style: .continuous)
        return HStack(spacing: theme.space("space_2")) {
            if done {
                IconView(.checkCircle, colorKey: "status_pass_text", size: theme.size("icon_sm"))
            } else if active {
                Text("\u{25CF}")
                    .font(theme.font(.sizeBase))
                    .foregroundStyle(theme.color("accent_text"))
                    .frame(width: theme.size("icon_sm"))
            } else {
                Text("\u{25CB}")
                    .font(theme.font(.sizeXs))
                    .foregroundStyle(theme.color("text_muted"))
                    .frame(width: theme.size("icon_sm"))
            }
            Text(step.title)
                .font(theme.font(.sizeMd, weight: active ? .semibold : .regular))
                .foregroundStyle(theme.color(titleColor))
                .lineLimit(1)
            Spacer(minLength: theme.space("space_2"))
            Text(step.file)
                .font(theme.font(.sizeBase))
                .foregroundStyle(theme.color(detailColor))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, theme.space("space_3"))
        .padding(.vertical, theme.space("space_3"))
        .background(shape.fill(active ? theme.color("bg_card_elevated") : Color.clear))
        .overlay {
            if active {
                shape.strokeBorder(theme.color("border_default"), lineWidth: 1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(step.title), \(step.file), \(step.status)"))
    }
}

/// Inspector of 02c: the locked roll settings and Cancel conversion.
public struct ConvertAnchorMergeInspector: View {
    @Environment(\.theme) private var theme
    private let store: AppStore

    public init(store: AppStore) {
        self.store = store
    }

    public var body: some View {
        let model = ConversionFlow(store: store).anchorMerge
        InspectorPanelView {
            InspectorSectionView(title: "Roll settings", last: true) {
                VStack(alignment: .leading, spacing: theme.space("space_2")) {
                    valueRow("Film", model.film)
                    valueRow("Scan", model.scan)
                    elidedRow("Flat", model.flat)
                    valueRow("D-min", model.dmin)
                    valueRow("D-max", model.dmax)
                    valueRow("Orientation", model.orientation)
                    elidedRow("Output", model.output)
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: theme.space("space_2")) {
                Button {
                    store.send("convert.cancel_conversion", [:])
                } label: {
                    Text("Cancel conversion")
                        .font(theme.font(.sizeBase, weight: .medium))
                }
                .buttonStyle(ConvertAnchorDangerButtonStyle(
                    theme: theme,
                    height: theme.size("control_h_md"),
                    expand: true
                ))
                .accessibilityLabel(Text("Cancel conversion"))
            }
            .padding(.vertical, theme.space("space_3"))
        }
    }

    private func valueRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: theme.space("space_2")) {
            Text(key)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_secondary"))
                .lineLimit(1)
            Spacer(minLength: theme.space("space_2"))
            Text(value)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_primary"))
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func elidedRow(_ key: String, _ value: String) -> some View {
        HStack(spacing: theme.space("space_3")) {
            Text(key)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_secondary"))
                .lineLimit(1)
            Text(value)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_primary"))
                .lineLimit(1)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .help(value)
        }
    }
}

/// Rose-tinted destructive action button.
private struct ConvertAnchorDangerButtonStyle: ButtonStyle {
    let theme: Theme
    let height: CGFloat
    let expand: Bool

    func makeBody(configuration: Configuration) -> some View {
        ConvertAnchorDangerButtonBody(
            configuration: configuration,
            theme: theme,
            height: height,
            expand: expand
        )
    }
}

private struct ConvertAnchorDangerButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let theme: Theme
    let height: CGFloat
    let expand: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    private var background: Color {
        if !isEnabled { return theme.color("bg_card") }
        if configuration.isPressed { return theme.color("status_error_pressed_bg") }
        if hovering { return theme.color("status_error_hover_bg") }
        return theme.color("status_error_bg")
    }

    private var border: Color {
        if !isEnabled { return theme.color("border_subtle") }
        if hovering { return theme.color("status_error_text") }
        return theme.color("status_error_border")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_sm"), style: .continuous)
        configuration.label
            .font(theme.font(.sizeBase, weight: .medium))
            .foregroundStyle(isEnabled ? theme.color("status_error_text") : theme.color("text_disabled"))
            .padding(.horizontal, theme.space("space_3"))
            .frame(maxWidth: expand ? .infinity : nil)
            .frame(height: height)
            .background(shape.fill(background))
            .overlay(shape.strokeBorder(border, lineWidth: 1))
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}
