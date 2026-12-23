import Darwin
import Foundation

/// File-system and path helpers matching Python: `pathlib.Path`
/// string forms, code-point string ordering, strict UTF-8 JSON reads and
/// non-strict `resolve()`.
enum PyFile {
    /// str(PurePosixPath(path)): collapses repeated slashes and "." parts,
    /// keeps a leading "//", keeps "..", empty becomes ".".
    static func pathString(_ path: String) -> String {
        if path.isEmpty { return "." }
        let scalars = Array(path.unicodeScalars)
        let doubleLead = scalars.count >= 2 && scalars[0] == "/" && scalars[1] == "/" &&
            !(scalars.count >= 3 && scalars[2] == "/")
        let absolute = scalars[0] == "/"
        var parts: [String] = []
        var current = String.UnicodeScalarView()
        for scalar in scalars {
            if scalar == "/" {
                if !current.isEmpty {
                    let part = String(current)
                    if part != "." { parts.append(part) }
                    current = String.UnicodeScalarView()
                }
            } else {
                current.append(scalar)
            }
        }
        if !current.isEmpty {
            let part = String(current)
            if part != "." { parts.append(part) }
        }
        if absolute {
            let lead = doubleLead ? "//" : "/"
            return lead + parts.joined(separator: "/")
        }
        return parts.isEmpty ? "." : parts.joined(separator: "/")
    }

    /// os.path.expanduser, with the home directory passed in.
    static func expandUser(
        _ path: String,
        home: String = Paths.homeDirectory()
    ) -> String {
        guard path.hasPrefix("~") else { return path }
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + String(path.dropFirst(1)) }
        let rest = String(path.dropFirst())
        let user: String
        let tail: String
        if let slash = rest.firstIndex(of: "/") {
            user = String(rest[..<slash])
            tail = String(rest[slash...])
        } else {
            user = rest
            tail = ""
        }
        guard !user.isEmpty, let directory = homeDirectory(ofUser: user) else {
            return path
        }
        return directory + tail
    }

    private static func homeDirectory(ofUser user: String) -> String? {
        var pwd = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 4096)
        let status = buffer.withUnsafeMutableBufferPointer { pointer in
            getpwnam_r(user, &pwd, pointer.baseAddress, pointer.count, &result)
        }
        guard status == 0, let entry = result, let dir = entry.pointee.pw_dir else {
            return nil
        }
        return String(cString: dir)
    }

    /// str(Path(raw).expanduser()).
    static func expand(_ raw: String) -> String {
        pathString(expandUser(raw))
    }

    /// Path(raw).name; "" for "/" and ".".
    static func name(_ raw: String) -> String {
        let norm = pathString(raw)
        if norm == "." || norm.allSatisfy({ $0 == "/" }) { return "" }
        if let slash = norm.lastIndex(of: "/") {
            return String(norm[norm.index(after: slash)...])
        }
        return norm
    }

    /// Path(raw).suffix: "" for a leading-dot name or a trailing dot.
    static func suffix(_ raw: String) -> String {
        let part = name(raw)
        if part.isEmpty || part == "." || part == ".." { return "" }
        guard let dot = part.lastIndex(of: "."), dot != part.startIndex,
              part.index(after: dot) != part.endIndex else {
            return ""
        }
        return String(part[dot...])
    }

    /// Path(raw).stem.
    static func stem(_ raw: String) -> String {
        let norm = pathString(raw)
        if norm == "/" || norm == "." { return "" }
        let part: String
        if let slash = norm.lastIndex(of: "/") {
            part = String(norm[norm.index(after: slash)...])
        } else {
            part = norm
        }
        if let dot = part.lastIndex(of: "."), dot != part.startIndex,
           part.index(after: dot) != part.endIndex {
            return String(part[..<dot])
        }
        return part
    }

    /// Path(raw).parent.
    static func parent(_ raw: String) -> String {
        let norm = pathString(raw)
        if norm == "/" || norm == "." { return norm }
        if norm.hasPrefix("//") {
            let rest = norm.dropFirst(2)
            if let slash = rest.lastIndex(of: "/") {
                return String(norm[..<slash])
            }
            return "//"
        }
        if let slash = norm.lastIndex(of: "/") {
            let prefix = String(norm[..<slash])
            return prefix.isEmpty ? "/" : prefix
        }
        return "."
    }

    /// Path(base) / child, normalised like pathlib.
    static func join(_ base: String, _ child: String) -> String {
        let normBase = pathString(base)
        if child.hasPrefix("/") { return pathString(child) }
        if normBase == "/" { return pathString("/" + child) }
        if normBase == "//" { return pathString("//" + child) }
        return pathString(normBase + "/" + child)
    }

    /// Joins a root with plain relative components.
    static func join(root: String, _ parts: String...) -> String {
        join(root: root, parts: parts)
    }

    static func join(root: String, parts: [String]) -> String {
        parts.reduce(root) { PyFile.join($0, $1) }
    }

    /// posixpath.normpath.
    static func normpath(_ path: String) -> String {
        if path.isEmpty { return "." }
        let scalars = Array(path.unicodeScalars)
        let doubleLead = scalars.count >= 2 && scalars[0] == "/" && scalars[1] == "/" &&
            !(scalars.count >= 3 && scalars[2] == "/")
        let absolute = scalars[0] == "/"
        var parts: [String] = []
        var current = String.UnicodeScalarView()
        func finish() {
            if current.isEmpty { return }
            let part = String(current)
            current = String.UnicodeScalarView()
            if part == "." { return }
            if part == ".." {
                if let last = parts.last, last != ".." {
                    parts.removeLast()
                } else if !absolute {
                    parts.append(part)
                }
                return
            }
            parts.append(part)
        }
        for scalar in scalars {
            if scalar == "/" {
                finish()
            } else {
                current.append(scalar)
            }
        }
        finish()
        if absolute {
            let lead = doubleLead ? "//" : "/"
            return lead + parts.joined(separator: "/")
        }
        return parts.isEmpty ? "." : parts.joined(separator: "/")
    }

    /// Python string ordering: by Unicode code point.
    static func stringLess(_ lhs: String, _ rhs: String) -> Bool {
        var left = lhs.unicodeScalars.makeIterator()
        var right = rhs.unicodeScalars.makeIterator()
        while true {
            switch (left.next(), right.next()) {
            case (nil, nil): return false
            case (nil, _): return true
            case (_, nil): return false
            case (let l?, let r?):
                if l.value != r.value { return l.value < r.value }
            }
        }
    }

    static func sorted(_ names: [String]) -> [String] {
        names.sorted(by: stringLess)
    }

    /// Either Path.is_dir() (follows symlinks) or lstat's directory bit.
    static func isDirectory(_ path: String) -> Bool {
        var info = stat()
        let status = path.withCString { stat($0, &info) }
        return status == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    static func isDirNoFollow(_ path: String) -> Bool {
        var info = stat()
        let status = path.withCString { lstat($0, &info) }
        return status == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    static func isFile(_ path: String) -> Bool {
        var info = stat()
        let status = path.withCString { stat($0, &info) }
        return status == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    static func exists(_ path: String) -> Bool {
        var info = stat()
        return path.withCString { stat($0, &info) } == 0
    }

    /// st_mtime as Python's float seconds.
    static func mtime(_ path: String) -> Double? {
        var info = stat()
        let status = path.withCString { stat($0, &info) }
        guard status == 0 else { return nil }
        let seconds = Double(info.st_mtimespec.tv_sec)
            + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000.0
        return seconds
    }

    /// os.scandir names in raw order; nil when the folder cannot be opened.
    static func entries(_ folder: String) -> [String]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else {
            return nil
        }
        return names
    }

    /// Entries sorted by Python string order; empty when the folder fails.
    static func sortedEntries(_ folder: String) -> [String] {
        sorted(entries(folder) ?? [])
    }

    /// Strict UTF-8 text of a file; nil on any read or decode failure.
    static func readText(_ path: String) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// json.loads(Path(path).read_text()) when the result is an object.
    static func readJSONObject(_ path: String) -> JSONObject? {
        guard let text = readText(path),
              let value = try? JSONCodec.parse(text),
              let object = value.objectValue else {
            return nil
        }
        return object
    }

    /// json.loads(Path(path).read_text()); nil on OSError or ValueError.
    static func readJSON(_ path: String) -> JSONValue? {
        guard let text = readText(path) else { return nil }
        return try? JSONCodec.parse(text)
    }

    /// `Path(path).resolve()` without strictness: symlinks in the existing
    /// part resolve, "." and ".." fold on the rest.
    static func resolve(_ raw: String) -> String {
        let normalized = pathString(raw)
        let absolute = normalized.hasPrefix("/")
            ? normalized : join(currentDirectory(), normalized)
        var resolved = "/"
        for part in absolute.split(separator: "/") where part != "." {
            if part == ".." {
                resolved = parent(resolved)
                continue
            }
            let candidate = join(resolved, String(part))
            resolved = realpathString(candidate) ?? candidate
        }
        return resolved
    }

    private static func realpathString(_ path: String) -> String? {
        path.withCString { source -> String? in
            guard let buffer = realpath(source, nil) else { return nil }
            defer { free(UnsafeMutableRawPointer(buffer)) }
            return String(cString: buffer)
        }
    }

    static func currentDirectory() -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        let result = buffer.withUnsafeMutableBufferPointer { pointer in
            getcwd(pointer.baseAddress, pointer.count)
        }
        if result != nil {
            return buffer.withUnsafeBufferPointer { pointer in
                String(cString: pointer.baseAddress!)
            }
        }
        return FileManager.default.currentDirectoryPath
    }

    /// Python str.OSError text: "[Errno 2] No such file or directory: 'path'".
    static func osErrorText(errno code: Int32, filename: String) -> String {
        let text = String(cString: strerror(code))
        return "[Errno \(code)] \(text): \(PyText.pythonReprString(filename))"
    }

    /// Python str(value) for an operation argument: absent or JSON null is
    /// Python None, which prints "None".
    static func pyStr(_ value: JSONValue?) -> String {
        guard let value = value, !value.isNull else { return "None" }
        return ConvertPy.str(value)
    }
}

/// Python string and number coercions for `str()`, `int()` or `float()`
/// applied to JSON input.
enum PyConvert {
    enum IntParse {
        case value(Int)
        case invalid
        case overflow
    }

    static func truthy(_ value: JSONValue?) -> Bool {
        guard let value = value else { return false }
        return value.isTruthy
    }

    /// Python int(text) base 10: whitespace, optional sign, Unicode decimal
    /// digits and single underscores between digits.
    static func parseInt(_ raw: String) -> IntParse {
        let scalars = Array(PyText.strip(raw).unicodeScalars)
        var index = 0
        var negative = false
        if index < scalars.count && (scalars[index] == "+" || scalars[index] == "-") {
            negative = scalars[index] == "-"
            index += 1
        }
        var digits = ""
        var previousWasDigit = false
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "_" {
                guard previousWasDigit, index + 1 < scalars.count,
                      decimalDigitValue(scalars[index + 1]) != nil else {
                    return .invalid
                }
                previousWasDigit = false
                index += 1
                continue
            }
            guard let digit = decimalDigitValue(scalar) else { return .invalid }
            digits.append(digit)
            previousWasDigit = true
            index += 1
        }
        guard !digits.isEmpty else { return .invalid }
        let signed = (negative ? "-" : "") + digits
        guard let value = Int(signed) else { return .overflow }
        return .value(value)
    }

    private static func decimalDigitValue(_ scalar: Unicode.Scalar) -> Character? {
        if scalar.value >= 0x30 && scalar.value <= 0x39 {
            return Character(scalar)
        }
        let properties = scalar.properties
        if properties.generalCategory == .decimalNumber,
           let number = properties.numericValue, number >= 0, number <= 9,
           number == number.rounded(.towardZero) {
            return Character(Unicode.Scalar(0x30 + UInt32(number))!)
        }
        return nil
    }

    /// Python int(value); nil on TypeError or ValueError.
    static func int(_ value: JSONValue?) -> Int? {
        guard let value = value else { return nil }
        switch value {
        case .bool(let flag): return flag ? 1 : 0
        case .int(let number): return number
        case .double(let number):
            guard number.isFinite else { return nil }
            return Int(exactly: number.rounded(.towardZero))
        case .string(let text):
            return int(string: text)
        default:
            return nil
        }
    }

    static func int(string raw: String) -> Int? {
        if case .value(let number) = parseInt(raw) { return number }
        return nil
    }

    /// Python float(value); nil on TypeError or ValueError.
    static func double(_ value: JSONValue?) -> Double? {
        guard let value = value else { return nil }
        switch value {
        case .bool(let flag): return flag ? 1.0 : 0.0
        case .int(let number): return Double(number)
        case .double(let number): return number
        case .string(let text):
            return PyText.parseFloatString(text)
        default:
            return nil
        }
    }

    /// Python round(float(v)) to an integer (round half to even).
    static func roundedInt(_ value: JSONValue?) -> Int? {
        guard let number = double(value), number.isFinite else { return nil }
        let rounded = number.rounded(.toNearestOrEven)
        return Int(exactly: rounded)
    }
}
