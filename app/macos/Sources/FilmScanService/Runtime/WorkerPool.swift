import Foundation

/// A bounded pool of background threads: work items run concurrently, at most
/// `maxThreads` at a time. Threads start lazily on the first submission.
final class WorkerPool: @unchecked Sendable {
    private let maxThreads: Int
    private let condition = NSCondition()
    private var queue: [() -> Void] = []
    private var started = false
    private var stopped = false
    private var workerIndex = 0

    init(maxThreads: Int) {
        self.maxThreads = max(1, maxThreads)
    }

    func submit(_ item: @escaping () -> Void) {
        condition.lock()
        if stopped {
            condition.unlock()
            return
        }
        queue.append(item)
        if !started {
            started = true
            for _ in 0..<maxThreads {
                let index = workerIndex
                workerIndex += 1
                let thread = Thread { [weak self] in while self?.runNext() == true {} }
                thread.name = "filmscan-service-pool-\(index)"
                thread.start()
            }
        }
        condition.signal()
        condition.unlock()
    }

    private func runNext() -> Bool {
        condition.lock()
        while queue.isEmpty && !stopped { condition.wait() }
        guard !stopped else {
            condition.unlock()
            return false
        }
        let body = queue.removeFirst()
        condition.unlock()
        body()
        return true
    }

    func shutdown() {
        condition.lock()
        stopped = true
        let dropped = queue
        queue.removeAll()
        condition.broadcast()
        condition.unlock()
        withExtendedLifetime(dropped) {}
    }
}
