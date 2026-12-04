import CryptoKit
import GRDB
import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadLibrary
import MoonreadSearchText
import Observation
import SQLite3
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import MoonreadData
@testable import MoonreadReader

final class LibraryFixedQueryAdapterTests: XCTestCase {
    @MainActor func testCatalogueKeepsPublishedGroupingUntilReplacementAndRejectsLateRows() async throws {
        let (names, nameUpdates) = AsyncThrowingStream.makeStream(of: CatalogueSnapshot.self)
        let (tags, tagUpdates) = AsyncThrowingStream.makeStream(of: CatalogueSnapshot.self)
        let entered = expectation(description: "replacement is requested")
        let replacementGate = RestorationGate(entered)
        let store = CatalogueStore(updates: { _, grouping in
            if grouping == .name { return names }
            await replacementGate.wait()
            return tags
        })
        let initial = expectation(description: "initial grouping is visible")
        withObservationTracking {
            _ = store.snapshot
        } onChange: {
            initial.fulfill()
        }
        let old = Task { await store.observe(shelfID: "first", grouping: .name) { XCTFail(String(describing: $0)) } }
        defer {
            nameUpdates.finish()
            tagUpdates.finish()
            old.cancel()
        }
        let named = CatalogueSnapshot(.init(entries: [], groups: nil), shelfID: "first")
        nameUpdates.yield(named)
        await fulfillment(of: [initial], timeout: 2)
        XCTAssertEqual(store.snapshot?.shelfID, "first")
        old.cancel()  // SwiftUI cancels the old .task(id:) before requesting new parameters.
        let replacement = Task { await store.observe(shelfID: "second", grouping: .tags) { XCTFail(String(describing: $0)) } }
        defer { replacement.cancel() }
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertEqual(store.snapshot?.grouping, .name)
        XCTAssertEqual(store.snapshot?.shelfID, "first", "A pending parameter change keeps its last valid snapshot")

        let installed = expectation(description: "new grouping is visible")
        withObservationTracking {
            _ = store.snapshot
        } onChange: {
            installed.fulfill()
        }
        let tagged = CatalogueSnapshot(.init(entries: [], groups: .init(shelfTagGroups: [])), shelfID: "second")
        tagUpdates.yield(tagged)
        await replacementGate.release()
        await fulfillment(of: [installed], timeout: 2)
        nameUpdates.yield(named)
        nameUpdates.finish()
        await old.value
        XCTAssertEqual(store.snapshot?.grouping, .tags)
        XCTAssertEqual(store.snapshot?.shelfID, "second", "A superseded read cannot publish over the new shelf")
    }
}
