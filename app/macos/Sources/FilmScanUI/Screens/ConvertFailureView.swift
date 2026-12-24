import FilmScanCore
import SwiftUI

/// Screen 11, 11c: conversion failure with the tool's own message, the output folder's
/// real state, the failed tile and the recovery actions.
public struct ConvertFailureView: View {
    @Environment(\.theme) private var theme
    private let store: AppStore
    @State private var logOpen = true

    public init(store: AppStore) {
        self.store = store
    }

    public var body: some View {
        let model = ConversionRunState(store: store).failure
        Group {
            if let model {
                VStack(spacing: 0) {
                    head(model)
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
        .onReceive(NotificationCenter.default.publisher(for: .filmScanPrimaryAction)) { _ in
            guard let model = ConversionRunState(store: store).failure else { return }
            primary(model)
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanToggleJobLog)) { _ in
            logOpen.toggle()
        }
    }

    private func head(_ model: ConversionFailureState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            StatusBannerView(
                status: .error,
                title: model.heading,
                detail: model.detail
            )
            if model.showStatement {
                Text(model.outputStatement)
                    .font(theme.font(.sizeSm))
                    .foregroundStyle(
                        theme.color(model.statementIsError ? "status_error_text" : "text_secondary")
                    )
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.color("bg_strip"))
    }

    private func primary(_ model: ConversionFailureState) {
        if model.folderChanged {
            store.send("app.return_to_setup", [:])
        } else {
            store.send("app.retry", [:])
        }
    }
}

/// Inspector of screen 11: Output state, Recovery actions and the retry footer.
public struct ConvertFailureInspector: View {
    @Environment(\.theme) private var theme
    private let store: AppStore

    public init(store: AppStore) {
        self.store = store
    }

    public var body: some View {
        let model = ConversionRunState(store: store).failure
        InspectorPanelView {
            if let model {
                VStack(spacing: 0) {
                    InspectorSectionView(title: "Output") {
                        VStack(alignment: .leading, spacing: 7) {
                            ConversionRunUI.PathValueRow(
                                label: "Folder",
                                path: model.folderDisplay
                            )
                            ConversionRunUI.KeyValueRow(
                                label: "Files",
                                value: model.outputValue,
                                colorKey: statusColorKey(model.outputValue)
                            )
                        }
                    }
                    InspectorSectionView(title: "Recovery", last: true) {
                        VStack(alignment: .leading, spacing: 8) {
                            ConversionRunUI.SecondaryButton(
                                label: model.revealLabel,
                                height: 28,
                                expand: true
                            ) {
                                if !model.revealPath.isEmpty {
                                    store.send("app.reveal_in_finder", [
                                        "path": .string(model.revealPath),
                                    ])
                                }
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
    private func footer(_ model: ConversionFailureState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ConversionRunUI.PrimaryButton(label: model.primaryLabel, enabled: true) {
                if model.folderChanged {
                    store.send("app.return_to_setup", [:])
                } else {
                    store.send("app.retry", [:])
                }
            }
            if model.retryVisible {
                ConversionRunUI.SecondaryButton(
                    label: "Return to setup",
                    height: 28,
                    expand: true
                ) {
                    store.send("app.return_to_setup", [:])
                }
            }
        }
        .padding(.top, 12)
        .padding(.bottom, 12)
    }

    private func statusColorKey(_ value: String) -> String {
        switch value {
        case "Interrupted", "Not a folder": return "status_error_text"
        case "Contains files": return "status_warn_text"
        case "Not created": return "text_secondary"
        default: return "text_primary"
        }
    }
}
