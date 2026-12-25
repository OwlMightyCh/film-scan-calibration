import Foundation

/// An error carrying the Python exception type name the wire reports
/// (`ValueError: ...`, `TypeError: ...`), so tests and the window see the
/// same `ErrorType: message` text.
public struct ServiceError: Error, Equatable, Sendable {
    public let type: String
    public let message: String

    public init(_ type: String, _ message: String) {
        self.type = type
        self.message = message
    }

    public static func value(_ message: String) -> ServiceError {
        ServiceError("ValueError", message)
    }

    public static func typeError(_ message: String) -> ServiceError {
        ServiceError("TypeError", message)
    }

    public static func runtime(_ message: String) -> ServiceError {
        ServiceError("RuntimeError", message)
    }

    public static func os(_ message: String) -> ServiceError {
        ServiceError("OSError", message)
    }

}

public extension Error {
    /// The exception type name and message used in error responses and logs.
    func serviceErrorInfo() -> (type: String, message: String) {
        if let error = self as? ServiceError {
            return (error.type, error.message)
        }
        let name = String(describing: Swift.type(of: self))
        if let localized = self as? LocalizedError, let description = localized.errorDescription {
            return (name, description)
        }
        let description = String(describing: self)
        if description == name || description.isEmpty {
            return (name, "")
        }
        return (name, description)
    }
}

public func formattedError(_ error: Error) -> String {
    let info = error.serviceErrorInfo()
    return info.message.isEmpty ? info.type : "\(info.type): \(info.message)"
}

public func tracebackText(_ error: Error) -> String {
    "Traceback (most recent call last):\n\(formattedError(error))"
}

public func oneLineText(_ text: String) -> String {
    text.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
}

extension ServiceError {
    static func posix(_ code: Int32, _ path: String, to destination: String? = nil) -> ServiceError {
        let type: String
        switch code {
        case EACCES, EPERM: type = "PermissionError"
        case ENOENT: type = "FileNotFoundError"
        case EISDIR: type = "IsADirectoryError"
        case ENOTDIR: type = "NotADirectoryError"
        case EEXIST: type = "FileExistsError"
        default: type = "OSError"
        }
        var message = "[Errno \(code)] \(String(cString: strerror(code))): \(pythonPathRepr(path))"
        if let destination { message += " -> " + pythonPathRepr(destination) }
        return ServiceError(type, message)
    }

    private static func pythonPathRepr(_ path: String) -> String {
        let quote: Unicode.Scalar = path.unicodeScalars.contains("'") && !path.unicodeScalars.contains("\"") ? "\"" : "'"
        var result = String(quote)
        for scalar in path.unicodeScalars {
            switch scalar {
            case quote, "\\": result += "\\" + String(scalar)
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            case " ": result += " "
            default:
                switch scalar.properties.generalCategory {
                case .control, .format, .privateUse, .surrogate, .unassigned,
                     .spaceSeparator, .lineSeparator, .paragraphSeparator:
                    let format = scalar.value <= 0xff ? "\\x%02x" : scalar.value <= 0xffff ? "\\u%04x" : "\\U%08x"
                    result += String(format: format, scalar.value)
                default: result.unicodeScalars.append(scalar)
                }
            }
        }
        return result + String(quote)
    }
}
