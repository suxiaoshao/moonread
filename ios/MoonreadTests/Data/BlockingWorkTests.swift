import Dispatch
import MoonreadData
import Synchronization
import XCTest

@testable import Moonread

final class BlockingWorkTests: XCTestCase {
    private enum WorkError: Error { case failed }

    func testRunChecksBeforeStartWaitsForStartedWorkThenThrows() async throws {
        let lane = BlockingWork.serial("moonread.tests.blocking-run")
        let ranWhileCancelled = Mutex(false)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await lane.run { ranWhileCancelled.withLock { $0 = true } }
        }
        do {
            try await cancelled.value
            XCTFail("A cancelled read must throw")
        } catch is CancellationError {}
        XCTAssertFalse(ranWhileCancelled.withLock { $0 })

        let started = expectation(description: "Read started")
        let allowedToFinish = DispatchSemaphore(value: 0)
        let earlyReturn = XCTestExpectation(description: "Read returned while work was blocked")
        earlyReturn.isInverted = true
        let workerSawCancellation = Mutex(false)
        let running = Task {
            defer { earlyReturn.fulfill() }
            try await lane.run {
                started.fulfill()
                XCTAssertEqual(allowedToFinish.wait(timeout: .now() + 5), .success)
                do { try Task.checkCancellation() } catch is CancellationError { workerSawCancellation.withLock { $0 = true } }
                throw WorkError.failed
            }
        }
        await fulfillment(of: [started], timeout: 3)
        running.cancel()
        await fulfillment(of: [earlyReturn], timeout: 0.1)
        allowedToFinish.signal()
        do {
            try await running.value
            XCTFail("The cancelled caller must throw after the read finishes")
        } catch is CancellationError {}
        XCTAssertTrue(workerSawCancellation.withLock { $0 })

        do {
            try await lane.run { throw WorkError.failed }
            XCTFail("An uncancelled caller must receive the original error")
        } catch WorkError.failed {}
    }

    func testPerformAlwaysDeliversResultAfterCallerCancellation() async throws {
        let lane = BlockingWork.serial("moonread.tests.blocking-perform")
        let committed = expectation(description: "Side effect ran")
        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await lane.perform {
                try Task.checkCancellation()
                committed.fulfill()
                return 42
            }
        }
        let value = try await caller.value
        await fulfillment(of: [committed], timeout: 3)
        XCTAssertEqual(value, 42)
    }

    func testReaderGateDoesNotLoseCrossExecutorRelease() async {
        let gate = ReadingWorkGate()
        let done = expectation(description: "All reader releases satisfy the waiting drain")
        let drain = Task.detached {
            for _ in 0..<100 {
                gate.holdReader("fixture", sourceFileID: nil)
                let release = Task.detached { gate.releaseReader("fixture") }
                try await gate.waitUntilIdle()
                await release.value
            }
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 3)
        drain.cancel()
    }

    func testLaneWidthAndSerialOrder() async {
        let parallel = BlockingLane(label: "moonread.tests.blocking-parallel", qos: .utility, width: 2)
        let firstTwo = expectation(description: "Two jobs run concurrently")
        firstTwo.expectedFulfillmentCount = 2
        let allowedToFinish = DispatchSemaphore(value: 0)
        let activity = Mutex((entered: 0, running: 0, peak: 0))
        let jobs: [Task<Void, Never>] = (0..<4).map { _ in
            Task.detached(executorPreference: parallel) {
                let entered = activity.withLock {
                    $0.entered += 1
                    $0.running += 1
                    $0.peak = max($0.peak, $0.running)
                    return $0.entered
                }
                if entered <= 2 { firstTwo.fulfill() }
                defer { activity.withLock { $0.running -= 1 } }
                XCTAssertEqual(allowedToFinish.wait(timeout: .now() + 5), .success)
            }
        }
        await fulfillment(of: [firstTwo], timeout: 3)
        XCTAssertEqual(activity.withLock { $0.running }, 2)
        for _ in jobs { allowedToFinish.signal() }
        for job in jobs { await job.value }
        XCTAssertEqual(activity.withLock { $0.peak }, 2)

        let serial = BlockingWork.serial("moonread.tests.blocking-serial")
        let order = Mutex([Int]())
        let finished = expectation(description: "Serial work finished in submission order")
        finished.expectedFulfillmentCount = 4
        for index in 0..<4 {
            serial.submit {
                order.withLock { $0.append(index) }
                finished.fulfill()
            }
        }
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertEqual(order.withLock { $0 }, [0, 1, 2, 3])
    }
}
