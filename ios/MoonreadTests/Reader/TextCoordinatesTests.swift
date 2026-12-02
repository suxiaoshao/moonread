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

    func testSmartIndentProjectionAndGeometryPreserveSourceCoordinates() throws {
        let raw = "    甲段 内 空格。\n\u{3000}\u{3000}乙段。\n\t\u{a0}丙段。\n  - 列表\n"
        let frame = try window(raw)
        let smart = ReadingText(frame, indent: .smart)
        XCTAssertEqual(smart.text, "甲段 内 空格。\n乙段。\n丙段。\n  - 列表\n")
        XCTAssertEqual(ReadingText(frame, indent: .original).text, raw)
        XCTAssertEqual(smart.coordinates.displayPoint(0), 0)
        XCTAssertEqual(smart.coordinates.sourcePoint(0), 4)
        var settings = defaultReaderSettings()
        let prepared = ReadingTypography.prepare(frame, settings: settings, ink: .black)
        let styled = prepared.attributedText
        XCTAssertEqual(prepared.readingText, smart)
        XCTAssertEqual(styled.string, smart.text)
        for paragraph in frame.paragraphs where paragraph.kind == .body {
            let range = try XCTUnwrap(smart.coordinates.displayRange(Int(paragraph.startUtf8)..<Int(paragraph.endUtf8)))
            let style = try XCTUnwrap(styled.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)
            XCTAssertEqual(style.firstLineHeadIndent, ReadingTypography.font(settings).pointSize * 2)
        }
        let pages = TextPage.paginate(prepared, size: CGSize(width: 180, height: 45))
        XCTAssertEqual(pages.map { $0.text.string }.joined(), smart.text)
        XCTAssertTrue(pages.allSatisfy { $0.layoutVersion == prepared.layoutVersion && $0.readingText.revision == smart.revision })
        let prefixed = prepared.prefixed(NSAttributedString(string: "\u{fffc}\n"))
        XCTAssertEqual(prefixed.attributedText.string, prefixed.readingText.text)
        XCTAssertEqual(prefixed.readingText.sourceStart, smart.sourceStart)
        XCTAssertEqual(prefixed.readingText.sourceEnd, smart.sourceEnd)
        XCTAssertEqual(prefixed.readingText.firstVisibleOffset, smart.firstVisibleOffset)
        XCTAssertEqual(prefixed.layoutVersion, prepared.layoutVersion)
        XCTAssertNil(prefixed.readingText.coordinates.sourcePoint(0))
        XCTAssertEqual(pages.first?.start, frame.start)
        XCTAssertEqual(pages.last?.end, frame.end)
        let page = try XCTUnwrap(pages.first)
        let firstView = page.makeTextView(frame: CGRect(x: 0, y: 0, width: 180, height: 45))
        let duplicate = page.makeTextView(frame: firstView.frame)
        XCTAssertFalse(firstView.textStorage === duplicate.textStorage)
        XCTAssertFalse(firstView.textContainer === duplicate.textContainer)
        XCTAssertEqual((firstView as? PageReadingTextView)?.visibleLength, page.text.length)
        XCTAssertEqual(firstView.accessibilityLabel, page.readingText.text)
        let heads = readingIndentOmissions(chunks: frame.chunks, paragraphs: frame.paragraphs, indent: .smart).map(\.endUtf8)
        let startingPages = pages.filter { heads.contains($0.firstVisibleOffset) }
        XCTAssertGreaterThan(startingPages.count, 1)
        for page in startingPages {
            let style = try XCTUnwrap(page.layoutText.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
            XCTAssertEqual(style.firstLineHeadIndent, ReadingTypography.font(settings).pointSize * 2)
        }
        settings.indent = .original
        XCTAssertEqual(ReadingTypography.prepare(frame, settings: settings, ink: .black).attributedText.string, raw)
    }

    // S304: 投影与原文 UTF-8/UTF-16 映射往返一致，省略区间亲和性不移动正式锚点；纯 mapping 输入。
    func testProjectionAffinitySelectionCopyAndPreviewKeepOneMapping() throws {
        let raw = "\n\n甲🌙e\u{301}👩‍👩‍👧‍👦。\n \t　\n\n乙。\n\n"
        let window = try window(raw)
        let projection = ReadingText(window)
        XCTAssertEqual(projection.text, "甲🌙e\u{301}👩‍👩‍👧‍👦。\n乙。\n")
        let seam = (projection.text as NSString).range(of: "乙").location
        let map = projection.coordinates
        let before = try XCTUnwrap(map.sourcePoint(seam, affinity: .upstream))
        let after = try XCTUnwrap(map.sourcePoint(seam, affinity: .downstream))
        XCTAssertLessThan(before, after)
        XCTAssertNil(
            map.displayRange(before..<after), "Pure blank annotations have no visible highlight")
        XCTAssertEqual(map.displayPoint(before), seam)
        let first = try XCTUnwrap(map.sourceRange(NSRange(location: 0, length: seam)))
        XCTAssertEqual(first.upperBound, before)
        let second = try XCTUnwrap(map.sourceRange(NSRange(location: seam, length: 1)))
        XCTAssertEqual(second.lowerBound, after)
        let all = try XCTUnwrap(
            map.sourceRange(NSRange(location: 0, length: projection.text.utf16.count)))
        XCTAssertTrue(all.contains(before))
        XCTAssertTrue(all.contains(after))
        XCTAssertNil(map.displayPoint(-1))
        XCTAssertNil(map.displayPoint(map.byteCount + 1))
        for segment in map.segments where segment.retained {
            for offset in 0..<segment.display.length {
                let display = segment.display.location + offset
                let original = try XCTUnwrap(map.sourcePoint(display))
                let roundtrip = try XCTUnwrap(map.displayPoint(original))
                XCTAssertEqual(map.sourcePoint(roundtrip), original)
            }
        }
        let left = projection.slice(NSRange(location: 0, length: seam))
        let right = projection.slice(
            NSRange(location: seam, length: projection.text.utf16.count - seam))
        XCTAssertEqual(left.sourceEnd, right.sourceStart)
        XCTAssertEqual(left.text + right.text, projection.text)
        let cover = projection.prefixed("\u{fffc}\n")
        XCTAssertNil(cover.coordinates.sourcePoint(0))
        XCTAssertNil(cover.coordinates.sourcePoint(1))
        XCTAssertEqual(cover.coordinates.sourcePoint(2), map.sourcePoint(0))
    }

    // S306: 全空投影不凭空生成可见正文页；只测本应用投影结果，不创建排版窗口。
    func testAllBlankProjectionHasNoSyntheticVisiblePage() {
        let raw = "\n \t　\n\n"
        let end = UInt64(raw.utf8.count)
        let window = ReadingWindow.preview(
            chunks: [.init(index: 0, startUtf8: 0, endUtf8: end, text: raw)],
            paragraphs: [
                .init(startUtf8: 0, endUtf8: end, kind: .blank, continuation: false, indented: false)
            ], trailing: .end)
        let projection = ReadingText(window)
        XCTAssertTrue(projection.text.isEmpty)
        XCTAssertNil(projection.firstVisibleOffset)
        XCTAssertNil(projection.coordinates.displayPoint(0))
        XCTAssertTrue(
            TextPage.paginate(
                ReadingTypography.prepare(window, settings: defaultReaderSettings(), ink: .black), size: .zero,
                layout: { _, _ in
                    return []
                }
            ).isEmpty)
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
