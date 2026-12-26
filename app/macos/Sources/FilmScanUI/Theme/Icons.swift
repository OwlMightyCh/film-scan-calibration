import AppKit
import FilmScanCore
import SwiftUI

/// Every icon of the interface: SF Symbols for standard glyphs and the four bundled
/// template SVGs for film-specific marks.
public enum FilmScanIcon: String, CaseIterable, Equatable, Sendable {
    case convert
    case calibrate
    case chartGrid = "chart_grid"
    case roi

    case check
    case checkCircle = "check_circle"
    case chevronLeft = "chevron_left"
    case chevronRight = "chevron_right"
    case chevronDown = "chevron_down"
    case copy
    case errorCircle = "error_circle"
    case external
    case film
    case fit
    case flip
    case flipVertical = "flip_vertical"
    case folder
    case gridSheet = "grid_sheet"
    case histogram
    case infoCircle = "info_circle"
    case lock
    case log
    case reset
    case rotate
    case rotateRight = "rotate_right"
    case rotateLeft = "rotate_left"
    case settings
    case singleFrame = "single_frame"
    case sliders
    case splitView = "split_view"
    case warningTriangle = "warning_triangle"
    case zoomIn = "zoom_in"
    case zoomOut = "zoom_out"
    case xmark

    /// The bundled template SVG for the four domain-specific marks, else nil.
    public var templateFileName: String? {
        switch self {
        case .convert: return "convert.svg"
        case .calibrate: return "calibrate.svg"
        case .chartGrid: return "chart_grid.svg"
        case .roi: return "roi.svg"
        default: return nil
        }
    }

    /// The SF Symbol name (SF Symbols 6, macOS 15) for the standard glyphs, else nil.
    public var symbolName: String? {
        switch self {
        case .convert, .calibrate, .chartGrid, .roi: return nil
        case .check: return "checkmark"
        case .checkCircle: return "checkmark.circle.fill"
        case .chevronLeft: return "chevron.left"
        case .chevronRight: return "chevron.right"
        case .chevronDown: return "chevron.down"
        case .copy: return "doc.on.doc"
        case .errorCircle: return "xmark.circle.fill"
        case .external: return "arrow.up.right.square"
        case .film: return "film"
        case .fit: return "viewfinder"
        case .flip: return "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .flipVertical: return "arrow.up.and.down.righttriangle.up.righttriangle.down"
        case .folder: return "folder"
        case .gridSheet: return "square.grid.3x3"
        case .histogram: return "chart.xyaxis.line"
        case .infoCircle: return "info.circle"
        case .lock: return "lock.fill"
        case .log: return "terminal"
        case .reset: return "arrow.counterclockwise"
        case .rotate, .rotateRight: return "rotate.right"
        case .rotateLeft: return "rotate.left"
        case .settings: return "gearshape"
        case .singleFrame: return "photo"
        case .sliders: return "slider.horizontal.3"
        case .splitView: return "rectangle.split.1x2"
        case .warningTriangle: return "exclamationmark.triangle.fill"
        case .zoomIn: return "plus"
        case .zoomOut: return "minus"
        case .xmark: return "xmark"
        }
    }

    public static let bundledTemplates: [FilmScanIcon] = [.convert, .calibrate, .chartGrid, .roi]

    /// The `design` folder inside the bundle, in the checkout from `FILMSCAN_APP_DIR`, or beside this source file.
    public static func designDirectory() -> String? {
        if let tokens = Theme.resolveTokensPath() {
            let directory = (tokens as NSString).deletingLastPathComponent
            if FileManager.default.fileExists(atPath: directory) { return directory }
        }
        if let appDir = ProcessInfo.processInfo.environment["FILMSCAN_APP_DIR"], !appDir.isEmpty {
            var base = appDir
            while base.count > 1 && base.hasSuffix("/") {
                base.removeLast()
            }
            let directory = (base as NSString).appendingPathComponent("design")
            if FileManager.default.fileExists(atPath: directory) { return directory }
        }
        let checkout = Theme.checkoutDesignDirectory
        if FileManager.default.fileExists(atPath: checkout) { return checkout }
        return nil
    }

    /// The template SVG as an `NSImage` with `isTemplate = true`, cached.
    public static func templateImage(_ fileName: String) -> NSImage? {
        if let cached = templateCache[fileName] { return cached }
        guard let directory = designDirectory() else { return nil }
        let path = (directory as NSString).appendingPathComponent("icons/\(fileName)")
        guard let image = NSImage(contentsOfFile: path) else { return nil }
        image.isTemplate = true
        templateCache[fileName] = image
        return image
    }

    /// The packaged app icon when available, else the SVG from the design folder.
    public static func appIconImage() -> NSImage? {
        if let directory = designDirectory() {
            let path = (directory as NSString).appendingPathComponent("icon/app_icon.svg")
            if let image = NSImage(contentsOfFile: path) {
                return image
            }
        }
        if let icon = NSApplication.shared.applicationIconImage, icon.size.width > 64 {
            return icon
        }
        return nil
    }

    private static var templateCache: [String: NSImage] = [:]
}

/// A monochrome icon tinted by token colour (or inheriting the foreground style when `color` is nil).
public struct IconView: View {
    @Environment(\.theme) private var theme
    private let icon: FilmScanIcon
    private let tint: Color?
    private let colorKey: String?
    private let size: CGFloat

    public init(_ icon: FilmScanIcon, color: Color? = nil, size: CGFloat = 14) {
        self.icon = icon
        self.tint = color
        self.colorKey = nil
        self.size = size
    }

    public init(_ icon: FilmScanIcon, colorKey: String, size: CGFloat = 14) {
        self.icon = icon
        self.tint = nil
        self.colorKey = colorKey
        self.size = size
    }

    @ViewBuilder
    private var imageContent: some View {
        if let fileName = icon.templateFileName {
            if let image = FilmScanIcon.templateImage(fileName) {
                Image(nsImage: image)
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size, height: size)
            } else {
                Color.clear.frame(width: size, height: size)
            }
        } else if let symbol = icon.symbolName {
            Image(systemName: symbol)
                .symbolRenderingMode(.monochrome)
                .font(.system(size: size))
                .frame(width: size, height: size)
        } else {
            Color.clear.frame(width: size, height: size)
        }
    }

    public var body: some View {
        Group {
            if let resolved = tint ?? colorKey.map({ theme.color($0) }) {
                imageContent.foregroundStyle(resolved)
            } else {
                imageContent
            }
        }
        .accessibilityHidden(true)
    }
}

/// The app icon drawn at an exact point size.
public struct AppIconView: View {
    private let size: CGFloat

    public init(size: CGFloat = 44) {
        self.size = size
    }

    public var body: some View {
        Group {
            if let image = FilmScanIcon.appIconImage() {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size, height: size)
            } else {
                RoundedRectangle(cornerRadius: size * 100 / 1024, style: .continuous)
                    .fill(Color.black.opacity(0.8))
                    .frame(width: size, height: size)
            }
        }
        .accessibilityHidden(true)
    }
}
