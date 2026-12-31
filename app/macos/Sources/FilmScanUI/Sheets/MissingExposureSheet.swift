import FilmScanCore
import SwiftUI

/// Sheet 12b: the job asks for a missing channel's shutter speed. Validation and
/// the readout come from the conversion flow; Continue enables only when it accepts.
public struct MissingExposureSheet: View {
    @Environment(\.theme) private var theme
    private let store: AppStore
    @State private var text: String = ""
    @State private var loadedAsk: Int?

    public init(store: AppStore) {
        self.store = store
    }

    public var body: some View {
        let model = ConversionRunState(store: store).missingExposure
        Group {
            if let model {
                content(model)
                    .onAppear {
                        if loadedAsk != model.askID {
                            loadedAsk = model.askID
                            text = model.text
                        }
                    }
                    .onChange(of: model.askID) { _, newValue in
                        loadedAsk = newValue
                        text = model.text
                    }
                    .onChange(of: text) { _, newValue in
                        store.send("convert.set_shutter_text", ["text": .string(newValue)])
                    }
            } else {
                Color.clear.frame(width: 440, height: 1)
            }
        }
    }

    private func content(_ model: ConversionMissingExposureState) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    IconView(.warningTriangle, colorKey: "status_warn_text", size: 18)
                    Text(model.title)
                        .font(theme.font(.sizeTitleSm, weight: .semibold))
                        .foregroundStyle(theme.color("text_primary"))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(model.intro)
                    .font(theme.font(.sizeBase))
                    .foregroundStyle(theme.color("text_secondary"))
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(model.rowLabel)
                            .font(theme.font(.sizeSm))
                            .foregroundStyle(theme.color("text_muted"))
                            .multilineTextAlignment(.trailing)
                            .lineLimit(1)
                            .frame(width: 76, alignment: .trailing)
                        TextField("", text: $text)
                            .textFieldStyle(FilmScanTextFieldStyle(
                                theme: theme,
                                error: model.fieldError
                            ))
                            .accessibilityLabel(Text(model.accessibleName))
                        Text(model.readout)
                            .font(theme.monoFont(.sizeXs))
                            .foregroundStyle(theme.color(
                                model.readoutStatus == "error"
                                    ? "status_error_text"
                                    : "status_pass_text"
                            ))
                            .lineLimit(1)
                    }
                    if let inline = model.inlineError {
                        Text(inline)
                            .font(theme.font(.sizeXs))
                            .foregroundStyle(theme.color("status_error_text"))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            footer(model)
        }
        .frame(width: 440)
        .background(theme.color("bg_window"))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(model.title))
    }

    private func footer(_ model: ConversionMissingExposureState) -> some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(theme.color("border_subtle"))
                .frame(height: 1)
            VStack(alignment: .leading, spacing: 8) {
                if let note = model.footerNote {
                    HStack(alignment: .top, spacing: 6) {
                        IconView(.errorCircle, colorKey: "status_error_text", size: 14)
                        Text(note)
                            .font(theme.font(.sizeSm))
                            .foregroundStyle(theme.color("status_error_text"))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    ConversionRunUI.SecondaryButton(
                        label: model.cancelLabel,
                        height: 28,
                        expand: false,
                        shortcut: .cancelAction
                    ) {
                        store.send("convert.cancel_shutter", [:])
                    }
                    ConversionRunUI.PrimaryButton(
                        label: model.continueLabel,
                        enabled: model.continueEnabled,
                        height: 32,
                        expand: false,
                        shortcut: .defaultAction
                    ) {
                        store.send("convert.answer_shutter", ["text": .string(text)])
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 14)
        }
        .background(theme.color("bg_panel"))
    }
}
