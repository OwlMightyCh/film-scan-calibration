import Foundation

/// Environment-derived locations: the engine checkout, the settings file and
/// the app log.
public enum Paths {
    public static func homeDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let home = environment["HOME"], !home.isEmpty {
            return home
        }
        return NSHomeDirectory()
    }

    /// `pathlib.Path.expanduser` for the two forms `~` and `~/...`.
    public static func expandTilde(
        _ path: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        guard path.hasPrefix("~") else { return path }
        if path == "~" {
            return homeDirectory(environment: environment)
        }
        if path.hasPrefix("~/") {
            return homeDirectory(environment: environment) + String(path.dropFirst(1))
        }
        return path
    }

    /// The film-scan-calibration checkout root: FILMSCAN_ROOT, else
    /// FILMSCAN_PROJECT (paths.py:root).
    public static func projectRoot(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> String {
        if let override = environment["FILMSCAN_ROOT"], !override.isEmpty {
            return resolvedPath(expandTilde(override, environment: environment))
        }
        guard let project = environment["FILMSCAN_PROJECT"], !project.isEmpty else {
            throw ServiceError.runtime(
                "FILMSCAN_PROJECT is not set: set FILMSCAN_PROJECT to the "
                    + "film-scan-calibration checkout path")
        }
        let expanded = expandTilde(project, environment: environment)
        return resolvedPath(expanded)
    }

    private static func resolvedPath(_ path: String) -> String {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        return url.resolvingSymlinksInPath().path
    }

    /// Build metadata from `app_build.json` in the checkout, or an empty object
    /// (paths.py:build_info).
    public static func buildInfo(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> JSONObject {
        guard let root = try? projectRoot(environment: environment) else {
            return JSONObject()
        }
        let path = URL(fileURLWithPath: root).appendingPathComponent("app_build.json")
        guard let data = try? Data(contentsOf: path),
              let text = String(data: data, encoding: .utf8),
              let value = try? JSONCodec.parse(text),
              let object = value.objectValue else {
            return JSONObject()
        }
        return object
    }

    /// The app log file: FILMSCAN_LOG, else the Logs folder.
    public static func logPath(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let override = environment["FILMSCAN_LOG"], !override.isEmpty {
            return expandTilde(override, environment: environment)
        }
        return homeDirectory(environment: environment)
            + "/Library/Logs/Film Scan/filmscan.log"
    }

    /// The default settings file. The service's
    /// FILMSCAN_SETTINGS override is applied in `settingsFromEnvironment`.
    public static func defaultSettingsPath(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        return homeDirectory(environment: environment)
            + "/Library/Application Support/Film Scan/settings.json"
    }
}
