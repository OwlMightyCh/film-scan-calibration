import CScanCore
import Foundation

/// Whole-roll frame orientation.
///
/// Applied to the raw camera frame: mirror left-right when `mirror`, then
/// rotate clockwise by `turns * 90` degrees. Default: the horizontal flip of
/// the camera frame (film is photographed from its back).
public struct Orientation: Equatable, Hashable, Sendable {
    public let mirror: Bool
    public let turns: Int

    public init(mirror: Bool = true, turns: Int = 0) {
        self.mirror = mirror
        self.turns = ((turns % 4) + 4) % 4
    }

    public static let defaultOrientation = Orientation(mirror: true, turns: 0)

    public func rotateRight() -> Orientation {
        Orientation(mirror: mirror, turns: turns + 1)
    }

    public func rotateLeft() -> Orientation {
        Orientation(mirror: mirror, turns: turns - 1)
    }

    public func flipH() -> Orientation {
        Orientation(mirror: !mirror, turns: -turns)
    }

    public func flipV() -> Orientation {
        Orientation(mirror: !mirror, turns: 2 - turns)
    }

    public var isDefault: Bool { mirror && turns == 0 }

    public var portrait: Bool { turns % 2 == 1 }

    /// Label of the orientation.
    public var label: String {
        switch (mirror, turns) {
        case (true, 0): return "Default"
        case (true, 1): return "90\u{00B0} right"
        case (true, 2): return "180\u{00B0}"
        case (true, 3): return "90\u{00B0} left"
        case (false, 0): return "Flipped horizontally"
        case (false, 1): return "90\u{00B0} left \u{00B7} Flipped"
        case (false, 2): return "Flipped vertically"
        default: return "90\u{00B0} right \u{00B7} Flipped"
        }
    }

    /// (mirror, turns) to do to a frame already in the default orientation.
    public func relative() -> (mirror: Bool, turns: Int) {
        (!mirror, turns)
    }

    public func toRequest() -> JSONObject {
        var out = JSONObject()
        out["mirror"] = .bool(mirror)
        out["turns"] = .int(turns)
        return out
    }

    /// Read a request's orientation; malformed values
    /// raise ValueError with Python's wording.
    public static func fromRequest(_ request: JSONValue) throws -> Orientation {
        guard case .object(let object) = request else {
            throw ServiceError.value("request must be an object")
        }
        if let value = object["orientation"] {
            guard case .object(let data) = value else {
                throw ServiceError.value("orientation must be an object")
            }
            guard let mirrorValue = data["mirror"], let turnsValue = data["turns"] else {
                throw ServiceError.value("orientation needs 'mirror' and 'turns'")
            }
            guard case .bool(let mirror) = mirrorValue else {
                throw ServiceError.value("orientation 'mirror' must be a boolean")
            }
            guard case .int(let turns) = turnsValue else {
                throw ServiceError.value("orientation 'turns' must be an integer")
            }
            return Orientation(mirror: mirror, turns: turns)
        }
        if let rotate = object["rotate"], rotate.isTruthy {
            return Orientation(mirror: true, turns: 2)
        }
        return .defaultOrientation
    }

    /// The values of the C `sc_orientation` struct (mirror 1/0, turns 0...3).
    public var cValues: (mirror: Int32, turns: Int32) {
        (mirror ? 1 : 0, Int32(turns))
    }

    /// The C `sc_orientation` struct passed to ScanCore.
    public var cStruct: sc_orientation {
        sc_orientation(mirror: mirror ? 1 : 0, turns: Int32(turns))
    }
}
