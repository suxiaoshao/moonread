import MoonreadCoreBindings
import SwiftUI
import UIKit

@MainActor
struct TextPage {
    // Page views own their text storage/container. UIPageViewController can ask
    // for the same page twice; sharing a container would detach visible text.
    let prepared: PreparedReadingText
    var text: NSAttributedString { prepared.attributedText }
    var start: UInt64 { readingText.sourceStart }
    var end: UInt64 { readingText.sourceEnd }
    let lineCount: Int
    var readingText: ReadingText { prepared.readingText }
    var layoutVersion: Int { prepared.layoutVersion }
    var firstVisibleOffset: UInt64 { readingText.firstVisibleOffset ?? start }
    init(prepared: PreparedReadingText, lineCount: Int, insets: UIEdgeInsets = ReadingTextMetrics.insets) {
        self.prepared = prepared
        self.lineCount = lineCount
        self.insets = insets
    }
    var insets = ReadingTextMetrics.insets
    var continuation = NSAttributedString(string: "")
    // Only the first leaf of a known chapter owns its layout input. A later
    // window may add a volume, edit a heading or extend the unfinished tail.
    private var chapterInput: PreparedReadingText?
    private var pageSize: CGSize = .zero

    var layoutText: NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        result.append(continuation)
        if result.length > 0,
            let paragraphStart = result.attribute(.readingParagraphStart, at: 0, effectiveRange: nil) as? NSNumber,
            paragraphStart.uint64Value < start,
            let style = result.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle,
            let continued = style.mutableCopy() as? NSMutableParagraphStyle
        {
            continued.firstLineHeadIndent = continued.headIndent
            continued.paragraphSpacingBefore = 0
            let first = (result.string as NSString).paragraphRange(for: NSRange(location: 0, length: 0))
            result.addAttribute(.paragraphStyle, value: continued.copy() as! NSParagraphStyle, range: first)
        }
        return result
    }

    func makeTextView(frame: CGRect) -> UITextView {
        let storage = NSTextStorage(attributedString: layoutText)
        let manager = ReadingLayoutManager()
        let container = NSTextContainer(
            size: CGSize(width: ReadingTextMetrics.contentSize(in: frame.size, insets: insets).width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        container.maximumNumberOfLines = lineCount
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        let view = PageReadingTextView(frame: frame, textContainer: container)
        view.readingText = readingText
        view.visibleLength = text.length
        view.accessibilityLabel = text.string
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.showsVerticalScrollIndicator = false
        view.showsHorizontalScrollIndicator = false
        view.contentInsetAdjustmentBehavior = .never
        // Match scrolling text so the navigation edge leaves the paper texture visible.
        if #available(iOS 26, *) { view.topEdgeEffect.isHidden = true }
        view.textContainerInset = insets
        view.backgroundColor = .clear
        return view
    }

    static func paginate(
        _ prepared: PreparedReadingText, size: CGSize,
        insets: UIEdgeInsets = ReadingTextMetrics.insets,
        preserving previous: [TextPage] = [], keeping anchor: UInt64? = nil,
        layout: ((ReadingText, Bool) -> [NSRange])? = nil
    ) -> [TextPage] {
        let starts = prepared.chapterStarts
        let length = prepared.attributedText.length
        guard length > 0 else { return [] }
        let previous = previous.first?.pageSize == size ? previous : []
        var result: [TextPage] = []
        let prefix = starts.first ?? length
        if prefix > 0 {
            // Only a prefix with no known start may be filled backwards.
            let input = prefix == length ? prepared : prepared.slice(NSRange(location: 0, length: prefix))
            let overlap = previous.filter { $0.start < input.readingText.sourceEnd && $0.end > input.readingText.sourceStart }
            let old = overlap.contains { $0.chapterInput != nil } ? [] : overlap
            result = paginateContinuous(input, size: size, insets: insets, preserving: old, keeping: anchor, layout: layout)
            guard result.last?.end == input.readingText.sourceEnd else { return [] }
        }
        var cursor = 0
        for index in starts.indices {
            let start = starts[index], end = index + 1 < starts.count ? starts[index + 1] : length
            let chapter = prepared.slice(NSRange(location: start, length: end - start))
            let source = chapter.readingText
            while cursor < previous.count && previous[cursor].start < source.sourceStart { cursor += 1 }
            let first = cursor
            while cursor < previous.count && previous[cursor].end <= source.sourceEnd { cursor += 1 }
            if first < cursor, previous[first].start == source.sourceStart, previous[cursor - 1].end == source.sourceEnd,
                previous[first].insets == insets, let cached = previous[first].chapterInput,
                cached.layoutVersion == chapter.layoutVersion, cached.readingText == source,
                cached.attributedText.isEqual(to: chapter.attributedText)
            {
                result.append(contentsOf: previous[first..<cursor])
            } else {
                var leaves = paginateForward(chapter, size: size, insets: insets, layout: layout)
                guard leaves.last?.end == source.sourceEnd else { return [] }
                leaves[0].chapterInput = chapter
                result.append(contentsOf: leaves)
            }
        }
        for index in result.indices { result[index].pageSize = size }
        return result
    }

    private static func paginateContinuous(
        _ prepared: PreparedReadingText, size: CGSize, insets: UIEdgeInsets, preserving previous: [TextPage],
        keeping anchor: UInt64?, layout: ((ReadingText, Bool) -> [NSRange])?
    ) -> [TextPage] {
        let projection = prepared.readingText
        let coordinates = projection.coordinates
        func slice(from start: UInt64, to end: UInt64) -> PreparedReadingText {
            let first = coordinates.displayPoint(Int(start - projection.sourceStart)) ?? 0
            let last =
                end == projection.sourceEnd
                ? coordinates.length : (coordinates.displayPoint(Int(end - projection.sourceStart)) ?? coordinates.length)
            let range = NSRange(location: first, length: last - first)
            return prepared.slice(range)
        }
        var retained = previous.filter {
            $0.layoutVersion == prepared.layoutVersion && $0.insets == insets
                && $0.start >= projection.sourceStart && $0.end <= projection.sourceEnd
                && slice(from: $0.start, to: $0.end).readingText == $0.readingText
        }
        if let oldStart = previous.first?.start, projection.sourceStart < oldStart,
            retained.first?.start == oldStart, retained.first?.firstVisibleOffset != anchor
        {
            retained.removeFirst()
        }
        // The previous window's last page may have ended only because loaded
        // text ran out. Extend it into the new chunk instead of keeping a gap.
        if let oldEnd = previous.last?.end, projection.sourceEnd > oldEnd,
            retained.last?.end == oldEnd, retained.last?.firstVisibleOffset != anchor
        {
            retained.removeLast()
        }
        guard let first = retained.first, let last = retained.last,
            zip(retained, retained.dropFirst()).allSatisfy({ $0.end == $1.start })
        else {
            return paginateForward(prepared, size: size, insets: insets, layout: layout)
        }
        let earlier = slice(from: projection.sourceStart, to: first.start), later = slice(from: last.end, to: projection.sourceEnd)
        let prefix = paginateBackward(earlier, size: size, insets: insets, layout: layout)
        let suffix = paginateForward(later, size: size, insets: insets, layout: layout)
        return contextualized(prefix + retained + suffix, prepared: prepared)
    }

    private static func paginateForward(
        _ prepared: PreparedReadingText, size: CGSize, insets: UIEdgeInsets, layout: ((ReadingText, Bool) -> [NSRange])? = nil
    ) -> [TextPage] {
        let projection = prepared.readingText
        if let layout {
            return contextualized(layout(projection, false).map { page(prepared, range: $0, lines: 1, insets: insets) }, prepared: prepared)
        }
        // A suffix can begin inside a paragraph. Apply the same continuation
        // style used by visible pages before asking TextKit for page boundaries.
        let storage = NSTextStorage(attributedString: TextPage(prepared: prepared, lineCount: 0).layoutText)
        let manager = ReadingLayoutManager()
        storage.addLayoutManager(manager)
        let laidOut = prepared.withLayoutAttributes(storage)
        var result: [TextPage] = []
        var consumed = 0
        while consumed < storage.length {
            let container = NSTextContainer(size: ReadingTextMetrics.contentSize(in: size, insets: insets))
            container.lineFragmentPadding = 0
            container.widthTracksTextView = false
            container.heightTracksTextView = false
            manager.addTextContainer(container)
            manager.ensureLayout(for: container)
            let glyphRange = manager.glyphRange(for: container)
            let range = manager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            guard range.length > 0, range.location == consumed else { return [] }
            var lineCount = 0
            manager.enumerateLineFragments(forGlyphRange: glyphRange) { _, _, _, _, _ in lineCount += 1 }
            result.append(page(laidOut, range: range, lines: lineCount, insets: insets))
            consumed = NSMaxRange(range)
        }
        return contextualized(result, prepared: laidOut)
    }

    /// Lay newly loaded earlier text backwards from an established page start.
    /// Full lines are grouped from the end, keeping the join page full; only the
    /// temporary window's first page can be partial. Recentring happens before
    /// that edge is reached, and existing overlap pages keep identical ranges.
    private static func paginateBackward(
        _ prepared: PreparedReadingText, size: CGSize, insets: UIEdgeInsets, layout: ((ReadingText, Bool) -> [NSRange])? = nil
    ) -> [TextPage] {
        let projection = prepared.readingText
        if let layout { return layout(projection, true).map { page(prepared, range: $0, lines: 1, insets: insets) } }
        guard prepared.attributedText.length > 0 else { return [] }
        let storage = NSTextStorage(attributedString: TextPage(prepared: prepared, lineCount: 0).layoutText)
        let manager = ReadingLayoutManager()
        let container = NSTextContainer(
            size: CGSize(width: ReadingTextMetrics.contentSize(in: size, insets: insets).width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        manager.ensureLayout(for: container)
        var lines: [(range: NSRange, rect: CGRect)] = []
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { rect, _, _, glyphs, _ in
            lines.append((manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil), rect))
        }
        let laidOut = prepared.withLayoutAttributes(storage)
        let coordinates = projection.coordinates
        let base = projection.sourceStart
        let height = ReadingTextMetrics.contentSize(in: size, insets: insets).height
        var end = lines.count
        var result: [TextPage] = []
        while end > 0 {
            var start = end - 1
            func leadingSpace(_ index: Int) -> CGFloat {
                let location = lines[index].range.location
                guard let position = storage.attribute(.readingParagraphStart, at: location, effectiveRange: nil) as? NSNumber,
                    let source = coordinates.sourcePoint(location), position.uint64Value == base + UInt64(source)
                else { return 0 }
                return (storage.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacingBefore
                    ?? 0
            }
            while start > 0, lines[end - 1].rect.maxY - lines[start - 1].rect.minY + leadingSpace(start - 1) <= height { start -= 1 }
            let range = NSRange(
                location: lines[start].range.location,
                length: NSMaxRange(lines[end - 1].range) - lines[start].range.location)
            result.append(page(laidOut, range: range, lines: end - start, insets: insets))
            end = start
        }
        return Array(result.reversed())
    }

    private static func page(_ prepared: PreparedReadingText, range: NSRange, lines: Int, insets: UIEdgeInsets) -> TextPage {
        TextPage(prepared: prepared.slice(range), lineCount: lines, insets: insets)
    }

    /// Keep real lookahead for the typesetter when a page ends inside a paragraph.
    /// The line limit excludes it from rendering; selection stays on visible text.
    /// No invented characters enter copying or the UTF-8 anchor coordinates.
    private static func contextualized(_ pages: [TextPage], prepared: PreparedReadingText) -> [TextPage] {
        let source = prepared.attributedText
        let projection = prepared.readingText
        let coordinates = projection.coordinates
        let base = projection.sourceStart
        let string = source.string as NSString
        return pages.map { page in
            var page = page
            page.continuation = NSAttributedString(string: "")
            guard let end = coordinates.displayPoint(Int(page.end - base)) else { return page }
            guard end < source.length, !page.text.string.hasSuffix("\n") else { return page }
            let range = string.rangeOfComposedCharacterSequences(for: NSRange(location: end, length: min(512, source.length - end)))
            page.continuation = source.attributedSubstring(from: range)
            return page
        }
    }

}
