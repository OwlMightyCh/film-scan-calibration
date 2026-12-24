import Foundation

/// The EXR frames of a roll folder and whether a folder holds a roll.
public enum CalibrationRoll {
    /// *.exr frames except plain and the session's dmin
    /// frame, sorted by name.
    public static func frames(_ roll: String) -> [String] {
        let folder = PyFile.pathString(roll)
        var skip: Set<String> = ["plain.exr"]
        if let path = Library.rollJSONPath(folder),
           let value = PyFile.readJSON(path),
           case .object(let data) = value,
           let frames = data["frames"]?.objectValue,
           let dmin = frames["dmin"]?.objectValue,
           let channel = dmin["R"]?.objectValue,
           case .string(let name)? = channel["file"],
           !name.isEmpty {
            skip.insert(name)
        }
        var found: [String] = []
        for name in PyFile.sortedEntries(folder) where name.hasSuffix(".exr") {
            if !skip.contains(name) {
                found.append(PyFile.join(folder, name))
            }
        }
        return found
    }

    public static func isRoll(_ folder: String) -> Bool {
        let path = PyFile.pathString(folder)
        let rollFrames = frames(path)
        if rollFrames.isEmpty { return false }
        if Library.rollJSONPath(path) != nil { return true }
        let records = Library.anchorRecords(path)
        if records.count > 1 {
            for frame in rollFrames where Library.rollJSONPath(path, frame: frame) != nil {
                return true
            }
        }
        return false
    }
}
