import MoonreadCoreBindings
import Observation
import SQLite3
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import MoonreadReader

final class ReadingActivityReadingReviewTests: XCTestCase {
    @MainActor func testNativePresentationExemptsOnlyTheCurrentReadingAccessory() {
        let host = StatisticsPresentationController(), reader = ReadingController()
        host.addChild(reader)
        reader.didMove(toParent: host)
        let viewport = ReadingViewportAccess()
        viewport.controller = reader
        reader.retainedSelection = (0, 10)
        XCTAssertFalse(
            viewport.hasBlockingPresentation(allowingReaderAccessory: false), "A text selection/menu without a modal does not pause")
        let accessory = StatisticsPresentationController()
        host.modal = accessory
        XCTAssertTrue(viewport.hasBlockingPresentation(allowingReaderAccessory: false))
        XCTAssertFalse(viewport.hasBlockingPresentation(allowingReaderAccessory: true))
        let content = StatisticsPresentationController()
        accessory.addChild(content)
        content.didMove(toParent: accessory)
        content.modal = UIViewController()
        XCTAssertTrue(
            viewport.hasBlockingPresentation(allowingReaderAccessory: true), "Only the accessory layer is exempt, not its child tasks")
        content.modal = nil
        accessory.dismissing = true
        XCTAssertTrue(
            viewport.hasBlockingPresentation(allowingReaderAccessory: true), "Keep pausing until the presentation relation is removed")
        host.modal = nil
        XCTAssertFalse(viewport.hasBlockingPresentation(allowingReaderAccessory: true))
        let leaf = StatisticsPresentationController()
        reader.addChild(leaf)
        leaf.didMove(toParent: reader)
        leaf.modal = UIViewController()
        XCTAssertTrue(viewport.hasBlockingPresentation(allowingReaderAccessory: false), "A text page can own its own task presentation")
    }
}
