import Foundation
import Observation

/// The service operations `AppStore` drives; injectable for tests and fixtures.
public protocol ServiceClientProtocol: AnyObject, Sendable {
    var events: AsyncStream<ServiceEvent> { get }
    @MainActor func request(_ op: String, _ args: [String: JSONValue]) async throws -> JSONValue
    func stop()
}

extension ServiceClient: ServiceClientProtocol {}

@MainActor
@Observable
public final class AppStore {
    public enum ConnectionState: Equatable, Sendable {
        case starting
        case ready
        case terminated(status: Int32)
        case failed(String)
    }

    public static let maxLogLines = 200

    public private(set) var connection: ConnectionState = .starting
    public private(set) var build: JSONValue = .null
    public private(set) var snapshots: [String: JSONValue] = [:]
    public private(set) var settings: JSONValue = .null
    public private(set) var logLines: [String] = []
    public var lastError: String?
    /// Receives service events outside snapshots, logs and lifecycle (`reveal`, `quit`, `clipboard`).
    public var serviceEventHandler: (@MainActor (String, JSONValue) -> Void)?
    /// The Calibration Results tab shown (`0` Resolve values, `1` Diagnostics),
    /// shared by the workspace and the inspector.
    public var resultsTab: Int = 0

    public var appSnapshot: JSONValue { snapshots["app"] ?? .null }
    public var convertSnapshot: JSONValue { snapshots["convert"] ?? .null }
    public var calibrateSnapshot: JSONValue { snapshots["calibrate"] ?? .null }

    @ObservationIgnored private var client: (any ServiceClientProtocol)?
    @ObservationIgnored private var injectedClient: (any ServiceClientProtocol)?
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var stopping = false

    public init() {}

    public init(client: any ServiceClientProtocol) {
        self.injectedClient = client
    }

    public func start() {
        guard !started else { return }
        started = true
        connection = .starting
        if let injectedClient {
            self.client = injectedClient
            self.injectedClient = nil
            eventTask = Task { @MainActor [weak self] in
                for await event in injectedClient.events {
                    self?.handle(event)
                }
            }
            return
        }
        do {
            let launch = try Bootstrap.resolve()
            let client = try ServiceClient(launch: launch)
            self.client = client
            eventTask = Task { @MainActor [weak self] in
                for await event in client.events {
                    self?.handle(event)
                }
            }
        } catch {
            let message = error.localizedDescription
            connection = .failed(message)
            lastError = message
        }
    }

    public func shutdown() {
        guard !stopping else { return }
        stopping = true
        client?.stop()
        client = nil
    }

    /// Send an intent to the service. Failures are published in `lastError`.
    public func send(_ op: String, _ args: [String: JSONValue] = [:]) {
        send(op, args, completion: {})
    }

    /// Send an intent to the service, calling `completion` on the main actor once
    /// the service has answered (or immediately when no service is running).
    public func send(
        _ op: String,
        _ args: [String: JSONValue] = [:],
        completion: @escaping @MainActor () -> Void
    ) {
        send(op, args, reply: { _ in completion() })
    }

    /// Send an intent and pass the service's reply on: nil when it failed or no
    /// service is running.
    public func send(
        _ op: String,
        _ args: [String: JSONValue] = [:],
        reply: @escaping @MainActor (JSONValue?) -> Void
    ) {
        guard let client else {
            lastError = "The Film Scan service is not running."
            reply(nil)
            return
        }
        Task { @MainActor [weak self] in
            var answer: JSONValue?
            do {
                let result = try await client.request(op, args)
                self?.apply(op: op, result: result)
                answer = result
            } catch let error as ServiceError {
                self?.lastError = error.message
            } catch is CancellationError {
            } catch {
                self?.lastError = error.localizedDescription
            }
            reply(answer)
        }
    }

    private func apply(op: String, result: JSONValue) {
        if op.hasPrefix("settings."), result.object != nil {
            settings = result
        }
    }

    private func handle(_ event: ServiceEvent) {
        switch event {
        case .ready(_, let build):
            self.build = build
            connection = .ready
            refreshSettings()
        case .snapshot(let flow, let data):
            let previous = snapshots[flow]
            snapshots[flow] = data
            guard flow == "app" else { break }
            if let value = data["settings"], value != .null {
                settings = value
            } else if Self.settingsKeys.contains(where: { previous?[$0] != data[$0] }) {
                refreshSettings()
            }
        case .log(_, let text):
            appendLog(text)
        case .terminated(let status):
            connection = .terminated(status: status)
        case .other(let name, let payload):
            serviceEventHandler?(name, payload)
        }
    }

    /// Parts of the app snapshot that change when the service itself saves settings: first run,
    /// an opened folder, a finished roll.
    private static let settingsKeys = ["state", "empty", "recent_menu"]

    private func appendLog(_ text: String) {
        logLines.append(text)
        if logLines.count > Self.maxLogLines {
            logLines.removeFirst(logLines.count - Self.maxLogLines)
        }
    }

    private func refreshSettings() {
        guard let client else { return }
        Task { @MainActor [weak self] in
            guard let result = try? await client.request("settings.get", [:]),
                  result.object != nil else {
                return
            }
            self?.settings = result
        }
    }
}

// MARK: - Screen fixtures

private struct FixtureError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

extension AppStore {
    /// Directory holding the generated screen fixtures (`Tests/Fixtures/screens`).
    public static var fixturesDirectory: URL {
        let environment = ProcessInfo.processInfo.environment
        if let override = environment["FILMSCAN_SCREEN_FIXTURES"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        if let found = findFixturesDirectory() {
            return found
        }
#if DEBUG
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Tests/Fixtures/screens", isDirectory: true)
#else
        return URL(fileURLWithPath: "Tests/Fixtures/screens", isDirectory: true)
#endif
    }

    private static func findFixturesDirectory() -> URL? {
        let fileManager = FileManager.default
        var starts: [URL] = [
            URL(fileURLWithPath: fileManager.currentDirectoryPath, isDirectory: true),
        ]
        if let executable = Bundle.main.executableURL {
            starts.append(executable.deletingLastPathComponent())
        }
        if let argument = CommandLine.arguments.first, !argument.isEmpty {
            let expanded = (argument as NSString).expandingTildeInPath
            starts.append(URL(fileURLWithPath: expanded).standardizedFileURL.deletingLastPathComponent())
        }
        let relatives = [
            "Tests/Fixtures/screens",
            "macos/Tests/Fixtures/screens",
        ]
        for start in starts {
            var directory = start.standardizedFileURL
            for _ in 0..<12 {
                for relative in relatives {
                    let candidate = directory.appendingPathComponent(relative, isDirectory: true)
                    var isDirectory: ObjCBool = false
                    if fileManager.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
                       isDirectory.boolValue {
                        return candidate
                    }
                }
                let parent = directory.deletingLastPathComponent()
                if parent.path == directory.path { break }
                directory = parent
            }
        }
        return nil
    }

    /// Load a saved screen fixture without starting a service process. Relative
    /// image paths are resolved against the fixture directory.
    public static func fixture(named name: String, in directory: URL? = nil) -> AppStore {
        let store = AppStore()
        store.started = true
        do {
            let base = directory ?? fixturesDirectory
            let url = try fixtureURL(named: name, in: base)
            let data = try Data(contentsOf: url)
            let decoded = try JSONDecoder().decode(JSONValue.self, from: data)
            let resolved = resolveImagePaths(
                in: decoded,
                base: url.deletingLastPathComponent()
            )
            guard let object = resolved.object else {
                throw FixtureError(message: "fixture \(url.lastPathComponent) is not a JSON object")
            }
            if let app = object["app"], app != .null { store.snapshots["app"] = app }
            if let convert = object["convert"], convert != .null {
                store.snapshots["convert"] = convert
            }
            if let calibrate = object["calibrate"], calibrate != .null {
                store.snapshots["calibrate"] = calibrate
            }
            if let settings = object["settings"], settings != .null {
                store.settings = settings
            } else if let settings = object["app"]?["settings"], settings != .null {
                store.settings = settings
            }
            if let lines = object["app"]?["job"]?["log"]?.array {
                store.logLines = lines.compactMap(\.string)
            }
            store.connection = .ready
            store.client = FixtureClient(settings: store.settings)
        } catch {
            let message = "Cannot load fixture \(name): \(error.localizedDescription)"
            store.connection = .failed(message)
            store.lastError = message
        }
        return store
    }

    private static func fixtureURL(named name: String, in directory: URL) throws -> URL {
        let fileManager = FileManager.default
        let direct = directory.appendingPathComponent(name + ".json")
        if fileManager.fileExists(atPath: direct.path) {
            return direct
        }
        let entries = (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )) ?? []
        let matches = entries.filter { url in
            guard url.pathExtension == "json" else { return false }
            let stem = url.deletingPathExtension().lastPathComponent
            return stem == name || stem.hasPrefix(name + "_")
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        if matches.count == 1 {
            return matches[0]
        }
        if matches.isEmpty {
            throw FixtureError(message: "no fixture named \(name) in \(directory.path)")
        }
        throw FixtureError(
            message: "fixture name \(name) is ambiguous: "
                + matches.map { $0.lastPathComponent }.joined(separator: ", ")
        )
    }

    private static func resolveImagePaths(in value: JSONValue, base: URL) -> JSONValue {
        switch value {
        case .array(let items):
            return .array(items.map { resolveImagePaths(in: $0, base: base) })
        case .object(let fields):
            var out = fields
            if let png = fields["png"]?.string, fields["w"] != nil, fields["h"] != nil,
               !png.hasPrefix("/") {
                out["png"] = .string(base.appendingPathComponent(png).path)
            }
            for (key, item) in fields where key != "png" {
                out[key] = resolveImagePaths(in: item, base: base)
            }
            return .object(out)
        default:
            return value
        }
    }
}

/// In-memory client for a fixture store: answers settings ops locally and
/// never emits service events.
private final class FixtureClient: ServiceClientProtocol, @unchecked Sendable {
    let events: AsyncStream<ServiceEvent>

    private let lock = NSLock()
    private let continuation: AsyncStream<ServiceEvent>.Continuation
    private var settings: JSONValue

    init(settings: JSONValue) {
        self.settings = settings
        let (stream, continuation) = AsyncStream<ServiceEvent>.makeStream()
        self.events = stream
        self.continuation = continuation
    }

    func request(_ op: String, _ args: [String: JSONValue]) async throws -> JSONValue {
        lock.withLock {
            switch op {
            case "settings.get":
                return settings
            case "settings.set":
                if let values = args["values"]?.object, var current = settings.object {
                    for (key, value) in values where current[key] != nil {
                        current[key] = value
                    }
                    settings = .object(current)
                }
                return settings
            default:
                return .null
            }
        }
    }

    func stop() {
        continuation.finish()
    }
}
