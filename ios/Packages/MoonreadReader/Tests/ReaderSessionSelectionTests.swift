import MoonreadCoreBindings
import Observation
import SQLite3
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import MoonreadReader

final class ReaderSessionReaderSelectionTests: ReaderSelectionFixture {
    // S308: 忙碌窗口请求不能被当作已消费而丢失，解除忙碌仍处理当前 viewport 请求。
    func testBusyWindowAdmissionDoesNotConsumeViewportRequest() {
        var admissions = ReadingFrontierAdmissions()
        var accepted = false
        var attempts = 0
        let keep = SourceSpan(startUtf8: 3, endUtf8: 30)
        func request() {
            admissions.request(.forward, cursor: 40, keeping: keep) {
                attempts += 1
                return accepted
            }
        }
        request()
        XCTAssertEqual(attempts, 1)
        accepted = true
        request()
        request()
        XCTAssertEqual(attempts, 2)
        admissions.reset()
        request()
        XCTAssertEqual(attempts, 3)
    }
}
