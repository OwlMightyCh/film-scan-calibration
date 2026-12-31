import FilmScanCore
import SwiftUI

/// Opaque `bg_panel` inspector: scrolling sections with the footer inline when the panel has
/// at least 64 pt of spare height, otherwise pinned to the bottom edge.
public struct InspectorPanelView<Sections: View, Footer: View>: View {
    @Environment(\.theme) private var theme
    private let pinFooter: Bool
    private let footerHorizontalPadding: CGFloat
    private let sections: Sections
    private let footer: Footer
    @State private var sectionsHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @State private var panelHeight: CGFloat = 0

    public init(
        pinFooter: Bool = false,
        footerHorizontalPadding: CGFloat = 14,
        @ViewBuilder sections: () -> Sections,
        @ViewBuilder footer: () -> Footer
    ) {
        self.pinFooter = pinFooter
        self.footerHorizontalPadding = footerHorizontalPadding
        self.sections = sections()
        self.footer = footer()
    }

    private var hasFooter: Bool { Footer.self != EmptyView.self }

    private var pinned: Bool {
        if pinFooter { return true }
        if panelHeight <= 0 { return true }
        return sectionsHeight + footerHeight + 64 > panelHeight
    }

    public var body: some View {
        let isPinned = pinned
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    sections
                        .padding(.horizontal, 14)
                        .padding(.top, 4)
                        .padding(.bottom, 8)
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.size.height + 12
                        } action: { height in
                            sectionsHeight = height
                        }
                    if hasFooter && !isPinned {
                        footer
                            .padding(.horizontal, footerHorizontalPadding)
                            .padding(.top, 12)
                            .padding(.bottom, 14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .overlay(alignment: .top) {
                                Rectangle().fill(theme.color("border_subtle")).frame(height: 1)
                            }
                            .onGeometryChange(for: CGFloat.self) { proxy in
                                proxy.size.height
                            } action: { height in
                                footerHeight = height
                            }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            if hasFooter && isPinned {
                footer
                    .padding(.horizontal, footerHorizontalPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) {
                        Rectangle().fill(theme.color("border_subtle")).frame(height: 1)
                    }
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { height in
                        footerHeight = height
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(theme.color("bg_panel"))
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            panelHeight = height
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Inspector"))
    }
}

public extension InspectorPanelView where Footer == EmptyView {
    init(
        pinFooter: Bool = false,
        @ViewBuilder sections: () -> Sections
    ) {
        self.init(
            pinFooter: pinFooter,
            footerHorizontalPadding: 14,
            sections: sections,
            footer: { EmptyView() }
        )
    }
}
