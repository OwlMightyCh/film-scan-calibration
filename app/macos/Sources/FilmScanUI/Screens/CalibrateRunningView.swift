import FilmScanCore
import SwiftUI

/// Screen 08 (Calibration Run) and 11b (Calibration failed): the seven-step pipeline,
/// the elapsed clock and the failure banner.
public struct CalibrateRunningView: View {
    private let store: AppStore

    @MainActor
    public init(store: AppStore) {
        self.store = store
    }

    public var body: some View {
        let app = AppState(store: store)
        let state = CalibrationResultsState(store: store)
        if app.screen == .calibrateFailed {
            CalibrationFailureWorkspace(failure: state.failure, logLines: store.logLines)
        } else {
            CalibrationRunningWorkspace(run: state.run, logLines: store.logLines)
        }
    }
}

/// Inspector of screen 08 (locked settings and Cancel calibration) and 11b
/// (Recovery and Return to setup / Retry calibration).
public struct CalibrateRunningInspector: View {
    private let store: AppStore

    @MainActor
    public init(store: AppStore) {
        self.store = store
    }

    public var body: some View {
        let app = AppState(store: store)
        let state = CalibrationResultsState(store: store)
        if app.screen == .calibrateFailed {
            CalibrationFailureInspector(send: { op, args in store.send(op, args) })
        } else {
            CalibrationRunningInspectorContent(run: state.run, send: { op, args in store.send(op, args) })
        }
    }
}

// MARK: - Workspace: running

private struct CalibrationRunningWorkspace: View {
    @Environment(\.theme) private var theme
    let run: CalibrationRunState
    let logLines: [String]
    @State private var logOpen = false

    var body: some View {
        VStack(spacing: 0) {
            WorkbenchSurfaceView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .lastTextBaseline, spacing: 12) {
                        Text("Calibrating")
                            .font(theme.font(.sizeHeading, weight: .semibold))
                            .foregroundStyle(theme.color("text_primary"))
                        Spacer(minLength: 12)
                        Text(run.elapsedText)
                            .font(theme.font(.sizeBase))
                            .foregroundStyle(theme.color("text_secondary"))
                            .accessibilityLabel(Text("Elapsed time"))
                            .accessibilityValue(Text(run.elapsedText))
                    }
                    .padding(.bottom, 2)
                    PipelineStepsView(rows: run.rows)
                }
                .frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 26)
                .padding(.bottom, 20)
            }
            .frame(maxHeight: .infinity)
            LogDrawerView(lines: logLines, isOpen: $logOpen, title: "Calibration log")
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanToggleJobLog)) { _ in
            logOpen.toggle()
        }
    }
}

// MARK: - Workspace: failure

private struct CalibrationFailureWorkspace: View {
    @Environment(\.theme) private var theme
    let failure: CalibrationFailureInfo
    let logLines: [String]
    @State private var logOpen = true

    var body: some View {
        VStack(spacing: 0) {
            WorkbenchSurfaceView {
                VStack(alignment: .leading, spacing: 14) {
                    StatusBannerView(
                        status: .error,
                        title: failure.heading,
                        detail: failure.message
                    )
                    PipelineStepsView(rows: failure.rows)
                }
                .frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 26)
                .padding(.bottom, 20)
            }
            .frame(maxHeight: .infinity)
            LogDrawerView(lines: logLines, isOpen: $logOpen, title: "Calibration log")
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanToggleJobLog)) { _ in
            logOpen.toggle()
        }
    }
}

// MARK: - Pipeline steps

struct PipelineStepsView: View {
    let rows: [CalibrationRunRow]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(rows) { row in
                PipelineStepRow(row: row, isFirst: row.id == rows.first?.id)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Calibration steps"))
    }
}

private struct PipelineStepRow: View {
    @Environment(\.theme) private var theme
    let row: CalibrationRunRow
    let isFirst: Bool

    private var highlighted: Bool {
        row.status == .active || row.status == .failed
    }

    private var titleWeight: Font.Weight {
        highlighted ? .semibold : .regular
    }

    private var titleColorKey: String {
        switch row.status {
        case .done, .active: return "text_primary"
        case .failed: return "status_error_text"
        case .pending: return "text_muted"
        }
    }

    private var shownDetail: String {
        row.status == .failed ? "Stopped" : row.detail
    }

    private var detailColorKey: String {
        switch row.status {
        case .active: return "accent_text"
        case .failed: return "status_error_text"
        case .done: return "text_secondary"
        case .pending: return "text_muted"
        }
    }

    private var detailText: some View {
        Text(shownDetail)
            .font(theme.font(.sizeBase))
            .foregroundStyle(theme.color(detailColorKey))
            .lineLimit(1)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_md"), style: .continuous)
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                statusMark
                    .frame(width: 14, height: 14)
                Text(row.title.isEmpty ? "\(row.index)." : "\(row.index). \(row.title)")
                    .font(theme.font(.sizeMd, weight: titleWeight))
                    .foregroundStyle(theme.color(titleColorKey))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if !shownDetail.isEmpty {
                    if row.status == .failed && !row.detail.isEmpty {
                        detailText
                            .help(row.detail)
                    } else {
                        detailText
                    }
                }
            }
            if let fraction = row.fraction {
                StepProgressBar(fraction: fraction)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if highlighted {
                shape.fill(theme.color(row.status == .active ? "bg_card_elevated" : "status_error_bg"))
            }
        }
        .overlay {
            if highlighted {
                shape.strokeBorder(
                    theme.color(row.status == .active ? "border_default" : "status_error_border"),
                    lineWidth: 1
                )
            }
        }
        .overlay(alignment: .top) {
            if !isFirst && !highlighted {
                Rectangle().fill(theme.color("border_subtle")).frame(height: 1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var statusMark: some View {
        switch row.status {
        case .done:
            IconView(.checkCircle, colorKey: "status_pass_text", size: 14)
        case .active:
            Circle()
                .fill(theme.color("accent_text"))
                .frame(width: 8, height: 8)
        case .failed:
            IconView(.errorCircle, colorKey: "status_error_text", size: 14)
        case .pending:
            Circle()
                .strokeBorder(theme.color("text_muted"), lineWidth: 1.2)
                .frame(width: 8, height: 8)
        }
    }
}

private struct StepProgressBar: View {
    @Environment(\.theme) private var theme
    let fraction: Double

    var body: some View {
        let clamped = min(max(fraction, 0), 1)
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: theme.radius("radius_xs"), style: .continuous)
                    .fill(theme.color("bg_input"))
                RoundedRectangle(cornerRadius: theme.radius("radius_xs"), style: .continuous)
                    .fill(theme.color("accent_border"))
                    .frame(width: proxy.size.width * CGFloat(clamped))
            }
        }
        .frame(height: theme.size("progress_bar_h"))
    }
}

// MARK: - Inspector: running

private struct CalibrationRunningInspectorContent: View {
    @Environment(\.theme) private var theme
    let run: CalibrationRunState
    let send: (String, [String: JSONValue]) -> Void

    var body: some View {
        let summary = run.summary
        InspectorPanelView {
            InspectorSectionView(title: "Settings", last: true) {
                VStack(alignment: .leading, spacing: 0) {
                    CalibrationKeyValueRow(label: "Chart", value: summary.chartFrame)
                    CalibrationKeyValueRow(label: "Stock", value: summary.stock)
                    CalibrationKeyValueRow(label: "Paper", value: summary.paper)
                    if let fit = summary.fit, !fit.isEmpty {
                        CalibrationKeyValueRow(label: "C-41 fit", value: fit)
                    }
                    CalibrationKeyValueRow(label: "Camera", value: summary.camera)
                    CalibrationKeyValueRow(label: "Light", value: summary.light)
                    outputRow
                }
            }
        } footer: {
            Button("Cancel calibration") {
                send("calibrate.cancel", [:])
            }
            .buttonStyle(DangerButtonStyle(theme: theme, height: theme.size("control_h_md")))
            .accessibilityLabel(Text("Cancel calibration"))
            .padding(.vertical, 12)
        }
    }

    private var outputRow: some View {
        HStack(alignment: .center, spacing: 8) {
            Text("Output")
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_secondary"))
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(run.summary.outputPath)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_primary"))
                .lineLimit(1)
                .truncationMode(.head)
                .help(run.summary.outputPath)
        }
        .padding(.vertical, 1)
    }
}

// MARK: - Inspector: failure

private struct CalibrationFailureInspector: View {
    @Environment(\.theme) private var theme
    let send: (String, [String: JSONValue]) -> Void

    var body: some View {
        InspectorPanelView {
            InspectorSectionView(title: "Recovery", last: true) {
                VStack(spacing: 6) {
                    Button("Reveal roll folder") {
                        send("calibrate.reveal_roll", [:])
                    }
                    .buttonStyle(FilmScanSecondaryButtonStyle(
                        theme: theme,
                        height: theme.size("control_h_md"),
                        expand: true
                    ))
                    .accessibilityLabel(Text("Reveal roll folder"))
                }
            }
        } footer: {
            VStack(spacing: 8) {
                Button("Return to setup") {
                    send("calibrate.return_to_setup", [:])
                }
                .buttonStyle(FilmScanPrimaryButtonStyle(
                    theme: theme,
                    height: theme.size("control_h_lg"),
                    expand: true
                ))
                .accessibilityLabel(Text("Return to setup"))

                Button("Retry calibration") {
                    send("calibrate.retry", [:])
                }
                .buttonStyle(FilmScanSecondaryButtonStyle(
                    theme: theme,
                    height: theme.size("control_h_md"),
                    expand: true
                ))
                .accessibilityLabel(Text("Retry calibration"))
            }
            .padding(.vertical, 12)
        }
    }
}

// MARK: - Shared rows and styles

/// A quiet key-value fact row of the calibration inspectors.
struct CalibrationKeyValueRow: View {
    @Environment(\.theme) private var theme
    let label: String
    let value: String
    var bold: Bool = false
    var valueColorKey: String = "text_primary"

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_secondary"))
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(value)
                .font(theme.font(.sizeSm, weight: bold ? .semibold : .regular))
                .foregroundStyle(theme.color(valueColorKey))
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 1)
    }
}

private struct DangerButtonStyle: ButtonStyle {
    let theme: Theme
    let height: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        DangerButtonBody(configuration: configuration, theme: theme, height: height)
    }
}

private struct DangerButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let theme: Theme
    let height: CGFloat
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius("radius_sm"), style: .continuous)
        let background: Color = !isEnabled
            ? theme.color("bg_card")
            : (configuration.isPressed
                ? theme.color("status_error_pressed_bg")
                : (hovering ? theme.color("status_error_hover_bg") : theme.color("status_error_bg")))
        let border = !isEnabled
            ? theme.color("border_subtle")
            : (hovering ? theme.color("status_error_text") : theme.color("status_error_border"))
        configuration.label
            .font(theme.font(.sizeBase, weight: .medium))
            .foregroundStyle(isEnabled ? theme.color("status_error_text") : theme.color("text_disabled"))
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(shape.fill(background))
            .overlay(shape.strokeBorder(border, lineWidth: 1))
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}
