import Foundation

/// Request dispatch and response writing. Testable without a process by
/// supplying the line writer.
public final class ProtocolDispatcher: @unchecked Sendable {
    public let ctx: Context
    public let loop: Loop
    private let writeLine: (JSONValue) -> Void

    public init(ctx: Context, loop: Loop, writeLine: @escaping (JSONValue) -> Void) {
        self.ctx = ctx
        self.loop = loop
        self.writeLine = writeLine
    }

    public convenience init(ctx: Context, stream: ProtocolStream) {
        self.init(ctx: ctx, loop: ctx.loop, writeLine: { stream.writeLine($0) })
    }

    public func handleLine(_ text: String) {
        let request: JSONValue
        do {
            request = try JSONCodec.parse(text)
        } catch let error as JSONParseError {
            respondError(.null, "invalid JSON request line: \(error.message)", nil)
            return
        } catch {
            respondError(.null, "invalid JSON request line: \(error)", nil)
            return
        }
        handleRequest(request)
    }

    public func handleRequest(_ request: JSONValue) {
        guard case .object(let object) = request else {
            respondError(.null, "request must be a JSON object", nil)
            return
        }
        let requestId = object["id"] ?? .null
        guard case .string(let op)? = object["op"], !op.isEmpty else {
            respondError(requestId, "invalid request: missing op", nil)
            return
        }
        guard let entry = ctx.lookupOp(op) else {
            respondError(requestId, "unknown op: \(op)", nil)
            return
        }
        let rawArgs = object["args"] ?? .null
        if !rawArgs.isNull {
            switch rawArgs {
            case .object, .array:
                break
            default:
                respondError(requestId, "invalid args: must be an object or a list", nil)
                return
            }
        }
        if entry.onLoop {
            let outcome = invoke(entry, rawArgs)
            finish(outcome, requestId)
        } else {
            loop.submit({ [self] in
                self.invoke(entry, rawArgs)
            }, onDone: { [self] outcome in
                self.finish(outcome, requestId)
            }, onError: { [self] message in
                self.respondError(requestId, message, nil)
            })
        }
    }

    /// Writes one snapshot event for a flow.
    public func snapshotEvent(_ flowName: String) {
        guard let flow = ctx.flows[flowName] else { return }
        let data = flow.snapshot()
        var event = JSONObject()
        event["event"] = .string("snapshot")
        event["flow"] = .string(flowName)
        event["data"] = data
        writeLine(.object(event))
    }

    private struct Outcome: Sendable {
        let ok: Bool
        let result: JSONValue
        let message: String
        let traceback: String
    }

    private func invoke(_ entry: OpEntry, _ rawArgs: JSONValue) -> Outcome {
        do {
            let args = try entry.makeArgs(rawArgs)
            let result = try entry.body(args)
            return Outcome(ok: true, result: result, message: "", traceback: "")
        } catch {
            let info = error.serviceErrorInfo()
            let message = info.message.isEmpty ? info.type : "\(info.type): \(info.message)"
            return Outcome(ok: false, result: .null, message: message,
                           traceback: tracebackText(error))
        }
    }

    private func finish(_ outcome: Outcome, _ requestId: JSONValue) {
        if outcome.ok {
            respondOK(requestId, outcome.result)
        } else {
            respondError(requestId, outcome.message, outcome.traceback)
        }
    }

    public func respondOK(_ requestId: JSONValue, _ result: JSONValue) {
        var response = JSONObject()
        response["id"] = requestId
        response["ok"] = .bool(true)
        response["result"] = result
        writeLine(.object(response))
    }

    public func respondError(_ requestId: JSONValue, _ message: String, _ traceback: String?) {
        var response = JSONObject()
        response["id"] = requestId
        response["ok"] = .bool(false)
        response["error"] = .string(oneLineText(message))
        response["traceback"] = traceback.map { .string($0) } ?? .null
        writeLine(.object(response))
    }
}
