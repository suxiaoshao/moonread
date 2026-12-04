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

final class TextCoordinatesReaderIntegrationTests: ReaderIntegrationFixture {
    // The highlight hit and native selection menu use independent inputs.
    @MainActor
    func testOverlappingAnnotationsDoNotChangeNativeSelectionActions() throws {
        let controller = ReadingController()
        controller.annotations = [
            .init(id: "one", kind: .annotation, startUtf8: 0, endUtf8: 9, excerpt: "", note: "", created: 1),
            .init(id: "two", kind: .annotation, startUtf8: 3, endUtf8: 9, excerpt: "", note: "A note", created: 2),
        ]
        let text = ReadingTextView(frame: CGRect(x: 0, y: 0, width: 240, height: 100))
        text.readingText = ReadingText(text: "甲乙丙丁")
        text.text = text.readingText.text
        text.layoutManager.ensureLayout(for: text.textContainer)
        let glyph = text.layoutManager.boundingRect(forGlyphRange: NSRange(location: 1, length: 1), in: text.textContainer)
        let hit = CGPoint(x: glyph.midX + text.textContainerInset.left, y: glyph.midY + text.textContainerInset.top)
        XCTAssertEqual(controller.annotationIDs(at: hit, in: text), ["one", "two"])
        XCTAssertTrue(controller.annotationIDs(at: .zero, in: text).isEmpty)

        let menu = controller.selectionMenu(suggestedActions: []) { _ in XCTFail("Building the menu must not perform an action") }
        let primary = try XCTUnwrap(menu.children.first as? UIMenu)
        let advanced = try XCTUnwrap(menu.children.last as? UIMenu)
        XCTAssertEqual(primary.children.compactMap { ($0 as? UIAction)?.title }.first, String(localized: "标注"))
        XCTAssertEqual(advanced.children.compactMap { ($0 as? UIAction)?.title }.first, String(localized: "写批注"))
        XCTAssertEqual(text.selectedRange.length, 0)
    }

    // S398: 封面不参与正文 offset，加入/移除封面仍按同一原文锚点恢复；纯投影输入。
    func testCoverIsOutsideTextCoordinatesAcrossWindowAndLayoutChanges() throws {
        let window = ReadingWindow.preview(chunks: Array(readingChunks().prefix(2)))
        let body = ReadingText(window)
        let covered = body.prefixed("\u{fffc}\n")
        XCTAssertNil(covered.coordinates.sourcePoint(0))
        XCTAssertNil(covered.coordinates.sourcePoint(1))
        XCTAssertEqual(covered.coordinates.sourcePoint(2), body.coordinates.sourcePoint(0))
        let source = try XCTUnwrap(covered.coordinates.sourceRange(covered.selectableRange))
        XCTAssertEqual(UInt64(source.lowerBound) + covered.sourceStart, window.start)
        XCTAssertEqual(UInt64(source.upperBound) + covered.sourceStart, window.end)
        XCTAssertEqual(covered.slice(covered.selectableRange).text, body.text)
        let extended = ReadingText(ReadingWindow.preview(chunks: Array(readingChunks().prefix(3)))).prefixed(
            "\u{fffc}\n")
        XCTAssertEqual(extended.coordinates.sourcePoint(2), 0)
    }

    // S421: 更新高亮不能修改正文、用户选区或阅读锚点；纯文本存储/假 viewport，不做色值截图。
    func testHighlightChangesNeverEditTextOrMoveSelectionAndViewport() {
        let layout = ReadingLayoutManager()
        var commands = [NSRange]()
        layout.invalidatePaint = { commands.append($0) }
        let mark = ReadingLayoutManager.Decoration(
            range: NSRange(location: 2, length: 3), color: .systemPink)
        layout.setDecorations([mark])
        layout.setDecorations([mark])
        XCTAssertEqual(layout.decorations, [mark])
        XCTAssertEqual(commands.count, 1)
        layout.setDecorations([])
        XCTAssertTrue(layout.decorations.isEmpty)
        XCTAssertEqual(commands.count, 2)
        XCTAssertNil(
            layout.textStorage,
            "Paint commands require neither text replacement nor a native selection/viewport")
    }

    // S422: Swift 自有 UTF-8↔UTF-16 桥接在 ASCII/多字节/代理对边界往返，和 Rust 原文 UTF-8 校准职责不同。
    func testUTF8AndUTF16RoundTripAtEveryScalarBoundary() {
        let text = "月亮🌙，👨‍👩‍👧‍👦与e\u{301}，𠮷。\n下一行"
        for prefix in [0, 2] {
            let mapping = TextCoordinates(text, leadingUTF16: prefix)
            var bytes = 0
            var units = prefix
            XCTAssertEqual(mapping.utf16Offset(atUTF8: 0), prefix)
            for scalar in text.unicodeScalars {
                XCTAssertEqual(mapping.utf8Offset(atUTF16: units), bytes)
                XCTAssertEqual(mapping.utf16Offset(atUTF8: bytes), units)
                for interior in 1..<scalar.utf8.count {
                    XCTAssertEqual(mapping.utf16Offset(atUTF8: bytes + interior), units)
                }
                bytes += scalar.utf8.count
                units += scalar.utf16.count
            }
            XCTAssertEqual(mapping.utf8Offset(atUTF16: units), bytes)
            XCTAssertEqual(mapping.utf16Offset(atUTF8: bytes), units)
            XCTAssertEqual(mapping.utf8Offset(atUTF16: -10), 0)
            XCTAssertEqual(mapping.utf16Offset(atUTF8: bytes + 100), units)
            XCTAssertEqual(mapping.byteCount, text.utf8.count)
        }
    }

    // S423: 合成 page spans 跨窗口拼接无丢字/重复，重叠窗口保留正确边界；一个前移和一个回移，不测 TextKit。
    @MainActor func testPaginationCoversChunkWithoutMissingOrRepeatedBytes() {
        let text = String(repeating: "月🌙👨‍👩‍👧‍👦e\u{301}。\n", count: 5)
        let window = ReadingWindow.preview(chunks: [
            .init(index: 0, startUtf8: 321, endUtf8: 321 + UInt64(text.utf8.count), text: text)
        ])
        let pages = syntheticPages(window)
        XCTAssertGreaterThan(pages.count, 1)
        assertCoverage(pages, window: window)
        for page in pages {
            XCTAssertEqual(page.readingText.sourceStart, page.start)
            XCTAssertEqual(page.readingText.sourceEnd, page.end)
        }
        let chunks = readingChunks()
        let first = ReadingWindow.preview(chunks: Array(chunks.prefix(3)))
        let next = ReadingWindow.preview(chunks: Array(chunks[1...3]))
        let firstPages = syntheticPages(first)
        let forward = syntheticPages(next, preserving: firstPages)
        assertCoverage(forward, window: next)
        XCTAssertTrue(
            forward.contains { page in firstPages.contains { $0.text === page.text } }, "unchanged middle pages retain the prepared value")
        assertCoverage(syntheticPages(first, preserving: forward), window: first)
    }
}
