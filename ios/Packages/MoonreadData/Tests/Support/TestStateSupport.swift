import Foundation
import Observation
import XCTest

/// Test time advances only when the test says so; cancellation releases sleepers.
final class ManualTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant = Date(timeIntervalSince1970: 1_800_000_000)
    private var sleepers: [UUID: (Date, CheckedContinuation<Void, Error>)] = [:]
    var now: Date { lock.withLock { instant } }
    var pendingSleeps: Int { lock.withLock { sleepers.count } }
    func advance(_ seconds: TimeInterval) {
        let ready: [CheckedContinuation<Void, Error>] = lock.withLock {
            instant.addTimeInterval(seconds)
            let due = sleepers.filter { $0.value.0 <= instant }
            for key in due.keys { sleepers[key] = nil }
            return due.values.map { $0.1 }
        }
        ready.forEach { $0.resume() }
    }
    func sleep(_ seconds: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                lock.withLock {
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        sleepers[id] = (instant.addingTimeInterval(seconds), continuation)
                    }
                }
                TestFixtureEvents.changed()
            }
        } onCancel: {
            let pending = self.lock.withLock { self.sleepers.removeValue(forKey: id)?.1 }
            pending?.resume(throwing: CancellationError())
        }
    }
}

enum TestFixtureEvents {
    static let notification = Notification.Name("Moonread.Tests.FixtureChanged")
    static func changed() { NotificationCenter.default.post(name: notification, object: nil) }
}

@MainActor private final class TestStateObservation {
    let done: XCTestExpectation
    var active = true
    private var observers: [NSObjectProtocol] = []
    let condition: @MainActor () -> Bool
    init(_ condition: @escaping @MainActor () -> Bool, notifications: [Notification.Name]) {
        self.condition = condition
        done = XCTestExpectation(description: "Observed application state")
        for name in notifications {
            observers.append(
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) {
                    [weak self] _ in
                    Task { @MainActor in self?.arm() }
                })
        }
    }
    func stop() {
        active = false
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
    }
    func arm() {
        guard active else { return }
        withObservationTracking {
            if condition() {
                active = false
                done.fulfill()
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.arm() }
        }
    }
}
extension XCTestCase {
    @MainActor func awaitObservedState(
        timeout: TimeInterval, notifications: [Notification.Name], _ condition: @escaping @MainActor () -> Bool
    ) async {
        if condition() { return }
        let observation = TestStateObservation(condition, notifications: notifications)
        observation.arm()
        await fulfillment(of: [observation.done], timeout: timeout)
        observation.stop()
    }
}

#if !MOONREAD_APP_HOST_TESTS
    extension XCTestCase {
        @MainActor func awaitState(
            timeout: TimeInterval = 3, _ condition: @escaping @MainActor () -> Bool
        ) async {
            await awaitObservedState(timeout: timeout, notifications: [TestFixtureEvents.notification], condition)
        }
    }
#endif
