import Foundation

/// Python value semantics the report reader and the results model depend on:
/// dict.get/AttributeError wording, the `in` test, str(), int(), float() and
/// the "%%.Nf" / "%%.Ng" formats.
enum PythonValue {
    static func typeName(_ value: JSONValue) -> String {
        switch value {
        case .null: return "NoneType"
        case .bool: return "bool"
        case .int: return "int"
        case .double: return "float"
        case .string: return "str"
        case .array: return "list"
        case .object: return "dict"
        }
    }

    static func keyError(_ key: String) -> ServiceError {
        ServiceError("KeyError", PyText.pythonReprString(key))
    }

    static func attributeError(_ value: JSONValue, _ attribute: String) -> ServiceError {
        ServiceError(
            "AttributeError",
            "'\(typeName(value))' object has no attribute '\(attribute)'")
    }

    /// dict.get(key, default) on a JSON value that must be an object.
    static func get(
        _ container: JSONValue, _ key: String, _ defaultValue: JSONValue = .null
    ) throws -> JSONValue {
        guard case .object(let object) = container else {
            throw attributeError(container, "get")
        }
        return object[key] ?? defaultValue
    }

    /// object.get(key, default) on a known dict.
    static func get(_ object: JSONObject, _ key: String, _ defaultValue: JSONValue = .null) -> JSONValue {
        object[key] ?? defaultValue
    }

    /// `needle in container` for a string needle.
    static func contains(_ needle: String, _ container: JSONValue) throws -> Bool {
        switch container {
        case .object(let object):
            return object.contains(needle)
        case .array(let items):
            return items.contains(.string(needle))
        case .string(let text):
            return text.contains(needle)
        default:
            throw ServiceError.typeError(
                "argument of type '\(typeName(container))' is not iterable")
        }
    }

    static func truthy(_ value: JSONValue?) -> Bool {
        guard let value else { return false }
        return value.isTruthy
    }

    static func str(_ value: JSONValue?) -> String {
        guard let value else { return "None" }
        return pythonString(value)
    }

    /// str(x or fallback): Python's `or` keeps the left operand when truthy.
    static func strOr(_ value: JSONValue?, _ fallback: String = "") -> String {
        guard let value, value.isTruthy else { return fallback }
        return pythonString(value)
    }

    /// list(value or []): a string iterates its characters, a dict its keys.
    static func list(_ value: JSONValue) throws -> [JSONValue] {
        switch value {
        case .array(let items): return items
        case .string(let text): return text.unicodeScalars.map { .string(String($0)) }
        case .object(let object): return object.keys.map { .string($0) }
        default:
            throw ServiceError.typeError("'\(typeName(value))' object is not iterable")
        }
    }

    /// list(x or []).
    static func listOrEmpty(_ value: JSONValue?) throws -> [JSONValue] {
        guard let value, value.isTruthy else { return [] }
        return try list(value)
    }

    /// dict(value): a mapping copy, or pairs from an iterable of pairs.
    static func dict(_ value: JSONValue) throws -> JSONObject {
        switch value {
        case .object(let object):
            return object
        case .array(let items):
            var out = JSONObject()
            for (index, item) in items.enumerated() {
                guard case .array(let pair) = item else {
                    throw ServiceError.typeError(
                        "cannot convert dictionary update sequence element #\(index) to a sequence")
                }
                guard pair.count == 2 else {
                    throw ServiceError.value(
                        "dictionary update sequence element #\(index) has length \(pair.count); 2 is required")
                }
                guard case .string(let key) = pair[0] else {
                    throw ServiceError.typeError(
                        "cannot convert dictionary update sequence element #\(index) to a sequence")
                }
                out[key] = pair[1]
            }
            return out
        case .string:
            throw ServiceError.value(
                "dictionary update sequence element #0 has length 1; 2 is required")
        default:
            throw ServiceError.typeError("'\(typeName(value))' object is not iterable")
        }
    }

    /// float(value): int, double, bool and numeric strings; ValueError or
    /// TypeError where Python raises.
    static func float(_ value: JSONValue) throws -> Double {
        switch value {
        case .bool(let flag):
            return flag ? 1.0 : 0.0
        case .int(let number):
            return Double(number)
        case .double(let number):
            return number
        case .string(let text):
            guard let parsed = PyText.parseFloatString(text) else {
                throw ServiceError.value("could not convert string to float: \(PyText.pythonReprString(text))")
            }
            return parsed
        case .null:
            throw ServiceError.typeError("float() argument must be a string or a real number, not 'NoneType'")
        case .array:
            throw ServiceError.typeError(
                "float() argument must be a string or a real number, not 'list'")
        case .object:
            throw ServiceError.typeError(
                "float() argument must be a string or a real number, not 'dict'")
        }
    }

    /// float(value) with TypeError/ValueError caught as nil.
    static func floatOrNil(_ value: JSONValue?) -> Double? {
        guard let value else { return nil }
        return try? float(value)
    }

    /// int(value): a faithful subset of Python int() for report values.
    static func int(_ value: JSONValue) throws -> Int {
        switch value {
        case .bool(let flag):
            return flag ? 1 : 0
        case .int(let number):
            return number
        case .double(let number):
            if number.isNaN {
                throw ServiceError.value("cannot convert float NaN to integer")
            }
            if number.isInfinite {
                throw ServiceError("OverflowError", "cannot convert float infinity to integer")
            }
            let truncated = number.rounded(.towardZero)
            if truncated >= 9.2e18 { return Int.max }
            if truncated <= -9.2e18 { return Int.min }
            return Int(truncated)
        case .string(let text):
            return try parseInt(text)
        default:
            throw ServiceError.typeError(
                "int() argument must be a string, a bytes-like object or a real number, not '\(typeName(value))'")
        }
    }

    /// int(value) with any exception caught as nil.
    static func intOrNil(_ value: JSONValue?) -> Int? {
        guard let value else { return nil }
        return try? int(value)
    }

    /// Python int(text, 10) as an optional: nil where Python raises ValueError.
    /// Magnitudes outside Int saturate like an arbitrary-precision int would
    /// only matter for range tests.
    static func parsePythonInt(_ text: String) -> Int? {
        switch PyConvert.parseInt(text) {
        case .value(let number): return number
        case .invalid: return nil
        case .overflow: return PyText.strip(text).hasPrefix("-") ? Int.min : Int.max
        }
    }

    /// int(text, 10) for a string, ValueError text as Python writes it.
    static func parseInt(_ text: String) throws -> Int {
        guard let parsed = parsePythonInt(text) else {
            throw ServiceError.value(
                "invalid literal for int() with base 10: \(PyText.pythonReprString(text))")
        }
        return parsed
    }

    /// `("%%.%df" % n) % x` through libc's printf (matches Python's rounding).
    static func formatFixed(_ value: Double, _ digits: Int) -> String {
        var buffer = [CChar](repeating: 0, count: 512)
        let format = "%.\(digits)f"
        format.withCString { fmt in
            withVaList([value]) { arguments in
                _ = vsnprintf(&buffer, buffer.count, fmt, arguments)
            }
        }
        return String(cString: buffer)
    }

    /// Python f"{number:.3g}".
    static func formatGeneral(_ value: Double, _ precision: Int) -> String {
        var buffer = [CChar](repeating: 0, count: 512)
        let format = "%.\(precision)g"
        format.withCString { fmt in
            withVaList([value]) { arguments in
                _ = vsnprintf(&buffer, buffer.count, fmt, arguments)
            }
        }
        return String(cString: buffer)
    }

    /// Python round(x) (half to even).
    static func round(_ value: Double) -> Double {
        value.rounded(.toNearestOrEven)
    }

    /// Python round(x) as an Int (half to even), saturated outside Int.
    static func roundInt(_ value: Double) -> Int {
        let rounded = value.rounded(.toNearestOrEven)
        if rounded >= 9.2e18 { return Int.max }
        if rounded <= -9.2e18 { return Int.min }
        return Int(rounded)
    }

    /// colorchecker_calibration.py:fval for a control's fields; nil where
    /// Python raises.
    static func fval(
        ids: [String], labels: [String], type: String, step: Double?,
        value: JSONValue?
    ) -> String? {
        if !ids.isEmpty || type == "DCTLUI_COMBO_BOX" {
            guard let raw = value, let index = try? int(raw) else { return nil }
            var position = index
            if position < 0 { position += labels.count }
            guard position >= 0, position < labels.count else { return nil }
            return labels[position]
        }
        if type == "DCTLUI_CHECK_BOX" {
            return truthy(value) ? "On" : "Off"
        }
        guard let step, step > 0, step.isFinite else { return nil }
        let digits = max(0, Int(round(-log10(step))))
        guard let value else { return nil }
        let numeric: Double
        switch value {
        case .bool(let flag):
            numeric = flag ? 1.0 : 0.0
        case .int(let number):
            numeric = Double(number)
        case .double(let number):
            numeric = number
        default:
            return nil
        }
        return formatFixed(numeric, digits)
    }
}
