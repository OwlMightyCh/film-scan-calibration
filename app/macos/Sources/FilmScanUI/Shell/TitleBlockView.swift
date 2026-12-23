import FilmScanCore
import SwiftUI

/// Toolbar leading block: roll title (middle-elided) over a muted subtitle (tail-elided).
public struct TitleBlockView: View {
    @Environment(\.theme) private var theme
    private let title: String
    private let subtitle: String

    public init(title: String, subtitle: String) {
        self.title = title
        self.subtitle = subtitle
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(theme.font(.sizeBase, weight: .semibold))
                .foregroundStyle(theme.color("text_primary"))
                .lineLimit(1)
                .truncationMode(.middle)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(theme.font(.sizeXs))
                    .foregroundStyle(theme.color("text_muted"))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(minWidth: 148, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(subtitle.isEmpty ? title : "\(title), \(subtitle)"))
    }
}
