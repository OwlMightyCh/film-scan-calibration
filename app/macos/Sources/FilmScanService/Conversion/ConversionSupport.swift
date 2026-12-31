import CryptoKit
import Darwin
import Foundation

/// Python semantics the conversion job relies on: float
/// repr and decimal formatting, container repr, json.dumps output, path
/// operations and errno errors.
enum ConvertPy {
    static let locale = Locale(identifier: "en_US_POSIX")

    static func systemExit(_ message: String) -> ServiceError {
        ServiceError("SystemExit", message)
    }

    static func valueError(_ message: String) -> ServiceError {
        ServiceError("ValueError", message)
    }

    static func typeError(_ message: String) -> ServiceError {
        ServiceError("TypeError", message)
    }

    static func runtimeError(_ message: String) -> ServiceError {
        ServiceError("RuntimeError", message)
    }

    static func osError(_ type: String, _ message: String) -> ServiceError {
        ServiceError(type, message)
    }

    /// Python errno exception for one failed filesystem call.
    static func posixError(_ code: Int32, path: String,
                           destination: String? = nil) -> ServiceError {
        let type: String
        switch code {
        case EACCES, EPERM: type = "PermissionError"
        case ENOENT: type = "FileNotFoundError"
        case EISDIR: type = "IsADirectoryError"
        case ENOTDIR: type = "NotADirectoryError"
        case EEXIST: type = "FileExistsError"
        default: type = "OSError"
        }
        let text = String(cString: strerror(code))
        var message = "[Errno \(code)] \(text): \(reprString(path))"
        if let destination = destination {
            message += " -> \(reprString(destination))"
        }
        return ServiceError(type, message)
    }

    /// Python repr(float): shortest round-trip digits, fixed for decimal
    /// exponents -4...15, scientific outside, ".0" on whole numbers.
    static func floatRepr(_ value: Double) -> String {
        if value.isNaN { return "nan" }
        if value.isInfinite { return value > 0 ? "inf" : "-inf" }
        if value == 0 { return value.sign == .minus ? "-0.0" : "0.0" }
        let negative = value < 0
        let text = String(abs(value))
        var mantissa = text
        var exponent = 0
        if let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            mantissa = String(text[..<e])
            exponent = Int(text[text.index(after: e)...]) ?? 0
        }
        var digits = ""
        var intCount = 0
        var seenDot = false
        for ch in mantissa {
            if ch == "." {
                seenDot = true
            } else {
                digits.append(ch)
                if !seenDot { intCount += 1 }
            }
        }
        guard let first = digits.firstIndex(where: { $0 != "0" }) else {
            return negative ? "-0.0" : "0.0"
        }
        let leadingZeros = digits.distance(from: digits.startIndex, to: first)
        var significant = String(digits[first...])
        while significant.count > 1 && significant.hasSuffix("0") {
            significant.removeLast()
        }
        let p = intCount - leadingZeros + exponent - 1
        var body: String
        if p >= -4 && p < 16 {
            if p >= 0 {
                let integerDigits = p + 1
                if significant.count <= integerDigits {
                    body = significant + String(repeating: "0", count: integerDigits - significant.count) + ".0"
                } else {
                    let split = significant.index(significant.startIndex, offsetBy: integerDigits)
                    body = String(significant[..<split]) + "." + String(significant[split...])
                }
            } else {
                body = "0." + String(repeating: "0", count: -p - 1) + significant
            }
        } else {
            let firstDigit = String(significant.first!)
            let rest = String(significant.dropFirst())
            let mant = rest.isEmpty ? firstDigit : firstDigit + "." + rest
            let sign = p < 0 ? "-" : "+"
            let magnitude = abs(p)
            let exp = magnitude < 10 ? "0\(magnitude)" : String(magnitude)
            body = mant + "e" + sign + exp
        }
        return negative ? "-" + body : body
    }

    /// Python str(value) for a parsed JSON value.
    static func str(_ value: JSONValue) -> String {
        switch value {
        case .null: return "None"
        case .bool(let flag): return flag ? "True" : "False"
        case .int(let number): return String(number)
        case .double(let number): return floatRepr(number)
        case .string(let text): return text
        case .array, .object: return repr(value)
        }
    }

    /// Python repr() for a parsed JSON value.
    static func repr(_ value: JSONValue) -> String {
        switch value {
        case .null: return "None"
        case .bool(let flag): return flag ? "True" : "False"
        case .int(let number): return String(number)
        case .double(let number): return floatRepr(number)
        case .string(let text): return reprString(text)
        case .array(let items):
            return "[" + items.map(repr).joined(separator: ", ") + "]"
        case .object(let object):
            let body = object.pairs.map { "\(reprString($0.0)): \(repr($0.1))" }
            return "{" + body.joined(separator: ", ") + "}"
        }
    }

    /// Python repr(str): printable scalars kept, quotes and escapes added.
    static func reprString(_ text: String) -> String {
        let hasSingle = text.contains("'")
        let hasDouble = text.contains("\"")
        let quote: Unicode.Scalar = (hasSingle && !hasDouble) ? "\"" : "'"
        var out = String(Character(quote))
        for scalar in text.unicodeScalars {
            if scalar == quote {
                out += "\\" + String(Character(scalar))
            } else if scalar == "\\" {
                out += "\\\\"
            } else if scalar == "\n" {
                out += "\\n"
            } else if scalar == "\r" {
                out += "\\r"
            } else if scalar == "\t" {
                out += "\\t"
            } else if scalar.value < 0x20 || scalar.value == 0x7F ||
                        (scalar.value >= 0x80 && scalar.value <= 0x9F) {
                out += String(format: "\\x%02x", locale: locale, Int(scalar.value))
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        out.append(Character(quote))
        return out
    }

    /// json.dumps: default separators (", ", ": ") or indent formatting,
    /// ensure_ascii, Python float repr and NaN/Infinity literals.
    static func jsonDumps(_ value: JSONValue, indent: Int? = nil,
                          ensureASCII: Bool = true) -> String {
        var out = ""
        writeJSON(value, indent: indent, ensureASCII: ensureASCII, level: 0, into: &out)
        return out
    }

    private static func writeJSON(_ value: JSONValue, indent: Int?, ensureASCII: Bool,
                                  level: Int, into out: inout String) {
        switch value {
        case .null: out += "null"
        case .bool(let flag): out += flag ? "true" : "false"
        case .int(let number): out += String(number)
        case .double(let number):
            if number.isNaN {
                out += "NaN"
            } else if number.isInfinite {
                out += number > 0 ? "Infinity" : "-Infinity"
            } else {
                out += floatRepr(number)
            }
        case .string(let text): writeJSONString(text, ensureASCII: ensureASCII, into: &out)
        case .array(let items):
            if items.isEmpty { out += "[]"; return }
            out += "["
            if indent != nil { out += "\n" }
            for (offset, item) in items.enumerated() {
                if let indent = indent {
                    out += String(repeating: " ", count: indent * (level + 1))
                }
                writeJSON(item, indent: indent, ensureASCII: ensureASCII,
                          level: level + 1, into: &out)
                if offset + 1 < items.count {
                    out += indent == nil ? ", " : ","
                    if indent != nil { out += "\n" }
                }
            }
            if let indent = indent {
                out += "\n" + String(repeating: " ", count: indent * level)
            }
            out += "]"
        case .object(let object):
            if object.isEmpty { out += "{}"; return }
            out += "{"
            if indent != nil { out += "\n" }
            for (offset, pair) in object.pairs.enumerated() {
                if let indent = indent {
                    out += String(repeating: " ", count: indent * (level + 1))
                }
                writeJSONString(pair.0, ensureASCII: ensureASCII, into: &out)
                out += indent == nil ? ": " : ": "
                writeJSON(pair.1, indent: indent, ensureASCII: ensureASCII,
                          level: level + 1, into: &out)
                if offset + 1 < object.count {
                    out += indent == nil ? ", " : ","
                    if indent != nil { out += "\n" }
                }
            }
            if let indent = indent {
                out += "\n" + String(repeating: " ", count: indent * level)
            }
            out += "}"
        }
    }

    private static func writeJSONString(_ text: String, ensureASCII: Bool,
                                        into out: inout String) {
        out += "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                let value = scalar.value
                if value < 0x20 {
                    out += String(format: "\\u%04x", locale: locale, value)
                } else if value < 0x80 || !ensureASCII {
                    out.unicodeScalars.append(scalar)
                } else if value <= 0xFFFF {
                    out += String(format: "\\u%04x", locale: locale, value)
                } else {
                    let adjusted = value - 0x10000
                    let high = 0xD800 + (adjusted >> 10)
                    let low = 0xDC00 + (adjusted & 0x3FF)
                    out += String(format: "\\u%04x\\u%04x", locale: locale, high, low)
                }
            }
        }
        out += "\""
    }

    /// Python format(value, ".Nf").
    static func fixed(_ value: Double, _ digits: Int) -> String {
        if value.isNaN { return "nan" }
        if value.isInfinite { return value > 0 ? "inf" : "-inf" }
        return String(format: "%.\(digits)f", locale: locale, value)
    }

    /// Python format(value, "+.Nf").
    static func signedFixed(_ value: Double, _ digits: Int) -> String {
        if value.isNaN { return "+nan" }
        if value.isInfinite { return value > 0 ? "+inf" : "-inf" }
        let sign = value.sign == .minus ? "-" : "+"
        return sign + String(format: "%.\(digits)f", locale: locale, abs(value))
    }

    /// Python format(value, "g") with the default precision 6.
    static func formatG(_ value: Double, precision: Int = 6) -> String {
        if value.isNaN { return "nan" }
        if value.isInfinite { return value > 0 ? "inf" : "-inf" }
        return String(format: "%.\(precision)g", locale: locale, value)
    }

    /// Python int(value) on a parsed JSON value.
    static func intValue(_ value: JSONValue) throws -> Int {
        switch value {
        case .int(let number): return number
        case .bool(let flag): return flag ? 1 : 0
        case .double(let number):
            if number.isNaN { throw valueError("cannot convert float NaN to integer") }
            if number.isInfinite {
                throw ServiceError("OverflowError", "cannot convert float infinity to integer")
            }
            if let exact = PyConvert.int(value) { return exact }
            throw ServiceError("OverflowError", "Python int too large to convert to C ssize_t")
        case .string(let text): return try parseIntText(text)
        case .null:
            throw typeError("int() argument must be a string, a bytes-like object or a real number, not 'NoneType'")
        case .array:
            throw typeError("int() argument must be a string, a bytes-like object or a real number, not 'list'")
        case .object:
            throw typeError("int() argument must be a string, a bytes-like object or a real number, not 'dict'")
        }
    }

    /// Python int(text) base 10: whitespace, optional sign, Unicode decimal digits.
    static func parseIntText(_ text: String) throws -> Int {
        switch PyConvert.parseInt(text) {
        case .value(let number):
            return number
        case .overflow:
            throw ServiceError("ValueError", "Exceeds the limit (4300 digits) for integer string conversion")
        case .invalid:
            throw valueError("invalid literal for int() with base 10: \(reprString(text))")
        }
    }
}

/// File-system operations with pathlib and os semantics on path strings.
enum ConvertFS {
    static func exists(_ path: String) -> Bool {
        PyFile.exists(path)
    }

    static func isDir(_ path: String) -> Bool {
        PyFile.isDirectory(path)
    }

    static func isFile(_ path: String) -> Bool {
        PyFile.isFile(path)
    }

    static func fileSize(_ path: String) throws -> Int64 {
        var info = stat()
        let status = path.withCString { stat($0, &info) }
        if status != 0 {
            throw ConvertPy.posixError(errno, path: path)
        }
        return Int64(info.st_size)
    }

    /// The name in place: a readdir record is only d_reclen bytes long, so
    /// copying the whole d_name array would read past its end.
    private static func entryName(_ entry: UnsafeMutablePointer<dirent>) -> String {
        let offset = MemoryLayout<dirent>.offset(of: \dirent.d_name)!
        return String(cString: UnsafeRawPointer(entry).advanced(by: offset)
            .assumingMemoryBound(to: CChar.self))
    }

    /// os.listdir order (readdir), without "." and "..".
    static func listDir(_ path: String) throws -> [String] {
        guard let dir = path.withCString({ opendir($0) }) else {
            throw ConvertPy.posixError(errno, path: path)
        }
        defer { closedir(dir) }
        var names: [String] = []
        while let entry = readdir(dir) {
            let text = entryName(entry)
            if text == "." || text == ".." { continue }
            names.append(text)
        }
        return names
    }

    static func readData(_ path: String) throws -> Data {
        let fd = path.withCString { open($0, O_RDONLY) }
        if fd < 0 {
            throw ConvertPy.posixError(errno, path: path)
        }
        defer { close(fd) }
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let count = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                throw ConvertPy.posixError(errno, path: path)
            }
            if count == 0 { break }
            data.append(contentsOf: chunk[0..<count])
        }
        return data
    }

    static func readText(_ path: String) throws -> String {
        if let text = PyFile.readText(path) { return text }
        _ = try readData(path)
        throw ConvertPy.valueError(
            "'utf-8' codec can't decode the text of \(ConvertPy.reprString(path))")
    }

    static func writeText(_ path: String, _ text: String) throws {
        try writeData(path, Data(text.utf8))
    }

    static func writeData(_ path: String, _ data: Data) throws {
        let fd = path.withCString { open($0, O_WRONLY | O_CREAT | O_TRUNC, 0o666) }
        if fd < 0 {
            throw ConvertPy.posixError(errno, path: path)
        }
        defer { close(fd) }
        try data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let written = write(fd, base + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw ConvertPy.posixError(errno, path: path)
                }
                offset += written
            }
        }
    }

    static func sha256(_ path: String) throws -> String {
        let fd = path.withCString { open($0, O_RDONLY) }
        if fd < 0 {
            throw ConvertPy.posixError(errno, path: path)
        }
        defer { close(fd) }
        var hasher = SHA256()
        var chunk = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            let count = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                throw ConvertPy.posixError(errno, path: path)
            }
            if count == 0 { break }
            hasher.update(data: Data(chunk[0..<count]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// tempfile.mkdtemp(prefix:, dir:) name shape and 0700 mode.
    static func makeTempDir(dir: String, prefix: String) throws -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789_")
        for _ in 0..<1000 {
            let suffix = String((0..<8).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] })
            let candidate = PyPath.join(dir, prefix + suffix)
            let status = candidate.withCString { mkdir($0, 0o700) }
            if status == 0 { return candidate }
            if errno != EEXIST {
                throw ConvertPy.posixError(errno, path: candidate)
            }
        }
        throw ServiceError.runtime("cannot create a temporary directory in \(dir)")
    }

    /// shutil.rmtree(ignore_errors=True) / rmtree with best effort.
    static func removeTree(_ path: String) {
        guard let dir = path.withCString({ opendir($0) }) else {
            _ = path.withCString { rmdir($0) }
            return
        }
        var entries: [String] = []
        while let entry = readdir(dir) {
            let text = entryName(entry)
            if text != "." && text != ".." { entries.append(text) }
        }
        closedir(dir)
        for name in entries {
            let child = PyPath.join(path, name)
            var info = stat()
            if child.withCString({ lstat($0, &info) }) == 0 &&
                (info.st_mode & S_IFMT) == S_IFDIR {
                removeTree(child)
            } else {
                _ = child.withCString { unlink($0) }
            }
        }
        _ = path.withCString { rmdir($0) }
    }

    /// Recursive delete that propagates the first errno like
    /// shutil.rmtree (used where Python's TemporaryDirectory cleanup raises).
    static func removeTreeThrowing(_ path: String) throws {
        var info = stat()
        let status = path.withCString { lstat($0, &info) }
        if status != 0 {
            throw ConvertPy.posixError(errno, path: path)
        }
        if (info.st_mode & S_IFMT) == S_IFDIR {
            let names = try listDir(path)
            for name in names {
                try removeTreeThrowing(PyPath.join(path, name))
            }
            let removed = path.withCString { rmdir($0) }
            if removed != 0 {
                throw ConvertPy.posixError(errno, path: path)
            }
        } else {
            let removed = path.withCString { unlink($0) }
            if removed != 0 {
                throw ConvertPy.posixError(errno, path: path)
            }
        }
    }

    static func rename(_ from: String, _ to: String) throws {
        let status = from.withCString { source in
            to.withCString { destination in
                Darwin.rename(source, destination)
            }
        }
        if status != 0 {
            throw ConvertPy.posixError(errno, path: from, destination: to)
        }
    }

    /// Path.mkdir(parents=True, exist_ok=True).
    static func makeDirectories(_ path: String) throws {
        let norm = PyPath.posixPathString(path)
        if isDir(norm) { return }
        if exists(norm) {
            throw ConvertPy.posixError(EEXIST, path: norm)
        }
        let parent = PyPath.parent(norm)
        if parent != norm && parent != "." && parent != "/" {
            try makeDirectories(parent)
        }
        let status = norm.withCString { mkdir($0, 0o777) }
        if status != 0 && errno != EEXIST {
            throw ConvertPy.posixError(errno, path: norm)
        }
    }

    static func removeEmptyDirectory(_ path: String) throws {
        let status = path.withCString { rmdir($0) }
        if status != 0 {
            throw ConvertPy.posixError(errno, path: path)
        }
    }
}

/// pathlib path-string pieces, forwarded to PyFile.
enum ConvertPath {
    /// Path(path).name.
    static func name(_ path: String) -> String {
        PyFile.name(path)
    }

    /// Path(path).suffix.
    static func suffix(_ path: String) -> String {
        PyFile.suffix(path)
    }

    static func stem(_ path: String) -> String {
        PyFile.stem(path)
    }

    static func parent(_ path: String) -> String {
        PyFile.parent(path)
    }

    static func join(_ base: String, _ name: String) -> String {
        PyFile.join(base, name)
    }

    static func normalized(_ path: String) -> String {
        PyFile.pathString(path)
    }

    static func expanded(_ path: String) -> String {
        PyFile.expand(path)
    }

    /// Path(path).resolve().
    static func resolved(_ path: String) -> String {
        PyFile.resolve(path)
    }

    static func currentDirectory() -> String {
        PyFile.currentDirectory()
    }
}
