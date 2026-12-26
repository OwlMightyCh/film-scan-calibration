import FilmScanCore
import SwiftUI

/// Screen 06, 06b, 06c: positive contact sheet of the written frames with the output
/// and anchor facts, Convert another and (negative rolls only) Calibrate this roll.
public struct ConvertDoneView: View {
    @Environment(\.theme) private var theme
    private let store: AppStore
    @State private var logOpen = false

    public init(store: AppStore) {
        self.store = store
    }

    public var body: some View {
        let model = ConversionRunState(store: store).done
        Group {
            if let model {
                VStack(spacing: 0) {
                    header(model)
                    ConversionRunUI.ContactSheet(tiles: model.tiles, loBase: 140)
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
        .onReceive(NotificationCenter.default.publisher(for: .filmScanPrimaryAction)) { _ in
            if ConversionRunState(store: store).done != nil {
                store.send("app.convert_another", [:])
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanToggleJobLog)) { _ in
            logOpen.toggle()
        }
    }

    private func header(_ model: ConversionDoneState) -> some View {
        HStack(spacing: 8) {
            IconView(.checkCircle, colorKey: "status_pass_text", size: 15)
            Text(model.headerTitle)
                .font(theme.font(.sizeBase, weight: .semibold))
                .foregroundStyle(theme.color("text_primary"))
                .lineLimit(1)
            Spacer(minLength: 8)
            Button("Reveal in Finder") {
                store.send("app.reveal_in_finder", ["path": .string(model.outDir)])
            }
            .buttonStyle(FilmScanSecondaryButtonStyle(
                theme: theme,
                height: 26,
                horizontalPadding: 10
            ))
            .disabled(model.outDir.isEmpty)
        }
        .padding(.leading, 16)
        .padding(.trailing, 16)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .frame(minHeight: 32)
        .background(theme.color("bg_strip"))
    }
}

/// Inspector of screen 06: Output, Anchor and the next actions.
public struct ConvertDoneInspector: View {
    @Environment(\.theme) private var theme
    private let store: AppStore

    public init(store: AppStore) {
        self.store = store
    }

    public var body: some View {
        let model = ConversionRunState(store: store).done
        InspectorPanelView {
            if let model {
                VStack(spacing: 0) {
                    InspectorSectionView(title: "Output") {
                        VStack(alignment: .leading, spacing: 7) {
                            ConversionRunUI.PathValueRow(
                                label: "Folder",
                                path: model.folder
                            )
                            ConversionRunUI.KeyValueRow(
                                label: "First",
                                value: model.firstFile
                            )
                            ConversionRunUI.KeyValueRow(
                                label: "Last",
                                value: model.lastFile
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
                            ConversionRunUI.KeyValueRow(
                                label: "Time",
                                value: model.timeText
                            )
                        }
                    }
                    InspectorSectionView(title: "Anchor", last: true) {
                        VStack(alignment: .leading, spacing: 8) {
                            ConversionRunUI.ChannelTable(
                                columns: model.anchorTable.columns,
                                rows: model.anchorTable.rows,
                                small: true
                            )
                            if let dmax = model.dmaxText {
                                ConversionRunUI.KeyValueRow(
                                    label: "D-max",
                                    value: dmax
                                )
                            }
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
    private func footer(_ model: ConversionDoneState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ConversionRunUI.PrimaryButton(
                label: model.primaryLabel,
                enabled: model.primaryEnabled
            ) {
                store.send("app.convert_another", [:])
            }
            if model.calibrateVisible {
                ConversionRunUI.SecondaryButton(
                    label: model.calibrateLabel,
                    height: 28,
                    expand: true
                ) {
                    store.send("app.calibrate_this_roll", [:])
                }
                .disabled(!model.calibrateEnabled)
            }
        }
        .padding(.top, 12)
        .padding(.bottom, 12)
    }
}
