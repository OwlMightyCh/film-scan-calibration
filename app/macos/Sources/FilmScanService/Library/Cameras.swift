import Foundation

/// Camera table, labels, ordering and scan extensions.
public enum Cameras {
    /// preflight.RAW_EXTS.
    public static let rawExts: [String] = [
        ".dng", ".arw", ".arq", ".cr2", ".cr3", ".nef", ".nrw", ".raf",
    ]
    /// preflight.TIFF_EXTS.
    public static let tiffExts: [String] = [".tif", ".tiff"]

    /// preflight.PUBLISHED_CAMERAS, in table order.
    public static let published: [(key: String, label: String)] = [
        ("Canon_EOS_R5", "Canon EOS R5, R5 C"),
        ("Canon_EOS_R5m2", "Canon EOS R5 Mark II"),
        ("Fujifilm_GFX_100", "Fujifilm GFX 100, 100S"),
        ("Nikon_D850", "Nikon D850"),
        ("Sony_ILCE-7RM2", "Sony a7R II"),
        ("Sony_ILCE-7RM3", "Sony a7R III"),
        ("Sony_ILCE-7RM4", "Sony a7R IV, a7R V"),
        ("QHYCCD_QHY600M-PH", "QHYCCD QHY600M-PH"),
        ("monochrome", "Monochrome (general)"),
    ]

    /// preflight.camera_names: camera folder names with a build under builds/
    /// (C-41 or ECN-2).
    public static func cameraNames(root overrideRoot: String? = nil) -> [String] {
        let root: String
        if let overrideRoot = overrideRoot {
            root = overrideRoot
        } else {
            do {
                root = try Paths.projectRoot()
            } catch {
                return []
            }
        }
        let builds = PyFile.join(root, "builds")
        let camerasDir = PyFile.join(PyFile.join(root, "data"), "cameras")
        guard let dirs = PyFile.entries(builds) else { return [] }
        var names = Set<String>()
        for name in dirs where !name.hasPrefix("_") {
            let folder = PyFile.join(builds, name)
            if !PyFile.isDirectory(folder) { continue }
            let ecn2 = PyFile.isFile(
                PyFile.join(PyFile.join(folder, "ecn2"), "Vision3 to ADX16.cube"))
            var statusm = false
            let c41 = PyFile.join(folder, "c41")
            if PyFile.isDirectory(c41) {
                statusm = (PyFile.entries(c41) ?? []).contains {
                    $0.hasSuffix("_StatusM.cube")
                }
            }
            let hasSSF = PyFile.isFile(
                PyFile.join(camerasDir, name + "_ssf.json"))
            if ecn2 || (statusm && hasSSF) {
                names.insert(name)
            }
        }
        return orderCameras(names)
    }

    /// preflight.camera_label.
    public static func cameraLabel(_ name: String?) -> String {
        guard let name = name else { return "" }
        if let entry = published.first(where: { $0.key == name }) {
            return entry.label
        }
        return PyText.strip(name.replacingOccurrences(of: "_", with: " "))
    }

    /// preflight.order_cameras: published cameras in their fixed order, then
    /// any other by name.
    public static func orderCameras(_ names: Set<String>) -> [String] {
        var known: [String] = []
        for entry in published where names.contains(entry.key) {
            known.append(entry.key)
        }
        let rest = PyFile.sorted(Array(names.subtracting(known)))
        return known + rest
    }
}
