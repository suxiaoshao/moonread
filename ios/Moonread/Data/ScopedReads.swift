import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import Synchronization

/// The coordinator and its slow path borrow the owning facade only for a call.
final class ReaderFacadeLink: Sendable {
    private struct Reference { weak var service: AppDataService? }
    private let reference = Mutex(Reference())

    var service: AppDataService? { reference.withLock { $0.service } }

    func attach(_ service: AppDataService) {
        reference.withLock { $0.service = service }
    }

    func requireService() throws -> AppDataService {
        guard let service else { throw CancellationError() }
        return service
    }
}

struct ScopedReads: Sendable {
    let scope: DataScopeAuthority
    let facade: ReaderFacadeLink

    func admission(requiresUsers: Bool = true) async throws -> DataScopeAuthority.Admission {
        if let admission = try scope.readAdmission(requiresUsers: requiresUsers) { return admission }
        return try await facade.requireService().prepareReadAdmission(requiresUsers: requiresUsers)
    }

    func run<Value: Sendable>(
        requiresUsers: Bool = true, lane: BlockingLane? = nil, _ read: @escaping @Sendable (ReaderIndex) throws -> Value
    ) async throws -> Value {
        try await run(on: admission(requiresUsers: requiresUsers), lane: lane, read)
    }

    func run<Value: Sendable>(
        on admission: DataScopeAuthority.Admission, lane: BlockingLane? = nil, _ read: @escaping @Sendable (ReaderIndex) throws -> Value
    ) async throws -> Value {
        try await checked(admission) {
            try await (lane ?? BlockingWork.lane(for: Task.currentPriority)).run { try read(admission.index) }
        }
    }

    /// Check the scope before exposing the outcome, including errors from a retired lease.
    func checked<Value: Sendable>(
        _ admission: DataScopeAuthority.Admission, _ read: () async throws -> Value
    ) async throws -> Value {
        try scope.validate(admission)
        let result: Result<Value, Error>
        do { result = .success(try await read()) } catch { result = .failure(error) }
        try Task.checkCancellation()
        try scope.validate(admission)
        return try result.get()
    }

    func snapshot(_ id: String, on admission: DataScopeAuthority.Admission) async throws -> ReadingSnapshot {
        try await run(on: admission) { try $0.readerSnapshot(id) }
    }

    func book(_ id: String) async throws -> BookInfo {
        try await snapshot(id, on: admission()).book
    }

    func noteLocationDetails(_ id: String, offsets: [UInt64]) async throws -> [UInt64: (ChapterInfo?, Double?)] {
        try await run { try $0.noteLocationDetails(id, offsets: offsets) }
    }
}

func currentUserValueClock() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

func publishReadingDataChange() {
    NotificationCenter.default.post(name: .readingDataChanged, object: nil)
}

/// Normal user writes hold the write gate through their final side effects.
struct ScopedWrites: Sendable {
    let reads: ScopedReads
    let gate: UserDataWriteGate

    func commit<Value: Sendable>(
        _ admission: DataScopeAuthority.Admission,
        _ write: @escaping @Sendable (ReaderIndex) throws -> Value
    ) async throws -> Value {
        try await gate.acquireCancellable()
        defer { gate.release() }
        try Task.checkCancellation()
        try reads.scope.validate(admission)
        guard !reads.scope.changing else { throw CancellationError() }
        return try await BlockingWork.interactive.perform { try write(admission.index) }
    }
}

final class ReadingDeletionTokens: Sendable {
    private let state = Mutex<[String: UUID]>([:])

    func token(for key: String) -> UUID {
        let key = DataIdentity.canonical(key)
        return state.withLock {
            if let token = $0[key] { return token }
            let token = UUID()
            $0[key] = token
            return token
        }
    }

    func clear(_ keys: Set<String>) {
        state.withLock { values in
            for key in keys { values[key] = nil }
        }
    }

    func removeAll() { state.withLock { $0.removeAll() } }
}

// Foundation documents UserDefaults as thread-safe. Each data domain keeps
// the same defaults handle while confining its own compound updates.
struct DataSourceDefaults: @unchecked Sendable {
    let value: UserDefaults
}
