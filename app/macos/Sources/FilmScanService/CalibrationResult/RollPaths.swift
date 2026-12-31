import Darwin
import Foundation

/// pathlib-compatible helpers the calibration modules share, forwarding to
/// PathUtil.
enum CalibrationRollPath {
    /// Path(path).name.
    static func name(_ path: String) -> String {
        PyFile.name(path)
    }

    /// Path(path) string: posixPathString keeps "..", collapses "." and
    /// repeated slashes.
    static func normalize(_ path: String) -> String {
        PyFile.pathString(path)
    }

    static func readJSON(_ path: String) -> JSONValue? {
        PyFile.readJSON(path)
    }

    /// Path(path).expanduser().resolve().
    static func resolve(_ path: String, home: String = Paths.homeDirectory()) -> String {
        PyFile.resolve(PyPath.expandUser(path, home: home))
    }
}
