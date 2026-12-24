import FilmScanCore
import SwiftUI

/// Screen 00: first-run Scanning setup (camera and scan light).
public struct FirstRunView: View {
    @Environment(\.theme) private var theme
    private let state: AppState
    private let settings: SettingsStore
    private let logLines: [String]
    private let cameraLabels: [String: String]
    private let send: (String, [String: JSONValue]) -> Void
    @State private var selectedCamera: String
    @State private var selectedLight: String
    @State private var logOpen = false

    public init(
        state: AppState,
        settings: SettingsStore,
        logLines: [String] = [],
        cameraLabels: [String: String] = [:],
        send: @escaping (String, [String: JSONValue]) -> Void
    ) {
        self.state = state
        self.settings = settings
        self.logLines = logLines
        self.cameraLabels = cameraLabels
        self.send = send
        _selectedCamera = State(initialValue: state.firstRun.camera ?? "")
        _selectedLight = State(initialValue: state.firstRun.scanLight ?? "")
    }

    private var model: FirstRunModel { state.firstRun }

    private var labels: [String: String] {
        var merged = model.cameraLabels
        merged.merge(cameraLabels) { _, shell in shell }
        if let camera = model.camera, let label = model.cameraLabel, !label.isEmpty {
            merged[camera] = label
        }
        return merged
    }

    private var lightOptions: [ScanLightOption] {
        if !model.lights.isEmpty { return model.lights }
        return [
            ScanLightOption(label: "CuteNew RGB Pro Light Source", value: "cutenew_rgb_pro"),
            ScanLightOption(label: "Other light source", value: "other"),
        ]
    }

    private var ready: Bool {
        !selectedCamera.isEmpty && !selectedLight.isEmpty
    }

    public var body: some View {
        let model = self.model
        VStack(spacing: 0) {
            WorkbenchSurfaceView {
                StartEmptyPanelView(width: 480, padding: 28) {
                    VStack(spacing: 10) {
                        AppIconView(size: 44)
                            .frame(maxWidth: .infinity, alignment: .center)
                        Text(model.heading)
                            .font(theme.font(.sizeTitle, weight: .semibold))
                            .foregroundStyle(theme.color("text_primary"))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, alignment: .center)
                        Text(model.scope)
                            .font(theme.font(.sizeSm))
                            .foregroundStyle(theme.color("text_secondary"))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, alignment: .center)

                        HairlineDivider()
                            .padding(.vertical, 4)

                        FormRowView("Camera", labelWidth: 76) {
                            Picker("Scan camera", selection: $selectedCamera) {
                                Text(model.cameraPlaceholder).tag("")
                                ForEach(model.cameras, id: \.self) { key in
                                    Text(CameraLabels.label(for: key, labels: labels)).tag(key)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .accessibilityLabel(Text("Scan camera"))
                        }

                        FormRowView("Scan light", labelWidth: 76) {
                            Picker("Scan light", selection: $selectedLight) {
                                Text(model.lightPlaceholder).tag("")
                                ForEach(lightOptions, id: \.value) { option in
                                    Text(option.label).tag(option.value)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .help(model.scanLightTooltip)
                            .accessibilityLabel(Text("Scan light"))
                        }

                        if selectedLight == "other" {
                            Text(model.lightNote)
                                .font(theme.font(.sizeXs))
                                .foregroundStyle(theme.color("text_muted"))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        if !ready {
                            Text(model.blocker)
                                .font(theme.font(.sizeXs))
                                .foregroundStyle(theme.color("text_muted"))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        Color.clear.frame(height: 10)

                        HStack(spacing: theme.space("space_2")) {
                            Spacer(minLength: 0)
                            Button {
                                send("app.skip_first_run", [:])
                            } label: {
                                Text(model.skipLabel)
                                    .font(theme.font(.sizeBase, weight: .medium))
                            }
                            .buttonStyle(FilmScanSecondaryButtonStyle(theme: theme, height: 32))
                            .accessibilityLabel(Text("Skip scanning setup"))

                            Button {
                                submit()
                            } label: {
                                Text(model.continueLabel)
                                    .font(theme.font(.sizeBase, weight: .medium))
                            }
                            .buttonStyle(FilmScanPrimaryButtonStyle(theme: theme, height: 32))
                            .disabled(!ready)
                            .accessibilityLabel(Text("Continue"))
                        }
                    }
                }
            }
            if LogDrawerRules.showsStrip(hasBottomBar: true, isOpen: logOpen) {
                LogDrawerView(lines: logLines, isOpen: $logOpen, title: "Job log")
            }
            BottomCanvasBarView {
                BottomBarLogButton(isOpen: logOpen) { logOpen.toggle() }
            } trailing: {
                BottomBarHint(model.footer)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanPrimaryAction)) { _ in
            if ready { submit() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .filmScanToggleJobLog)) { _ in
            logOpen.toggle()
        }
    }

    private func submit() {
        guard ready else { return }
        send("app.submit_first_run", [
            "camera": .string(selectedCamera),
            "scan_light": .string(selectedLight),
        ])
    }
}
