import Darwin
import Foundation

public struct BootstrapError: Error, LocalizedError, CustomStringConvertible, Equatable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
    public var description: String { message }
}

/// The environment and command line for the Film Scan service.
public enum Bootstrap {
    public struct Launch: Equatable, Sendable {
        public let argv: [String]
        public let environment: [String: String]
        public let root: String
        public let appDirectory: String
        public let designDirectory: String
        public let bundled: Bool

        public init(
            argv: [String],
            environment: [String: String],
            root: String,
            appDirectory: String,
            designDirectory: String,
            bundled: Bool
        ) {
            self.argv = argv
            self.environment = environment
            self.root = root
            self.appDirectory = appDirectory
            self.designDirectory = designDirectory
            self.bundled = bundled
        }
    }

    /// Variables removed from the inherited environment before launching the
    /// service through a Python interpreter.
    public static let scrubbedVariables: [String] = [
        "PYTHONPATH",
        "PYTHONSTARTUP",
        "PYTHONHOME",
        "PYTHONNOUSERSITE",
        "PYTHONDONTWRITEBYTECODE",
    ]

    /// Resolve the running executable through `_NSGetExecutablePath` and `realpath`,
    /// as the packaged launcher does.
    public static func resolvedExecutablePath(executablePath: String? = nil) throws -> String {
        if let executablePath {
            return try realPath(executablePath)
        }
        var size: UInt32 = 1024
        while true {
            var buffer = [CChar](repeating: 0, count: Int(size))
            var needed = size
            if _NSGetExecutablePath(&buffer, &needed) == 0 {
                return try realPath(String(cString: buffer))
            }
            size = needed + 1
        }
    }

    /// `Contents/Resources` when the executable sits at `<something>.app/Contents/MacOS/<name>`.
    public static func bundleResourcesDirectory(executablePath: String? = nil) -> String? {
        guard let resolved = try? resolvedExecutablePath(executablePath: executablePath) else {
            return nil
        }
        return bundleResourcesDirectory(resolvedExecutablePath: resolved)
    }

    private static func bundleResourcesDirectory(resolvedExecutablePath resolved: String) -> String? {
        let executableURL = URL(fileURLWithPath: resolved)
        let macosDirectory = executableURL.deletingLastPathComponent()
        let contentsDirectory = macosDirectory.deletingLastPathComponent()
        let bundleDirectory = contentsDirectory.deletingLastPathComponent()
        guard macosDirectory.lastPathComponent == "MacOS",
              contentsDirectory.lastPathComponent == "Contents",
              bundleDirectory.pathExtension == "app" else {
            return nil
        }
        return contentsDirectory.appendingPathComponent("Resources").path
    }

    /// The app checkout holding `packaging/build_app.py` and `macos/Package.swift`:
    /// `FILMSCAN_APP_DIR`, or found above the running executable.
    public static func appCheckoutDirectory(
        executablePath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> String? {
        if let appDir = environment["FILMSCAN_APP_DIR"], !appDir.isEmpty {
            return trimmedTrailingSlashes(expandUserPath(appDir))
        }
        let executable: String?
        if let executablePath {
            executable = try? resolvedExecutablePath(executablePath: executablePath)
        } else {
            executable = try? resolvedExecutablePath()
        }
        guard let executable else { return nil }
        var directory = URL(fileURLWithPath: executable).deletingLastPathComponent()
        for _ in 0..<12 {
            let packaging = directory.appendingPathComponent("packaging/build_app.py").path
            let package = directory.appendingPathComponent("macos/Package.swift").path
            if fileManager.isReadableFile(atPath: packaging),
               fileManager.isReadableFile(atPath: package) {
                return directory.path
            }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path { break }
            directory = parent
        }
        return nil
    }

    /// `FILMSCAN_PROJECT`, else the parent folder when this app checkout sits
    /// inside a film-scan-calibration checkout.
    public static func projectDirectory(
        executablePath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> String? {
        if let project = environment["FILMSCAN_PROJECT"], !project.isEmpty {
            return trimmedTrailingSlashes(expandUserPath(project))
        }
        guard let appDir = appCheckoutDirectory(
            executablePath: executablePath,
            environment: environment,
            fileManager: fileManager
        ) else { return nil }
        let parent = URL(fileURLWithPath: appDir).deletingLastPathComponent().path
        let engine = join(parent, "engine")
        let data = join(parent, "data")
        var isEngine: ObjCBool = false
        var isData: ObjCBool = false
        guard fileManager.fileExists(atPath: engine, isDirectory: &isEngine),
              isEngine.boolValue,
              fileManager.fileExists(atPath: data, isDirectory: &isData),
              isData.boolValue else {
            return nil
        }
        return parent
    }

    /// Compute the service command line and environment.
    ///
    /// Inside a bundle `<bundle>/Contents/MacOS/filmscan-service` runs the native
    /// service with the staged project under `Contents/Resources/project` and the
    /// calibration packs under `Contents/Resources/calibration`. Outside a bundle
    /// `FILMSCAN_SERVICE` selects the native executable and `FILMSCAN_PYTHON` starts
    /// the service through a Python interpreter.
    public static func resolve(
        executablePath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) throws -> Launch {
        let resolved = try resolvedExecutablePath(executablePath: executablePath)

        if let resources = bundleResourcesDirectory(resolvedExecutablePath: resolved) {
            let service = URL(fileURLWithPath: resources)
                .deletingLastPathComponent()
                .appendingPathComponent("MacOS/filmscan-service")
                .path
            return try resolveBundledService(
                resources: resources,
                service: service,
                environment: environment,
                fileManager: fileManager
            )
        }

        if let service = environment["FILMSCAN_SERVICE"], !service.isEmpty {
            return try resolveService(
                service: service,
                executablePath: resolved,
                environment: environment,
                fileManager: fileManager
            )
        }
        if let python = environment["FILMSCAN_PYTHON"], !python.isEmpty {
            return try resolvePythonService(
                python: python,
                executablePath: resolved,
                environment: environment,
                fileManager: fileManager
            )
        }
        throw BootstrapError(
            "Film Scan: not inside an app bundle and FILMSCAN_SERVICE is not set; "
                + "set FILMSCAN_SERVICE to filmscan-service or FILMSCAN_PYTHON to the "
                + "Python reference interpreter"
        )
    }

    /// The native service inside a bundle: `Contents/MacOS/filmscan-service`,
    /// `Contents/Frameworks/libscancore.dylib`, the staged project, design assets
    /// and calibration packs under `Contents/Resources`, and the bundled ExifTool
    /// first on PATH. No Python variable is passed on.
    private static func resolveBundledService(
        resources: String,
        service: String,
        environment: [String: String],
        fileManager: FileManager
    ) throws -> Launch {
        let contents = URL(fileURLWithPath: resources).deletingLastPathComponent()
        let dylib = contents.appendingPathComponent("Frameworks/libscancore.dylib").path
        let stagedProject = join(resources, "project")
        let designDirectory = join(resources, "design")
        let calibration = join(resources, "calibration")
        let binDirectory = join(resources, "bin")

        guard isExecutableFile(service, fileManager: fileManager) else {
            throw BootstrapError("Film Scan: bundled filmscan-service missing at \(service)")
        }
        guard fileManager.isReadableFile(atPath: dylib) else {
            throw BootstrapError("Film Scan: bundled libscancore missing at \(dylib)")
        }
        guard isDirectory(stagedProject, fileManager: fileManager) else {
            throw BootstrapError("Film Scan: bundled project missing at \(stagedProject)")
        }
        guard isDirectory(calibration, fileManager: fileManager) else {
            throw BootstrapError(
                "Film Scan: bundled calibration packs missing at \(calibration)"
            )
        }

        var env = scrubService(environment)
        env["FILMSCAN_PROJECT"] = stagedProject
        env["FILMSCAN_CALIB_PACKS"] = calibration
        env["PATH"] = prepend(binDirectory, to: env["PATH"])

        return Launch(
            argv: [service],
            environment: env,
            root: stagedProject,
            appDirectory: stagedProject,
            designDirectory: designDirectory,
            bundled: true
        )
    }

    /// Outside a bundle `FILMSCAN_SERVICE` selects the native executable.
    private static func resolveService(
        service: String,
        executablePath: String,
        environment: [String: String],
        fileManager: FileManager
    ) throws -> Launch {
        let path = trimmedTrailingSlashes(expandUserPath(service))
        guard isExecutableFile(path, fileManager: fileManager) else {
            throw BootstrapError("Film Scan: filmscan-service missing at \(path)")
        }
        guard let project = projectDirectory(
            executablePath: executablePath,
            environment: environment,
            fileManager: fileManager
        ) else {
            throw BootstrapError(
                "Film Scan: cannot find the film-scan-calibration checkout; set "
                    + "FILMSCAN_PROJECT to the checkout path"
            )
        }
        let appDir = appCheckoutDirectory(
            executablePath: executablePath,
            environment: environment,
            fileManager: fileManager
        )
        let designDirectory = appDir.map { join($0, "design") }
            ?? join(FileManager.default.currentDirectoryPath, "design")
        var env = scrubService(environment)
        env["FILMSCAN_PROJECT"] = project
        return Launch(
            argv: [path],
            environment: env,
            root: project,
            appDirectory: appDir ?? "",
            designDirectory: designDirectory,
            bundled: false
        )
    }

    /// `FILMSCAN_PYTHON` starts the service through a Python interpreter for comparison.
    private static func resolvePythonService(
        python: String,
        executablePath: String,
        environment: [String: String],
        fileManager: FileManager
    ) throws -> Launch {
        guard let project = projectDirectory(
            executablePath: executablePath,
            environment: environment,
            fileManager: fileManager
        ) else {
            throw BootstrapError(
                "Film Scan: cannot find the film-scan-calibration checkout; set "
                    + "FILMSCAN_PROJECT to the checkout path"
            )
        }
        guard let appDirectory = appCheckoutDirectory(
            executablePath: executablePath,
            environment: environment,
            fileManager: fileManager
        ) else {
            throw BootstrapError(
                "Film Scan: cannot find the app checkout; set FILMSCAN_APP_DIR to "
                    + "the Film Scan checkout"
            )
        }
        let expanded = expandUserPath(python)
        var env = scrub(environment)
        env["FILMSCAN_PROJECT"] = project
        env["FILMSCAN_ROOT"] = project
        env["FILMSCAN_APP_DIR"] = appDirectory
        env["FILMSCAN_PYTHON"] = expanded
        env["PYTHONPATH"] = appDirectory
        return Launch(
            argv: [expanded, "-B", "-m", "filmscan.service"],
            environment: env,
            root: project,
            appDirectory: appDirectory,
            designDirectory: join(appDirectory, "design"),
            bundled: false
        )
    }

    private static func realPath(_ path: String) throws -> String {
        guard let resolved = realpath(path, nil) else {
            let reason = String(cString: strerror(errno))
            throw BootstrapError("Film Scan: cannot resolve the executable path: \(reason)")
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func scrub(_ environment: [String: String]) -> [String: String] {
        var env: [String: String] = [:]
        for (key, value) in environment {
            if key.hasPrefix("DYLD_") {
                continue
            }
            if scrubbedVariables.contains(key) {
                continue
            }
            env[key] = value
        }
        return env
    }

    /// The native service needs no Python: drop every `PYTHON*` and `DYLD_*`
    /// variable and the environment-only selector variables.
    private static func scrubService(_ environment: [String: String]) -> [String: String] {
        var env: [String: String] = [:]
        for (key, value) in environment {
            if key.hasPrefix("DYLD_") || key.hasPrefix("PYTHON") {
                continue
            }
            if [
                "FILMSCAN_ROOT", "FILMSCAN_APP_DIR", "FILMSCAN_NATIVE",
                "FILMSCAN_CALIBRATION_CATALOGUE", "FILMSCAN_PYTHON", "FILMSCAN_SERVICE",
            ].contains(key) {
                continue
            }
            env[key] = value
        }
        return env
    }

    private static func expandUserPath(_ path: String) -> String {
        guard path.hasPrefix("~") else { return path }
        let home = ProcessInfo.processInfo.environment["HOME"].flatMap {
            $0.isEmpty ? nil : $0
        } ?? NSHomeDirectory()
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + String(path.dropFirst(1)) }
        return path
    }

    private static func isExecutableFile(_ path: String, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return false
        }
        return fileManager.isExecutableFile(atPath: path)
    }

    private static func isDirectory(_ path: String, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory) else {
            return false
        }
        return isDirectory.boolValue
    }

    private static func prepend(_ directory: String, to path: String?) -> String {
        guard let path, !path.isEmpty else {
            return directory
        }
        return directory + ":" + path
    }

    private static func trimmedTrailingSlashes(_ path: String) -> String {
        var out = path
        while out.count > 1 && out.hasSuffix("/") {
            out.removeLast()
        }
        return out
    }

    private static func join(_ base: String, _ relative: String) -> String {
        URL(fileURLWithPath: base).appendingPathComponent(relative).path
    }
}
