import FilmScanCore
import SwiftUI

/// Toolbar leading block: roll title (middle-elided) over a muted subtitle (tail-elided).
/// When a shorter subtitle is supplied it is tried before truncating the full one.
public struct TitleBlockView: View {
    @Environment(\.theme) private var theme
    private let title: String
    private let subtitle: String
    private let compactSubtitle: String?

    public init(title: String, subtitle: String, compactSubtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.compactSubtitle = compactSubtitle
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(theme.font(.sizeBase, weight: .semibold))
                .foregroundStyle(theme.color("text_primary"))
                .lineLimit(1)
                .truncationMode(.middle)
            if !subtitle.isEmpty {
                subtitleView
            }
        }
        .frame(minWidth: 148, alignment: .leading)
        .help(subtitle)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(subtitle.isEmpty ? title : "\(title), \(subtitle)"))
    }

    @ViewBuilder
    private var subtitleView: some View {
        if let compactSubtitle, !compactSubtitle.isEmpty {
            ViewThatFits(in: .horizontal) {
                subtitleText(subtitle)
                    .fixedSize(horizontal: true, vertical: false)
                subtitleText(compactSubtitle)
                    .fixedSize(horizontal: true, vertical: false)
                subtitleText(compactSubtitle)
            }
        } else {
            subtitleText(subtitle)
        }
    }

    private func subtitleText(_ text: String) -> some View {
        Text(text)
            .font(theme.font(.sizeXs))
            .foregroundStyle(theme.color("text_muted"))
            .lineLimit(1)
            .truncationMode(.tail)
    }
}
