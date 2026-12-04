import MoonreadCoreBindings
import MoonreadDataTypes
import Observation
import SQLite3
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import Moonread
@testable import MoonreadData
@testable import MoonreadReader

final class TextCoordinatesReaderSelectionTests: ReaderSelectionFixture {
    // S301: 复制/搜索/AI 共用选择结果，退出后旧选择任务不发布；算法 UTF-8 查询交给 Rust，仅测应用调用和取消。
    func testSelectionRangeReaderUnifiesCrossPageCopySearchAIAndCancelsOnLeave() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let raw = "    甲🌙段。\n \t　\n乙段。\n"
        let expected = "甲🌙段。\n乙段。\n"
        let file = root.appendingPathComponent("选取.txt")
        try Data(raw.utf8).write(to: file)
        let core = try makeReaderIndexFixture(at: root.appendingPathComponent("db"))
        let book = try importBookFixture(core, filePath: file.path, title: "选取")
        let service = AppDataService(core: core)
        let session = ReaderSession(service: service)
        await session.open(.book(book.id))
        await awaitState { session.window != nil }
        var clipboard = [String]()
        let copied = expectation(description: "complete projected selection delivered")
        session.readSelection(start: 0, end: book.byteCount) { range in
            XCTAssertEqual(range.startUtf8, 0)
            XCTAssertEqual(range.endUtf8, book.byteCount)
            clipboard.append(range.text)
            copied.fulfill()
        }
        XCTAssertTrue(clipboard.isEmpty)
        await fulfillment(of: [copied], timeout: 3)
        XCTAssertEqual(clipboard, [expected])
        session.readSelection(start: 0, end: book.byteCount) { clipboard.append($0.text) }
        await session.leave().value
        XCTAssertEqual(clipboard, [expected], "Leaving invalidates the pending selection owner")
    }

}
