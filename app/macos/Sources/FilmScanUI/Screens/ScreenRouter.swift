import FilmScanCore
import SwiftUI

// MARK: - Conversion and calibration screen registries

/// Conversion screens (02..06, 11). Later runs install their views through
/// `ConversionScreenRegistry.shared`; the defaults show a placeholder.
@MainActor
public enum ConversionScreens {
    public static func workspace(store: AppStore) -> AnyView {
        ConversionScreenRegistry.shared.workspace(store)
    }

    public static func inspector(store: AppStore) -> AnyView {
        ConversionScreenRegistry.shared.inspector(store)
    }
}

@MainActor
public final class ConversionScreenRegistry {
    public static let shared = ConversionScreenRegistry()

    public var workspace: @MainActor (AppStore) -> AnyView = { _ in
        AnyView(NotBuiltPlaceholder(flow: "Conversion", role: "Workspace"))
    }
    public var inspector: @MainActor (AppStore) -> AnyView = { _ in
        AnyView(NotBuiltPlaceholder(flow: "Conversion", role: "Inspector"))
    }

    public init() {}
}

/// Calibration screens (07..10, 11b). Later runs install their views through
/// `CalibrationScreenRegistry.shared`; the defaults show a placeholder.
@MainActor
public enum CalibrationScreens {
    public static func workspace(store: AppStore) -> AnyView {
        CalibrationScreenRegistry.shared.workspace(store)
    }

    public static func inspector(store: AppStore) -> AnyView {
        CalibrationScreenRegistry.shared.inspector(store)
    }
}

@MainActor
public final class CalibrationScreenRegistry {
    public static let shared = CalibrationScreenRegistry()

    public var workspace: @MainActor (AppStore) -> AnyView = { _ in
        AnyView(NotBuiltPlaceholder(flow: "Calibration", role: "Workspace"))
    }
    public var inspector: @MainActor (AppStore) -> AnyView = { _ in
        AnyView(NotBuiltPlaceholder(flow: "Calibration", role: "Inspector"))
    }

    public init() {}
}

private struct NotBuiltPlaceholder: View {
    @Environment(\.theme) private var theme
    let flow: String
    let role: String

    var body: some View {
        VStack(spacing: theme.space("space_2")) {
            Text("\(flow) \(role.lowercased())")
                .font(theme.font(.sizeBase, weight: .semibold))
                .foregroundStyle(theme.color("text_primary"))
            Text("Not built yet")
                .font(theme.font(.sizeSm))
                .foregroundStyle(theme.color("text_muted"))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.color("bg_panel"))
    }
}

// MARK: - Shell screens (00, 01, 01b, 01c)

/// Builds the workspace and inspector of the shell-owned screens from explicit values,
/// so both the live shell and the preview fixtures render the same views.
@MainActor
public enum ShellScreens {
    public static func workspace(
        state: AppState,
        settings: SettingsStore,
        logLines: [String] = [],
        cameraLabels: [String: String] = [:],
        send: @escaping (String, [String: JSONValue]) -> Void,
        openSettings: @escaping () -> Void = {}
    ) -> AnyView {
        switch state.screen?.workspaceKind ?? .start {
        case .firstRun:
            return AnyView(FirstRunView(
                state: state,
                settings: settings,
                logLines: logLines,
                cameraLabels: cameraLabels,
                send: send
            ))
        case .start:
            return AnyView(StartView(state: state, settings: settings, logLines: logLines, send: send))
        case .convertEmpty:
            return AnyView(ConvertEmptyView(state: state, settings: settings, logLines: logLines, send: send))
        case .calibrateEmpty:
            return AnyView(CalibrateEmptyView(state: state, settings: settings, logLines: logLines, send: send))
        case .conversion:
            return AnyView(NotBuiltPlaceholder(flow: "Conversion", role: "Workspace"))
        case .calibration:
            return AnyView(NotBuiltPlaceholder(flow: "Calibration", role: "Workspace"))
        }
    }

    public static func inspector(
        state: AppState,
        settings: SettingsStore,
        send: @escaping (String, [String: JSONValue]) -> Void,
        openSettings: @escaping () -> Void = {}
    ) -> AnyView {
        switch state.screen?.workspaceKind ?? .start {
        case .start:
            return AnyView(StartInspectorView(
                state: state,
                settings: settings,
                send: send,
                openSettings: openSettings
            ))
        case .convertEmpty:
            return AnyView(ConvertEmptyInspectorView(
                state: state,
                send: send,
                openSettings: openSettings
            ))
        case .calibrateEmpty:
            return AnyView(CalibrateEmptyInspectorView(
                state: state,
                send: send,
                openSettings: openSettings
            ))
        default:
            return AnyView(EmptyView())
        }
    }
}

// MARK: - Screen router

/// Picks the workspace and inspector content for the current screen.
@MainActor
public enum ScreenRouter {
    public static func workspace(
        store: AppStore,
        openSettings: @escaping () -> Void = {}
    ) -> AnyView {
        let state = AppState(store: store)
        let settings = SettingsStore(store: store)
        let send: (String, [String: JSONValue]) -> Void = { op, args in store.send(op, args) }
        let labels = cameraLabels(store)
        switch state.screen?.workspaceKind ?? .start {
        case .firstRun, .start, .convertEmpty, .calibrateEmpty:
            return ShellScreens.workspace(
                state: state,
                settings: settings,
                logLines: store.logLines,
                cameraLabels: labels,
                send: send,
                openSettings: openSettings
            )
        case .conversion:
            return ConversionScreens.workspace(store: store)
        case .calibration:
            return CalibrationScreens.workspace(store: store)
        }
    }

    public static func inspector(
        store: AppStore,
        openSettings: @escaping () -> Void = {}
    ) -> AnyView {
        let state = AppState(store: store)
        let settings = SettingsStore(store: store)
        let send: (String, [String: JSONValue]) -> Void = { op, args in store.send(op, args) }
        switch state.screen?.workspaceKind ?? .start {
        case .firstRun, .start, .convertEmpty, .calibrateEmpty:
            return ShellScreens.inspector(
                state: state,
                settings: settings,
                send: send,
                openSettings: openSettings
            )
        case .conversion:
            return ConversionScreens.inspector(store: store)
        case .calibration:
            return CalibrationScreens.inspector(store: store)
        }
    }

    public static func showsInspector(store: AppStore) -> Bool {
        AppState(store: store).screen?.showsInspector ?? true
    }

    private static func cameraLabels(_ store: AppStore) -> [String: String] {
        var labels = store.calibrateSnapshot["camera_labels"]?.object?.compactMapValues { $0.string } ?? [:]
        let firstRun = store.appSnapshot["first_run"]
        if let catalog = firstRun?["camera_labels"]?.object {
            for (key, value) in catalog {
                if let label = value.string, !label.isEmpty {
                    labels[key] = label
                }
            }
        }
        if let camera = firstRun?["camera"]?.string,
           let label = firstRun?["camera_label"]?.string, !label.isEmpty {
            labels[camera] = label
        }
        return labels
    }
}

// MARK: - Preview fixtures for Shots

/// Fixed snapshots and settings used to render screens 00, 01, 01b, 01c, 12d and 12e
/// through `Shots` without a running service.
@MainActor
public enum ShellPreviewFixtures {
    public static let cameraLabels: [String: String] = [
        "Canon_EOS_R5": "Canon EOS R5, R5 C",
        "Canon_EOS_R5m2": "Canon EOS R5 Mark II",
        "Fujifilm_GFX_100": "Fujifilm GFX 100, 100S",
        "Nikon_D850": "Nikon D850",
        "Sony_ILCE-7RM2": "Sony a7R II",
        "Sony_ILCE-7RM3": "Sony a7R III",
        "Sony_ILCE-7RM4": "Sony a7R IV, a7R V",
        "QHYCCD_QHY600M-PH": "QHYCCD QHY600M-PH",
        "monochrome": "Monochrome (general)",
        "Sony_IMX455_mono": "Sony IMX455 mono",
        "Sony_IMX455_mono_photon": "Sony IMX455 mono photon",
    ]

    public static let cameras: [CameraOption] = [
        CameraOption(key: "Sony_ILCE-7RM3", label: "Sony a7R III"),
        CameraOption(key: "Canon_EOS_R5", label: "Canon EOS R5, R5 C"),
        CameraOption(key: "Fujifilm_GFX_100", label: "Fujifilm GFX 100, 100S"),
        CameraOption(key: "Nikon_D850", label: "Nikon D850"),
        CameraOption(key: "Sony_ILCE-7RM2", label: "Sony a7R II"),
        CameraOption(key: "Sony_ILCE-7RM4", label: "Sony a7R IV, a7R V"),
    ]

    public static var settingsValue: JSONValue {
        decode("""
        {
          "library": "~/Pictures/Linear scan",
          "workers": 4,
          "camera": "Sony_ILCE-7RM3",
          "geometry": null,
          "inspector_width": null,
          "last_scan_folder": "~/Pictures/RAW",
          "calibration_outputs": {},
          "skip_clean_review": true,
          "last_film_family": "negative",
          "last_scan_mode": "pixelshift",
          "last_stock": "gold200",
          "last_rois": {},
          "history_enabled": true,
          "recent_rolls": [
            {"path": "~/Pictures/Linear scan/home/gold200", "name": "gold200", "frames": 36, "film_family": "negative", "calibrated": true, "last_used": "2026-12-01T10:00:00+00:00"},
            {"path": "~/Pictures/Linear scan/lab/portra400", "name": "portra400", "frames": 24, "film_family": "negative", "calibrated": false, "last_used": "2026-11-28T09:00:00+00:00"},
            {"path": "~/Pictures/Linear scan/home/rvp50", "name": "rvp50", "frames": 16, "film_family": "reversal", "calibrated": false, "last_used": "2026-11-20T09:00:00+00:00"}
          ],
          "scan_light": "cutenew_rgb_pro",
          "setup_completed": true,
          "appearance": "system",
          "chart_grid_hint_seen": true,
          "notification_prompted": true
        }
        """)
    }

    /// Builds a preview from the generated screen fixtures (`AppStore.fixture(named:)`) when present.
    private static func fixturePreview(_ name: String) -> AnyView? {
        let store = AppStore.fixture(named: name)
        guard store.connection == .ready else { return nil }
        return AnyView(ShellPreviewContent(
            state: AppState(store: store),
            settings: SettingsStore(store: store)
        ))
    }

    public static func firstRunPreview() -> AnyView {
        fixturePreview("00_first_run") ?? AnyView(ShellPreviewContent(
            state: AppState(snapshot: firstRunSnapshot),
            settings: SettingsStore(values: settingsValue)
        ))
    }

    public static func startPreview() -> AnyView {
        fixturePreview("01_start") ?? AnyView(ShellPreviewContent(
            state: AppState(snapshot: startSnapshot),
            settings: SettingsStore(values: settingsValue)
        ))
    }

    public static func convertEmptyPreview() -> AnyView {
        fixturePreview("01b_convert_empty") ?? AnyView(ShellPreviewContent(
            state: AppState(snapshot: convertEmptySnapshot),
            settings: SettingsStore(values: settingsValue)
        ))
    }

    public static func calibrateEmptyPreview() -> AnyView {
        fixturePreview("01c_calibrate_empty") ?? AnyView(ShellPreviewContent(
            state: AppState(snapshot: calibrateEmptySnapshot),
            settings: SettingsStore(values: settingsValue)
        ))
    }

    public static func settingsPreview() -> AnyView {
        let store = AppStore.fixture(named: "12d_dialog_settings")
        if store.connection == .ready {
            return AnyView(SettingsView(store: store))
        }
        return AnyView(SettingsView(
            settings: SettingsStore(values: settingsValue),
            cameras: { cameras },
            workersEnabled: { true },
            onChooseLibrary: {}
        ))
    }

    public static func aboutPreview() -> AnyView {
        let build: JSONValue = .object([
            "version": .string("1.0.0"),
            "revision": .string("abc1234"),
        ])
        return AnyView(AboutView(version: "0.1.1", build: build))
    }

    // MARK: Snapshot fixtures

    private static let firstRunJSON = decode("""
    {
      "title": "Film Scan",
      "heading": "Scanning setup",
      "scope": "Used for Calibration.",
      "camera": null,
      "camera_label": null,
      "scan_light": null,
      "cameras": ["Sony_ILCE-7RM3", "Canon_EOS_R5", "Fujifilm_GFX_100", "Nikon_D850"],
      "camera_placeholder": "Choose a camera…",
      "light_placeholder": "Choose light source…",
      "lights": [
        {"label": "CuteNew RGB Pro Light Source", "value": "cutenew_rgb_pro"},
        {"label": "Other light source", "value": "other"}
      ],
      "scan_light_tooltip": "Calibration uses the measured spectrum of the CuteNew RGB Pro Light Source. Named for reproducibility only; no affiliation.",
      "light_note": "Calibration requires the CuteNew RGB Pro Light Source.",
      "light_note_visible": false,
      "blocker": "Choose a camera and scan light, or skip.",
      "continue_enabled": false,
      "skip_label": "Skip for now",
      "continue_label": "Continue",
      "footer": "Change later in Settings (⌘,)"
    }
    """)

    private static let startJSON = decode("""
    {
      "title": "Film Scan",
      "cards": [
        {
          "key": "convert",
          "icon": "convert",
          "title": "Conversion",
          "tag": "Any film",
          "in": "Raw scan folder",
          "out": "Linear EXR roll",
          "button_label": "Open raw scan folder…",
          "accessible_name": "Open raw scan folder",
          "tooltip": "Open or drop a raw scan folder (negative or reversal film) to write a linear EXR roll anchored to the film base.",
          "primary": true,
          "action": "open_scan"
        },
        {
          "key": "calibrate",
          "icon": "calibrate",
          "title": "Calibration",
          "tag": "Optional · C-41 & ECN-2",
          "in": "Negative EXR roll with ColorChecker",
          "out": "Resolve DCTL values",
          "button_label": "Open EXR roll…",
          "accessible_name": "Open EXR roll",
          "tooltip": "Open or drop a converted C-41 or ECN-2 negative EXR roll containing a ColorChecker Classic frame to fit Resolve DCTL values. Optional; done once per stock and camera setup.",
          "primary": false,
          "action": "open_roll"
        }
      ],
      "recent": {
        "rows": [
          {"name": "gold200", "meta": "36 frames · 1 Dec", "state": "Calibrated", "path": "~/Pictures/Linear scan/home/gold200", "film_family": "negative", "frames": 36, "measured": "2026-12-01", "calibrated": true},
          {"name": "portra400", "meta": "24 frames · 28 Nov", "state": "Converted", "path": "~/Pictures/Linear scan/lab/portra400", "film_family": "negative", "frames": 24, "measured": "2026-11-28", "calibrated": false},
          {"name": "rvp50", "meta": "16 frames · Reversal · 20 Nov", "state": "Converted", "path": "~/Pictures/Linear scan/home/rvp50", "film_family": "reversal", "frames": 16, "measured": "2026-11-20", "calibrated": false}
        ],
        "empty_text": "No recent rolls.",
        "history_enabled": true,
        "clear_visible": true
      },
      "footer": {"library": "~/Pictures/Linear scan", "settings_label": "Settings…"},
      "hint": "⌘O Raw scan  ·  ⇧⌘O EXR roll"
    }
    """)

    private static let emptyJSON = decode("""
    {
      "convert": {
        "mode": "convert",
        "title": "Film Scan",
        "heading": "Conversion",
        "body": "Raw captures of any film to linear EXR.",
        "button_label": "Open raw scan folder…",
        "button_name": "Open raw scan folder",
        "button_tooltip": "Open or drop a raw scan folder (single shots, pixel-shift or long-exposure sets, with optional flats) to write a linear EXR roll.",
        "hint": "⌘O Raw scan",
        "footer": {"workers": "4 workers", "settings_label": "Settings…"},
        "last_raw": {"visible": true, "path": "~/Pictures/RAW", "can_open": true},
        "recent_title": "Recent conversions",
        "recent": {
          "rows": [
            {"name": "gold200", "meta": "36 frames · 1 Dec", "state": "Calibrated", "path": "~/Pictures/Linear scan/home/gold200", "film_family": "negative", "frames": 36, "calibrated": true},
            {"name": "portra400", "meta": "24 frames · 28 Nov", "state": "Converted", "path": "~/Pictures/Linear scan/lab/portra400", "film_family": "negative", "frames": 24, "calibrated": false}
          ],
          "empty_text": "No recent conversions.",
          "history_enabled": true,
          "clear_visible": true
        }
      },
      "calibrate": {
        "mode": "calibrate",
        "title": "Film Scan",
        "heading": "Calibration",
        "body": "Optional · C-41 and ECN-2 colour negatives only.\\nRequires a ColorChecker frame and CuteNew RGB Pro Light Source.",
        "button_label": "Open EXR roll…",
        "button_name": "Open EXR roll",
        "button_tooltip": "Open or drop a converted C-41 or ECN-2 negative EXR roll containing a ColorChecker Classic frame to fit Resolve DCTL values. Optional; done once per stock and camera setup.",
        "hint": "⇧⌘O EXR roll",
        "footer": {"text": "Sony a7R III · CuteNew RGB Pro", "color": "text_muted", "settings_label": "Settings…"},
        "recent_title": "Recent negative rolls",
        "recent": {
          "rows": [
            {"name": "gold200", "meta": "36 frames · 1 Dec", "state": "Calibrated", "path": "~/Pictures/Linear scan/home/gold200", "film_family": "negative", "frames": 36, "calibrated": true},
            {"name": "portra400", "meta": "24 frames · 28 Nov", "state": "Converted", "path": "~/Pictures/Linear scan/lab/portra400", "film_family": "negative", "frames": 24, "calibrated": false}
          ],
          "empty_text": "No recent negative rolls.",
          "history_enabled": true,
          "clear_visible": true
        }
      }
    }
    """)

    private static let openActions: JSONValue = .object([
        "open_scan": .bool(true),
        "open_roll": .bool(true),
        "recent_menu": .bool(true),
        "reveal_active_roll": .bool(false),
        "start_continue": .bool(true),
        "cancel_job": .bool(false),
        "start_screen": .bool(true),
        "switch_convert": .bool(true),
        "switch_calibrate": .bool(true),
        "mode": .null,
        "appearance": .bool(true),
    ])

    private static let firstRunActions: JSONValue = .object([
        "open_scan": .bool(false),
        "open_roll": .bool(false),
        "recent_menu": .bool(false),
        "reveal_active_roll": .bool(false),
        "start_continue": .bool(true),
        "cancel_job": .bool(false),
        "start_screen": .bool(false),
        "switch_convert": .bool(false),
        "switch_calibrate": .bool(false),
        "mode": .null,
        "appearance": .bool(true),
    ])

    private static let hiddenSteps: JSONValue = .object([
        "visible": .bool(false),
        "titles": .array([]),
        "current": .number(0),
        "failed": .null,
    ])

    private static var firstRunSnapshot: JSONValue {
        appSnapshot(state: "FIRST_RUN", function: nil, steps: hiddenSteps, actions: firstRunActions)
    }

    private static var startSnapshot: JSONValue {
        appSnapshot(state: "START", function: nil, steps: hiddenSteps, actions: openActions)
    }

    private static var convertEmptySnapshot: JSONValue {
        appSnapshot(state: "CONVERT_EMPTY", function: "convert", steps: hiddenSteps, actions: openActions)
    }

    private static var calibrateEmptySnapshot: JSONValue {
        appSnapshot(state: "CALIBRATE_EMPTY", function: "calibrate", steps: hiddenSteps, actions: openActions)
    }

    private static func appSnapshot(
        state: String,
        function: String?,
        steps: JSONValue,
        actions: JSONValue
    ) -> JSONValue {
        .object([
            "state": .string(state),
            "function": function.map { JSONValue.string($0) } ?? .null,
            "switch_locked": .bool(false),
            "steps": steps,
            "first_run": firstRunJSON,
            "start": startJSON,
            "empty": emptyJSON,
            "job": .object([
                "running": .bool(false),
                "flow": .null,
                "module": .null,
                "kind": .null,
                "request": .null,
                "step": .null,
                "progress": .null,
                "started_at": .null,
                "elapsed": .number(0),
                "log": .array([]),
                "last_outcome": .null,
            ]),
            "done": .null,
            "failure": .null,
            "can_quit": .bool(true),
            "message": .null,
            "cancelled_banner": .null,
            "folders": .object(["convert": .null, "roll": .null, "active_roll": .null]),
            "recent_menu": .array([]),
            "actions": actions,
            "quit": .object([
                "active": .bool(false),
                "kind": .string("conversion"),
                "destination": .string("~/Pictures/Linear scan/"),
                "completed": .null,
                "total": .null,
            ]),
        ])
    }

    private static func decode(_ text: String) -> JSONValue {
        guard let data = text.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            return .null
        }
        return value
    }
}

private struct ShellPreviewContent: View {
    @Environment(\.colorScheme) private var colorScheme
    let state: AppState
    let settings: SettingsStore

    var body: some View {
        let theme = Theme.resolved(mode: Theme.Mode.from(colorScheme))
        let workspace = ShellScreens.workspace(
            state: state,
            settings: settings,
            logLines: [],
            cameraLabels: ShellPreviewFixtures.cameraLabels,
            send: { _, _ in }
        )
        let inspector = ShellScreens.inspector(
            state: state,
            settings: settings,
            send: { _, _ in }
        )
        return Group {
            if state.screen?.showsInspector ?? false {
                WorkspaceSplitView(workspace: workspace, inspector: inspector)
            } else {
                workspace
            }
        }
        .environment(\.theme, theme)
        .background(theme.color("bg_window"))
    }
}
