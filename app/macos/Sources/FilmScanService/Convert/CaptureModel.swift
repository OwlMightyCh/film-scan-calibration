import CScanCore
import Foundation

/// One menu entry of CaptureModel.menuSpec.
public struct ConvertMenuEntry: Equatable, Sendable {
    public let action: String
    public let label: String
    public let checked: Bool
    public let enabled: Bool
    public let tooltip: String

    public init(action: String, label: String, checked: Bool, enabled: Bool,
                tooltip: String) {
        self.action = action
        self.label = label
        self.checked = checked
        self.enabled = enabled
        self.tooltip = tooltip
    }

    public func toJSON() -> JSONObject {
        var out = JSONObject()
        out["action"] = .string(action)
        out["label"] = .string(label)
        out["checked"] = .bool(checked)
        out["enabled"] = .bool(enabled)
        out["tooltip"] = .string(tooltip)
        return out
    }
}

/// An operation key argument as Python sees it in dict lookups and `==`
/// comparisons: nil/None, a string, another hashable value (bool, number) or
/// an unhashable list/dict.
public enum KeyArg: Equatable, Sendable {
    case none
    case string(String)
    case hashableNonString
    case list
    case dict

    public init(_ value: JSONValue?) {
        guard let value = value else {
            self = .none
            return
        }
        switch value {
        case .null: self = .none
        case .string(let text): self = .string(text)
        case .array: self = .list
        case .object: self = .dict
        case .bool, .int, .double: self = .hashableNonString
        }
    }

    /// Python key == string-or-None.
    func equals(_ string: String?) -> Bool {
        if let string = string {
            if case .string(let key) = self { return key == string }
            return false
        }
        if case .none = self { return true }
        return false
    }

    /// The dictionary key when it can name a stored key (nil for absent
    /// values); raises TypeError for an unhashable list or dict.
    func storedKey() throws -> String? {
        switch self {
        case .none, .hashableNonString:
            return nil
        case .string(let text):
            return text
        case .list:
            throw ServiceError.typeError("unhashable type: 'list'")
        case .dict:
            throw ServiceError.typeError("unhashable type: 'dict'")
        }
    }
}

/// One capture model for the capture sets: flat, D-min, D-max and the guard.
///
/// A reference type, like the Python class: the flow mutates `mode`, `flat`
/// and the role keys directly, and every key is the first file path of a set.
public final class CaptureModel {
    public var mode: String
    public var order: [String]
    public var filesByKey: [String: [String]]
    public var flat: String?
    public var dmin: String?
    public var dmax: String?
    public var onChanged: (() -> Void)?

    public init(onChanged: (() -> Void)? = nil) {
        self.onChanged = onChanged
        mode = "pixelshift"
        order = []
        filesByKey = [:]
        flat = nil
        dmin = nil
        dmax = nil
    }

    func changed() {
        onChanged?()
    }

    public var longSet: Bool {
        mode == "pixelshift_long"
    }

    public func clear() {
        order = []
        filesByKey = [:]
        flat = nil
        dmin = nil
        dmax = nil
    }

    /// A Preflight always
    /// carries its sets, so the frames/flats fallback does not apply.
    static func setsFromPreflight(_ preflight: Preflight) -> [CaptureSet] {
        preflight.sets
    }

    public func applyPreflight(_ preflight: Preflight?, keepRoles: Bool = true) {
        let oldDmin = dmin
        let oldDmax = dmax
        guard let preflight = preflight else {
            clear()
            return
        }
        var newOrder: [String] = []
        var newFiles: [String: [String]] = [:]
        var flatKey: String?
        for item in CaptureModel.setsFromPreflight(preflight) {
            let files = item.files
            if files.isEmpty { continue }
            let key = files[0]
            if newFiles[key] != nil { continue }
            newOrder.append(key)
            newFiles[key] = files
            if item.flat { flatKey = key }
        }
        order = newOrder
        filesByKey = newFiles
        flat = flatKey
        if keepRoles {
            if let old = oldDmin, newFiles[old] != nil, old != flatKey {
                dmin = old
            } else {
                dmin = keyForFrame(1)
            }
            if let old = oldDmax, newFiles[old] != nil, old != flatKey {
                dmax = old
            } else {
                dmax = nil
            }
        } else {
            dmin = keyForFrame(1)
            dmax = nil
        }
    }

    public func files(_ key: String?) -> [String] {
        guard let key = key else { return [] }
        return filesByKey[key] ?? []
    }

    public func frameKeys() -> [String] {
        order.filter { $0 != flat }
    }

    public func frameCount() -> Int {
        frameKeys().count
    }

    /// Key for a frame (Python int() coercion).
    public func keyForFrame(_ number: JSONValue?) -> String? {
        guard let value = ConvertText.int(number) else { return nil }
        return keyForFrame(value)
    }

    public func keyForFrame(_ number: Int?) -> String? {
        guard let number = number else { return nil }
        let keys = frameKeys()
        guard number >= 1, number <= keys.count else { return nil }
        return keys[number - 1]
    }

    public func frameNumber(_ key: String?) -> Int? {
        guard let key = key, key != flat else { return nil }
        let keys = frameKeys()
        guard let index = keys.firstIndex(of: key) else { return nil }
        return index + 1
    }

    public func isLast(_ key: String?) -> Bool {
        guard let last = order.last else { return false }
        return last == key
    }

    public func flatFiles() -> [String]? {
        guard let flat = flat, let files = filesByKey[flat], !files.isEmpty else {
            return nil
        }
        return files
    }

    public func flatsValue() -> [String]? {
        flatFiles()
    }

    public func flatLabel(_ key: String? = nil) -> String {
        let target = key ?? flat
        guard let target = target, filesByKey[target] != nil else { return "" }
        var text = ConvertText.span(files(target))
        if isLast(target) {
            text += " (last)"
        }
        return text
    }

    public func flatStem(_ key: String? = nil) -> String {
        let target = key ?? flat
        let files = files(target)
        guard let first = files.first else { return "" }
        return PyPath.stem(first)
    }

    public func badge(_ key: String?) -> String? {
        let keyArg = KeyArg(key.map { JSONValue.string($0) } ?? JSONValue.null)
        if keyArg.equals(flat) { return "Flat" }
        var roles: [String] = []
        if keyArg.equals(dmin) { roles.append("D-min") }
        if keyArg.equals(dmax) { roles.append("D-max") }
        return roles.isEmpty ? nil : roles.joined(separator: " \u{00B7} ")
    }

    private func hasKey(_ key: KeyArg) throws -> Bool {
        guard let stored = try key.storedKey() else { return false }
        return filesByKey[stored] != nil
    }

    private func keyCount(_ key: KeyArg) throws -> Int {
        guard let stored = try key.storedKey() else { return 0 }
        return filesByKey[stored]?.count ?? 0
    }

    public func canDmin(_ key: KeyArg) throws -> Bool {
        guard try hasKey(key) else { return false }
        return !key.equals(flat)
    }

    public func canDmax(_ key: KeyArg) throws -> Bool {
        guard try hasKey(key) else { return false }
        return !key.equals(flat)
    }

    public func canBeFlat(_ key: KeyArg) throws -> Bool {
        guard try hasKey(key) else { return false }
        if key.equals(flat) { return true }
        if key.equals(dmin) || key.equals(dmax) { return false }
        let count = try keyCount(key)
        if count != 3 { return false }
        if longSet {
            guard case .string(let text) = key else { return false }
            if !(isLast(text) && count == 3) { return false }
        }
        return true
    }

    public func flattenReason(_ key: KeyArg) throws -> String {
        if key.equals(dmin) || key.equals(dmax) {
            return "In use as D-min or D-max"
        }
        if longSet {
            var isLastKey = false
            if case .string(let text) = key {
                isLastKey = isLast(text)
            }
            let count = try keyCount(key)
            if !(isLastKey && count == 3) {
                return "Only the left-over set of three can be the flat"
            }
        }
        return "In use as D-min or D-max"
    }

    public func menuSpec(_ key: KeyArg) throws -> [ConvertMenuEntry] {
        let isNone = key == .none
        let flatTooltip = (!isNone && key.equals(flat)) ? "In use as the flat" : ""
        var dminEnabled = false
        var dmaxEnabled = false
        var flatEnabled = false
        var flatTooltipEntry = ""
        if !isNone {
            dminEnabled = try canDmin(key)
            dmaxEnabled = try canDmax(key)
            flatEnabled = try canBeFlat(key)
            if !flatEnabled {
                flatTooltipEntry = try flattenReason(key)
            }
        }
        return [
            ConvertMenuEntry(action: "dmin", label: "Use as D-min",
                             checked: !isNone && key.equals(dmin),
                             enabled: dminEnabled, tooltip: flatTooltip),
            ConvertMenuEntry(action: "dmax", label: "Use as D-max",
                             checked: !isNone && key.equals(dmax),
                             enabled: dmaxEnabled, tooltip: flatTooltip),
            ConvertMenuEntry(action: "separator", label: "", checked: false,
                             enabled: false, tooltip: ""),
            ConvertMenuEntry(action: "flat", label: "Use as flat",
                             checked: !isNone && key.equals(flat),
                             enabled: flatEnabled,
                             tooltip: flatTooltipEntry),
        ]
    }

    public func setDmin(_ key: KeyArg) throws -> Bool {
        if !(try canDmin(key)) || key.equals(dmin) { return false }
        if case .string(let text) = key {
            dmin = text
        } else {
            return false
        }
        changed()
        return true
    }

    public func setDmax(_ key: KeyArg) throws -> Bool {
        if key == .none {
            if dmax == nil { return false }
            dmax = nil
            changed()
            return true
        }
        if !(try canDmax(key)) || key.equals(dmax) { return false }
        if case .string(let text) = key {
            dmax = text
        } else {
            return false
        }
        changed()
        return true
    }

    public func toggleDmax(_ key: KeyArg) throws -> Bool {
        if key != .none && key.equals(dmax) {
            dmax = nil
            changed()
            return true
        }
        return try setDmax(key)
    }

    public func setFlat(_ key: KeyArg) throws -> Bool {
        if key.equals(flat) { return false }
        if key == .none {
            flat = nil
            changed()
            return true
        }
        if !(try canBeFlat(key)) { return false }
        if case .string(let text) = key {
            flat = text
        } else {
            return false
        }
        changed()
        return true
    }

    public func toggleFlat(_ key: KeyArg) throws -> Bool {
        if key != .none && key.equals(flat) {
            return try setFlat(.none)
        }
        return try setFlat(key)
    }

}
