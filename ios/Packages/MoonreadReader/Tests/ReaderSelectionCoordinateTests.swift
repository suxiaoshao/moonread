import MoonreadCoreBindings
import MoonreadDataTypes
import Observation
import SQLite3
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import MoonreadData
@testable import MoonreadReader

final class ReaderAnnotationPanelTests: XCTestCase {
    func testDetailHeightStaysStableWhileResizingAndIncludesUndoWhenVisible() {
        for height: CGFloat in [240, 360, 720] {
            let detail = ReaderAnnotationPanelSize(content: 140, viewport: height - 70)
            let undo = ReaderAnnotationPanelSize(content: 140, viewport: height - 122)
            for bottom: CGFloat in [0, 34] {
                XCTAssertEqual(detail.fittingHeight(in: height + bottom, bottomInset: bottom), 210)
                XCTAssertEqual(undo.fittingHeight(in: height + bottom, bottomInset: bottom), 262)
            }
        }
    }
}

final class TextCoordinatesReaderSelectionTests: ReaderSelectionFixture {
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
