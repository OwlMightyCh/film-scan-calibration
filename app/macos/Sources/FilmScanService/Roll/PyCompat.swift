import Darwin
import Foundation

/// Python text semantics the Roll page depends on: str.strip/split whitespace,
/// float() coercion, "%g" formatting, int() text and repr of strings.
enum PyText {
    /// Python str.isspace() for one Unicode scalar.
    static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.value >= 0x1C && scalar.value <= 0x1F { return true }
        return scalar.properties.isWhitespace
    }

    /// Python str.strip() with no arguments.
    static func strip(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var start = 0
        var end = scalars.count
        while start < end && isWhitespace(scalars[start]) { start += 1 }
        while end > start && isWhitespace(scalars[end - 1]) { end -= 1 }
        return String(String.UnicodeScalarView(scalars[start..<end]))
    }

    /// Python str.split() with no arguments.
    static func splitWhitespace(_ text: String) -> [String] {
        var parts: [String] = []
        var current = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if isWhitespace(scalar) {
                if !current.isEmpty {
                    parts.append(String(current))
                    current = String.UnicodeScalarView()
                }
            } else {
                current.append(scalar)
            }
        }
        if !current.isEmpty { parts.append(String(current)) }
        return parts
    }

    /// Python repr(str) for error messages (single quotes unless the text
    /// holds a single quote and no double quote).
    static func pythonReprString(_ text: String) -> String {
        let hasSingle = text.contains("'")
        let hasDouble = text.contains("\"")
        let quote: Character = (hasSingle && !hasDouble) ? "\"" : "'"
        var out = String(quote)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\x08"
            case "\u{0C}": out += "\\x0c"
            default:
                if scalar == quote.unicodeScalars.first {
                    out.append("\\")
                    out.append(quote)
                } else if scalar.value < 0x20 || scalar.value == 0x7F {
                    out += String(format: "\\x%02x", locale: Locale(identifier: "en_US_POSIX"), Int(scalar.value))
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out.append(quote)
        return out
    }

    private static func isASCIIDigit(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= 0x30 && scalar.value <= 0x39
    }

    private static func asciiDigit(_ scalar: Unicode.Scalar) -> Unicode.Scalar? {
        if isASCIIDigit(scalar) { return scalar }
        if scalar.properties.generalCategory == .decimalNumber,
           let value = scalar.properties.numericValue,
           value >= 0, value <= 9, value == value.rounded(.towardZero) {
            return Unicode.Scalar(0x30 + UInt32(value))
        }
        return nil
    }

    /// Python float(text): optional whitespace, underscores between digits,
    /// inf/infinity/nan (any case, optional sign), decimal/exponent only (no
    /// hex), Unicode decimal digits accepted. nil where Python raises.
    static func parseFloatString(_ text: String) -> Double? {
        let trimmed = strip(text)
        if trimmed.isEmpty { return nil }
        var scalars: [Unicode.Scalar] = []
        for scalar in trimmed.unicodeScalars {
            if let digit = asciiDigit(scalar) {
                scalars.append(digit)
            } else {
                scalars.append(scalar)
            }
        }
        for (index, scalar) in scalars.enumerated() where scalar == "_" {
            guard index > 0, index + 1 < scalars.count,
                  isASCIIDigit(scalars[index - 1]),
                  isASCIIDigit(scalars[index + 1]) else { return nil }
        }
        let cleaned = String(String.UnicodeScalarView(scalars.filter { $0 != "_" }))
        var body = cleaned.lowercased()
        var negative = false
        if body.hasPrefix("+") {
            body.removeFirst()
        } else if body.hasPrefix("-") {
            negative = true
            body.removeFirst()
        }
        if body == "inf" || body == "infinity" {
            return negative ? -.infinity : .infinity
        }
        if body == "nan" { return .nan }
        // Grammar: sign? (digits [. digits?] | . digits) ([eE] sign? digits)?
        let chars = Array(body.unicodeScalars)
        var index = 0
        var before = 0
        var after = 0
        while index < chars.count, isASCIIDigit(chars[index]) {
            before += 1
            index += 1
        }
        if index < chars.count, chars[index] == "." {
            index += 1
            while index < chars.count, isASCIIDigit(chars[index]) {
                after += 1
                index += 1
            }
        }
        if before == 0 && after == 0 { return nil }
        if index < chars.count, chars[index] == "e" || chars[index] == "E" {
            index += 1
            if index < chars.count, chars[index] == "+" || chars[index] == "-" {
                index += 1
            }
            var exponentDigits = 0
            while index < chars.count, isASCIIDigit(chars[index]) {
                exponentDigits += 1
                index += 1
            }
            if exponentDigits == 0 { return nil }
        }
        if index != chars.count { return nil }
        var text = body
        if negative { text = "-" + text }
        return Double(text)
    }

    /// Python float(value) for a JSON value: nil where Python raises
    /// TypeError/ValueError (None itself is handled by the callers first).
    static func float(_ value: JSONValue?) -> Double? {
        PyConvert.double(value)
    }

    private static func cFormat(_ format: String, _ value: Double, size: Int) -> String {
        var buffer = [CChar](repeating: 0, count: size)
        return withVaList([value]) { arguments in
            _ = vsnprintf(&buffer, buffer.count, format, arguments)
            return String(cString: buffer)
        }
    }

    /// Python C-printf "%g" for one double.
    static func percentG(_ value: Double) -> String {
        // libc's vsnprintf matches Python's %g exactly (Foundation's %g keeps
        // too many digits and writes an upper-case exponent here).
        cFormat("%g", value, size: 128)
    }

    /// Python "%d" % int(value) for a finite integral double, including values
    /// beyond Int64 (printed in full through "%.0f").
    static func integerText(_ value: Double) -> String {
        if value == 0 { return "0" }
        if value >= -9.0e18 && value <= 9.0e18 {
            return String(Int64(value))
        }
        return cFormat("%.0f", value, size: 512)
    }
}

/// pathlib/posixpath operations on file-system path strings, forwarded to
/// PyFile where the shared implementation lives.
enum PyPath {
    /// str(PurePosixPath(path)).
    static func posixPathString(_ path: String) -> String {
        PyFile.pathString(path)
    }

    static func expandUser(
        _ path: String,
        home: String = Paths.homeDirectory()
    ) -> String {
        PyFile.expandUser(path, home: home)
    }

    /// str(Path(path).parent).
    static func parent(_ path: String) -> String {
        PyFile.parent(path)
    }

    /// Path(path).stem.
    static func stem(_ path: String) -> String {
        PyFile.stem(path)
    }

    /// pathlib.Path.resolve() without strictness.
    static func realPath(_ path: String) -> String {
        PyFile.resolve(path)
    }

    static func currentDirectory() -> String {
        PyFile.currentDirectory()
    }

    /// posixpath.normpath.
    static func normpath(_ path: String) -> String {
        PyFile.normpath(path)
    }

    /// Joins a base and a relative name like Path(base) / name.
    static func join(_ base: String, _ name: String) -> String {
        PyFile.join(base, name)
    }

    /// Joins a resolved root with plain relative components.
    static func join(root: String, _ parts: String...) -> String {
        PyFile.join(root: root, parts: parts)
    }

    /// Path.is_file(): stat follows symlinks; true for a regular file only.
    static func isRegularFile(_ path: String) -> Bool {
        PyFile.isFile(path)
    }

    /// Python str(OSError) text: "[Errno 2] No such file or directory: 'path'".
    static func osErrorText(errno code: Int32, filename: String) -> String {
        PyFile.osErrorText(errno: code, filename: filename)
    }
}
