import AppKit
import FilmScanCore
import SwiftUI

public struct ShotWindowSpec: Equatable {
    public let contentWidth: Int
    public let contentHeight: Int
    public let title: String
    public let styleMask: NSWindow.StyleMask
    public let showsTitle: Bool
    public let unifiedToolbar: Bool

    public init(
        contentWidth: Int,
        contentHeight: Int,
        title: String,
        styleMask: NSWindow.StyleMask,
        showsTitle: Bool,
        unifiedToolbar: Bool
    ) {
        self.contentWidth = contentWidth
        self.contentHeight = contentHeight
        self.title = title
        self.styleMask = styleMask
        self.showsTitle = showsTitle
        self.unifiedToolbar = unifiedToolbar
    }
}

public struct ShotView {
    public let id: String
    public let makeView: @MainActor () -> AnyView

    public init(id: String, makeView: @escaping @MainActor () -> AnyView) {
        self.id = id
        self.makeView = makeView
    }
}

/// Renders registered views at the six reference window sizes in both appearances
/// through `screencapture`, driven by the hidden `--shots <out_dir>` launch argument.
public enum Shots {
    public static let sizes: [(width: Int, height: Int)] = [
        (1024, 640),
        (1280, 800),
        (1440, 900),
        (1728, 1117),
        (2560, 1415),
        (3008, 1660),
    ]

    public static func outputDirectory(from arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: "--shots"), index + 1 < arguments.count else {
            return nil
        }
        return arguments[index + 1]
    }

    /// Sizes for one run: the six reference sizes by default, or
    /// `--shot-size WxH` / `FILMSCAN_SHOT_SIZES=WxH[,WxH]` for a short check.
    public static func activeSizes(
        from arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [(width: Int, height: Int)] {
        var spec: String?
        if let index = arguments.firstIndex(of: "--shot-size"), index + 1 < arguments.count {
            spec = arguments[index + 1]
        }
        if spec == nil, let value = environment["FILMSCAN_SHOT_SIZES"], !value.isEmpty {
            spec = value
        }
        guard let spec else { return sizes }
        var parsed: [(width: Int, height: Int)] = []
        for token in spec.split(separator: ",") {
            let parts = token.lowercased().split(separator: "x")
            if parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]),
               width > 0, height > 0 {
                parsed.append((width, height))
            }
        }
        return parsed.isEmpty ? sizes : parsed
    }

    /// Window chrome for one fixture: the main window's titled unified-toolbar configuration,
    /// or the Settings and About windows' own sizes and styles.
    public static func windowSpec(forFixture id: String, width: Int, height: Int) -> ShotWindowSpec {
        switch id {
        case "12e_dialog_about":
            return ShotWindowSpec(
                contentWidth: 360,
                contentHeight: 260,
                title: "About Film Scan",
                styleMask: [.titled, .closable],
                showsTitle: true,
                unifiedToolbar: false
            )
        case "12d_dialog_settings":
            return ShotWindowSpec(
                contentWidth: 480,
                contentHeight: 220,
                title: "Settings",
                styleMask: [.titled, .closable, .miniaturizable],
                showsTitle: true,
                unifiedToolbar: true
            )
        default:
            return ShotWindowSpec(
                contentWidth: width,
                contentHeight: height,
                title: "Film Scan",
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                showsTitle: false,
                unifiedToolbar: true
            )
        }
    }

    /// Every screen fixture, named by its fixture id.
    @MainActor
    public static func fixtureIDs() -> [String] {
        let directory = AppStore.fixturesDirectory
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )) ?? []
        return entries
            .filter { $0.pathExtension == "json" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted()
    }

    @MainActor
    public static func registeredViews() -> [ShotView] {
        fixtureIDs().map { id in
            ShotView(id: id) { fixtureView(named: id) }
        }
    }

    @MainActor
    private static func fixtureView(named id: String) -> AnyView {
        let store = AppStore.fixture(named: id)
        switch id {
        case "12d_dialog_settings":
            return AnyView(SettingsView(store: store))
        case "12e_dialog_about":
            return ShellPreviewFixtures.aboutPreview()
        case "09b_calibrate_result_diagnostics":
            return AnyView(
                AppShellView()
                    .environment(store)
                    .environment(\.resultsInitialState, ResultsInitialState(tab: 1))
            )
        case "09e_calibrate_result_copying":
            return AnyView(
                AppShellView()
                    .environment(store)
                    .environment(\.resultsInitialState, ResultsInitialState(
                        copiedControl: "Cyan Slope"
                    ))
            )
        default:
            return AnyView(AppShellView().environment(store))
        }
    }

    @MainActor
    public static func run(outputDirectory: String, views: [ShotView]? = nil) {
        ConversionRouter.install()
        CalibrationRouter.install()
        SheetRouter.install()
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let controller = ShotController(
            outputDirectory: outputDirectory,
            views: views ?? registeredViews()
        )
        activeController = controller
        Task { @MainActor in
            controller.start()
        }
        app.run()
    }

    @MainActor
    private static var activeController: ShotController?
}

/// Renders with the key-window appearance while ordered behind other apps' windows.
@MainActor
private final class ShotWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }

    /// Keeps reference sizes larger than the display, which `screencapture -l` still captures whole.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@MainActor
private final class ShotController {
    private struct Job {
        let view: ShotView
        let width: Int
        let height: Int
        let light: Bool
    }

    private let outputDirectory: String
    private let jobs: [Job]
    private var index = 0
    private var window: ShotWindow?

    init(outputDirectory: String, views: [ShotView]) {
        self.outputDirectory = URL(fileURLWithPath: outputDirectory).standardizedFileURL.path
        var jobs: [Job] = []
        for view in views {
            for size in Shots.activeSizes() {
                jobs.append(Job(view: view, width: size.width, height: size.height, light: false))
                jobs.append(Job(view: view, width: size.width, height: size.height, light: true))
            }
        }
        self.jobs = jobs
    }

    func start() {
        try? FileManager.default.createDirectory(
            atPath: outputDirectory,
            withIntermediateDirectories: true
        )
        next()
    }

    private func next() {
        guard index < jobs.count else {
            exit(0)
        }
        let job = jobs[index]
        index += 1

        let scheme: ColorScheme = job.light ? .light : .dark
        NSApp.appearance = NSAppearance(named: job.light ? .aqua : .darkAqua)
        let theme = Theme.resolved(mode: Theme.Mode.from(scheme))
        let root = job.view.makeView()
            .environment(\.colorScheme, scheme)
            .environment(\.theme, theme)
        let hosting = NSHostingController(rootView: root)
        hosting.sizingOptions = []

        let spec = Shots.windowSpec(forFixture: job.view.id, width: job.width, height: job.height)
        let window = ShotWindow(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: CGFloat(spec.contentWidth),
                height: CGFloat(spec.contentHeight)
            ),
            styleMask: spec.styleMask,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.hasShadow = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: job.light ? .aqua : .darkAqua)
        window.title = spec.title
        window.titleVisibility = spec.showsTitle ? .visible : .hidden
        window.toolbarStyle = spec.unifiedToolbar ? .unified : .automatic
        if job.view.id == "12d_dialog_settings" {
            window.toolbarStyle = .preference
        }
        window.contentViewController = hosting
        window.setContentSize(NSSize(width: spec.contentWidth, height: spec.contentHeight))
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            window.setFrameOrigin(NSPoint(x: screen.frame.minX, y: screen.frame.minY))
        }
        window.orderBack(nil)
        window.makeKey()
        window.displayIfNeeded()
        self.window = window
        if job.view.id == "12c_dialog_quit_active_job" {
            let store = AppStore.fixture(named: job.view.id)
            QuitActiveJobAlert.present(on: window, info: AppState(store: store).quit) { _ in }
        }

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let self else { return }
            self.capture(job: job, window: window)
            window.orderOut(nil)
            window.close()
            self.window = nil
            try? await Task.sleep(nanoseconds: 50_000_000)
            self.next()
        }
    }

    private func capture(job: Job, window: NSWindow) {
        let suffix = job.light ? "_light" : ""
        let name = "\(job.view.id)_\(job.width)x\(job.height)\(suffix).png"
        let path = (outputDirectory as NSString).appendingPathComponent(name)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l", String(window.windowNumber), path]
        do {
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                log("screencapture failed for \(name) (status \(process.terminationStatus))")
            }
        } catch {
            log("cannot run screencapture for \(name): \(error.localizedDescription)")
        }
    }

    private func log(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }
}
