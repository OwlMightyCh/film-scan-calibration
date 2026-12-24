import CScanCore
import Foundation

/// Calls into the ScanCore C ABI with the service's error mapping and JSON codec.
///
/// Every helper checks the returned status and turns `sc_last_error` into a
/// `ServiceError` (SC_ERR_INVALID -> ValueError, SC_ERR_IO -> OSError, any
/// other status -> RuntimeError, message text kept). A malloc'd result string
/// is released with `sc_free` on every path, including failures and parse
/// errors. NULL out pointers come back as nil.
public enum ScanCore {
    /// `sc_last_error` text for the calling thread, "" after a success.
    public static func lastError() -> String {
        guard let pointer = sc_last_error() else { return "" }
        return String(cString: pointer)
    }

    /// Maps one scancore status code (scancore.h statuses) to a ServiceError.
    public static func error(forStatus code: Int32, what: String = "") -> ServiceError {
        let message = lastError()
        let text = message.isEmpty ? what : message
        switch code {
        case Int32(SC_ERR_INVALID):
            return ServiceError.value(text)
        case Int32(SC_ERR_IO):
            return ServiceError.os(text)
        default:
            return ServiceError.runtime(text)
        }
    }

    /// Throws the mapped ServiceError when `code` is not SC_OK.
    public static func check(_ code: Int32, what: String = "") throws {
        if code == Int32(SC_OK) { return }
        throw error(forStatus: code, what: what)
    }

    /// Runs `body` with `text` as a null-terminated UTF-8 byte string. The
    /// bytes are passed unchanged (no Unicode normalisation), so a decomposed
    /// file-system name reaches open() as it is. The pointer is valid only
    /// inside `body`.
    public static func withCString<T>(
        _ text: String, _ body: (UnsafePointer<CChar>) throws -> T
    ) rethrows -> T {
        try text.utf8CString.withUnsafeBufferPointer { buffer in
            try body(UnsafePointer(buffer.baseAddress!))
        }
    }

    /// `withCString` for an optional string; nil passes NULL.
    public static func withOptionalCString<T>(
        _ text: String?, _ body: (UnsafePointer<CChar>?) throws -> T
    ) rethrows -> T {
        if let text = text {
            return try withCString(text) { try body($0) }
        }
        return try body(nil)
    }

    /// Calls a ScanCore function that returns a status and writes a malloc'd
    /// UTF-8 string through its out parameter. Returns nil when the function
    /// wrote NULL.
    public static func callString(
        _ what: String = "",
        _ body: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32
    ) throws -> String? {
        var out: UnsafeMutablePointer<CChar>?
        let code = body(&out)
        defer {
            if let pointer = out { sc_free(UnsafeMutableRawPointer(pointer)) }
        }
        try check(code, what: what)
        guard let pointer = out else { return nil }
        return String(cString: pointer)
    }

    /// `callString` parsed as JSON; nil when the out pointer is NULL.
    public static func callJSONOptional(
        _ what: String = "",
        _ body: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32
    ) throws -> JSONValue? {
        guard let text = try callString(what, body) else { return nil }
        return try JSONCodec.parse(text)
    }

    /// `callString` parsed as JSON; a NULL out pointer is an error.
    public static func callJSON(
        _ what: String = "",
        _ body: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32
    ) throws -> JSONValue {
        guard let value = try callJSONOptional(what, body) else {
            throw ServiceError.runtime("\(what): no JSON returned")
        }
        return value
    }

    /// Calls a ScanCore function that returns only a status.
    public static func callStatus(
        _ what: String = "",
        _ body: () -> Int32
    ) throws {
        try check(body(), what: what)
    }
}
