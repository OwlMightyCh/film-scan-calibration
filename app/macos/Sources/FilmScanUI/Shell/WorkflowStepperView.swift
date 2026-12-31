import FilmScanCore
import SwiftUI

/// Typographic workflow rail: done steps carry a muted checkmark, the current step a 2 pt accent
/// underline, and a failed step a rose error mark and underline. Labels never truncate.
public struct WorkflowStepperView: View {
    @Environment(\.theme) private var theme
    private let steps: AppSteps

    public init(steps: AppSteps) {
        self.steps = steps
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            rail(gap: theme.space("space_3"))
            rail(gap: theme.space("space_1"))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityText))
        // The toolbar keeps the first label of a view it already hosts.
        .id(accessibilityText)
    }

    private var accessibilityText: String {
        let n = steps.titles.count
        guard n > 0 else { return "" }
        let index = max(0, min(n - 1, steps.current))
        return "Step \(index + 1) of \(n), \(steps.titles[index])"
    }

    private func rail(gap: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(steps.titles.enumerated()), id: \.offset) { index, title in
                if index > 0 {
                    IconView(.chevronRight, colorKey: "border_strong", size: 10)
                        .padding(.horizontal, gap)
                }
                stepView(index: index, title: title)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func stepView(index: Int, title: String) -> some View {
        let failed = steps.failed == index
        let current = index == steps.current && !failed
        let done = index < steps.current && !failed
        let colorKey = failed ? "status_error_text"
            : (current ? "text_primary" : (done ? "text_secondary" : "text_muted"))
        let labelColor = theme.color(colorKey)
        let weight: Font.Weight = (current || failed) ? .semibold : (done ? .medium : .regular)
        HStack(spacing: theme.space("space_1")) {
            if failed {
                IconView(.errorCircle, colorKey: "status_error_text", size: 12)
            } else if done {
                IconView(.check, colorKey: "text_muted", size: 11)
            }
            Text(title)
                .font(theme.font(.sizeBase, weight: weight))
                .foregroundStyle(labelColor)
                .fixedSize()
        }
        .padding(.bottom, 3)
        .overlay(alignment: .bottom) {
            if current || failed {
                Rectangle()
                    .fill(theme.color(failed ? "status_error_text" : "accent_text"))
                    .frame(height: 2)
            }
        }
    }
}
