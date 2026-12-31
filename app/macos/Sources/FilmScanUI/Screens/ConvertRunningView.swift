import FilmScanCore
import SwiftUI

/// Screen 05: frames being written, with the live contact sheet, counter, elapsed clock
/// and progress bar (no time-remaining estimate).
public struct ConvertRunningView: View {
    @Environment(\.theme) private var theme
    private let store: AppStore
    @State private var logOpen = false

    public init(store: AppStore) {
        self.store = store
    }

    public var body: some View {
        let model = ConversionRunState(store: store).running
        Group {
            if let model {
                VStack(spacing: 0) {
                    BakeHeaderView(
                        done: model.done,
                        total: model.total,
                        elapsed: model.elapsed
                    )
                    ConversionRunUI.ContactSheet(tiles: model.tiles, loBase: 116)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    LogDrawerView(
                        lines: store.logLines,
                        isOpen: $logOpen,
                        title: "Conversion log"
                    )
                }
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.color("bg_panel"))
        .onReceive(NotificationCenter.default.publisher(for: .filmScanToggleJobLog)) { _ in
            logOpen.toggle()
        }
    }
}

/// Inspector of screen 05: Output, Anchor and the Cancel conversion action.
public struct ConvertRunningInspector: View {
    @Environment(\.theme) private var theme
    private let store: AppStore

    public init(store: AppStore) {
        self.store = store
    }

    public var body: some View {
        let model = ConversionRunState(store: store).running
        InspectorPanelView {
            if let model {
                VStack(spacing: 0) {
                    InspectorSectionView(title: "Output") {
                        VStack(alignment: .leading, spacing: 7) {
                            ConversionRunUI.PathValueRow(
                                label: "Folder",
                                path: model.outDirDisplay
                            )
                            ConversionRunUI.KeyValueRow(
                                label: "Frames",
                                value: model.framesText
                            )
                            ConversionRunUI.KeyValueRow(
                                label: "Record",
                                value: model.recordName
                            )
                            if model.showOrientation {
                                ConversionRunUI.KeyValueRow(
                                    label: "Orientation",
                                    value: model.orientationLabel
                                )
                            }
                        }
                    }
                    InspectorSectionView(title: "Anchor", last: true) {
                        ConversionRunUI.ChannelTable(
                            columns: model.anchorTable.columns,
                            rows: model.anchorTable.rows,
                            small: true
                        )
                    }
                }
            }
        } footer: {
            if ConversionRunState(store: store).running != nil {
                ConversionRunUI.SecondaryButton(
                    label: "Cancel conversion",
                    height: 28,
                    expand: true,
                    destructive: true
                ) {
                    store.send("convert.cancel_conversion", [:])
                }
                .padding(.top, 12)
                .padding(.bottom, 12)
            }
        }
    }
}

private struct BakeHeaderView: View {
    @Environment(\.theme) private var theme
    let done: Int
    let total: Int
    let elapsed: Double

    var body: some View {
        VStack(spacing: 10) {
            HStack(alignment: .bottom, spacing: 10) {
                Text("\(done) of \(total)")
                    .font(theme.font(.sizeCounter, weight: .semibold))
                    .foregroundStyle(theme.color("text_primary"))
                    .lineLimit(1)
                Text("frames written")
                    .font(theme.font(.sizeMd))
                    .foregroundStyle(theme.color("text_secondary"))
                    .lineLimit(1)
                    .padding(.bottom, 5)
                Spacer(minLength: 8)
                ElapsedClock(base: elapsed)
            }
            progressBar
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.color("bg_strip"))
    }

    private var progressBar: some View {
        let fraction: CGFloat = total > 0
            ? CGFloat(min(1, max(0, Double(done) / Double(total))))
            : 0
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: theme.radius("radius_xs"), style: .continuous)
                    .fill(theme.color("bg_input"))
                RoundedRectangle(cornerRadius: theme.radius("radius_xs"), style: .continuous)
                    .fill(theme.color("accent_border"))
                    .frame(width: proxy.size.width * fraction)
            }
        }
        .frame(height: theme.size("progress_bar_h"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Conversion progress"))
        .accessibilityValue(Text("\(done) of \(total)"))
    }
}

private struct ElapsedClock: View {
    @Environment(\.theme) private var theme
    let base: Double
    @State private var stamp = Date()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let extra = max(0, context.date.timeIntervalSince(stamp))
            Text(ConversionRunFormat.elapsed(base + extra))
                .font(theme.font(.sizeHeading, weight: .medium))
                .foregroundStyle(theme.color("text_secondary"))
                .lineLimit(1)
                .accessibilityLabel(Text("Elapsed time"))
        }
        .onChange(of: base) { _, _ in
            stamp = Date()
        }
    }
}
