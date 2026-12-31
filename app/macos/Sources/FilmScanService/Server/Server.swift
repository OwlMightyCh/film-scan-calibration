import Darwin
import Dispatch
import Foundation

public struct FlowFailure: Sendable {
    public let name: String
    public let text: String
}

/// Where flows register themselves; a flow that
/// fails leaves a log event after `ready`.
public enum ServiceFlows {
    public static func register(_ ctx: Context) -> [FlowFailure] {
        let failures: [FlowFailure] = []
        _ = AppFlow.register(ctx)
        JobBodies.register("convert_worker") { request, context in
            try ConvertJob.run(.object(request), context)
        }
        ConvertFlow.register(
            ctx, app: ctx.flow("app") as? AppFlowLink,
            pictures: ConvertPictureQueue(loop: ctx.loop))
        CalibrationJob.install()
        CalibrateFlow.register(ctx)
        return failures
    }
}

/// The service process runtime: protocol stream, loop, context, flows, stdin
/// reader, SIGTERM handling and shutdown.
public final class ServiceServer: @unchecked Sendable {
    public static let protocolVersion = 1

    public let loop: Loop
    public let ctx: Context
    public let dispatcher: ProtocolDispatcher
    private let output: ProtocolStream
    private let signalQueue = DispatchQueue(label: "filmscan-service.signal")
    private var signalSource: DispatchSourceSignal?
    private var shuttingDown = false

    public init(output: ProtocolStream, settings: Settings? = nil,
                maxThreads: Int = Loop.defaultMaxThreads) {
        self.output = output
        let loop = Loop(maxThreads: maxThreads)
        self.loop = loop
        self.ctx = Context(loop: loop, settings: settings ?? ServiceServer.settingsFromEnvironment())
        self.dispatcher = ProtocolDispatcher(ctx: ctx, loop: loop,
                                             writeLine: { output.writeLine($0) })
        loop.onEmit = { [weak self] event, payload in
            guard let self = self else { return }
            var message = JSONObject()
            message["event"] = .string(event)
            message.merge(payload)
            self.output.writeLine(.object(message))
        }
        loop.onPublish = { [weak self] flowName in
            guard let self = self else { return }
            if let flow = self.ctx.flows[flowName] as? ThrowingSnapshotFlow {
                let data = try flow.snapshotThrowing()
                var event = JSONObject()
                event["event"] = .string("snapshot")
                event["flow"] = .string(flowName)
                event["data"] = data
                self.output.writeLine(.object(event))
            } else {
                self.dispatcher.snapshotEvent(flowName)
            }
        }
        loop.onUncaught = { text in
            ServiceLog.write(text)
        }
    }

    /// FILMSCAN_SETTINGS overrides the settings file.
    public static func settingsFromEnvironment(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Settings {
        if let override = environment["FILMSCAN_SETTINGS"], !override.isEmpty {
            return Settings(path: URL(fileURLWithPath: Paths.expandTilde(
                override, environment: environment)))
        }
        return Settings(path: URL(
            fileURLWithPath: Paths.defaultSettingsPath(environment: environment)))
    }

    public func run() -> Int32 {
        run(input: STDIN_FILENO)
    }

    func run(input: Int32) -> Int32 {
        Ops.register(ctx)
        let failures = ServiceFlows.register(ctx)

        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: signalQueue)
        source.setEventHandler { [weak self] in
            guard let self = self else { return }
            self.loop.post { [weak self] in self?.shutdown() }
        }
        source.resume()
        signalSource = source

        let reader = Thread { [weak self] in self?.readStdin(input) }
        reader.name = "filmscan-stdin"
        reader.start()

        let build = Paths.buildInfo()
        var ready = JSONObject()
        ready["event"] = .string("ready")
        ready["protocol"] = .int(ServiceServer.protocolVersion)
        ready["build"] = build.isEmpty ? .null : .object(build)
        output.writeLine(.object(ready))

        for failure in failures {
            ServiceLog.write(failure.text)
            var event = JSONObject()
            event["event"] = .string("log")
            event["flow"] = .string(failure.name)
            event["text"] = .string(failure.text)
            output.writeLine(.object(event))
        }
        for name in ctx.flowNames {
            loop.publish(name)
        }
        loop.run()
        loop.stop()
        loop.close()
        signalSource?.cancel()
        signalSource = nil
        try? FileManager.default.removeItem(atPath: ctx.cacheDir)
        return 0
    }

    private func shutdown() {
        if shuttingDown { return }
        shuttingDown = true
        for name in ctx.flowNames {
            if let flow = ctx.flows[name] {
                flow.shutdown()
            }
        }
        loop.stop()
    }

    private func readStdin(_ input: Int32) {
        var buffer: [UInt8] = []
        let size = 4096
        var chunk = [UInt8](repeating: 0, count: size)
        while true {
            let count = chunk.withUnsafeMutableBytes { pointer -> Int in
                read(input, pointer.baseAddress, size)
            }
            if count < 0 {
                if errno == EINTR { continue }
                break
            }
            if count == 0 { break }
            buffer.append(contentsOf: chunk[0..<count])
            while let index = buffer.firstIndex(of: 0x0A) {
                let line = Array(buffer[..<index])
                buffer.removeFirst(index + 1)
                submit(line)
            }
        }
        if !buffer.isEmpty {
            submit(buffer)
        }
        loop.post { [weak self] in self?.shutdown() }
    }

    private func submit(_ bytes: [UInt8]) {
        let text = String(decoding: bytes, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return }
        loop.post { [weak self] in
            self?.dispatcher.handleLine(text)
        }
    }
}

public enum ServiceMain {
    public static func run() -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        let output = ProtocolStream.install()
        let server = ServiceServer(output: output)
        return server.run()
    }
}
