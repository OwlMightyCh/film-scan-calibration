import AppKit
import FilmScanCore
import SwiftUI

public struct ThemeError: Error, LocalizedError, CustomStringConvertible, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
    public var description: String { message }
}

/// Design tokens from `design/tokens.json` in the app directory for one appearance.
public struct Theme: Sendable {
    public enum Mode: String, Sendable, CaseIterable {
        case dark
        case light

        public static func from(_ colorScheme: ColorScheme) -> Mode {
            colorScheme == .dark ? .dark : .light
        }

        /// The mode of the running app's effective appearance.
        public static func effective() -> Mode {
            let app: NSApplication? = NSApp
            guard let appearance = app?.effectiveAppearance,
                  appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua else {
                return .light
            }
            return .dark
        }
    }

    public let tokens: JSONValue
    public let mode: Mode

    public init(tokens: JSONValue, mode: Mode) {
        self.tokens = tokens
        self.mode = mode
    }

    public init(mode: Mode = .effective(), path: String? = nil) throws {
        self.tokens = try Theme.loadTokens(path: path)
        self.mode = mode
    }

    /// Load the theme, falling back to an empty token set if `tokens.json` cannot be read.
    public static func load(mode: Mode, path: String? = nil) -> Theme {
        if let tokens = try? loadTokens(path: path) {
            return Theme(tokens: tokens, mode: mode)
        }
        return Theme(tokens: .object([:]), mode: mode)
    }

    /// `Contents/Resources/design/tokens.json` inside a bundle,
    /// `<FILMSCAN_APP_DIR>/design/tokens.json` in a checkout.
    public static func resolveTokensPath(
        executablePath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        if let resources = Bootstrap.bundleResourcesDirectory(executablePath: executablePath) {
            return resources + "/design/tokens.json"
        }
        if let appDir = environment["FILMSCAN_APP_DIR"], !appDir.isEmpty {
            var base = appDir
            while base.count > 1 && base.hasSuffix("/") {
                base.removeLast()
            }
            return (base == "/" ? "" : base) + "/design/tokens.json"
        }
        return nil
    }

    public static func loadTokens(path: String? = nil) throws -> JSONValue {
        guard let resolved = path ?? resolveTokensPath() else {
            throw ThemeError("tokens.json not found: run inside the app bundle or set FILMSCAN_APP_DIR")
        }
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: resolved))
        } catch {
            throw ThemeError("cannot read \(resolved): \(error.localizedDescription)")
        }
        do {
            return try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw ThemeError("invalid tokens.json at \(resolved): \(error.localizedDescription)")
        }
    }

    private func token(_ section: String, _ key: String) -> JSONValue? {
        tokens[section]?[key]
    }

    public func hexString(_ key: String) -> String? {
        let preferred = mode == .dark ? "color" : "color_light"
        if let value = tokens[preferred]?[key]?.string {
            return value
        }
        let fallback = mode == .dark ? "color_light" : "color"
        return tokens[fallback]?[key]?.string
    }

    public func nsColor(_ key: String) -> NSColor {
        guard let hex = hexString(key), let components = Theme.components(hex) else {
            return .clear
        }
        return NSColor(
            srgbRed: components.red,
            green: components.green,
            blue: components.blue,
            alpha: components.alpha
        )
    }

    public func color(_ key: String) -> Color {
        guard let hex = hexString(key), let components = Theme.components(hex) else {
            return .clear
        }
        return Color(
            .sRGB,
            red: Double(components.red),
            green: Double(components.green),
            blue: Double(components.blue),
            opacity: Double(components.alpha)
        )
    }

    public func size(_ key: String) -> CGFloat {
        CGFloat(token("size", key)?.double ?? 0)
    }

    public func space(_ key: String) -> CGFloat {
        CGFloat(token("spacing", key)?.double ?? 0)
    }

    public func radius(_ key: String) -> CGFloat {
        CGFloat(token("radius", key)?.double ?? 0)
    }

    public func fontSize(_ key: String) -> CGFloat {
        CGFloat(token("typography", key)?.double ?? 0)
    }

    private static func components(
        _ hex: String
    ) -> (red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat)? {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") {
            text.removeFirst()
        }
        guard text.count == 6, let value = UInt32(text, radix: 16) else {
            return nil
        }
        let red = CGFloat((value >> 16) & 0xFF) / 255.0
        let green = CGFloat((value >> 8) & 0xFF) / 255.0
        let blue = CGFloat(value & 0xFF) / 255.0
        return (red, green, blue, 1.0)
    }
}

// MARK: - Font scale and colour helpers

public extension Theme {
    /// Named text styles backed by the explicit point sizes in `tokens.json`.
    enum FontStyle: String, Sendable, CaseIterable {
        case size2xs = "size_2xs"
        case sizeXs = "size_xs"
        case sizeSm = "size_sm"
        case sizeBase = "size_base"
        case sizeMd = "size_md"
        case sizeVal = "size_val"
        case sizeTitleSm = "size_title_sm"
        case sizeLg = "size_lg"
        case sizeTitle = "size_title"
        case sizeHeading = "size_heading"
        case sizeXl = "size_xl"
        case sizeCounter = "size_counter"
    }

    func font(_ style: FontStyle, weight: Font.Weight = .regular) -> Font {
        .system(size: fontSize(style.rawValue), weight: weight).monospacedDigit()
    }

    func monoFont(_ style: FontStyle = .sizeXs, weight: Font.Weight = .regular) -> Font {
        .system(size: fontSize(style.rawValue), weight: weight, design: .monospaced).monospacedDigit()
    }

    /// A token colour with an explicit opacity.
    func color(_ key: String, opacity: Double) -> Color {
        color(key).opacity(opacity)
    }
}

public extension Theme {
    /// Tokens resolved from the bundle or `FILMSCAN_APP_DIR`, falling back to the checkout beside this source file.
    static func resolved(mode: Mode = .effective()) -> Theme {
        if let path = resolveTokensPath(), let tokens = try? loadTokens(path: path) {
            return Theme(tokens: tokens, mode: mode)
        }
        let fallback = (checkoutDesignDirectory as NSString)
            .appendingPathComponent("tokens.json")
        if let tokens = try? loadTokens(path: fallback) {
            return Theme(tokens: tokens, mode: mode)
        }
        return Theme(tokens: .object([:]), mode: mode)
    }

    /// The checkout's `design` folder, used as a last-resort fallback for bundled template icons.
    static var checkoutDesignDirectory: String {
        let fileManager = FileManager.default
        var starts: [URL] = [
            URL(fileURLWithPath: fileManager.currentDirectoryPath, isDirectory: true),
        ]
        if let executable = Bundle.main.executableURL {
            starts.append(executable.deletingLastPathComponent())
        }
        if let argument = CommandLine.arguments.first, !argument.isEmpty {
            let expanded = (argument as NSString).expandingTildeInPath
            starts.append(URL(fileURLWithPath: expanded).standardizedFileURL.deletingLastPathComponent())
        }
        for start in starts {
            var directory = start.standardizedFileURL
            for _ in 0..<12 {
                for relative in ["design"] {
                    let candidate = directory.appendingPathComponent(relative, isDirectory: true)
                    let tokens = candidate.appendingPathComponent("tokens.json").path
                    if fileManager.fileExists(atPath: tokens) {
                        return candidate.path
                    }
                }
                let parent = directory.deletingLastPathComponent()
                if parent.path == directory.path { break }
                directory = parent
            }
        }
#if DEBUG
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url = url.deletingLastPathComponent() }
        return url.appendingPathComponent("design").path
#else
        return ""
#endif
    }
}

private struct ThemeEnvironmentKey: EnvironmentKey {
    static let defaultValue: Theme = Theme.resolved(mode: .effective())
}

public extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeEnvironmentKey.self] }
        set { self[ThemeEnvironmentKey.self] = newValue }
    }
}

/// Resolves the theme for the current colour scheme and injects it into the environment.
public struct ThemeReader<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    private let content: (Theme) -> Content

    public init(@ViewBuilder content: @escaping (Theme) -> Content) {
        self.content = content
    }

    public var body: some View {
        let theme = Theme.resolved(mode: Theme.Mode.from(colorScheme))
        return content(theme).environment(\.theme, theme)
    }
}
