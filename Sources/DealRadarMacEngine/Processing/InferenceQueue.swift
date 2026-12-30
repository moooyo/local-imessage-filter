import Foundation

public enum InferencePriority: Int, Comparable, Sendable {
    case live = 0
    case interactive = 1 // User-triggered "AI Summarize" or "Track -> Pre-fill Schedule"

    public static func < (lhs: InferencePriority, rhs: InferencePriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Actor priority queue limiting concurrent AI calls (`maxConcurrency = 2` for steady-state local oMLX).
/// Interactive user actions jump ahead of background live processing.
public actor InferenceQueue {
    private struct Waiter {
        let id: UInt64
        let priority: InferencePriority
        let continuation: CheckedContinuation<Void, Error>
    }

    private var maxConcurrency: Int
    private var activeCount: Int = 0
    private var nextWaiterID: UInt64 = 1
    private var waiters: [Waiter] = []
    private var isPaused: Bool = false

    public init(maxConcurrency: Int = 2) {
        self.maxConcurrency = max(1, maxConcurrency)
    }

    public func setMaxConcurrency(_ limit: Int) {
        self.maxConcurrency = max(1, limit)
        drainIfPossible()
    }

    public func pause() {
        isPaused = true
    }

    public func resume() {
        isPaused = false
        drainIfPossible()
    }

    public func status() -> (active: Int, queued: Int, maxConcurrency: Int, paused: Bool) {
        (activeCount, waiters.count, maxConcurrency, isPaused)
    }

    public func enqueue<T: Sendable>(
        priority: InferencePriority,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await acquire(priority: priority)
        defer { release() }
        return try await operation()
    }

    private func acquire(priority: InferencePriority) async throws {
        try Task.checkCancellation()
        if !isPaused && activeCount < maxConcurrency && waiters.isEmpty {
            activeCount += 1
            return
        }
        let waiterID = nextWaiterID
        nextWaiterID &+= 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    cont.resume(throwing: CancellationError())
                    return
                }
                waiters.append(Waiter(id: waiterID, priority: priority, continuation: cont))
                // Highest priority first; FIFO within the same priority tier.
                waiters.sort { lhs, rhs in
                    if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
                    return lhs.id < rhs.id
                }
                drainIfPossible()
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: waiterID) }
        }
        if Task.isCancelled {
            release()
            throw CancellationError()
        }
    }

    private func cancelWaiter(id: UInt64) {
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            let removed = waiters.remove(at: idx)
            removed.continuation.resume(throwing: CancellationError())
        }
    }

    private func release() {
        activeCount = max(0, activeCount - 1)
        drainIfPossible()
    }

    private func drainIfPossible() {
        while !isPaused && activeCount < maxConcurrency && !waiters.isEmpty {
            let next = waiters.removeFirst()
            activeCount += 1
            next.continuation.resume()
        }
    }
}
