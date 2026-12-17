import MoonreadCoreBindings
import MoonreadDataTypes
import SwiftUI
import UIKit

/// Defaults belong to the reading window, never to a presented settings sheet.
/// An edit writes just the edited field, including an explicit zero.
public struct ReadingPageMargins: Equatable {
    public private(set) var withInfo: Double
    public private(set) var withoutInfo: Double
    public private(set) var bottom: Double

    public init(topReserved: Bool, bottomReserved: Bool) {
        withInfo = 12
        withoutInfo = topReserved ? 0 : 12
        bottom = bottomReserved ? 0 : 12
    }

    @MainActor public init(window: UIWindow) {
        let area = window.safeAreaInsets
        let size = window.bounds.size
        let isPad = window.traitCollection.userInterfaceIdiom == .pad
        let windowed = window.windowScene.map { size.width < $0.screen.bounds.width || size.height < $0.screen.bounds.height } == true
        let status = window.windowScene?.statusBarManager?.statusBarFrame.height ?? 0
        // A full-screen pad hides its status row for reading. A phone with
        // only a temporary status row likewise has no permanent top reserve.
        let statusOnly = area.bottom == 0 && area.top <= status
        var top = isPad ? windowed : area.top > 0 && !statusOnly
        if #available(iOS 27.1, *), !top, window.traitCollection.userInterfaceIdiom == .phone {
            if ReadingContainerRegions.isExpandedPhone(window, wide: window.traitCollection.horizontalSizeClass == .regular) {
                top = true
            } else if size.height > size.width && window.reservedRegions(kind: .division).isEmpty {
                top =
                    ReadingContainerRegions.topCorner(
                        in: window.bounds, safeArea: window.bounds.inset(by: area),
                        occlusions: window.reservedRegions(kind: .occlusion).map(\.frame),
                        headerHeight: ReadingTextMetrics.compactHeaderHeight) != nil
            }
        }
        self.init(topReserved: top, bottomReserved: area.bottom > 0)
    }

    public func resolving(_ settings: ReaderSettings) -> Self {
        var result = self
        if let value = settings.pageTopWithInfo { result.withInfo = value }
        if let value = settings.pageTopWithoutInfo { result.withoutInfo = value }
        if let value = settings.pageBottom { result.bottom = value }
        return result
    }
}

extension ReaderSettings {
    /// Convenience for native layout fixtures and an explicitly chosen base style.
    init(mode: ReadingMode, fontSize: Double, lineSpacing: Double) {
        self = defaultReaderSettings()
        self.mode = mode
        self.fontSize = fontSize
        self.lineSpacing = lineSpacing
    }

    public var fontChoice: ReaderFontChoice { resolveReaderFontChoice(font: font, imported: importedFont) }

    mutating func setFontChoice(_ choice: ReaderFontChoice) {
        switch choice {
        case .builtin(let font):
            self.font = font
            importedFont = nil
        case .imported(let id, let fallback):
            font = fallback
            importedFont = id
        }
    }

    var pageTop: Double? { showReadingInfo ? pageTopWithInfo : pageTopWithoutInfo }

    func hasSameLayout(as other: ReaderSettings?) -> Bool {
        guard let other else { return false }
        return mode == other.mode && fontSize == other.fontSize && lineSpacing == other.lineSpacing
            && fontChoice == other.fontChoice && paragraphSpacing == other.paragraphSpacing && indent == other.indent
            && horizontalMargin == other.horizontalMargin && maximumLineWidth == other.maximumLineWidth
            && showReadingInfo == other.showReadingInfo
            && (mode != .pages || (pageTop == other.pageTop && pageBottom == other.pageBottom))
    }
}

extension NSAttributedString.Key {
    static let readingParagraphStart = NSAttributedString.Key("Moonread.paragraphStart")
}

@MainActor
struct PreparedReadingText {
    let readingText: ReadingText
    let attributedText: NSAttributedString
    let layoutVersion: Int
    /// UTF-16 boundaries of confirmed heading groups in this window only.
    let chapterStarts: [Int]
    fileprivate init(readingText: ReadingText, attributedText: NSAttributedString, layoutVersion: Int, chapterStarts: [Int] = []) {
        precondition(readingText.text.utf16.elementsEqual(attributedText.string.utf16))
        self.readingText = readingText
        self.attributedText = NSAttributedString(attributedString: attributedText)
        self.layoutVersion = layoutVersion
        self.chapterStarts = chapterStarts
    }
    func slice(_ range: NSRange) -> Self {
        Self(
            readingText: readingText.slice(range), attributedText: attributedText.attributedSubstring(from: range),
            layoutVersion: layoutVersion)
    }
    func prefixed(_ prefix: NSAttributedString) -> Self {
        let text = NSMutableAttributedString(attributedString: prefix)
        text.append(attributedText)
        return Self(readingText: readingText.prefixed(prefix.string), attributedText: text, layoutVersion: layoutVersion)
    }
    /// TextKit may adjust continuation paragraph attributes, never characters.
    func withLayoutAttributes(_ text: NSAttributedString) -> Self {
        precondition(text.string.utf16.elementsEqual(attributedText.string.utf16))
        return Self(readingText: readingText, attributedText: text, layoutVersion: layoutVersion)
    }
}

@MainActor
enum ReadingTypography {
    static func minimumColumnWidth(_ settings: ReaderSettings) -> CGFloat { max(320, 16 * font(settings).pointSize) }
    static var layoutVersion: Int { 4 + ReaderFontLibrary.shared.revision + ReaderBuiltinFonts.shared.revision }

    static func font(_ settings: ReaderSettings, heading: Bool = false, library: ReaderFontLibrary = .shared) -> UIFont {
        let size = settings.fontSize * (heading ? 1.2 : 1)
        let base: UIFont
        func builtin(_ font: ReaderFont) -> UIFont {
            ReaderBuiltinFonts.shared.font(font, size: size, heading: heading)
                ?? .systemFont(ofSize: size, weight: heading ? .medium : .regular)
        }
        switch settings.fontChoice {
        case .builtin(let font): base = builtin(font)
        case .imported(let imported, let fallback):
            base = (library.isAvailable(imported) ? UIFont(name: imported.face, size: size) : nil) ?? builtin(fallback)
        }
        return UIFontMetrics(forTextStyle: .body).scaledFont(for: base)
    }

    static func bodyMetrics(_ settings: ReaderSettings) -> (pointSize: CGFloat, lineAdvance: CGFloat) {
        let body = font(settings)
        return (body.pointSize, body.lineHeight + settings.lineSpacing)
    }

    static func insets(
        _ settings: ReaderSettings, width: CGFloat,
        defaults: ReadingPageMargins = .init(topReserved: false, bottomReserved: false)
    ) -> UIEdgeInsets {
        let horizontal = min(max(settings.horizontalMargin, (width - settings.maximumLineWidth) / 2), max(12, (width - 80) / 2))
        let scrollingTop = settings.showReadingInfo ? ReadingTextMetrics.insets.top : 0
        let margins = defaults.resolving(settings)
        return UIEdgeInsets(
            top: settings.mode == .pages ? (settings.showReadingInfo ? margins.withInfo : margins.withoutInfo) : scrollingTop,
            left: horizontal,
            bottom: settings.mode == .pages ? margins.bottom : ReadingTextMetrics.insets.bottom, right: horizontal)
    }

    static func attributes(_ settings: ReaderSettings, ink: UIColor) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = settings.lineSpacing
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.alignment = .justified
        return [.font: font(settings), .foregroundColor: ink, .paragraphStyle: paragraph.copy() as! NSParagraphStyle]
    }

    static func prepare(_ window: ReadingWindow, settings: ReaderSettings, ink: UIColor, preview: Bool = false) -> PreparedReadingText {
        let version = layoutVersion
        let projection = ReadingText(window, indent: settings.indent)
        let text = projection.text
        let source = NSMutableAttributedString(string: text, attributes: attributes(settings, ink: ink))
        let coordinates = projection.coordinates
        var chapterStarts: [Int] = []
        var previousHeadingEnd: Int?
        for block in window.paragraphs {
            let start = max(window.start, block.startUtf8), end = min(window.end, block.endUtf8)
            guard start < end else { continue }
            guard let range = coordinates.displayRange(Int(start - window.start)..<Int(end - window.start)) else { continue }
            let heading = block.kind == .heading || block.kind == .volume
            let font = font(settings, heading: heading)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            paragraph.alignment = heading ? .natural : .justified
            paragraph.lineSpacing = settings.lineSpacing
            let continues = block.continuation || block.startUtf8 < window.start
            if heading {
                // Only confirmed blanks collapse out of the visible projection.
                // A volume and the immediately following titles share a start.
                let startsGroup = settings.mode == .pages && !preview && !continues && previousHeadingEnd != range.location
                if startsGroup { chapterStarts.append(range.location) }
                previousHeadingEnd = NSMaxRange(range)
                // The scrolling cover is a preceding attachment. Do not let
                // that paragraph add a second top margin at the book start.
                let startsAtTop = !settings.showReadingInfo && window.isStartOfBook && range.location == 0
                paragraph.paragraphSpacingBefore = continues || startsAtTop || startsGroup ? 0 : font.pointSize * 0.65
                paragraph.paragraphSpacing = font.pointSize * 0.45
            } else if block.kind == .body || block.kind == .list {
                paragraph.paragraphSpacing = settings.paragraphSpacing
                if block.kind == .body, settings.indent == .smart, !continues { paragraph.firstLineHeadIndent = font.pointSize * 2 }
            }
            source.addAttributes(
                [
                    .font: font, .paragraphStyle: paragraph.copy() as! NSParagraphStyle,
                    .readingParagraphStart: NSNumber(
                        value: continues
                            ? start.saturatingPrevious
                            : window.start + UInt64(coordinates.sourcePoint(range.location) ?? Int(start - window.start))),
                ], range: range)
        }
        return PreparedReadingText(readingText: projection, attributedText: source, layoutVersion: version, chapterStarts: chapterStarts)
    }
}

private extension UInt64 {
    var saturatingPrevious: UInt64 { self > 0 ? self - 1 : 0 }
}
