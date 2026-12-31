import Darwin
import Foundation

/// A request to run `fn` after a delay; cancel keeps it from firing.
public final class TimerHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelledFlag = false
    private var firedFlag = false

    public init() {}

    public func cancel() {
        lock.lock()
        cancelledFlag = true
        lock.unlock()
    }

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelledFlag
    }

    public var isFired: Bool {
        lock.lock()
        defer { lock.unlock() }
        return firedFlag
    }

    var isDone: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelledFlag || firedFlag
    }

    /// Marks the timer fired unless it was cancelled.
    func markFired() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if cancelledFlag || firedFlag {
            return false
        }
        firedFlag = true
        return true
    }
}

private struct TimerEntry {
    let deadline: Double
    let seq: Int
    let handle: TimerHandle
    let body: () throws -> Void
}

private final class Box<T> {
    let value: T
    init(_ value: T) { self.value = value }
}

private final class WorkItem: @unchecked Sendable {
    let run: () throws -> Any
    let onSuccess: (Any) -> Void
    let onFailure: (String) -> Void

    init(run: @escaping () throws -> Any,
         onSuccess: @escaping (Any) -> Void,
         onFailure: @escaping (String) -> Void) {
        self.run = run
        self.onSuccess = onSuccess
        self.onFailure = onFailure
    }

    func execute() {
        do {
            let output = try run()
            onSuccess(output)
        } catch {
            onFailure(formattedError(error))
        }
    }
}

internal func monotonicSeconds() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000.0
}

/// The service's single-threaded event loop:
///
/// - `post` appends work that runs in order on the loop thread.
/// - `publish` marks a flow dirty; pending publishes flush once per turn,
///   after the batch of posted work, in first-published order.
/// - `callLater` schedules a timer; timers that are due run before posted work.
/// - `submit` runs work on a bounded background pool and posts `onDone` or
///   `onError` back to the loop.
/// - An error thrown by a callback is reported through `onUncaught` (the app
///   log in the service) and never stops the loop.
public final class Loop: @unchecked Sendable {
    /// Maximum thread count default; a thread count is an input, not a machine fact.
    public static let defaultMaxThreads = 3

    public let maxThreads: Int

    private let lock = NSLock()
    private var ready: [() throws -> Void] = []
    private var timers: [TimerEntry] = []
    private var timerSeq = 0
    private var pendingPublishes: [String] = []
    private var pendingSet = Set<String>()
    private var stopping = false
    private var loopThreadMarker: Thread?

    private let wakeLock = NSLock()
    private var wakeRead: Int32 = -1
    private var wakeWrite: Int32 = -1
    private var closed = false

    private let poolLock = NSLock()
    private var pool: WorkerPool?
    private var poolClosed = false

    public var onPublish: ((String) throws -> Void)?
    public var onEmit: ((String, JSONObject) throws -> Void)?
    public var onUncaught: ((String) throws -> Void)?

    public init(maxThreads: Int = Loop.defaultMaxThreads) {
        self.maxThreads = max(1, maxThreads)
        var fds: [Int32] = [0, 0]
        if pipe(&fds) == 0 {
            wakeRead = fds[0]
            wakeWrite = fds[1]
            for fd in fds {
                _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
                _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            }
        }
    }

    deinit {
        close()
    }

    // MARK: - Scheduling

    public func post(_ fn: @escaping () throws -> Void) {
        lock.lock()
        ready.append(fn)
        lock.unlock()
        wake()
    }

    public func callLater(_ seconds: Double, _ fn: @escaping () throws -> Void) -> TimerHandle {
        let delay: Double
        if seconds.isNaN || seconds < 0 {
            delay = 0
        } else {
            delay = seconds
        }
        let handle = TimerHandle()
        lock.lock()
        timerSeq += 1
        let entry = TimerEntry(deadline: monotonicSeconds() + delay, seq: timerSeq,
                               handle: handle, body: fn)
        heapPush(entry)
        lock.unlock()
        wake()
        return handle
    }

    /// Runs `work` on the background pool and posts its outcome to the loop.
    public func submit<T>(
        _ work: @escaping () throws -> T,
        onDone: ((T) -> Void)? = nil,
        onError: ((String) -> Void)? = nil
    ) {
        let item = WorkItem(
            run: { Box<T>(try work()) },
            onSuccess: { [weak self] output in
                guard let self, let onDone, let box = output as? Box<T> else { return }
                self.post { self.callCallback { onDone(box.value) } }
            },
            onFailure: { [weak self] message in
                guard let self, let onError else { return }
                self.post { self.callCallback { onError(message) } }
            }
        )
        ensurePool()?.submit { item.execute() }
    }

    private func ensurePool() -> WorkerPool? {
        poolLock.lock()
        defer { poolLock.unlock() }
        guard !poolClosed else { return nil }
        if let pool = pool {
            return pool
        }
        let created = WorkerPool(maxThreads: maxThreads)
        pool = created
        return created
    }

    private func callCallback(_ fn: () throws -> Void) {
        do {
            try fn()
        } catch {
            reportUncaught(tracebackText(error) + "\n")
        }
    }

    // MARK: - Publishing and events

    /// Marks `flowName` dirty; the snapshot is flushed after the current batch.
    public func publish(_ flowName: String) {
        lock.lock()
        if !pendingSet.contains(flowName) {
            pendingSet.insert(flowName)
            pendingPublishes.append(flowName)
        }
        lock.unlock()
    }

    public func emit(_ event: String, _ payload: JSONObject = JSONObject()) {
        guard let callback = onEmit else { return }
        do {
            try callback(event, payload)
        } catch {
            reportUncaught(tracebackText(error) + "\n")
        }
    }

    private func flushPublishes() {
        lock.lock()
        let pending = pendingPublishes
        pendingPublishes.removeAll(keepingCapacity: true)
        pendingSet.removeAll(keepingCapacity: true)
        lock.unlock()
        guard let callback = onPublish else { return }
        for name in pending {
            do {
                try callback(name)
            } catch {
                reportUncaught(tracebackText(error) + "\n")
            }
        }
    }

    // MARK: - Errors

    public func reportUncaught(_ text: String) {
        if let hook = onUncaught {
            do {
                try hook(text)
                return
            } catch {
                // Falls through to stderr.
            }
        }
        let line = text.hasSuffix("\n") ? text : text + "\n"
        let bytes = Array(line.utf8)
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeBytes { buffer in
                write(2, buffer.baseAddress!.advanced(by: offset), bytes.count - offset)
            }
            if written <= 0 {
                if written < 0 && errno == EINTR { continue }
                break
            }
            offset += written
        }
    }

    // MARK: - Run loop

    private func invoke(_ fn: () throws -> Void) {
        do {
            try fn()
        } catch {
            reportUncaught(tracebackText(error) + "\n")
        }
    }

    private func heapPush(_ entry: TimerEntry) {
        timers.append(entry)
        var index = timers.count - 1
        while index > 0 {
            let parent = (index - 1) / 2
            if precedes(timers[index], timers[parent]) {
                timers.swapAt(index, parent)
                index = parent
            } else {
                break
            }
        }
    }

    private func popHeap() -> TimerEntry {
        let first = timers[0]
        let last = timers.removeLast()
        if !timers.isEmpty {
            timers[0] = last
            var index = 0
            while true {
                let left = index * 2 + 1
                let right = left + 1
                var smallest = index
                if left < timers.count && precedes(timers[left], timers[smallest]) {
                    smallest = left
                }
                if right < timers.count && precedes(timers[right], timers[smallest]) {
                    smallest = right
                }
                if smallest == index { break }
                timers.swapAt(index, smallest)
                index = smallest
            }
        }
        return first
    }

    private func precedes(_ lhs: TimerEntry, _ rhs: TimerEntry) -> Bool {
        if lhs.deadline != rhs.deadline {
            return lhs.deadline < rhs.deadline
        }
        return lhs.seq < rhs.seq
    }

    private func popDueTimers() -> [() throws -> Void] {
        lock.lock()
        defer { lock.unlock() }
        while let first = timers.first, first.handle.isDone {
            _ = popHeap()
        }
        let now = monotonicSeconds()
        var due: [() throws -> Void] = []
        while let first = timers.first, first.deadline <= now {
            let entry = popHeap()
            if entry.handle.markFired() {
                due.append(entry.body)
            }
        }
        return due
    }

    private func nextTimeout() -> Double? {
        lock.lock()
        defer { lock.unlock() }
        while let first = timers.first, first.handle.isDone {
            _ = popHeap()
        }
        guard let first = timers.first else { return nil }
        return max(0.0, first.deadline - monotonicSeconds())
    }

    // End the callback lifetimes before blocking for the next wake.
    private func runBatch() {
        for fn in popDueTimers() {
            invoke(fn)
        }
        lock.lock()
        let batch = ready
        ready.removeAll(keepingCapacity: true)
        lock.unlock()
        for fn in batch {
            invoke(fn)
        }
        flushPublishes()
    }

    public func run() {
        loopThreadMarker = Thread.current
        defer {
            loopThreadMarker = nil
            drainWake()
        }
        while true {
            lock.lock()
            let stopAtTop = stopping
            lock.unlock()
            if stopAtTop { break }

            runBatch()
            lock.lock()
            let stopAfterBatch = stopping
            let hasReady = !ready.isEmpty
            lock.unlock()
            if stopAfterBatch { break }
            if hasReady { continue }
            let timeout = nextTimeout()
            if let timeout = timeout, timeout <= 0.0 { continue }
            waitForWake(timeout)
            drainWake()
        }
    }

    public func stop() {
        lock.lock()
        stopping = true
        lock.unlock()
        wake()
    }

    public func close() {
        poolLock.lock()
        poolClosed = true
        let current = pool
        pool = nil
        poolLock.unlock()
        current?.shutdown()
        wakeLock.lock()
        if !closed {
            closed = true
            if wakeRead >= 0 { _ = Darwin.close(wakeRead) }
            if wakeWrite >= 0 { _ = Darwin.close(wakeWrite) }
            wakeRead = -1
            wakeWrite = -1
        }
        wakeLock.unlock()
    }

    private func wake() {
        wakeLock.lock()
        defer { wakeLock.unlock() }
        guard !closed, wakeWrite >= 0 else { return }
        var byte: UInt8 = 0x78
        while true {
            let written = write(wakeWrite, &byte, 1)
            if written >= 0 { break }
            if errno == EINTR { continue }
            break
        }
    }

    private func drainWake() {
        wakeLock.lock()
        defer { wakeLock.unlock() }
        let fd = wakeRead
        guard fd >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count > 0 { continue }
            if count < 0 && errno == EINTR { continue }
            break
        }
    }

    private func waitForWake(_ timeout: Double?) {
        wakeLock.lock()
        let fd = wakeRead
        wakeLock.unlock()
        if fd < 0 {
            usleep(1000)
            return
        }
        var timeoutMs: Int32 = -1
        if let timeout = timeout, timeout.isFinite {
            let milliseconds = Int((timeout * 1000.0).rounded(.up))
            timeoutMs = Int32(max(1, min(milliseconds, Int(Int32.max))))
        }
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        while true {
            let result = poll(&descriptor, 1, timeoutMs)
            if result < 0 && errno == EINTR { continue }
            break
        }
    }
}
