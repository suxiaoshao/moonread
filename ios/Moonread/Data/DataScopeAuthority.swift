import Foundation
import MoonreadData
import Synchronization

/// The facade still orders account transitions. Readers can take and validate
/// a snapshot without waiting for unrelated work on the facade actor.
final class DataScopeAuthority: Sendable {
    struct Admission: Sendable {
        let index: ReaderIndex
        let configuration: UUID
    }

    private struct State {
        var index: ReaderIndex?
        var configuration = UUID()
        var changing = false
        var usersPrepared = false
        var publicationPending: Bool?
        var deviceAuthor: String
    }

    private let state: Mutex<State>

    init(index: ReaderIndex?, deviceAuthor: String) {
        state = Mutex(State(index: index, deviceAuthor: deviceAuthor))
    }

    var index: ReaderIndex? {
        get { state.withLock { $0.index } }
        set {
            state.withLock {
                $0.index = newValue
                $0.usersPrepared = false
            }
        }
    }

    var configuration: UUID {
        get { state.withLock { $0.configuration } }
        set { state.withLock { $0.configuration = newValue } }
    }

    var changing: Bool {
        get { state.withLock { $0.changing } }
        set { state.withLock { $0.changing = newValue } }
    }

    var publicationPending: Bool? {
        get { state.withLock { $0.publicationPending } }
        set { state.withLock { $0.publicationPending = newValue } }
    }

    var deviceAuthor: String { state.withLock { $0.deviceAuthor } }

    func installIndex(_ index: ReaderIndex, deviceAuthor: String) {
        state.withLock {
            $0.index = index
            $0.deviceAuthor = deviceAuthor
            $0.usersPrepared = false
        }
    }

    func markUsersPrepared(_ index: ReaderIndex) {
        state.withLock {
            if $0.index === index { $0.usersPrepared = true }
        }
    }

    func installPrepared(_ index: ReaderIndex, deviceAuthor: String) {
        state.withLock {
            $0.index = index
            $0.usersPrepared = true
            $0.deviceAuthor = deviceAuthor
        }
    }

    func readAdmission(requiresUsers: Bool) throws -> Admission? {
        try state.withLock {
            guard !$0.changing else { throw CancellationError() }
            guard let index = $0.index, !requiresUsers || $0.usersPrepared else { return nil }
            return Admission(index: index, configuration: $0.configuration)
        }
    }

    /// Pin the current scope for a synchronous cross-actor commit. The body
    /// uses the supplied index and only takes leaf locks. It must not call
    /// back into the scope, reader gate or source admission.
    func withCurrentIndex<Value>(_ admission: Admission, _ body: (ReaderIndex) throws -> Value) throws -> Value {
        try state.withLock {
            guard !$0.changing, $0.configuration == admission.configuration, $0.index === admission.index else {
                throw CancellationError()
            }
            return try body(admission.index)
        }
    }

    func allowsColdLaunch(_ admission: Admission) -> Bool {
        state.withLock {
            !$0.changing && $0.publicationPending != true && $0.configuration == admission.configuration && $0.index === admission.index
        }
    }

    func validate(_ admission: Admission) throws {
        try state.withLock {
            guard $0.configuration == admission.configuration, $0.index === admission.index else { throw CancellationError() }
        }
    }
}
