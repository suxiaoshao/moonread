import Foundation
import MoonreadCoreBindings
import MoonreadDataTypes

/// A bounded speech unit carries the reader's existing display/source map. No
/// normalization, indentation rule or persisted position format lives here.
struct SpeechSegment: Sendable {
    let id = UUID()
    let text: ReadingText
    let readingKey: ReadingKey?
    var chapter: ChapterInfo? = nil
    var atBookStart = false
    var atBookEnd = false
    var start: UInt64 { text.firstVisibleOffset ?? text.sourceStart }
    var end: UInt64 { text.sourceEnd }
    func sourceRange(_ range: NSRange) -> SourceSpan? {
        guard range.location != NSNotFound, range.location >= 0, range.length > 0,
            range.location <= text.coordinates.length, range.length <= text.coordinates.length - range.location,
            let source = text.coordinates.sourceRange(range), !source.isEmpty
        else { return nil }
        return SourceSpan(startUtf8: text.sourceStart + UInt64(source.lowerBound), endUtf8: text.sourceStart + UInt64(source.upperBound))
    }
    func sourcePoint(_ range: NSRange) -> UInt64? { sourceRange(range)?.startUtf8 }

}
struct ListeningCursor: Equatable, Sendable {
    let sentence: SourceSpan
    let unit: SourceSpan
}
struct ListeningRead: Sendable {
    let segment: SpeechSegment?
    let atEnd: Bool
}

enum ListeningStart: Sendable { case exact, paragraph, sentence, adoptedPosition }

actor ListeningTextProvider {
    private let service: any ReaderDataAccess
    private var window: ReadingWindow?
    private var bookID: String?
    private var identity: ReadingKey?
    private var projection: (indent: ReadingIndent, text: ReadingText)?
    init(service: any ReaderDataAccess) { self.service = service }

    func next(bookID: String, offset: UInt64, start: ListeningStart, indent: ReadingIndent) async throws -> ListeningRead {
        if start == .adoptedPosition {
            return try await readAdoptedPosition(bookID: bookID, offset: offset, indent: indent)
        }
        var offset = offset
        if start == .sentence {
            // A visible page or payload window can start in the middle of a
            // sentence. Use the complete source paragraph before slicing speech.
            let paragraph = try await service.paragraph(bookID, at: offset)
            offset = Self.sentenceStart(in: paragraph, at: offset)
        }
        let result = try await readUnit(bookID: bookID, offset: offset, paragraphStart: start == .paragraph, indent: indent)
        guard let segment = result.segment else { return result }
        // Read chapter metadata once per queued unit, never from a word callback.
        return try await resolved(segment, bookID: bookID)
    }

    private func readAdoptedPosition(bookID: String, offset: UInt64, indent: ReadingIndent) async throws -> ListeningRead {
        while true {
            try Task.checkCancellation()
            let revision = await service.readingChangeRevision(bookID)
            window = nil
            let result = try await readUnit(bookID: bookID, offset: offset, paragraphStart: false, indent: indent)
            if let segment = result.segment { return try await resolved(segment, bookID: bookID) }
            if result.atEnd { return result }

            let (snapshot, _) = try await service.openingFrame(bookID, offset: nil, attempt: nil, diagnostic: nil)
            switch snapshot.preparation {
            case .preparing, .importing, .finalizing:
                try await service.waitForChange(bookID, after: revision, timeout: .seconds(1))
            case .complete, .paused, .failed:
                return result
            }
        }
    }

    private func readUnit(bookID: String, offset: UInt64, paragraphStart: Bool, indent: ReadingIndent) async throws -> ListeningRead {
        var offset = offset
        while true {
            try Task.checkCancellation()
            if self.bookID != bookID || paragraphStart || window.map({ offset < $0.start || offset >= $0.end }) != false {
                let frame = try await service.frame(bookID, offset: offset)
                try Task.checkCancellation()
                window = ReadingWindow(frame: frame)
                self.bookID = bookID
                identity = frame.snapshot.book.readingKey
                projection = nil
            }
            guard let window, window.status == .ready || window.status == .end else {
                return ListeningRead(segment: nil, atEnd: window?.isEndOfBook == true)
            }
            let text: ReadingText
            if let projection, projection.indent == indent {
                text = projection.text
            } else {
                text = ReadingText(window, indent: indent)
                projection = (indent, text)
            }
            if let segment = Self.segment(in: text, window: window, at: offset, paragraphStart: paragraphStart, identity: identity) {
                return ListeningRead(segment: segment, atEnd: false)
            }
            if window.isEndOfBook { return ListeningRead(segment: nil, atEnd: true) }
            // Skip confirmed blank source, but never jump a preparation gap or
            // spin at a frontier whose next frame still has the same envelope.
            guard window.end > offset else { return ListeningRead(segment: nil, atEnd: false) }
            offset = window.end
        }
    }

    func adjacent(
        _ direction: ReadingDirection, to current: SpeechSegment, bookID: String,
        indent: ReadingIndent
    ) async throws -> ListeningRead {
        if direction == .forward {
            if current.atBookEnd { return ListeningRead(segment: nil, atEnd: true) }
            return try await next(bookID: bookID, offset: current.end, start: .exact, indent: indent)
        }
        if current.atBookStart || current.start == 0 { return ListeningRead(segment: nil, atEnd: true) }
        return try await previous(bookID: bookID, before: current.start, indent: indent)
    }

    private func previous(bookID: String, before offset: UInt64, indent: ReadingIndent) async throws -> ListeningRead {
        // Walk by source windows until the candidate has a real paragraph start.
        // Replaying the shared splitter from there also handles starts in the
        // middle of a sentence and capped speech units in long paragraphs.
        var probe = offset - 1
        var limit = offset
        var replayLimit: UInt64?
        while true {
            let frame = try await service.extensionFrame(bookID, cursor: probe, direction: .backward, retaining: nil)
            try Task.checkCancellation()
            let window = ReadingWindow(frame: frame)
            if window.status == .beginning { break }
            guard window.status == .ready || window.status == .end else {
                return ListeningRead(segment: nil, atEnd: false)
            }
            let projection = ReadingText(window, indent: indent)
            for paragraph in window.paragraphs.reversed() {
                guard paragraph.startUtf8 < limit, paragraph.kind != .blank else { continue }
                if paragraph.continuation {
                    replayLimit = replayLimit ?? limit
                    break
                }
                if let end = replayLimit {
                    if let candidate = try await replay(bookID: bookID, from: paragraph.startUtf8, before: end, indent: indent) {
                        return try await resolved(candidate, bookID: bookID)
                    }
                    replayLimit = nil
                    limit = paragraph.startUtf8
                    continue
                }
                var cursor = paragraph.startUtf8
                var candidate: SpeechSegment?
                while cursor < min(limit, paragraph.endUtf8),
                    let segment = Self.segment(
                        in: projection, window: window, at: cursor,
                        paragraphStart: false, identity: frame.snapshot.book.readingKey),
                    segment.end > cursor, segment.end <= limit, segment.start < paragraph.endUtf8
                {
                    candidate = segment
                    cursor = segment.end
                }
                if let candidate { return try await resolved(candidate, bookID: bookID) }
            }
            guard let previous = window.previousCursor, previous < probe else { break }
            limit = min(limit, window.start)
            probe = previous
        }
        return ListeningRead(segment: nil, atEnd: true)
    }

    private func replay(
        bookID: String, from start: UInt64, before end: UInt64,
        indent: ReadingIndent
    ) async throws -> SpeechSegment? {
        var cursor = start
        var candidate: SpeechSegment?
        while cursor < end {
            let result = try await readUnit(bookID: bookID, offset: cursor, paragraphStart: false, indent: indent)
            guard let segment = result.segment, segment.end > cursor, segment.end <= end else { break }
            candidate = segment
            cursor = segment.end
        }
        return candidate
    }

    private func resolved(_ unit: SpeechSegment, bookID: String) async throws -> ListeningRead {
        var segment = unit
        segment.chapter = try await service.chapter(bookID: bookID, offset: segment.start)
        return ListeningRead(segment: segment, atEnd: false)
    }

    static func segment(
        in window: ReadingWindow, at offset: UInt64, paragraphStart: Bool,
        indent: ReadingIndent, identity: ReadingKey?
    ) -> SpeechSegment? {
        segment(
            in: ReadingText(window, indent: indent), window: window, at: offset,
            paragraphStart: paragraphStart, identity: identity)
    }

    private static func sentenceStart(in paragraph: TextRange, at offset: UInt64) -> UInt64 {
        let text = paragraph.text
        guard paragraph.startUtf8 <= offset, offset < paragraph.endUtf8 else { return offset }
        let point = text.utf8.index(text.utf8.startIndex, offsetBy: Int(offset - paragraph.startUtf8))
        guard let sentence = sentence(in: text, range: text.startIndex..<text.endIndex, containing: point) else { return offset }
        return paragraph.startUtf8 + UInt64(text.utf8.distance(from: text.utf8.startIndex, to: sentence.lowerBound))
    }

    private static func sentence(
        in text: String, range: Range<String.Index>,
        containing point: String.Index? = nil
    ) -> Range<String.Index>? {
        var result: Range<String.Index>?
        text.enumerateSubstrings(in: range, options: [.bySentences, .substringNotRequired]) { _, _, enclosing, stop in
            guard point.map(enclosing.contains) != false else { return }
            result = enclosing
            stop = true
        }
        return result
    }

    private static func segment(
        in projection: ReadingText, window: ReadingWindow, at offset: UInt64,
        paragraphStart: Bool, identity: ReadingKey?
    ) -> SpeechSegment? {
        var source = max(offset, window.start)
        if paragraphStart, let paragraph = window.paragraphs.last(where: { $0.startUtf8 <= source && source < $0.endUtf8 }),
            !paragraph.continuation
        {
            source = paragraph.startUtf8
        }
        guard source <= window.end, let display = projection.coordinates.displayPoint(Int(source - window.start)) else { return nil }
        let text = projection.text as NSString
        var cursor = display
        var range: NSRange?
        while cursor < text.length {
            let paragraph = text.paragraphRange(for: NSRange(location: cursor, length: 0))
            let requested = NSRange(location: cursor, length: NSMaxRange(paragraph) - cursor)
            guard let swiftRange = Range(requested, in: projection.text) else { return nil }
            let candidate = sentence(in: projection.text, range: swiftRange).map { NSRange($0, in: projection.text) } ?? requested
            if let value = Range(candidate, in: projection.text),
                !projection.text[value].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                range = candidate
                break
            }
            guard NSMaxRange(candidate) > cursor else { return nil }
            cursor = NSMaxRange(candidate)
        }
        // Skip whitespace-only units without skipping a later readable paragraph.
        // The bytes we do speak are exactly the shared retained projection.
        guard var range, let candidate = Range(range, in: projection.text) else { return nil }
        var count = 0
        var end = candidate.lowerBound
        for character in projection.text[candidate] {
            let length = character.utf16.count
            if count > 0 && count + length > 500 { break }
            count += length
            end = projection.text.index(after: end)
        }
        range.length = NSRange(candidate.lowerBound..<end, in: projection.text).length
        let slice = projection.slice(range)
        guard slice.firstVisibleOffset != nil, slice.sourceEnd > offset || paragraphStart else { return nil }
        let nonWhitespace = CharacterSet.whitespacesAndNewlines.inverted
        let startsBook =
            window.isStartOfBook
            && text.rangeOfCharacter(
                from: nonWhitespace,
                range: NSRange(location: 0, length: range.location)
            ).location == NSNotFound
        let tail = NSMaxRange(range)
        let endsBook =
            window.isEndOfBook
            && text.rangeOfCharacter(
                from: nonWhitespace,
                range: NSRange(location: tail, length: text.length - tail)
            ).location == NSNotFound
        return SpeechSegment(text: slice, readingKey: identity, atBookStart: startsBook, atBookEnd: endsBook)
    }
}
