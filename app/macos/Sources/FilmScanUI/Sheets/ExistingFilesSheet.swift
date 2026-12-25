import FilmScanCore
import SwiftUI

/// Sheets 12a, 12a2, 12a3: files with the same names exist (convert) or calibration
/// results exist. Cancel / Replace (never default) / Keep both (primary, Return).
public struct ExistingFilesSheet: View {
    @Environment(\.theme) private var theme
    private let store: AppStore

    public init(store: AppStore) {
        self.store = store
    }

    public var body: some View {
        let model = ConversionRunState(store: store).existingFiles
        Group {
            if let model {
                content(model)
            } else {
                Color.clear.frame(width: 460, height: 1)
            }
        }
    }

    private func content(_ model: ConversionExistingFilesState) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Text(model.title)
                    .font(theme.font(.sizeTitleSm, weight: .semibold))
                    .foregroundStyle(theme.color("text_primary"))
                    .fixedSize(horizontal: false, vertical: true)
                Text(model.path)
                    .font(theme.font(.sizeSm))
                    .foregroundStyle(theme.color("text_muted"))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(model.path)
                    .accessibilityLabel(Text("Folder"))
                    .accessibilityValue(Text(model.path))
                VStack(alignment: .leading, spacing: 12) {
                    choiceRow(name: model.keepLabel, effect: model.keepText)
                    choiceRow(name: model.replaceLabel, effect: model.replaceText)
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            footer(model)
        }
        .frame(width: 460)
        .background(theme.color("bg_window"))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Files with the same names"))
    }

    private func choiceRow(name: String, effect: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text(name)
                .font(theme.font(.sizeBase, weight: .semibold))
                .foregroundStyle(theme.color("text_primary"))
                .frame(minWidth: 72, alignment: .leading)
            Text(effect)
                .font(theme.font(.sizeBase))
                .foregroundStyle(theme.color("text_secondary"))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func footer(_ model: ConversionExistingFilesState) -> some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(theme.color("border_subtle"))
                .frame(height: 1)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                ConversionRunUI.SecondaryButton(
                    label: model.cancelLabel,
                    height: 28,
                    expand: false,
                    shortcut: .cancelAction
                ) {
                    answer("cancel", model)
                }
                ConversionRunUI.DestructiveButton(
                    label: model.replaceLabel,
                    height: 28
                ) {
                    answer("replace", model)
                }
                ConversionRunUI.PrimaryButton(
                    label: model.keepLabel,
                    enabled: true,
                    height: 32,
                    expand: false,
                    shortcut: .defaultAction
                ) {
                    answer("keep_both", model)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 14)
        }
        .background(theme.color("bg_panel"))
    }

    private func answer(_ action: String, _ model: ConversionExistingFilesState) {
        switch model.source {
        case .convert:
            store.send("convert.resolve_conflicts", ["action": .string(action)])
        case .calibrate:
            store.send("calibrate.existing_finished", ["answer": .string(action)])
        }
    }
}
