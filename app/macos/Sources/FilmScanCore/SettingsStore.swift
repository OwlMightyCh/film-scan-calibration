import Foundation

/// Typed accessors over the service's `settings.json` values (`store.settings`).
/// Setters send the `settings.set` op so the service applies and persists them.
@MainActor
public struct SettingsStore {
    private let valuesProvider: () -> JSONValue
    private let sendHandler: (String, [String: JSONValue]) -> Void

    public init(
        values: JSONValue,
        send: @escaping (String, [String: JSONValue]) -> Void = { _, _ in }
    ) {
        self.valuesProvider = { values }
        self.sendHandler = send
    }

    public init(store: AppStore) {
        self.valuesProvider = { store.settings }
        self.sendHandler = { op, args in store.send(op, args) }
    }

    public var values: JSONValue { valuesProvider() }

    // MARK: - Accessors

    public var library: String {
        values["library"]?.string ?? "~/Pictures/Linear scan"
    }

    public var appearance: String {
        let value = values["appearance"]?.string ?? "system"
        return ["system", "light", "dark"].contains(value) ? value : "system"
    }

    public var historyEnabled: Bool {
        values["history_enabled"]?.bool ?? true
    }

    public var workers: Int? {
        guard let value = values["workers"]?.int, (1...4).contains(value) else { return nil }
        return value
    }

    public var skipCleanReview: Bool {
        values["skip_clean_review"]?.bool ?? true
    }

    public var camera: String? {
        guard let value = values["camera"]?.string, !value.isEmpty else { return nil }
        return value
    }

    public var scanLight: String? {
        guard let value = values["scan_light"]?.string,
              ["cutenew_rgb_pro", "other"].contains(value) else { return nil }
        return value
    }

    public var setupCompleted: Bool {
        values["setup_completed"]?.bool ?? false
    }

    public var inspectorWidth: Double? {
        guard let value = values["inspector_width"]?.double, (280...420).contains(value) else {
            return nil
        }
        return value
    }

    public var lastScanFolder: String? {
        guard let value = values["last_scan_folder"]?.string, !value.isEmpty else { return nil }
        return value
    }

    public var recentRolls: [JSONValue] {
        values["recent_rolls"]?.array ?? []
    }

    public var notificationPrompted: Bool {
        values["notification_prompted"]?.bool ?? false
    }

    public var hasHistory: Bool {
        !recentRolls.isEmpty || lastScanFolder != nil
    }

    // MARK: - Setters

    private func set(_ patch: [String: JSONValue]) {
        sendHandler("settings.set", ["values": .object(patch)])
    }

    public func setLibrary(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        set(["library": .string(trimmed)])
    }

    public func setAppearance(_ value: String) {
        guard ["system", "light", "dark"].contains(value) else { return }
        set(["appearance": .string(value)])
    }

    public func setHistoryEnabled(_ enabled: Bool) {
        set(["history_enabled": .bool(enabled)])
    }

    public func setWorkers(_ count: Int) {
        guard (1...4).contains(count) else { return }
        set(["workers": .number(Double(count))])
    }

    public func setSkipCleanReview(_ skip: Bool) {
        set(["skip_clean_review": .bool(skip)])
    }

    public func setCamera(_ name: String) {
        guard !name.isEmpty else { return }
        set(["camera": .string(name)])
    }

    public func setScanLight(_ value: String) {
        guard ["cutenew_rgb_pro", "other"].contains(value) else { return }
        set(["scan_light": .string(value)])
    }

    public func setSetupCompleted(_ completed: Bool) {
        set(["setup_completed": .bool(completed)])
    }

    public func setInspectorWidth(_ width: Int) {
        let clamped = max(280, min(420, width))
        set(["inspector_width": .number(Double(clamped))])
    }

    public func setNotificationPrompted(_ prompted: Bool) {
        set(["notification_prompted": .bool(prompted)])
    }

    public func clearHistory() {
        sendHandler("settings.clear_history", [:])
    }
}
