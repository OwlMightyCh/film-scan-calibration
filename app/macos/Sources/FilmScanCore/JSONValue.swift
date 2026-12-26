import Foundation

/// A JSON value as sent over the service wire protocol.
public enum JSONValue: Codable, Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .number(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let values) = self {
            return values[key]
        }
        return nil
    }

    public subscript(index: Int) -> JSONValue? {
        if case .array(let values) = self, values.indices.contains(index) {
            return values[index]
        }
        return nil
    }

    public var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var bool: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var double: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    public var int: Int? {
        guard case .number(let value) = self, let exact = Int(exactly: value) else {
            return nil
        }
        return exact
    }

    public var array: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var object: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }
}

/// An image published by the service: an absolute PNG path and its pixel size.
public struct ImageRef: Codable, Equatable, Hashable, Sendable {
    public let png: String
    public let w: Int
    public let h: Int

    public init(png: String, w: Int, h: Int) {
        self.png = png
        self.w = w
        self.h = h
    }

    public init?(json: JSONValue) {
        guard let png = json["png"]?.string,
              let w = json["w"]?.int,
              let h = json["h"]?.int else {
            return nil
        }
        self.init(png: png, w: w, h: h)
    }

    public var json: JSONValue {
        .object([
            "png": .string(png),
            "w": .number(Double(w)),
            "h": .number(Double(h)),
        ])
    }
}
