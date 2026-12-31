import Darwin
import Foundation

public struct ServiceError: Error, LocalizedError, Equatable, Sendable {
    public let message: String
    public let traceback: String?

    public init(message: String, traceback: String? = nil) {
        self.message = message
        self.traceback = traceback
    }

    public var errorDescription: String? { message }
}

public enum ServiceEvent: Equatable, Sendable {
    case ready(protocolVersion: Int, build: JSONValue)
    case snapshot(flow: String, data: JSONValue)
    case log(flow: String?, text: String)
    case terminated(status: Int32)
    case other(name: String, payload: JSONValue)
}

/// Client for the `filmscan.service` JSON-lines protocol.
public final class ServiceClient: @unchecked Sendable {
    public static var defaultLogURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Film Scan/filmscan.log")
    }

    public let events: AsyncStream<ServiceEvent>

    private let eventContinuation: AsyncStream<ServiceEvent>.Continuation
    private let process: Process
    private let stdinHandle: FileHandle
    private let stdoutHandle: FileHandle
    private let stderrHandle: FileHandle
    private let logWriter: LogWriter

    private let stateLock = NSLock()
    private var nextId = 0
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var readyWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    /// Requests made before the service is ready, in the order they were made.
    private var unsent: [(id: Int, line: Data)] = []
    private var isReady = false
    private var processExited = false
    private var stdoutClosed = false
    private var exitStatus: Int32 = 0
    private var finalized = false
    private var terminatedError: ServiceError?
    private var stopped = false

    private let writeLock = NSLock()
    private var stdoutBuffer = Data()

    public init(launch: Bootstrap.Launch, logURL: URL = ServiceClient.defaultLogURL) throws {
        let (stream, continuation) = AsyncStream<ServiceEvent>.makeStream(
            bufferingPolicy: .unbounded
        )
        self.events = stream
        self.eventContinuation = continuation

        let process = Process()
        process.executableURL = URL(fileURLWithPath: launch.argv[0])
        process.arguments = Array(launch.argv.dropFirst())
        process.environment = launch.environment
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        self.process = process
        self.stdinHandle = stdinPipe.fileHandleForWriting
        self.stdoutHandle = stdoutPipe.fileHandleForReading
        self.stderrHandle = stderrPipe.fileHandleForReading
        self.logWriter = LogWriter(url: logURL)

        process.terminationHandler = { [weak self] finished in
            self?.markProcessExited(status: finished.terminationStatus)
        }
        do {
            try process.run()
        } catch {
            throw ServiceError(
                message: "cannot start the Film Scan service (\(launch.argv[0])): "
                    + error.localizedDescription
            )
        }
        // A write after the service has died must fail with EPIPE, which
        // request() reports as an error, instead of raising SIGPIPE, which
        // would end the whole app.
        _ = fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let stdoutThread = Thread { self.readStdout() }
        stdoutThread.name = "FilmScan.service.stdout"
        stdoutThread.start()
        let stderrThread = Thread { self.readStderr() }
        stderrThread.name = "FilmScan.service.stderr"
        stderrThread.start()
    }

    // MARK: - Requests

    /// Wait until the service has sent its `ready` event, or throw if it exits first.
    public func waitUntilReady(timeout: TimeInterval = 30) async throws {
        let id = UUID()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stateLock.lock()
            if let error = terminatedError {
                stateLock.unlock()
                continuation.resume(throwing: error)
                return
            }
            if isReady {
                stateLock.unlock()
                continuation.resume()
                return
            }
            readyWaiters[id] = continuation
            stateLock.unlock()
            if timeout > 0 {
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                    self?.timeoutReadyWaiter(id: id, timeout: timeout)
                }
            }
        }
    }

    /// Stays on the main actor up to the write: requests made one after the other
    /// reach the service in that order.
    @MainActor
    public func request(
        _ op: String,
        _ args: [String: JSONValue] = [:]
    ) async throws -> JSONValue {
        let id = allocateId()
        let message = JSONValue.object([
            "id": .number(Double(id)),
            "op": .string(op),
            "args": .object(args),
        ])
        var line: Data
        do {
            line = try JSONEncoder().encode(message)
        } catch {
            throw ServiceError(
                message: "cannot encode request \(op): \(error.localizedDescription)"
            )
        }
        line.append(0x0A)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<JSONValue, Error>) in
                stateLock.lock()
                if let error = terminatedError {
                    stateLock.unlock()
                    continuation.resume(throwing: error)
                    return
                }
                if Task.isCancelled {
                    stateLock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                pending[id] = continuation
                if !isReady {
                    unsent.append((id, line))
                    stateLock.unlock()
                    DispatchQueue.global().asyncAfter(deadline: .now() + 30) { [weak self] in
                        self?.timeoutUnsent(id: id)
                    }
                    return
                }
                stateLock.unlock()
                do {
                    try writeLine(line)
                } catch {
                    complete(
                        id: id,
                        with: .failure(ServiceError(
                            message: "cannot write to the Film Scan service: "
                                + error.localizedDescription
                        ))
                    )
                }
            }
        } onCancel: {
            cancelPending(id: id)
        }
    }

    /// Close stdin and wait up to 10 s for the service to exit, then send SIGTERM.
    public func stop() {
        stateLock.lock()
        if stopped {
            stateLock.unlock()
            return
        }
        stopped = true
        stateLock.unlock()

        try? stdinHandle.close()
        waitForExit(timeout: 10)
        guard process.isRunning else { return }
        process.terminate()
        waitForExit(timeout: 5)
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
    }

    // MARK: - Pending work

    private func allocateId() -> Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        nextId += 1
        return nextId
    }

    private func writeLine(_ line: Data) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        let fd = stdinHandle.fileDescriptor
        try line.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(
                    fd,
                    base.advanced(by: offset),
                    raw.count - offset
                )
                if written > 0 {
                    offset += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }
    }

    private func complete(id: Int, with result: Result<JSONValue, Error>) {
        stateLock.lock()
        let continuation = pending.removeValue(forKey: id)
        stateLock.unlock()
        guard let continuation else { return }
        switch result {
        case .success(let value):
            continuation.resume(returning: value)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }

    private func cancelPending(id: Int) {
        stateLock.lock()
        unsent.removeAll { $0.id == id }
        let continuation = pending.removeValue(forKey: id)
        stateLock.unlock()
        continuation?.resume(throwing: CancellationError())
    }

    private func timeoutUnsent(id: Int) {
        stateLock.lock()
        let index = unsent.firstIndex { $0.id == id }
        if let index { unsent.remove(at: index) }
        stateLock.unlock()
        guard index != nil else { return }
        complete(id: id, with: .failure(ServiceError(
            message: "timed out waiting 30 s for the Film Scan service to start"
        )))
    }

    private func timeoutReadyWaiter(id: UUID, timeout: TimeInterval) {
        stateLock.lock()
        let continuation = readyWaiters.removeValue(forKey: id)
        stateLock.unlock()
        continuation?.resume(
            throwing: ServiceError(
                message: "timed out waiting \(Int(timeout)) s for the Film Scan service to start"
            )
        )
    }

    private func waitForExit(timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    // MARK: - Reading

    private func readStdout() {
        let descriptor = stdoutHandle.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return Darwin.read(descriptor, base, raw.count)
            }
            if count > 0 {
                stdoutBuffer.append(contentsOf: buffer[0..<count])
                drainStdoutLines()
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }
        if !stdoutBuffer.isEmpty {
            handleLine(Data(stdoutBuffer))
            stdoutBuffer.removeAll()
        }
        markStdoutClosed()
    }

    private func drainStdoutLines() {
        while let newlineIndex = stdoutBuffer.firstIndex(of: 0x0A) {
            let line = Data(stdoutBuffer[stdoutBuffer.startIndex..<newlineIndex])
            let afterNewline = stdoutBuffer.index(after: newlineIndex)
            stdoutBuffer.removeSubrange(stdoutBuffer.startIndex..<afterNewline)
            handleLine(line)
        }
    }

    private func readStderr() {
        defer { logWriter.close() }
        let descriptor = stderrHandle.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return Darwin.read(descriptor, base, raw.count)
            }
            if count > 0 {
                logWriter.write(Data(bytes: buffer, count: count))
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }
    }

    private func handleLine(_ rawLine: Data) {
        var line = rawLine
        if line.last == 0x0D {
            line.removeLast()
        }
        guard !line.isEmpty else { return }
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: line),
              let fields = value.object else {
            return
        }
        if let eventName = fields["event"]?.string {
            handleEvent(name: eventName, payload: value, fields: fields)
            return
        }
        guard let id = fields["id"]?.int else { return }
        if fields["ok"]?.bool == true {
            complete(id: id, with: .success(fields["result"] ?? .null))
        } else {
            let message = fields["error"]?.string ?? "Film Scan service error"
            let traceback = fields["traceback"]?.string
            complete(id: id, with: .failure(ServiceError(message: message, traceback: traceback)))
        }
    }

    private func handleEvent(name: String, payload: JSONValue, fields: [String: JSONValue]) {
        if name == "ready" {
            stateLock.lock()
            // Sent under the lock, so that no later request overtakes them. A failed
            // write means that the service is gone: its exit answers the requests.
            for request in unsent { try? writeLine(request.line) }
            unsent.removeAll()
            isReady = true
            let waiters = Array(readyWaiters.values)
            readyWaiters.removeAll()
            stateLock.unlock()
            eventContinuation.yield(
                .ready(
                    protocolVersion: fields["protocol"]?.int ?? 0,
                    build: fields["build"] ?? .null
                )
            )
            for waiter in waiters {
                waiter.resume()
            }
            return
        }
        let event: ServiceEvent
        switch name {
        case "snapshot":
            event = .snapshot(
                flow: fields["flow"]?.string ?? "",
                data: fields["data"] ?? .null
            )
        case "log":
            event = .log(flow: fields["flow"]?.string, text: fields["text"]?.string ?? "")
        default:
            event = .other(name: name, payload: payload)
        }
        eventContinuation.yield(event)
    }

    // MARK: - Termination

    private func markProcessExited(status: Int32) {
        stateLock.lock()
        processExited = true
        exitStatus = status
        let shouldFinalize = stdoutClosed && !finalized
        if shouldFinalize {
            finalized = true
        }
        stateLock.unlock()
        if shouldFinalize {
            finalize(status: status)
        }
    }

    private func markStdoutClosed() {
        stateLock.lock()
        stdoutClosed = true
        let shouldFinalize = processExited && !finalized
        if shouldFinalize {
            finalized = true
        }
        let status = exitStatus
        stateLock.unlock()
        if shouldFinalize {
            finalize(status: status)
        }
    }

    private func finalize(status: Int32) {
        let error = ServiceError(message: "Film Scan service exited (status \(status))")
        stateLock.lock()
        terminatedError = error
        unsent.removeAll()
        let waiters = Array(readyWaiters.values)
        readyWaiters.removeAll()
        let pendingContinuations = Array(pending.values)
        pending.removeAll()
        stateLock.unlock()

        for continuation in pendingContinuations {
            continuation.resume(throwing: error)
        }
        for waiter in waiters {
            waiter.resume(throwing: error)
        }
        eventContinuation.yield(.terminated(status: status))
        eventContinuation.finish()
    }
}

private final class LogWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: FileHandle?

    init(url: URL) {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if !fileManager.fileExists(atPath: url.path) {
            fileManager.createFile(atPath: url.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
    }

    func write(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        try? handle?.write(contentsOf: data)
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        try? handle?.close()
        handle = nil
    }
}
