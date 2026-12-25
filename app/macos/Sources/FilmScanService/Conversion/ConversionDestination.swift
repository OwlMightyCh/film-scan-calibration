import Foundation

/// Destination helpers shared with the conversion engine; the single
/// implementations live in Destination and Library.
enum ConversionDestination {
    /// Python string ordering: code-point (UTF-8 byte) lexicographic.
    static func pythonLess(_ a: String, _ b: String) -> Bool {
        PyFile.stringLess(a, b)
    }

    static func pythonSorted(_ names: [String]) -> [String] {
        PyFile.sorted(names)
    }

    /// destination.conflicts.
    static func conflicts(_ path: String, roll: String, frames: Int,
                          plain: Bool) -> Conflicts {
        Destination.conflicts(path: path, roll: roll, frames: frames, plain: plain)
    }
}
