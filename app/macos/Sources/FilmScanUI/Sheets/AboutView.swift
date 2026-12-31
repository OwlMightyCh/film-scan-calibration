import AppKit
import FilmScanCore
import SwiftUI

/// App version and build metadata for the About window.
public enum FilmScanInfo {
    public static var version: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.1"
    }

    public static func calibrationText(build: JSONValue) -> String {
        let value = build["version"]?.string ?? build["built"]?.string
        guard let value, !value.isEmpty, value != "unknown" else {
            return "Development checkout"
        }
        if let commit = build["revision"]?.string, !commit.isEmpty, commit != "unknown" {
            return "\(value) (\(commit))"
        }
        return value
    }
}

/// Screen 12e: compact non-modal About window.
public struct AboutView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    private let version: String
    private let build: JSONValue

    public init(version: String = FilmScanInfo.version, build: JSONValue = .null) {
        self.version = version
        self.build = build
    }

    public var body: some View {
        let theme = Theme.resolved(mode: Theme.Mode.from(colorScheme))
        VStack(alignment: .center, spacing: theme.space("space_2")) {
            AppIconView(size: 68)
            Text("Film Scan")
                .font(theme.font(.sizeTitle, weight: .semibold))
                .foregroundStyle(theme.color("text_primary"))
            Text("Version \(version)")
                .font(theme.font(.sizeBase))
                .foregroundStyle(theme.color("text_secondary"))
            Text("Calibration data: \(FilmScanInfo.calibrationText(build: build))")
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_muted"))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text("Linear film scan conversion and colour calibration for macOS.")
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_muted"))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, theme.space("space_6"))
        .padding(.vertical, theme.space("space_5"))
        .frame(width: 360, height: 260)
        .background(theme.color("bg_window"))
        .onExitCommand { dismiss() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("About Film Scan"))
    }
}
