import Foundation

/// One JSON value for the wire, snapshots, settings and stored records.
///
/// Unlike `FilmScanCore.JSONValue` it keeps integers and doubles apart and
/// keeps object keys in insertion order, both of which the wire and the
/// settings file depend on.
public enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object(JSONObject)
}

/// An ordered JSON object: setting an existing key keeps its position.
public struct JSONObject: Equatable, Sendable {
    private var order: [String]
    private var storage: [String: JSONValue]

    public init() {
        order = []
        storage = [:]
    }

    public init(_ pairs: [(String, JSONValue)]) {
        order = []
        storage = [:]
        for (key, value) in pairs {
            self[key] = value
        }
    }

    public var keys: [String] { order }
    public var count: Int { order.count }
    public var isEmpty: Bool { order.isEmpty }
    public var pairs: [(String, JSONValue)] { order.map { ($0, storage[$0]!) } }

    /// Visits keys in insertion order without building a pairs array; `isLast`
    /// is true for the final pair.
    func forEachPair(_ body: (String, JSONValue, Bool) throws -> Void) rethrows {
        let count = order.count
        for index in 0..<count {
            let key = order[index]
            try body(key, storage[key]!, index + 1 == count)
        }
    }

    public subscript(key: String) -> JSONValue? {
        get { storage[key] }
        set {
            if let value = newValue {
                if storage[key] == nil {
                    order.append(key)
                }
                storage[key] = value
            } else if storage.removeValue(forKey: key) != nil {
                order.removeAll { $0 == key }
            }
        }
    }

    public mutating func set(_ key: String, _ value: JSONValue) {
        self[key] = value
    }

    public mutating func setIfPresent(_ key: String, _ value: JSONValue?) {
        if let value = value {
            self[key] = value
        }
    }

    public mutating func remove(_ key: String) {
        self[key] = nil
    }

    /// Updates existing keys in place and appends new ones, like `dict.update`.
    public mutating func merge(_ other: JSONObject) {
        for key in other.order {
            self[key] = other.storage[key]!
        }
    }

    public func merging(_ other: JSONObject) -> JSONObject {
        var copy = self
        copy.merge(other)
        return copy
    }

    public func contains(_ key: String) -> Bool {
        storage[key] != nil
    }
}

extension JSONObject: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self.init(elements)
    }
}

extension JSONValue: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(JSONObject(elements))
    }
}

extension JSONValue: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: JSONValue...) {
        self = .array(elements)
    }
}

extension JSONValue: ExpressibleByNilLiteral {
    public init(nilLiteral: ()) { self = .null }
}

extension JSONValue: ExpressibleByBooleanLiteral {
    public init(booleanLiteral value: Bool) { self = .bool(value) }
}

extension JSONValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int) { self = .int(value) }
}

extension JSONValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) { self = .double(value) }
}

extension JSONValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
}

extension JSONValue {
    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    /// The integer when the value is a JSON integer (a double is not one).
    public var intValue: Int? {
        if case .int(let value) = self { return value }
        return nil
    }

    /// The floating-point value; an integer converts to a double.
    public var doubleValue: Double? {
        switch self {
        case .double(let value): return value
        case .int(let value): return Double(value)
        default: return nil
        }
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var objectValue: JSONObject? {
        if case .object(let value) = self { return value }
        return nil
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let value) = self { return value[key] }
        return nil
    }

    public subscript(index: Int) -> JSONValue? {
        if case .array(let value) = self, value.indices.contains(index) {
            return value[index]
        }
        return nil
    }

    /// Python truthiness: null, false, zero, empty string, array and object are false.
    public var isTruthy: Bool {
        switch self {
        case .null: return false
        case .bool(let value): return value
        case .int(let value): return value != 0
        case .double(let value): return value != 0
        case .string(let value): return !value.isEmpty
        case .array(let value): return !value.isEmpty
        case .object(let value): return !value.isEmpty
        }
    }

    public static func stringOrNull(_ value: String?) -> JSONValue {
        value.map { .string($0) } ?? .null
    }

    public static func intOrNull(_ value: Int?) -> JSONValue {
        value.map { .int($0) } ?? .null
    }

    public static func doubleOrNull(_ value: Double?) -> JSONValue {
        value.map { .double($0) } ?? .null
    }

    public static func boolOrNull(_ value: Bool?) -> JSONValue {
        value.map { .bool($0) } ?? .null
    }
}

/// Python `str(value)`, for converting an argument to text.
public func pythonString(_ value: JSONValue) -> String {
    switch value {
    case .null: return "None"
    case .bool(let flag): return flag ? "True" : "False"
    case .int(let number): return String(number)
    case .double(let number): return String(number)
    case .string(let text): return text
    case .array, .object: return pythonRepr(value)
    }
}

private func pythonRepr(_ value: JSONValue) -> String {
    switch value {
    case .null: return "None"
    case .bool(let flag): return flag ? "True" : "False"
    case .int(let number): return String(number)
    case .double(let number): return String(number)
    case .string(let text):
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
        return "'\(escaped)'"
    case .array(let items):
        return "[" + items.map(pythonRepr).joined(separator: ", ") + "]"
    case .object(let object):
        let body = object.pairs.map { "\(pythonRepr(.string($0.0))): \(pythonRepr($0.1))" }
        return "{" + body.joined(separator: ", ") + "}"
    }
}
