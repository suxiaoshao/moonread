import Dispatch
import Synchronization
import os

/// Task jobs keep their Swift task context while blocking on a dedicated queue.
/// Width one also preserves execution order for side-effecting file operations.
public final class BlockingLane: TaskExecutor {
    public let label: String
    public let width: Int

    private enum Work: Sendable {
        case job(UnownedJob)
        case block(@Sendable () -> Void)
    }

    private struct Item: Sendable {
        let work: Work
        let waiting: OSSignpostIntervalState?
    }

    private struct State {
        var pending: [Item] = []
        var running = 0
    }

    private let state = Mutex(State())
    private let queue: DispatchQueue
    private let qos: DispatchQoS
    private static let signposter = OSSignposter(subsystem: "dev.moonread.Moonread", category: "BlockingWork")

    public init(label: String, qos: DispatchQoS, width: Int) {
        precondition(width > 0)
        self.label = label
        self.qos = qos
        self.width = width
        queue = DispatchQueue(label: label, qos: qos, attributes: width > 1 ? .concurrent : [])
    }

    public func enqueue(_ job: consuming ExecutorJob) {
        schedule(.job(UnownedJob(job)))
    }

    /// Skip cancelled queued reads. Once started, wait for the work to finish
    /// before returning cancellation to the caller.
    public func run<T: Sendable>(priority: TaskPriority? = nil, _ body: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let work = Task.detached(executorPreference: self, priority: priority ?? Task.currentPriority) {
            try Task.checkCancellation()
            return try body()
        }
        let result = await withTaskCancellationHandler {
            await work.result
        } onCancel: {
            work.cancel()
        }
        try Task.checkCancellation()
        return try result.get()
    }

    /// A committed side effect must report its result even if the caller cancels.
    public func perform<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            submit { continuation.resume(with: Result { try body() }) }
        }
    }

    public func submit(_ body: @escaping @Sendable () -> Void) {
        schedule(.block(body))
    }

    private func schedule(_ work: Work) {
        let signposter = Self.signposter
        let waiting =
            signposter.isEnabled
            ? signposter.beginInterval("Queued", id: signposter.makeSignpostID(), "\(self.label, privacy: .public)")
            : nil
        let next = state.withLock { state -> Item? in
            state.pending.append(Item(work: work, waiting: waiting))
            guard state.running < width else { return nil }
            state.running += 1
            return state.pending.removeFirst()
        }
        if let next { dispatch(next) }
    }

    private func dispatch(_ item: Item) {
        // Dispatch each admitted item separately so a queued higher-priority
        // job can raise its QoS even if a utility job previously held its slot.
        if case .job(let job) = item.work, let promotion = promotedQoS(for: job.priority) {
            queue.async(execute: DispatchWorkItem(qos: promotion, flags: .enforceQoS) { self.execute(item) })
        } else {
            queue.async { self.execute(item) }
        }
    }

    private func execute(_ item: Item) {
        let signposter = Self.signposter
        if let waiting = item.waiting { signposter.endInterval("Queued", waiting) }
        let executing =
            signposter.isEnabled
            ? signposter.beginInterval("Executing", id: signposter.makeSignpostID(), "\(self.label, privacy: .public)")
            : nil
        switch item.work {
        case .job(let job): job.runSynchronously(on: asUnownedTaskExecutor())
        case .block(let body): body()
        }
        if let executing { signposter.endInterval("Executing", executing) }

        let next = state.withLock { state -> Item? in
            if !state.pending.isEmpty { return state.pending.removeFirst() }
            state.running -= 1
            return nil
        }
        if let next { dispatch(next) }
    }

    private func promotedQoS(for priority: JobPriority) -> DispatchQoS? {
        // JobPriority.init(TaskPriority) is missing from the Swift runtime on older iOS versions.
        let rawPriority = priority.rawValue
        switch qos.qosClass {
        case .userInteractive, .userInitiated:
            return nil
        case .default:
            return rawPriority >= TaskPriority.high.rawValue ? .userInitiated : nil
        case .utility:
            if rawPriority >= TaskPriority.high.rawValue { return .userInitiated }
            return rawPriority >= TaskPriority.medium.rawValue ? .default : nil
        case .background, .unspecified:
            if rawPriority >= TaskPriority.high.rawValue { return .userInitiated }
            if rawPriority >= TaskPriority.medium.rawValue { return .default }
            return rawPriority >= TaskPriority.low.rawValue ? .utility : nil
        @unknown default:
            return nil
        }
    }
}

public enum BlockingWork {
    public static let interactive = BlockingLane(label: "moonread.blocking.interactive", qos: .userInitiated, width: 4)
    public static let background = BlockingLane(label: "moonread.blocking.background", qos: .utility, width: 2)

    public static func lane(for priority: TaskPriority) -> BlockingLane {
        priority >= .medium ? interactive : background
    }

    /// Keep one lane per operation when a file provider can delay completion.
    public static func serial(_ label: String, qos: DispatchQoS = .unspecified) -> BlockingLane {
        BlockingLane(label: label, qos: qos, width: 1)
    }
}

/// Runs an actor's non-suspending state and I/O transitions as a single job
/// on a dedicated BlockingWork lane. The job retains its actor and task context.
public final class BlockingActorExecutor: SerialExecutor {
    private let lane: BlockingLane

    public init(_ label: String, qos: DispatchQoS = .userInitiated) {
        lane = BlockingWork.serial(label, qos: qos)
    }

    public func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        lane.submit { job.runSynchronously(on: self.asUnownedSerialExecutor()) }
    }
}
