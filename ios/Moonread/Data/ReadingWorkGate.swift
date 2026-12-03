import Foundation
import Synchronization

/// The facade admits foreground and background work. Other domains can read
/// the same holds synchronously when protecting a body or reclaiming an import.
final class ReadingWorkGate: Sendable {
    private struct State {
        var openings = 0
        var readers: [String: Int] = [:]
        var sources: [String: String] = [:]
        var backgroundCancellation: (@Sendable () -> Void)?
        var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    }

    private let state = Mutex(State())

    var hasForeground: Bool { state.withLock { $0.openings > 0 || !$0.readers.isEmpty } }
    var hasBackground: Bool { state.withLock { $0.backgroundCancellation != nil } }
    var readingIDs: Set<String> { state.withLock { Set($0.readers.keys) } }
    func hasReader(_ id: String) -> Bool { state.withLock { $0.readers[id] != nil } }
    func sourceFileID(for id: String) -> String? { state.withLock { $0.sources[id] } }
    func isReadingSource(_ fileID: String) -> Bool { state.withLock { $0.sources.values.contains(fileID) } }

    /// Keep new foreground holds out until a deletion or eviction has committed.
    func withReadersFrozen<Value>(_ operation: (Set<String>, Bool) throws -> Value) rethrows -> Value {
        try state.withLock { try operation(Set($0.readers.keys), $0.openings > 0) }
    }

    func holdOpening() {
        state.withLock { $0.openings += 1 }
        cancelBackground()
    }

    func releaseOpening() {
        state.withLock { $0.openings -= 1 }
        wakeWaiters()
    }

    func holdReader(_ id: String, sourceFileID: String?) {
        state.withLock {
            $0.readers[id, default: 0] += 1
            if let sourceFileID { $0.sources[id] = sourceFileID }
        }
        cancelBackground()
    }

    func releaseReader(_ id: String) {
        state.withLock {
            if let count = $0.readers[id], count > 1 {
                $0.readers[id] = count - 1
            } else {
                $0.readers[id] = nil
                $0.sources[id] = nil
            }
        }
        wakeWaiters()
    }

    func clearSources() { state.withLock { $0.sources.removeAll() } }

    func startBackground(cancel: @escaping @Sendable () -> Void) {
        state.withLock { $0.backgroundCancellation = cancel }
    }

    func finishBackground() {
        state.withLock { $0.backgroundCancellation = nil }
        wakeWaiters()
    }

    func cancelBackground() {
        let cancel = state.withLock { $0.backgroundCancellation }
        cancel?()
    }

    // The facade checks the gate and registers the waiter in the same actor turn.
    func waitForChange(on service: isolated AppDataService) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                state.withLock { $0.waiters[id] = continuation }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id, on: service) }
        }
        try Task.checkCancellation()
    }

    private func cancelWaiter(_ id: UUID, on service: isolated AppDataService) {
        let waiter = state.withLock { $0.waiters.removeValue(forKey: id) }
        waiter?.resume(throwing: CancellationError())
    }

    private func wakeWaiters() {
        let waiters = state.withLock {
            let waiters = $0.waiters
            $0.waiters.removeAll()
            return waiters
        }
        for waiter in waiters.values { waiter.resume() }
    }
}
