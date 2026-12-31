import Foundation

/// A flow registered in the service context: it owns the `snapshot()` event
/// data for its name, its `refreshSettings()` adopts changed settings and its
/// `shutdown()` is called when the service exits.
public protocol ServiceFlow: AnyObject {
    func snapshot() -> JSONValue
    func refreshSettings()
    func shutdown()
}

public extension ServiceFlow {
    func refreshSettings() {}
}

/// Arguments of one operation call, bound from the request's `args`: an
/// object maps to named arguments, an array to positional ones in the
/// operation's declared `params` order.
///
/// Missing required arguments, unexpected keyword arguments and too many
/// positional arguments raise the same `TypeError` text Python gives.
public final class OpArgs {
    public let errorName: String
    private let provided: [String: JSONValue]

    init(errorName: String, provided: [String: JSONValue]) {
        self.errorName = errorName
        self.provided = provided
    }

    /// The raw value for `name`, including explicit null; nil when absent.
    public func raw(_ name: String) -> JSONValue? {
        provided[name]
    }

    /// The value for `name`, or nil when absent or null (Python's default None).
    public func value(_ name: String) -> JSONValue? {
        guard let item = provided[name], !item.isNull else { return nil }
        return item
    }

    public func has(_ name: String) -> Bool {
        provided[name] != nil
    }

    public func required(_ name: String) throws -> JSONValue {
        guard let item = provided[name] else {
            throw ServiceError.typeError(
                "\(errorName)() missing 1 required positional argument: '\(name)'")
        }
        return item
    }

    private func expectString(_ name: String, _ item: JSONValue) throws -> String {
        guard case .string(let text) = item else {
            throw ServiceError.typeError("\(errorName)(): argument '\(name)' must be a string")
        }
        return text
    }

    private func expectBool(_ name: String, _ item: JSONValue) throws -> Bool {
        guard case .bool(let flag) = item else {
            throw ServiceError.typeError("\(errorName)(): argument '\(name)' must be a bool")
        }
        return flag
    }

    private func expectInt(_ name: String, _ item: JSONValue) throws -> Int {
        guard case .int(let number) = item else {
            throw ServiceError.typeError("\(errorName)(): argument '\(name)' must be an int")
        }
        return number
    }

    private func expectDouble(_ name: String, _ item: JSONValue) throws -> Double {
        guard let number = item.doubleValue else {
            throw ServiceError.typeError("\(errorName)(): argument '\(name)' must be a number")
        }
        return number
    }

    private func expectArray(_ name: String, _ item: JSONValue) throws -> [JSONValue] {
        guard case .array(let items) = item else {
            throw ServiceError.typeError("\(errorName)(): argument '\(name)' must be a list")
        }
        return items
    }

    private func expectObject(_ name: String, _ item: JSONValue) throws -> JSONObject {
        guard case .object(let object) = item else {
            throw ServiceError.typeError("\(errorName)(): argument '\(name)' must be an object")
        }
        return object
    }

    public func string(_ name: String) throws -> String {
        try expectString(name, try required(name))
    }

    public func optionalString(_ name: String) throws -> String? {
        guard let item = value(name) else { return nil }
        return try expectString(name, item)
    }

    public func bool(_ name: String) throws -> Bool {
        try expectBool(name, try required(name))
    }

    public func int(_ name: String) throws -> Int {
        try expectInt(name, try required(name))
    }

    public func double(_ name: String) throws -> Double {
        try expectDouble(name, try required(name))
    }

    public func array(_ name: String) throws -> [JSONValue] {
        try expectArray(name, try required(name))
    }

    public func object(_ name: String) throws -> JSONObject {
        try expectObject(name, try required(name))
    }

}

/// One registered operation.
public final class OpEntry {
    public let name: String
    public let params: [String]
    public let requiredCount: Int
    public let onLoop: Bool
    public let bound: Bool
    public let errorName: String
    let body: (OpArgs) throws -> JSONValue

    init(name: String, params: [String], requiredCount: Int, onLoop: Bool,
         bound: Bool, errorName: String, body: @escaping (OpArgs) throws -> JSONValue) {
        self.name = name
        self.params = params
        self.requiredCount = requiredCount
        self.onLoop = onLoop
        self.bound = bound
        self.errorName = errorName
        self.body = body
    }

    /// Binds `args` (a JSON object, array, null or missing) to the operation's
    /// parameters; throws `TypeError` with Python's wording on a bad binding.
    public func makeArgs(_ rawArgs: JSONValue?) throws -> OpArgs {
        var named: JSONObject?
        var positional: [JSONValue]?
        if let rawArgs = rawArgs, !rawArgs.isNull {
            switch rawArgs {
            case .object(let object):
                named = object
            case .array(let items):
                positional = items
            default:
                break
            }
        } else {
            named = JSONObject()
        }
        // A single object positional
        // argument is unpacked as keyword arguments.
        if bound, let items = positional, items.count == 1, case .object(let object) = items[0] {
            named = object
            positional = nil
        }
        if let named = named {
            for key in named.keys where !params.contains(key) {
                throw ServiceError.typeError(
                    "\(errorName)() got an unexpected keyword argument '\(key)'")
            }
        }
        if let items = positional, items.count > params.count {
            // Every operation is a functools.partial with the
            // context as its first bound argument. With optional parameters
            // Python names the range of accepted counts.
            let implicit = 1
            let takes = params.count + implicit
            let minimum = requiredCount + implicit
            let given = items.count + implicit
            let was = given == 1 ? "was" : "were"
            if minimum != takes {
                throw ServiceError.typeError(
                    "\(errorName)() takes from \(minimum) to \(takes) positional arguments but \(given) \(was) given")
            }
            let noun = takes == 1 ? "argument" : "arguments"
            throw ServiceError.typeError(
                "\(errorName)() takes \(takes) positional \(noun) but \(given) \(was) given")
        }
        var provided: [String: JSONValue] = [:]
        if let named = named {
            for (key, value) in named.pairs {
                provided[key] = value
            }
        }
        if let items = positional {
            for (index, value) in items.enumerated() {
                provided[params[index]] = value
            }
        }
        var missing: [String] = []
        if requiredCount > 0 {
            for index in 0..<min(requiredCount, params.count) {
                let name = params[index]
                if provided[name] == nil {
                    missing.append(name)
                }
            }
        }
        if !missing.isEmpty {
            let noun = missing.count == 1 ? "argument" : "arguments"
            throw ServiceError.typeError(
                "\(errorName)() missing \(missing.count) required positional \(noun): "
                    + OpEntry.formatNames(missing))
        }
        return OpArgs(errorName: errorName, provided: provided)
    }

    static func formatNames(_ names: [String]) -> String {
        let quoted = names.map { "'\($0)'" }
        if quoted.count == 1 { return quoted[0] }
        if quoted.count == 2 { return quoted[0] + " and " + quoted[1] }
        return quoted.dropLast().joined(separator: ", ") + ", and " + quoted.last!
    }
}

/// Shared service context: loop, settings, cache folder, flows and registered
/// operations.
public final class Context: @unchecked Sendable {
    public let loop: Loop
    public let settings: Settings
    public let cacheDir: String
    private var flowOrder: [String] = []
    private var flowMap: [String: ServiceFlow] = [:]
    private var opMap: [String: OpEntry] = [:]

    public init(loop: Loop, settings: Settings? = nil, cacheDir: String? = nil) {
        self.loop = loop
        self.settings = settings ?? Settings()
        let directory: String
        if let cacheDir = cacheDir {
            directory = cacheDir
        } else {
            directory = Context.makeTemporaryCacheDir()
        }
        self.cacheDir = (try? Images.setCacheDir(directory)) ?? directory
    }

    /// A temporary cache folder named with the "filmscan-service-" prefix.
    private static func makeTemporaryCacheDir() -> String {
        let base = ProcessInfo.processInfo.environment["TMPDIR"]
            ?? FileManager.default.temporaryDirectory.path
        let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
        for _ in 0..<50 {
            let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "")
                .prefix(8).lowercased()
            let candidate = trimmed + "/filmscan-service-" + suffix
            if mkdir(candidate, 0o700) == 0 {
                return candidate
            }
            if errno != EEXIST { break }
        }
        return trimmed + "/filmscan-service-\(getpid())"
    }

    public var flows: [String: ServiceFlow] { flowMap }
    public var flowNames: [String] { flowOrder }
    public var ops: [String: OpEntry] { opMap }

    public func flow(_ name: String) -> ServiceFlow? {
        flowMap[name]
    }

    public func registerFlow(_ name: String, _ flow: ServiceFlow) {
        if flowMap[name] == nil {
            flowOrder.append(name)
        }
        flowMap[name] = flow
    }

    public func lookupOp(_ name: String) -> OpEntry? {
        opMap[name]
    }

    /// Registers an operation whose body returns a JSON value. `params` lists
    /// the argument names in Python signature order (for positional calls);
    /// the first `required` of them must be present. `errorName` is the Python
    /// function name used in `TypeError` text.
    public func register(
        _ opName: String,
        params: [String] = [],
        required: Int? = nil,
        onLoop: Bool = true,
        bound: Bool = false,
        errorName: String? = nil,
        _ body: @escaping (OpArgs) throws -> JSONValue
    ) {
        opMap[opName] = OpEntry(
            name: opName,
            params: params,
            requiredCount: required ?? params.count,
            onLoop: onLoop,
            bound: bound,
            errorName: errorName ?? opName,
            body: body)
    }

    /// Marks every registered flow dirty.
    public func publishAll() {
        for name in flowOrder {
            loop.publish(name)
        }
    }
}
