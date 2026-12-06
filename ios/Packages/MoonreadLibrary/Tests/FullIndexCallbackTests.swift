import Dispatch
import MoonreadLibrary
import XCTest

final class LibraryModelRecentReadingRestorationTests: XCTestCase {
    @MainActor func testBackgroundTaskCallbacksHopToMainActor() async {
        let launched = expectation(description: "launch delivered on MainActor")
        let expired = expectation(description: "expiration delivered on MainActor")
        // BGTask is system-created (init is unavailable). Exercise the exact callback
        // factory used for both registrations with a stand-in payload instead.
        let launch = FullIndexSystemCallback.launch { (value: String) in
            MainActor.assertIsolated()
            XCTAssertEqual(value, "processing")
            launched.fulfill()
        }
        let expiration = FullIndexSystemCallback.expiration {
            MainActor.assertIsolated()
            expired.fulfill()
        }
        DispatchQueue.global().async {
            dispatchPrecondition(condition: .notOnQueue(.main))
            launch("processing")
            expiration()
        }
        await fulfillment(of: [launched, expired], timeout: 3)
    }
}
