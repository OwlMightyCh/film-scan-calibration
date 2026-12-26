import AppKit
import FilmScanCore
import SwiftUI

/// Where the log drawer appears: a strip above the bottom bar on bar screens
/// (only while open) or the sole bottom strip on screens without one.
public enum LogDrawerRules {
    public static func showsStrip(hasBottomBar: Bool, isOpen: Bool) -> Bool {
        !hasBottomBar || isOpen
    }

    public static func showsCopyLog(isOpen: Bool) -> Bool { isOpen }
}

/// Collapsible job log drawer: 28 pt collapsed, 148 pt expanded, Menlo 11 pt, auto-scroll to tail.
public struct LogDrawerView: View {
    @Environment(\.theme) private var theme
    private let lines: [String]
    @Binding private var isOpen: Bool
    private let title: String

    public init(lines: [String], isOpen: Binding<Bool>, title: String = "Job log") {
        self.lines = lines
        self._isOpen = isOpen
        self.title = title
    }

    private var countText: String {
        let count = lines.count
        return "\(title) (\(count) \(count == 1 ? "line" : "lines"))"
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            if isOpen {
                Rectangle().fill(theme.color("border_subtle")).frame(height: 1)
                logBody
            }
        }
        .frame(height: isOpen ? theme.size("log_drawer_h") : 28)
        .background(theme.color("bg_input"))
        .overlay(alignment: .top) {
            Rectangle().fill(theme.color("border_subtle")).frame(height: 1)
        }
        .clipped()
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button {
                isOpen.toggle()
            } label: {
                HStack(spacing: 6) {
                    IconView(isOpen ? .chevronDown : .chevronRight, colorKey: "text_muted", size: 12)
                    IconView(.log, colorKey: "text_secondary", size: 14)
                    Text(countText)
                        .font(theme.font(.sizeSm, weight: .medium))
                        .foregroundStyle(theme.color("text_secondary"))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text("\(isOpen ? "Expanded" : "Collapsed"), \(lines.count) lines"))

            if LogDrawerRules.showsCopyLog(isOpen: isOpen) {
                GhostIconButton(
                    "Copy log",
                    icon: nil,
                    height: 22,
                    fontSize: .sizeSm,
                    accessibilityLabel: "Copy log",
                    action: copyLog
                )
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .frame(height: 28)
        .background(theme.color("bg_window"))
    }

    private var logBody: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        Text(line)
                            .font(theme.monoFont(.sizeXs))
                            .foregroundStyle(theme.color("text_primary"))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(index)
                    }
                    Color.clear.frame(height: 1).id("tail")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .onAppear { scrollToTail(proxy, animated: false) }
            .onChange(of: lines.count) { _, _ in scrollToTail(proxy, animated: false) }
            .onChange(of: isOpen) { _, open in if open { scrollToTail(proxy, animated: false) } }
        }
        .accessibilityLabel(Text(title))
    }

    private func scrollToTail(_ proxy: ScrollViewProxy, animated: Bool) {
        DispatchQueue.main.async {
            if animated {
                withAnimation { proxy.scrollTo("tail", anchor: .bottom) }
            } else {
                proxy.scrollTo("tail", anchor: .bottom)
            }
        }
    }

    private func copyLog() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(lines.joined(separator: "\n"), forType: .string)
    }
}
