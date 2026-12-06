import Dispatch
import MoonreadData
import Synchronization
import XCTest

@testable import Moonread

final class BlockingWorkTests: XCTestCase {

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

}
