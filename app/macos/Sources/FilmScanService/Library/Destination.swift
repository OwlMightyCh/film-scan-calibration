import Foundation

/// Where an export or calibration result goes.
public struct Destination: Equatable, Sendable {
    public var path: String?
    public var problem: String?
    public var volume: String
    public var report: Bool

    public init(path: String?, problem: String?, volume: String = "", report: Bool = false) {
        self.path = path
        self.problem = problem
        self.volume = volume
        self.report = report
    }

    /// True when name is not one folder name
    /// (empty, '/', ':' or leading '.').
    public static func subfolderProblem(_ name: String?) -> Bool {
        guard let name = name, !name.isEmpty else { return true }
        if name.contains("/") || name.contains(":") || name.hasPrefix(".") {
            return true
        }
        return false
    }

    /// /Volumes/<name> when the folder lies under an
    /// absent mount, else nil.
    private static func volumeOf(_ folder: String) -> String? {
        let norm = PyFile.pathString(folder)
        if !norm.hasPrefix("/") || norm.hasPrefix("//") { return nil }
        let parts = norm.dropFirst().split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard parts.count >= 2, parts[0] == "Volumes" else { return nil }
        let name = parts[1]
        if !name.isEmpty && !PyFile.isDirectory("/Volumes/" + name) {
            return name
        }
        return nil
    }

    private static func ancestors(_ path: String) -> [String] {
        var list = [path]
        var current = path
        while true {
            let parent = PyPath.parent(current)
            if parent == current { break }
            list.append(parent)
            current = parent
        }
        return list
    }

    private static func nearestExisting(_ path: String) -> String? {
        for candidate in ancestors(path) {
            if PyFile.exists(candidate) { return candidate }
        }
        return nil
    }

    private static func writable(_ path: String) -> Bool {
        guard PyFile.isDirectory(path) else { return false }
        return access(path, W_OK | X_OK) == 0
    }

    /// Check a target folder (plus optional subfolder).
    public static func check(folder: String?, subfolder: String?,
                             createFolder: Bool = false) -> Destination {
        guard let folder = folder, !folder.isEmpty else {
            return Destination(path: nil, problem: "missing")
        }
        let base = PyFile.expand(folder)
        if let volume = volumeOf(base) {
            return Destination(path: nil, problem: "disconnected", volume: volume)
        }
        let baseExists = PyFile.exists(base)
        if baseExists && PyFile.isFile(base) {
            return Destination(path: nil, problem: "not_a_folder")
        }
        if !baseExists && !createFolder {
            return Destination(path: nil, problem: "missing")
        }
        if let subfolder = subfolder, subfolderProblem(subfolder) {
            return Destination(path: nil, problem: "bad_subfolder")
        }
        let target = subfolder.map { PyFile.join(base, $0) } ?? base
        if PyFile.exists(target) && PyFile.isFile(target) {
            return Destination(path: nil, problem: "not_a_folder")
        }
        let probe: String?
        if baseExists {
            probe = PyFile.exists(target) ? target : base
        } else {
            probe = nearestExisting(base)
        }
        if let probe = probe, !writable(probe) {
            // A cancelled run may have removed the folder it made since the look above.
            let vanished = baseExists && probe == target && !PyFile.exists(target)
            if !(vanished && writable(base)) {
                return Destination(path: nil, problem: "not_writable")
            }
        }
        let report = PyFile.isFile(PyFile.join(target, "report.json"))
        return Destination(path: target, problem: nil, volume: "", report: report)
    }
}

/// Existing files a new export would replace.
public struct Conflicts: Equatable, Sendable {
    public var names: [String]
    public var remove: [String]
    public var removeExrs: Int
    public var removeRecords: [String]
    public var keepExrs: Int
    public var suffix: String
    public var record: String

    public init(names: [String] = [], remove: [String] = [], removeExrs: Int = 0,
                removeRecords: [String] = [], keepExrs: Int = 0,
                suffix: String = "", record: String = "") {
        self.names = names
        self.remove = remove
        self.removeExrs = removeExrs
        self.removeRecords = removeRecords
        self.keepExrs = keepExrs
        self.suffix = suffix
        self.record = record
    }
}

extension Destination {
    /// Existing files a new export of <roll> would
    /// replace or collide with.
    public static func conflicts(path: String, roll: String, frames: Int,
                                 plain: Bool) -> Conflicts {
        let folder = PyFile.pathString(path)
        let frameCount = max(0, frames)
        var newFrameNames: [String] = frameCount > 0
            ? (1...frameCount).map { String(format: "%04d.exr", $0) }
            : []
        if plain { newFrameNames.append("plain.exr") }
        let recordName = roll + ".json"
        let newNames = newFrameNames + [recordName]

        let isDir = PyFile.isDirectory(folder)
        var existingFiles = Set<String>()
        var exrFiles: [String] = []
        if isDir, let names = PyFile.entries(folder) {
            for name in names {
                let entry = PyFile.join(folder, name)
                if PyFile.isFile(entry) {
                    existingFiles.insert(name)
                }
                if name.lowercased().hasSuffix(".exr") {
                    exrFiles.append(entry)
                }
            }
        }

        let names = PyFile.sorted(newNames.filter { existingFiles.contains($0) })
        var remove = Set(names)

        var owners: [String: String] = [:]
        for path in exrFiles {
            if let owner = Library.exrRecordName(path) {
                owners[PyFile.name(path)] = owner
            }
        }

        if existingFiles.contains(recordName) {
            for (exrName, owner) in owners where owner == recordName {
                remove.insert(exrName)
            }
        }

        var anchorNames = Set<String>()
        if isDir {
            for record in Library.anchorRecords(folder) {
                anchorNames.insert(PyFile.name(record))
            }
        }
        for anchorName in PyFile.sorted(Array(anchorNames)) {
            if anchorName == recordName { continue }
            let owned = owners.filter { $0.value == anchorName }.map { $0.key }
            if !owned.isEmpty && owned.allSatisfy({ remove.contains($0) }) {
                remove.insert(anchorName)
            }
        }

        let removeNames = PyFile.sorted(Array(remove))
        let removeExrs = removeNames.filter { $0.lowercased().hasSuffix(".exr") }.count
        let removeRecords = PyFile.sorted(
            removeNames.filter { !$0.lowercased().hasSuffix(".exr") })
        let keepExrs = max(0, exrFiles.count - removeExrs)
        let recordTaken = existingFiles.contains(recordName)

        func exists(_ name: String) -> Bool {
            PyFile.exists(PyFile.join(folder, name))
        }

        var index = 1
        var suffix: String
        var candidateRecord: String
        while true {
            if recordTaken {
                suffix = "_\(index + 1)"
            } else if index == 1 {
                suffix = "_" + roll
            } else {
                suffix = "_\(roll)_\(index)"
            }
            candidateRecord = recordTaken ? "\(roll)\(suffix).json" : recordName
            let candidateFrames = newFrameNames.map {
                String($0.dropLast(4)) + suffix + ".exr"
            }
            if !(candidateFrames + [candidateRecord]).contains(where: exists) {
                break
            }
            index += 1
        }
        return Conflicts(names: names, remove: removeNames, removeExrs: removeExrs,
                         removeRecords: removeRecords, keepExrs: keepExrs,
                         suffix: suffix, record: candidateRecord)
    }

    /// Path if it does not exist, else
    /// path_2, path_3, ...
    public static func nextFreeFolder(_ path: String) -> String {
        let normalized = PyFile.pathString(path)
        if !PyFile.exists(normalized) { return normalized }
        let parent = PyPath.parent(normalized)
        let name = PyFile.name(normalized)
        var index = 2
        while true {
            let candidate = PyFile.join(parent, "\(name)_\(index)")
            if !PyFile.exists(candidate) { return candidate }
            index += 1
        }
    }
}
