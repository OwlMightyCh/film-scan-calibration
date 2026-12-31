import AppKit
import FilmScanCore
import SwiftUI

/// Screen 12d: native Settings window with General, Conversion and Calibration panes applying live.
public struct SettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("filmScanSettingsTab") private var tabRaw: String = SettingsTab.general.rawValue

    private let settings: SettingsStore
    private let cameraCatalog: @MainActor () -> [CameraOption]
    private let workersEnabled: @MainActor () -> Bool
    private let onChooseLibrary: () -> Void

    @State private var paneHeight: CGFloat = 184

    private static let scanLightTooltip =
        "Calibration uses the measured spectrum of the CuteNew RGB Pro Light Source. "
        + "Named for reproducibility only; no affiliation."
    private static let appearanceTooltip =
        "Follow macOS appearance automatically, or force Light or Dark."

    public init(
        settings: SettingsStore,
        cameras: @escaping @MainActor () -> [CameraOption] = { [] },
        workersEnabled: @escaping @MainActor () -> Bool = { true },
        onChooseLibrary: @escaping () -> Void = {}
    ) {
        self.settings = settings
        self.cameraCatalog = cameras
        self.workersEnabled = workersEnabled
        self.onChooseLibrary = onChooseLibrary
    }

    @MainActor
    public init(store: AppStore) {
        let settingsStore = SettingsStore(store: store)
        self.settings = settingsStore
        self.cameraCatalog = { SettingsView.catalog(from: store) }
        self.workersEnabled = { !AppState(store: store).switchLocked }
        self.onChooseLibrary = {
            let start = PathDisplay.expand(settingsStore.library)
            FolderPicker.chooseFolder(title: "Choose library folder", prompt: "Choose", startingAt: start) { path in
                store.send("settings.set", ["values": .object(["library": .string(path)])])
            }
        }
    }

    private var tab: SettingsTab {
        SettingsTab(rawValue: tabRaw) ?? .general
    }

    private var theme: Theme {
        Theme.resolved(mode: Theme.Mode.from(colorScheme))
    }

    @MainActor
    private static func catalog(from store: AppStore) -> [CameraOption] {
        var labels = store.calibrateSnapshot["camera_labels"]?.object?.compactMapValues { $0.string } ?? [:]
        let firstRun = store.appSnapshot["first_run"]
        if let catalog = firstRun?["camera_labels"]?.object {
            for (key, value) in catalog {
                if let label = value.string, !label.isEmpty {
                    labels[key] = label
                }
            }
        }
        let keys = firstRun?["cameras"]?.array?.compactMap { $0.string } ?? []
        let saved = store.settings["camera"]?.string
        return CameraLabels.catalog(keys: keys, labels: labels, include: saved.map { [$0] } ?? [])
    }

    public var body: some View {
        let theme = self.theme
        SettingsTabHost(
            selection: Binding(
                get: { tab },
                set: { tabRaw = $0.rawValue }
            ),
            items: [
                SettingsTabItem(
                    tab: .general,
                    view: AnyView(generalPane(theme: theme)),
                    image: Self.tabImage(.general)
                ),
                SettingsTabItem(
                    tab: .conversion,
                    view: AnyView(conversionPane(theme: theme)),
                    image: Self.tabImage(.conversion)
                ),
                SettingsTabItem(
                    tab: .calibration,
                    view: AnyView(calibrationPane(theme: theme)),
                    image: Self.tabImage(.calibration)
                ),
            ],
            onHeight: { height in
                if abs(height - paneHeight) > 0.5 { paneHeight = height }
            }
        )
        .frame(width: 480, height: paneHeight)
    }

    private static func tabImage(_ tab: SettingsTab) -> NSImage? {
        switch tab {
        case .general:
            return NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        case .conversion:
            return FilmScanIcon.templateImage("convert.svg")
                ?? NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
        case .calibration:
            return FilmScanIcon.templateImage("calibrate.svg")
                ?? NSImage(systemSymbolName: "camera", accessibilityDescription: nil)
        }
    }

    private func pane<Content: View>(
        _ tab: SettingsTab,
        theme: Theme,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            content()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .frame(width: 480, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func generalPane(theme: Theme) -> some View {
        pane(.general, theme: theme) {
            FormRowView("Library", labelWidth: 76) {
                HStack(spacing: theme.space("space_2")) {
                    ElidedPathView(path: PathDisplay.abbreviate(settings.library), surface: .card)
                    Button("Choose…") {
                        onChooseLibrary()
                    }
                    .buttonStyle(FilmScanSecondaryButtonStyle(theme: theme, height: 28))
                    .accessibilityLabel(Text("Choose library folder"))
                }
            }
            FormRowView("Appearance", labelWidth: 76) {
                Picker("Appearance", selection: Binding(
                    get: { settings.appearance },
                    set: { value in
                        settings.setAppearance(value)
                        AppAppearance.apply(value)
                    }
                )) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help(Self.appearanceTooltip)
                .accessibilityLabel(Text("Appearance"))
            }
            FormRowView("History", labelWidth: 76) {
                HStack(spacing: theme.space("space_2")) {
                    Toggle("Remember recent rolls", isOn: Binding(
                        get: { settings.historyEnabled },
                        set: { settings.setHistoryEnabled($0) }
                    ))
                    .toggleStyle(.checkbox)
                    .help("Record opened scan folders and converted or calibrated rolls in Recent lists.")
                    .accessibilityLabel(Text("Remember recent rolls"))
                    Spacer(minLength: 4)
                    Button("Clear") {
                        settings.clearHistory()
                    }
                    .buttonStyle(FilmScanSecondaryButtonStyle(theme: theme, height: 26, horizontalPadding: 10))
                    .disabled(!settings.hasHistory)
                    .help("Clears the recent list only. Files on disk are not changed.")
                    .accessibilityLabel(Text("Clear recent history"))
                }
            }
        }
    }

    private func conversionPane(theme: Theme) -> some View {
        pane(.conversion, theme: theme) {
            FormRowView("Workers", labelWidth: 76) {
                Picker("Workers", selection: Binding(
                    get: { settings.workers ?? 4 },
                    set: { settings.setWorkers($0) }
                )) {
                    ForEach(1...4, id: \.self) { count in
                        Text("\(count)").tag(count)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(!workersEnabled())
                .accessibilityLabel(Text("Workers"))
            }
            FormRowView("Review", labelWidth: 76) {
                Toggle("Skip when anchors are clean", isOn: Binding(
                    get: { settings.skipCleanReview },
                    set: { settings.setSkipCleanReview($0) }
                ))
                .toggleStyle(.checkbox)
                .help("Skip the Review step when every anchor passes all checks.")
                .accessibilityLabel(Text("Skip when anchors are clean"))
            }
        }
    }

    private func calibrationPane(theme: Theme) -> some View {
        pane(.calibration, theme: theme) {
            FormRowView("Camera", labelWidth: 76) {
                cameraPicker
            }
            FormRowView("Scan light", labelWidth: 76) {
                Picker("Scan light", selection: Binding(
                    get: { settings.scanLight ?? "cutenew_rgb_pro" },
                    set: { settings.setScanLight($0) }
                )) {
                    Text("CuteNew RGB Pro Light Source").tag("cutenew_rgb_pro")
                    Text("Other light source").tag("other")
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .help(Self.scanLightTooltip)
                .accessibilityLabel(Text("Scan light"))
            }
        }
    }

    private var cameraPicker: some View {
        let saved = settings.camera
        var options = cameraCatalog()
        if let saved, !saved.isEmpty, !options.contains(where: { $0.key == saved }) {
            options.insert(CameraOption(key: saved, label: CameraLabels.label(for: saved)), at: 0)
        }
        return Picker("Camera", selection: Binding(
            get: { settings.camera ?? "" },
            set: { value in
                if !value.isEmpty && value != settings.camera {
                    settings.setCamera(value)
                }
            }
        )) {
            if saved == nil {
                Text("Choose a camera\u{2026}").tag("")
            }
            ForEach(options) { option in
                Text(option.label).tag(option.key)
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .accessibilityLabel(Text("Camera"))
    }
}

enum SettingsTab: String, CaseIterable, Equatable {
    case general
    case conversion
    case calibration

    var title: String {
        switch self {
        case .general: return "General"
        case .conversion: return "Conversion"
        case .calibration: return "Calibration"
        }
    }
}

struct SettingsTabItem {
    let tab: SettingsTab
    let view: AnyView
    let image: NSImage?
}

/// Native toolbar-style Settings tabs (icon above label, dynamic window title)
/// hosting the SwiftUI panes.
struct SettingsTabHost: NSViewControllerRepresentable {
    let selection: Binding<SettingsTab>
    let items: [SettingsTabItem]
    let onHeight: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSViewController(context: Context) -> SettingsTabViewController {
        let controller = SettingsTabViewController()
        controller.tabStyle = .toolbar
        controller.transitionOptions = []
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.controller = controller
        controller.onAppear = { [weak coordinator] window in
            coordinator?.windowDidAppear(window)
        }
        for item in items {
            let hosting = NSHostingController(rootView: item.view)
            hosting.sizingOptions = []
            let tabItem = NSTabViewItem(viewController: hosting)
            tabItem.label = item.tab.title
            tabItem.identifier = item.tab.rawValue
            tabItem.image = item.image
            controller.addTabViewItem(tabItem)
        }
        let index = items.firstIndex { $0.tab == selection.wrappedValue } ?? 0
        controller.selectedTabViewItemIndex = index
        coordinator.observeSelection(controller)
        DispatchQueue.main.async {
            coordinator.updatePreferredSize(controller)
        }
        return controller
    }

    func updateNSViewController(_ controller: SettingsTabViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        for (index, item) in items.enumerated() where index < controller.tabViewItems.count {
            let tabItem = controller.tabViewItems[index]
            if let hosting = tabItem.viewController as? NSHostingController<AnyView> {
                hosting.rootView = item.view
            }
            tabItem.image = item.image
        }
        let target = items.firstIndex { $0.tab == selection.wrappedValue } ?? 0
        if controller.selectedTabViewItemIndex != target, !coordinator.isUpdatingFromSelection {
            controller.selectedTabViewItemIndex = target
            coordinator.updateWindowTitle(controller)
            coordinator.updatePreferredSize(controller)
        }
        coordinator.updateWindowTitle(controller)
    }

    static func dismantleNSViewController(_ controller: SettingsTabViewController, coordinator: Coordinator) {
        coordinator.stopObserving()
    }

    final class Coordinator: NSObject {
        var parent: SettingsTabHost
        weak var controller: NSTabViewController?
        private var observation: NSKeyValueObservation?
        private var window: NSWindow?
        private var lastHeight: CGFloat = 0
        var isUpdatingFromSelection = false

        init(_ parent: SettingsTabHost) {
            self.parent = parent
        }

        func observeSelection(_ controller: NSTabViewController) {
            observation = controller.observe(\.selectedTabViewItemIndex, options: [.new]) { [weak self] controller, _ in
                guard let self else { return }
                self.isUpdatingFromSelection = true
                let index = controller.selectedTabViewItemIndex
                if let tabItem = controller.tabViewItems[safe: index],
                   let raw = tabItem.identifier as? String,
                   let tab = SettingsTab(rawValue: raw) {
                    self.parent.selection.wrappedValue = tab
                }
                self.updateWindowTitle(controller)
                self.updatePreferredSize(controller)
                DispatchQueue.main.async { self.isUpdatingFromSelection = false }
            }
        }

        func stopObserving() {
            observation?.invalidate()
            observation = nil
        }

        func windowDidAppear(_ window: NSWindow?) {
            self.window = window
            window?.toolbarStyle = .preference
            if let controller = controller {
                updateWindowTitle(controller)
                updatePreferredSize(controller)
            }
        }

        func updateWindowTitle(_ controller: NSTabViewController) {
            let index = controller.selectedTabViewItemIndex
            guard let tabItem = controller.tabViewItems[safe: index] else { return }
            let title = tabItem.label
            if let window = controller.view.window ?? window {
                window.title = title
            }
        }

        func updatePreferredSize(_ controller: NSTabViewController) {
            let index = controller.selectedTabViewItemIndex
            guard let tabItem = controller.tabViewItems[safe: index],
                  let hosting = tabItem.viewController as? NSHostingController<AnyView> else {
                return
            }
            let fitted = hosting.sizeThatFits(in: CGSize(width: 480, height: 2000))
            let height = max(1, ceil(fitted.height))
            controller.preferredContentSize = NSSize(width: 480, height: height)
            if abs(lastHeight - height) > 0.5 {
                lastHeight = height
                let callback = parent.onHeight
                DispatchQueue.main.async {
                    callback(height)
                }
            }
        }
    }
}

final class SettingsTabViewController: NSTabViewController {
    var onAppear: ((NSWindow?) -> Void)?

    override func viewDidAppear() {
        super.viewDidAppear()
        onAppear?(view.window)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
