import GRDB
import MoonreadCoreBindings
import MoonreadDataTypes
import Observation
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import MoonreadData
@testable import MoonreadReader

final class PortraitPhoneTestWindow: UIWindow {
    var simulatedSafeArea = UIEdgeInsets.zero
    override var safeAreaInsets: UIEdgeInsets { simulatedSafeArea }

    init(size: CGSize) {
        super.init(frame: CGRect(origin: .zero, size: size))
        // A synthetic frame has no corresponding host display or split scene.
        windowScene = nil
        traitOverrides.userInterfaceIdiom = .phone
        traitOverrides.horizontalSizeClass = .compact
        traitOverrides.verticalSizeClass = .regular
    }

    required init?(coder: NSCoder) { fatalError("Use init(size:)") }
}

class ReaderRenderingFixture: XCTestCase {
    @MainActor func syntheticPages(
        _ window: ReadingWindow, size: CGSize = .zero, preserving: [TextPage] = [], keeping: UInt64? = nil
    ) -> [TextPage] {
        var settings = defaultReaderSettings()
        settings.indent = .original
        return TextPage.paginate(
            ReadingTypography.prepare(window, settings: settings, ink: .black), size: size, preserving: preserving, keeping: keeping
        ) { projection, backward in
            let text = projection.text as NSString
            var ranges: [NSRange] = []
            var cursor = 0
            while cursor < text.length {
                let proposed = NSRange(location: cursor, length: min(37, text.length - cursor))
                let range = text.rangeOfComposedCharacterSequences(for: proposed)
                ranges.append(range)
                cursor = NSMaxRange(range)
            }
            return ranges
        }
    }

    func readingChunks() -> [TextChunk] {
        var offset: UInt64 = 0
        return (0..<5).map { index in
            let text = String(repeating: "月亮落在窗边，故事仍在继续。🌙 👨‍👩‍👧‍👦 e\u{301}，读者轻轻翻开下一页。\n", count: 2 + index)
            let end = offset + UInt64(text.utf8.count)
            defer { offset = end }
            return TextChunk(index: UInt32(index), startUtf8: offset, endUtf8: end, text: text)
        }
    }

    @MainActor
    func assertCoverage(
        _ pages: [TextPage], window: ReadingWindow, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(pages.first?.start, window.start, file: file, line: line)
        XCTAssertEqual(pages.last?.end, window.end, file: file, line: line)
        XCTAssertEqual(
            pages.map { $0.text.string }.joined(), ReadingText(window).text, file: file, line: line)
        for (page, next) in zip(pages, pages.dropFirst()) {
            XCTAssertEqual(page.end, next.start, file: file, line: line)
            XCTAssertEqual(
                UInt64(page.text.string.utf8.count), page.end - page.start, file: file, line: line)
        }
    }
}
