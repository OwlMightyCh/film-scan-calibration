import Foundation

/// Thrown by job work when `JobContext.isStopped` is seen; ends the job as
/// cancelled.
public struct JobCancelled: Error, Equatable, Sendable {
    public init() {}
}

public enum JobOutcome: String, Sendable {
    case done
    case failed
    case cancelled
}

/// Thread-safe stop flag for one job. `cCallback` and `cContext` expose it as
/// a C callback taking `void*` context, for ScanCore calls that poll a cancel
/// hook from another thread.
public final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stoppedFlag = false

    public init() {}

    public var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stoppedFlag
    }

    public func requestStop() {
        lock.lock()
        stoppedFlag = true
        lock.unlock()
    }

    /// Returns 1 when the flag behind `context` is set, 0 otherwise.
    public static let cCallback: @convention(c) (UnsafeMutableRawPointer?) -> Int32 = { context in
        guard let context = context else { return 0 }
        let flag = Unmanaged<StopFlag>.fromOpaque(context).takeUnretainedValue()
        return flag.isStopped ? 1 : 0
    }

    /// Opaque pointer to pass as the context of `cCallback`.
    public var cContext: UnsafeMutableRawPointer {
        Unmanaged.passUnretained(self).toOpaque()
    }
}

/// Receives a job's progress events on the loop thread, in the order the job
/// reported them. Every method has an empty default; implement what you need.
public protocol JobListener: AnyObject {
    func onLog(_ text: String)
    func onStep(_ k: Int, _ n: Int, _ text: String)
    func onCount(_ k: Int, _ n: Int, _ text: String)
    func onPhase(_ name: String)
    func onFrameStarted(_ frame: Int)
    func onAsk(_ id: JSONValue, _ kind: String, _ fields: JSONObject)
    /// Exactly one terminal event per job (unless it was shut down silently).
    func onEnded(_ outcome: JobOutcome, _ payload: JSONObject?)
}

public extension JobListener {
    func onLog(_ text: String) {}
    func onStep(_ k: Int, _ n: Int, _ text: String) {}
    func onCount(_ k: Int, _ n: Int, _ text: String) {}
    func onPhase(_ name: String) {}
    func onFrameStarted(_ frame: Int) {}
    func onAsk(_ id: JSONValue, _ kind: String, _ fields: JSONObject) {}
    func onEnded(_ outcome: JobOutcome, _ payload: JSONObject?) {}
}

/// Handed to the job's work closure: progress events, cancellation, asks and
/// the finishing section. All methods are safe to call from the job thread.
public final class JobContext: @unchecked Sendable {
    unowned let job: Job

    init(job: Job) {
        self.job = job
    }

    public var stopFlag: StopFlag { job.stopFlag }
    public var isStopped: Bool { job.stopFlag.isStopped }

    /// Context and callback for C APIs that poll a stop flag.
    public var cContext: UnsafeMutableRawPointer { job.stopFlag.cContext }
    public var cStopCallback: @convention(c) (UnsafeMutableRawPointer?) -> Int32 {
        StopFlag.cCallback
    }

    public func checkCancelled() throws {
        if isStopped { throw JobCancelled() }
    }

    public func log(_ text: String) {
        job.emitEvent { $0.onLog(text) }
    }

    public func step(_ k: Int, _ n: Int, _ text: String) {
        job.emitEvent(waitForDelivery: true) { $0.onStep(k, n, text) }
    }

    public func count(_ k: Int, _ n: Int, _ text: String) {
        job.emitEvent(waitForDelivery: true) { $0.onCount(k, n, text) }
    }

    public func phase(_ name: String) {
        job.emitEvent { $0.onPhase(name) }
    }

    public func frameStarted(_ frame: Int) {
        job.emitEvent { $0.onFrameStarted(frame) }
    }

    /// Posts an `onAsk` to the loop and blocks until the listener calls
    /// `Job.answer`; throws `JobCancelled` if the job is cancelled meanwhile.
    public func ask(_ kind: String, _ fields: JSONObject = JSONObject()) throws -> JSONValue {
        try job.ask(kind, fields)
    }

    /// protocol.Channel.finishing: defer a cancel while a finished roll moves
    /// into place. A cancel that arrives inside is held, so the block runs to
    /// its end. If the block ends normally the cancel is dropped, the job is
    /// finished and the log records that the roll was written; if it throws,
    /// the exception propagates as the failure. Once the block has ended
    /// normally a later cancel is ignored, so the run reports what is on disk.
    public func finishing<T>(_ body: () throws -> T) rethrows -> T {
        job.enterFinishing()
        do {
            let result = try body()
            if job.exitFinishingNormally() {
                log("Cancel arrived while the roll was moved into place; the roll "
                    + "was written.")
            }
            return result
        } catch {
            job.exitFinishingThrowing()
            throw error
        }
    }
}

private final class AskWaiter {
    let condition = NSCondition()
    var answered = false
    var cancelled = false
    var value: JSONValue = .null
}

/// An in-process job runner.
public final class Job: @unchecked Sendable {
    /// Grace period after cancel before the job is
    /// declared cancelled.
    public static let cancelTimeout: Double = 30.0

    let loop: Loop
    private(set) var listener: JobListener?
    let cancelTimeout: Double
    public let stopFlag = StopFlag()

    private var work: ((JobContext) throws -> JSONObject)?
    private let onFinished: ((Job) -> Void)?

    // Loop-thread state.
    private var finalEmitted = false
    private var silent = false
    private var abandoned = false
    private var cancelHandle: TimerHandle?
    private var holdDepth = 0
    private var heldCancel = false
    private var finishedFlag = false
    private var cancelRequested = false

    // Shared with the job thread.
    private let stateLock = NSLock()
    private var startedFlag = false
    private var bodyFinishedFlag = false
    private let doneSemaphore = DispatchSemaphore(value: 0)

    private let askLock = NSLock()
    private var askSeq = 0
    private var waiters: [Int: AskWaiter] = [:]

    init(loop: Loop,
         work: @escaping (JobContext) throws -> JSONObject,
         listener: JobListener?,
         cancelTimeout: Double,
         onFinished: ((Job) -> Void)?) {
        self.loop = loop
        self.work = work
        self.listener = listener
        self.cancelTimeout = cancelTimeout
        self.onFinished = onFinished
    }

    public var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return !silent && !finalEmitted && !bodyFinishedFlag
    }

    // MARK: - Running

    func startThread(name: String) {
        let thread = Thread { [self] in self.runBody() }
        thread.name = name
        thread.start()
    }

    private func begin() -> ((JobContext) throws -> JSONObject)? {
        stateLock.lock()
        defer { stateLock.unlock() }
        if finalEmitted || silent || bodyFinishedFlag {
            return nil
        }
        startedFlag = true
        defer { work = nil }
        return work
    }

    fileprivate var isAbandoned: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return abandoned
    }

    private var isTerminal: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return finalEmitted
    }

    private var isSilent: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return silent
    }

    func runBody() {
        defer {
            stateLock.lock()
            bodyFinishedFlag = true
            stateLock.unlock()
            doneSemaphore.signal()
        }
        guard let work = begin() else { return }
        if stopFlag.isStopped {
            loop.post { [self] in self.finish(.cancelled, nil) }
            return
        }
        let context = JobContext(job: self)
        do {
            let payload = try work(context)
            guard markBodyFinished() else { return }
            let wasCancelled = cancelWasRequested()
            loop.post { [self] in
                if wasCancelled {
                    self.finish(.cancelled, nil)
                } else {
                    self.finish(.done, payload)
                }
            }
        } catch is JobCancelled {
            guard markBodyFinished() else { return }
            loop.post { [self] in self.finish(.cancelled, nil) }
        } catch {
            guard markBodyFinished() else { return }
            let wasCancelled = cancelWasRequested()
            if wasCancelled {
                loop.post { [self] in self.finish(.cancelled, nil) }
                return
            }
            let info = error.serviceErrorInfo()
            let payload: JSONObject
            if info.type == "SystemExit" {
                let message = info.message.isEmpty ? "SystemExit" : info.message
                payload = [
                    "message": .string(message),
                    "traceback": .null,
                ]
            } else {
                let message = info.message.isEmpty
                    ? info.type : "\(info.type): \(info.message)"
                payload = [
                    "message": .string(message),
                    "traceback": .string(tracebackText(error)),
                ]
            }
            loop.post { [self] in self.finish(.failed, payload) }
        }
    }

    private func cancelWasRequested() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return cancelRequested
    }

    private func markBodyFinished() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        bodyFinishedFlag = true
        return !silent && !abandoned && !finalEmitted
    }

    // MARK: - Finishing (Protocol.Channel.finishing)

    func enterFinishing() {
        stateLock.lock()
        holdDepth += 1
        stateLock.unlock()
    }

    /// Returns true when the finishing block ended normally at depth zero with
    /// a held cancel, so the caller logs the written-roll line.
    func exitFinishingNormally() -> Bool {
        stateLock.lock()
        holdDepth -= 1
        var logCancel = false
        if holdDepth == 0 {
            finishedFlag = true
            if heldCancel {
                heldCancel = false
                cancelRequested = false
                logCancel = true
            }
        }
        stateLock.unlock()
        return logCancel
    }

    func exitFinishingThrowing() {
        stateLock.lock()
        holdDepth -= 1
        if holdDepth == 0 && heldCancel {
            heldCancel = false
            cancelRequested = false
        }
        stateLock.unlock()
    }

    // MARK: - Events from the job thread

    func emitEvent(_ deliver: @escaping (JobListener) -> Void) {
        if isSilent || isTerminal { return }
        loop.post { [self] in
            if self.isSilent || self.isTerminal { return }
            guard let listener = self.listener else { return }
            deliver(listener)
        }
    }

    /// Progress events are delivered one loop turn each, so the flow's snapshot
    /// shows every step and counter as it runs.
    func emitEvent(waitForDelivery: Bool, _ deliver: @escaping (JobListener) -> Void) {
        if !waitForDelivery {
            emitEvent(deliver)
            return
        }
        if isSilent || isTerminal { return }
        let semaphore = DispatchSemaphore(value: 0)
        loop.post { [self] in
            defer { semaphore.signal() }
            if self.isSilent || self.isTerminal { return }
            guard let listener = self.listener else { return }
            deliver(listener)
        }
        _ = semaphore.wait(timeout: .now() + 5.0)
    }

    func ask(_ kind: String, _ fields: JSONObject) throws -> JSONValue {
        if stopFlag.isStopped { throw JobCancelled() }
        let waiter = AskWaiter()
        askLock.lock()
        if stopFlag.isStopped {
            askLock.unlock()
            throw JobCancelled()
        }
        askSeq += 1
        let askId = askSeq
        waiters[askId] = waiter
        askLock.unlock()
        loop.post { [self] in
            if self.isSilent || self.isTerminal { return }
            guard let listener = self.listener else { return }
            listener.onAsk(.int(askId), kind, fields)
        }
        waiter.condition.lock()
        while !waiter.answered && !waiter.cancelled {
            waiter.condition.wait()
        }
        let cancelled = waiter.cancelled && !waiter.answered
        let value = waiter.value
        waiter.condition.unlock()
        askLock.lock()
        waiters.removeValue(forKey: askId)
        askLock.unlock()
        if cancelled { throw JobCancelled() }
        return value
    }

    /// Sends an answer to the pending `ask` with this id (loop thread).
    public func answer(_ askId: JSONValue, _ value: JSONValue) {
        guard let id = askId.intValue else { return }
        askLock.lock()
        let waiter = waiters[id]
        askLock.unlock()
        guard let waiter = waiter else { return }
        waiter.condition.lock()
        if !waiter.answered && !waiter.cancelled {
            waiter.value = value
            waiter.answered = true
            waiter.condition.broadcast()
        }
        waiter.condition.unlock()
    }

    private func wakeAsks() {
        askLock.lock()
        let all = Array(waiters.values)
        askLock.unlock()
        for waiter in all {
            waiter.condition.lock()
            waiter.cancelled = true
            waiter.condition.broadcast()
            waiter.condition.unlock()
        }
    }

    // MARK: - Cancellation (loop thread)

    public func cancel() {
        stateLock.lock()
        let finished = finalEmitted || bodyFinishedFlag || silent
        let started = startedFlag
        let holding = holdDepth > 0
        let alreadyFinishedBlock = finishedFlag
        if !finished {
            if holding {
                heldCancel = true
                cancelRequested = true
            } else if alreadyFinishedBlock {
                // A cancel after a normal finishing block is ignored by the
                // run; only the cancel timeout still applies.
            } else {
                cancelRequested = true
                stopFlag.requestStop()
            }
        }
        let shouldStop = !finished && !holding && !alreadyFinishedBlock
        stateLock.unlock()
        if finished { return }
        if !started {
            stopFlag.requestStop()
            wakeAsks()
            finish(.cancelled, nil)
            return
        }
        if shouldStop {
            wakeAsks()
        }
        if cancelHandle == nil {
            cancelHandle = loop.callLater(cancelTimeout) { [weak self] in
                self?.onCancelTimeout()
            }
        }
    }

    private func onCancelTimeout() {
        cancelHandle = nil
        stateLock.lock()
        abandoned = startedFlag && !bodyFinishedFlag && !finalEmitted
        stateLock.unlock()
        wakeAsks()
        finish(.cancelled, nil)
    }

    private func stopCancelTimer() {
        if let handle = cancelHandle {
            cancelHandle = nil
            handle.cancel()
        }
    }

    // MARK: - Termination (loop thread)

    private func finish(_ outcome: JobOutcome, _ payload: JSONObject?) {
        stateLock.lock()
        if finalEmitted {
            stateLock.unlock()
            return
        }
        finalEmitted = true
        let deliver = !silent
        stateLock.unlock()
        stopCancelTimer()
        work = nil
        defer { listener = nil }
        onFinished?(self)
        if deliver, let listener = listener {
            listener.onEnded(outcome, payload)
        }
    }

    /// Stops a running job and waits, with the shutdown limits:
    /// cancel_timeout for the stop to land, then 5 s. No listener events are
    /// delivered after shutdown begins.
    public func shutdown() {
        stateLock.lock()
        let started = startedFlag
        let alreadyFinal = finalEmitted
        silent = true
        stateLock.unlock()
        stopCancelTimer()
        if !started {
            stopFlag.requestStop()
            wakeAsks()
            finish(.cancelled, nil)
            return
        }
        if alreadyFinal {
            _ = doneSemaphore.wait(timeout: .now() + 5.0)
            return
        }
        stopFlag.requestStop()
        wakeAsks()
        let result = doneSemaphore.wait(timeout: .now() + cancelTimeout)
        if result == .timedOut {
            finish(.cancelled, nil)
            _ = doneSemaphore.wait(timeout: .now() + 5.0)
        } else {
            finish(.cancelled, nil)
        }
    }
}

/// A group of in-process jobs. `threads: nil` gives one thread per job;
/// `threads: 1` is a serial lane; a larger count is a
/// bounded concurrent pool.
public final class JobGroup: @unchecked Sendable {
    public static let cancelTimeout: Double = Job.cancelTimeout

    private let loop: Loop
    private let threads: Int?
    private let cancelTimeout: Double

    private let condition = NSCondition()
    private var jobs: [Job] = []
    private var queue: [Job] = []
    private var workersStarted = false
    private var stopping = false

    public init(loop: Loop, threads: Int? = nil,
                cancelTimeout: Double = JobGroup.cancelTimeout) {
        self.loop = loop
        self.threads = threads
        self.cancelTimeout = cancelTimeout
    }

    @discardableResult
    public func start(
        work: @escaping (JobContext) throws -> JSONObject,
        listener: JobListener
    ) -> Job {
        let job = Job(loop: loop, work: work, listener: listener,
                      cancelTimeout: cancelTimeout,
                      onFinished: { [weak self] finished in self?.forget(finished) })
        condition.lock()
        guard !stopping else {
            condition.unlock()
            job.shutdown()
            return job
        }
        jobs.append(job)
        if let count = threads {
            queue.append(job)
            if !workersStarted {
                workersStarted = true
                for _ in 0..<max(1, count) { startWorker() }
            }
            condition.signal()
        } else {
            job.startThread(name: "filmscan-job")
        }
        condition.unlock()
        return job
    }

    private func startWorker() {
        let thread = Thread { [weak self] in
            while self?.runNext() == true {}
        }
        thread.name = "filmscan-jobs"
        thread.start()
    }

    private func runNext() -> Bool {
        condition.lock()
        while queue.isEmpty && !stopping { condition.wait() }
        guard !stopping else {
            condition.unlock()
            return false
        }
        let job = queue.removeFirst()
        condition.unlock()
        job.runBody()
        return !job.isAbandoned
    }

    private func forget(_ job: Job) {
        condition.lock()
        jobs.removeAll { $0 === job }
        queue.removeAll { $0 === job }
        if !stopping && threads != nil && job.isAbandoned { startWorker() }
        condition.unlock()
    }

    public func shutdown() {
        condition.lock()
        stopping = true
        let current = jobs
        jobs.removeAll()
        queue.removeAll()
        condition.broadcast()
        condition.unlock()
        for job in current { job.shutdown() }
    }
}

public typealias JobManager = JobGroup
