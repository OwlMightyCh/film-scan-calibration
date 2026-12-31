import Foundation

/// Why a JSON text could not be parsed. The message follows the shape of
/// Python's `json.JSONDecodeError` text: `<reason>: line L column C (char N)`.
public struct JSONParseError: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

/// Strict JSON reader and writer for the wire and stored files.
public enum JSONCodec {
    // MARK: - Reading

    public static func parse(_ text: String) throws -> JSONValue {
        var parser = Parser(scalars: Array(text.unicodeScalars))
        return try parser.parseDocument()
    }

    private struct Parser {
        let scalars: [Unicode.Scalar]
        var index = 0

        var count: Int { scalars.count }

        init(scalars: [Unicode.Scalar]) {
            self.scalars = scalars
        }

        func error(_ reason: String, at position: Int) -> JSONParseError {
            var line = 1
            var lastNewline = -1
            if position > 0 {
                for offset in 0..<min(position, count) where scalars[offset] == "\n" {
                    line += 1
                    lastNewline = offset
                }
            }
            let column = position - lastNewline
            return JSONParseError("\(reason): line \(line) column \(column) (char \(position))")
        }

        static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
            scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r"
        }

        static func isDigit(_ scalar: Unicode.Scalar) -> Bool {
            scalar.value >= 0x30 && scalar.value <= 0x39
        }

        mutating func skipWhitespace() {
            while index < count && Parser.isWhitespace(scalars[index]) {
                index += 1
            }
        }

        mutating func parseDocument() throws -> JSONValue {
            skipWhitespace()
            let (value, next) = try parseValue(at: index)
            index = next
            skipWhitespace()
            if index < count {
                throw error("Extra data", at: index)
            }
            return value
        }

        func matches(_ word: String, at position: Int) -> Bool {
            let expected = Array(word.unicodeScalars)
            guard position + expected.count <= count else { return false }
            for offset in 0..<expected.count where scalars[position + offset] != expected[offset] {
                return false
            }
            return true
        }

        mutating func parseValue(at start: Int) throws -> (JSONValue, Int) {
            skipWhitespace()
            let position = index
            guard position < count else {
                throw error("Expecting value", at: position)
            }
            let scalar = scalars[position]
            switch scalar {
            case "\"":
                let (text, next) = try parseString(at: position)
                return (.string(text), next)
            case "{":
                return try parseObject(at: position)
            case "[":
                return try parseArray(at: position)
            case "t":
                guard matches("true", at: position) else {
                    throw error("Expecting value", at: position)
                }
                return (.bool(true), position + 4)
            case "f":
                guard matches("false", at: position) else {
                    throw error("Expecting value", at: position)
                }
                return (.bool(false), position + 5)
            case "n":
                guard matches("null", at: position) else {
                    throw error("Expecting value", at: position)
                }
                return (.null, position + 4)
            case "N":
                guard matches("NaN", at: position) else {
                    throw error("Expecting value", at: position)
                }
                return (.double(.nan), position + 3)
            case "I":
                guard matches("Infinity", at: position) else {
                    throw error("Expecting value", at: position)
                }
                return (.double(.infinity), position + 8)
            case "-", "0", "1", "2", "3", "4", "5", "6", "7", "8", "9":
                return try parseNumber(at: position)
            default:
                throw error("Expecting value", at: position)
            }
        }

        mutating func parseNumber(at start: Int) throws -> (JSONValue, Int) {
            index = start
            if scalars[index] == "-" {
                index += 1
                if matches("Infinity", at: index) {
                    return (.double(-Double.infinity), index + 8)
                }
            }
            guard index < count else {
                throw error("Expecting value", at: start)
            }
            let first = scalars[index]
            if first == "0" {
                index += 1
            } else if first.value >= 0x31 && first.value <= 0x39 {
                index += 1
                while index < count && Parser.isDigit(scalars[index]) {
                    index += 1
                }
            } else {
                throw error("Expecting value", at: start)
            }
            var isFloat = false
            if index + 1 < count && scalars[index] == "." && Parser.isDigit(scalars[index + 1]) {
                isFloat = true
                index += 2
                while index < count && Parser.isDigit(scalars[index]) {
                    index += 1
                }
            }
            if index < count && (scalars[index] == "e" || scalars[index] == "E") {
                var probe = index + 1
                if probe < count && (scalars[probe] == "+" || scalars[probe] == "-") {
                    probe += 1
                }
                if probe < count && Parser.isDigit(scalars[probe]) {
                    isFloat = true
                    probe += 1
                    while probe < count && Parser.isDigit(scalars[probe]) {
                        probe += 1
                    }
                    index = probe
                }
            }
            let token = String(String.UnicodeScalarView(scalars[start..<index]))
            if isFloat {
                guard let number = Double(token) else {
                    throw error("Expecting value", at: start)
                }
                return (.double(number), index)
            }
            if let number = Int(token) {
                return (.int(number), index)
            }
            if let number = Double(token) {
                return (.double(number), index)
            }
            throw error("Expecting value", at: start)
        }

        func hex4(at start: Int) throws -> UInt32 {
            guard start + 4 <= count else {
                throw error("Invalid \\uXXXX escape", at: start - 1)
            }
            var value: UInt32 = 0
            for offset in 0..<4 {
                let scalar = scalars[start + offset]
                let digit: UInt32
                switch scalar {
                case "0"..."9": digit = scalar.value - 0x30
                case "a"..."f": digit = scalar.value - 0x61 + 10
                case "A"..."F": digit = scalar.value - 0x41 + 10
                default:
                    throw error("Invalid \\uXXXX escape", at: start - 1)
                }
                value = value * 16 + digit
            }
            return value
        }

        mutating func parseString(at start: Int) throws -> (String, Int) {
            var out = ""
            var position = start + 1
            while true {
                guard position < count else {
                    throw error("Unterminated string starting at", at: start)
                }
                let scalar = scalars[position]
                if scalar == "\"" {
                    return (out, position + 1)
                }
                if scalar == "\\" {
                    let escapeAt = position
                    position += 1
                    guard position < count else {
                        throw error("Unterminated string starting at", at: start)
                    }
                    let escape = scalars[position]
                    switch escape {
                    case "\"": out.append("\""); position += 1
                    case "\\": out.append("\\"); position += 1
                    case "/": out.append("/"); position += 1
                    case "b": out.append("\u{08}"); position += 1
                    case "f": out.append("\u{0C}"); position += 1
                    case "n": out.append("\n"); position += 1
                    case "r": out.append("\r"); position += 1
                    case "t": out.append("\t"); position += 1
                    case "u":
                        let code = try hex4(at: position + 1)
                        position += 5
                        var value = code
                        if code >= 0xD800 && code <= 0xDBFF {
                            if position + 5 < count,
                               scalars[position] == "\\", scalars[position + 1] == "u" {
                                let low = try hex4(at: position + 2)
                                if low >= 0xDC00 && low <= 0xDFFF {
                                    value = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                                    position += 6
                                } else {
                                    value = 0xFFFD
                                }
                            } else {
                                value = 0xFFFD
                            }
                        } else if code >= 0xDC00 && code <= 0xDFFF {
                            value = 0xFFFD
                        }
                        out.unicodeScalars.append(Unicode.Scalar(value) ?? "\u{FFFD}")
                    default:
                        throw error("Invalid \\escape", at: escapeAt)
                    }
                    continue
                }
                if scalar.value < 0x20 {
                    throw error("Invalid control character at", at: position)
                }
                out.unicodeScalars.append(scalar)
                position += 1
            }
        }

        mutating func parseObject(at start: Int) throws -> (JSONValue, Int) {
            var object = JSONObject()
            index = start + 1
            skipWhitespace()
            if index < count && scalars[index] == "}" {
                return (.object(object), index + 1)
            }
            while true {
                guard index < count && scalars[index] == "\"" else {
                    throw error("Expecting property name enclosed in double quotes", at: index)
                }
                let (key, afterKey) = try parseString(at: index)
                index = afterKey
                skipWhitespace()
                guard index < count && scalars[index] == ":" else {
                    throw error("Expecting ':' delimiter", at: index)
                }
                index += 1
                let (value, afterValue) = try parseValue(at: index)
                object[key] = value
                index = afterValue
                skipWhitespace()
                guard index < count else {
                    throw error("Expecting ',' delimiter", at: index)
                }
                let scalar = scalars[index]
                if scalar == "}" {
                    return (.object(object), index + 1)
                }
                if scalar == "," {
                    index += 1
                    skipWhitespace()
                    continue
                }
                throw error("Expecting ',' delimiter", at: index)
            }
        }

        mutating func parseArray(at start: Int) throws -> (JSONValue, Int) {
            var items: [JSONValue] = []
            index = start + 1
            skipWhitespace()
            if index < count && scalars[index] == "]" {
                return (.array(items), index + 1)
            }
            while true {
                let (value, afterValue) = try parseValue(at: index)
                items.append(value)
                index = afterValue
                skipWhitespace()
                guard index < count else {
                    throw error("Expecting ',' delimiter", at: index)
                }
                let scalar = scalars[index]
                if scalar == "]" {
                    return (.array(items), index + 1)
                }
                if scalar == "," {
                    index += 1
                    skipWhitespace()
                    continue
                }
                throw error("Expecting ',' delimiter", at: index)
            }
        }
    }

    // MARK: - Writing

    private static let nullBytes: [UInt8] = [0x6E, 0x75, 0x6C, 0x6C]
    private static let trueBytes: [UInt8] = [0x74, 0x72, 0x75, 0x65]
    private static let falseBytes: [UInt8] = [0x66, 0x61, 0x6C, 0x73, 0x65]
    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    /// Encodes `value` as one line (compact) or with `indent` spaces per level,
    /// matching Python's `json.dumps` separators. Non-finite doubles become null.
    public static func encode(
        _ value: JSONValue,
        pretty: Bool = false,
        indent: Int = 1,
        ensureASCII: Bool = false
    ) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(256)
        write(value, into: &out, level: 0, pretty: pretty, indent: indent, ensureASCII: ensureASCII)
        return String(decoding: out, as: UTF8.self)
    }

    /// One UTF-8 JSON line terminated by a newline.
    public static func encodeLine(_ value: JSONValue) -> Data {
        var out: [UInt8] = []
        out.reserveCapacity(512)
        write(value, into: &out, level: 0, pretty: false, indent: 1, ensureASCII: false)
        out.append(0x0A)
        return Data(out)
    }

    private static func write(
        _ value: JSONValue,
        into out: inout [UInt8],
        level: Int,
        pretty: Bool,
        indent: Int,
        ensureASCII: Bool
    ) {
        switch value {
        case .null:
            out.append(contentsOf: nullBytes)
        case .bool(let flag):
            out.append(contentsOf: flag ? trueBytes : falseBytes)
        case .int(let number):
            appendInt(number, to: &out)
        case .double(let number):
            if number.isFinite {
                appendDouble(number, to: &out)
            } else {
                out.append(contentsOf: nullBytes)
            }
        case .string(let text):
            appendString(text, to: &out, ensureASCII: ensureASCII)
        case .array(let items):
            if items.isEmpty {
                out.append(0x5B)
                out.append(0x5D)
                return
            }
            out.append(0x5B)
            if pretty { out.append(0x0A) }
            for (offset, item) in items.enumerated() {
                if pretty { appendIndent(level + 1, indent: indent, to: &out) }
                write(item, into: &out, level: level + 1, pretty: pretty,
                      indent: indent, ensureASCII: ensureASCII)
                if offset + 1 < items.count {
                    out.append(0x2C)
                    if pretty { out.append(0x0A) }
                }
            }
            if pretty {
                out.append(0x0A)
                appendIndent(level, indent: indent, to: &out)
            }
            out.append(0x5D)
        case .object(let object):
            if object.isEmpty {
                out.append(0x7B)
                out.append(0x7D)
                return
            }
            out.append(0x7B)
            if pretty { out.append(0x0A) }
            object.forEachPair { key, item, isLast in
                if pretty { appendIndent(level + 1, indent: indent, to: &out) }
                appendString(key, to: &out, ensureASCII: ensureASCII)
                out.append(0x3A)
                if pretty { out.append(0x20) }
                write(item, into: &out, level: level + 1, pretty: pretty,
                      indent: indent, ensureASCII: ensureASCII)
                if !isLast {
                    out.append(0x2C)
                    if pretty { out.append(0x0A) }
                }
            }
            if pretty {
                out.append(0x0A)
                appendIndent(level, indent: indent, to: &out)
            }
            out.append(0x7D)
        }
    }

    private static func appendIndent(_ level: Int, indent: Int, to out: inout [UInt8]) {
        let (width, overflow) = indent.multipliedReportingOverflow(by: level)
        guard !overflow, width > 0 else { return }
        out.append(contentsOf: repeatElement(0x20, count: width))
    }

    private static func appendInt(_ number: Int, to out: inout [UInt8]) {
        if number == 0 {
            out.append(0x30)
            return
        }
        var magnitude = UInt(bitPattern: number)
        if number < 0 {
            out.append(0x2D)
            magnitude = 0 &- magnitude
        }
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 20) { buffer in
            var index = buffer.count
            var value = magnitude
            while value > 0 {
                index -= 1
                buffer[index] = 0x30 &+ UInt8(value % 10)
                value /= 10
            }
            for position in index..<buffer.count {
                out.append(buffer[position])
            }
        }
    }

    private static func appendDouble(_ number: Double, to out: inout [UInt8]) {
        let text = String(number)
        let done: Void? = text.utf8.withContiguousStorageIfAvailable { bytes in
            out.append(contentsOf: bytes)
        }
        if done == nil {
            out.append(contentsOf: text.utf8)
        }
    }

    private static func appendString(_ text: String, to out: inout [UInt8], ensureASCII: Bool) {
        out.append(0x22)
        if ensureASCII {
            appendEscapedASCII(text, to: &out)
        } else {
            let done: Void? = text.utf8.withContiguousStorageIfAvailable { bytes in
                appendRawBytes(bytes, to: &out)
            }
            if done == nil {
                let bytes = Array(text.utf8)
                bytes.withUnsafeBufferPointer { appendRawBytes($0, to: &out) }
            }
        }
        out.append(0x22)
    }

    /// Copies runs of unescaped UTF-8 and escapes quote, backslash and control
    /// bytes; non-ASCII bytes pass through unchanged (ensureASCII is false).
    private static func appendRawBytes(_ bytes: UnsafeBufferPointer<UInt8>, to out: inout [UInt8]) {
        let count = bytes.count
        var runStart = 0
        var index = 0
        while index < count {
            let byte = bytes[index]
            if byte >= 0x20 && byte != 0x22 && byte != 0x5C {
                index += 1
                continue
            }
            if index > runStart {
                out.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[runStart..<index]))
            }
            switch byte {
            case 0x22:
                out.append(0x5C)
                out.append(0x22)
            case 0x5C:
                out.append(0x5C)
                out.append(0x5C)
            case 0x08:
                out.append(0x5C)
                out.append(0x62)
            case 0x0C:
                out.append(0x5C)
                out.append(0x66)
            case 0x0A:
                out.append(0x5C)
                out.append(0x6E)
            case 0x0D:
                out.append(0x5C)
                out.append(0x72)
            case 0x09:
                out.append(0x5C)
                out.append(0x74)
            default:
                out.append(0x5C)
                out.append(0x75)
                out.append(0x30)
                out.append(0x30)
                out.append(hexDigits[Int(byte >> 4)])
                out.append(hexDigits[Int(byte & 0x0F)])
            }
            index += 1
            runStart = index
        }
        if runStart < count {
            out.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[runStart..<count]))
        }
    }

    private static func appendEscapedASCII(_ text: String, to out: inout [UInt8]) {
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"":
                out.append(0x5C)
                out.append(0x22)
            case "\\":
                out.append(0x5C)
                out.append(0x5C)
            case "\u{08}":
                out.append(0x5C)
                out.append(0x62)
            case "\u{0C}":
                out.append(0x5C)
                out.append(0x66)
            case "\n":
                out.append(0x5C)
                out.append(0x6E)
            case "\r":
                out.append(0x5C)
                out.append(0x72)
            case "\t":
                out.append(0x5C)
                out.append(0x74)
            default:
                let value = scalar.value
                if value < 0x20 {
                    appendUnicodeEscape(UInt32(value), to: &out)
                } else if value >= 0x7F {
                    if value <= 0xFFFF {
                        appendUnicodeEscape(UInt32(value), to: &out)
                    } else {
                        let shifted = value - 0x10000
                        let high = 0xD800 + (shifted >> 10)
                        let low = 0xDC00 + (shifted & 0x3FF)
                        appendUnicodeEscape(high, to: &out)
                        appendUnicodeEscape(low, to: &out)
                    }
                } else {
                    out.append(UInt8(value))
                }
            }
        }
    }

    private static func appendUnicodeEscape(_ value: UInt32, to out: inout [UInt8]) {
        out.append(0x5C)
        out.append(0x75)
        out.append(hexDigits[Int((value >> 12) & 0xF)])
        out.append(hexDigits[Int((value >> 8) & 0xF)])
        out.append(hexDigits[Int((value >> 4) & 0xF)])
        out.append(hexDigits[Int(value & 0xF)])
    }
}
