import XCTest

actor RestorationGate {
    let entered: XCTestExpectation?
    var continuation: CheckedContinuation<Void, Never>?
    var released = false
    private var arrived = false
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []
    init(_ entered: XCTestExpectation? = nil) { self.entered = entered }
    func waitForEntry() async {
        if arrived { return }
        await withCheckedContinuation { entryWaiters.append($0) }
    }
    func wait() async {
        if !released {
            await withCheckedContinuation {
                continuation = $0
                arrived = true
                entered?.fulfill()
                let waiters = entryWaiters
                entryWaiters.removeAll()
                for waiter in waiters { waiter.resume() }
            }
        }
    }
    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}
