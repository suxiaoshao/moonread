import Foundation
import Synchronization

/// FIFO admission for local user-data mutations. A waiter that has already
/// received the gate owns it even when cancellation races the handoff.
final class UserDataWriteGate: Sendable {
    private struct Waiter {
        let id: UUID?
        let continuation: CheckedContinuation<Bool, Never>
    }
    private struct State {
        var busy = false
        var waiters: [Waiter] = []
    }
    private let state = Mutex(State())

    var isBusy: Bool { state.withLock { $0.busy } }

    func tryAcquire() -> Bool {
        state.withLock {
            guard !$0.busy else { return false }
            $0.busy = true
            return true
        }
    }

    func acquire(isolation: isolated (any Actor)? = #isolation) async {
        _ = await wait(id: nil, isolation: isolation)
    }

    func acquireCancellable(isolation: isolated (any Actor)? = #isolation) async throws {
        try Task.checkCancellation()
        let id = UUID()
        let acquired = await withTaskCancellationHandler {
            await wait(id: id, isolation: isolation)
        } onCancel: {
            let waiter = self.state.withLock { state -> Waiter? in
                guard let index = state.waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return state.waiters.remove(at: index)
            }
            waiter?.continuation.resume(returning: false)
        }
        guard acquired else { throw CancellationError() }
    }

    private func wait(id: UUID?, isolation: isolated (any Actor)?) async -> Bool {
        await withCheckedContinuation { continuation in
            let immediate = state.withLock { state -> Bool? in
                if id != nil, Task.isCancelled { return false }
                if !state.busy {
                    state.busy = true
                    return true
                }
                state.waiters.append(Waiter(id: id, continuation: continuation))
                return nil
            }
            if let immediate { continuation.resume(returning: immediate) }
        }
    }

    func release() {
        let next = state.withLock { state -> Waiter? in
            if !state.waiters.isEmpty { return state.waiters.removeFirst() }
            state.busy = false
            return nil
        }
        next?.continuation.resume(returning: true)
    }
}
