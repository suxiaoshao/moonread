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
    var readingIDs: Set<String> { state.withLock { Set($0.readers.keys) } }
    func hasReader(_ id: String) -> Bool { state.withLock { $0.readers[id] != nil } }
    func sourceFileID(for id: String) -> String? { state.withLock { $0.sources[id] } }

    /// Keep new foreground holds out until a deletion or eviction has committed.
    func withReadersFrozen<Value>(_ operation: (Set<String>, Bool) throws -> Value) rethrows -> Value {
        try state.withLock { try operation(Set($0.readers.keys), $0.openings > 0) }
    }

    func withSourcesFrozen<Value>(_ operation: (Bool, [String: String]) throws -> Value) rethrows -> Value {
        try state.withLock { try operation($0.openings > 0 || !$0.readers.isEmpty, $0.sources) }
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

    func finishBackground() {
        state.withLock { $0.backgroundCancellation = nil }
        wakeWaiters()
    }

    func cancelBackground() {
        let cancel = state.withLock { $0.backgroundCancellation }
        cancel?()
    }

    func waitUntilIdle(foreground: Bool = true, background: Bool = true) async throws {
        while try await waitWhileBusy(foreground: foreground, background: background) {}
    }

    /// Admission and waiter registration use the same snapshot as release.
    private func waitWhileBusy(foreground: Bool, background: Bool) async throws -> Bool {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let registered = state.withLock { snapshot in
                    let busy =
                        (foreground && (snapshot.openings > 0 || !snapshot.readers.isEmpty))
                        || (background && snapshot.backgroundCancellation != nil)
                    guard busy, !Task.isCancelled else { return false }
                    snapshot.waiters[id] = continuation
                    return true
                }
                if !registered { continuation.resume() }
            }
            try Task.checkCancellation()
            return state.withLock {
                (foreground && ($0.openings > 0 || !$0.readers.isEmpty)) || (background && $0.backgroundCancellation != nil)
            }
        } onCancel: {
            let waiter = self.state.withLock { $0.waiters.removeValue(forKey: id) }
            waiter?.resume(throwing: CancellationError())
        }
    }

    func tryStartBackground(cancel: @escaping @Sendable () -> Void) -> Bool {
        state.withLock {
            guard $0.openings == 0, $0.readers.isEmpty, $0.backgroundCancellation == nil else { return false }
            $0.backgroundCancellation = cancel
            return true
        }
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
