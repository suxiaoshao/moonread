import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadReader
import UIKit

actor ReaderDataCoordinator: ReaderDataAccess {
    let reads: ScopedReads
    private let facade: ReaderFacadeLink
    private let importer: ImportCoordinator

    init(reads: ScopedReads, facade: ReaderFacadeLink, importer: ImportCoordinator) {
        self.reads = reads
        self.facade = facade
        self.importer = importer
    }

    func frame(_ id: String, offset: UInt64) async throws -> ReadingFrame {
        try await reads.run { try $0.readerFrame(id, offset: offset) }
    }

    func extensionFrame(_ id: String, cursor: UInt64, direction: ReadingDirection, retaining: SourceSpan? = nil) async throws
        -> ReadingFrame
    {
        try await reads.run { try $0.readerFrame(id, offset: cursor, direction: direction, locate: false, keep: retaining) }
    }

    /// Header, current position and bounded payload use one read snapshot.
    func openingFrame(_ id: String, offset: UInt64?, attempt: UUID?, diagnostic: ReaderOpenTrace?) async throws -> (
        ReadingSnapshot, ReadingFrame?
    ) {
        diagnostic?.mark("openingFrame.actor.begin")
        defer { diagnostic?.mark("openingFrame.actor.return") }
        ReaderOpenDiagnostics.mark(attempt, "actorOpeningBegin")
        diagnostic?.mark("fixedReaderOpening.queued")
        ReaderOpenDiagnostics.mark(attempt, "actorFrameBegin")
        let result = try await reads.run { try $0.readerOpening(id, offset: offset) }
        ReaderOpenDiagnostics.mark(attempt, "actorFrameEnd")
        diagnostic?.mark("fixedReaderOpening.resumed")
        return result
    }

    func textRange(_ id: String, start: UInt64, end: UInt64) async throws -> TextRange {
        try await reads.run(requiresUsers: false, lane: BlockingWork.interactive) {
            try $0.textRange(bookId: id, startUtf8: start, endUtf8: end)
        }
    }

    func displayTextRange(_ id: String, start: UInt64, end: UInt64, indent: ReadingIndent = .original) async throws -> TextRange {
        try await reads.run { try $0.displayTextRange(bookId: id, startUtf8: start, endUtf8: end, indent: indent) }
    }

    func paragraph(_ id: String, at offset: UInt64) async throws -> TextRange {
        try await reads.run(requiresUsers: false, lane: BlockingWork.interactive) { try $0.paragraphRange(bookId: id, offsetUtf8: offset) }
    }

    func location(_ id: String, percentage: Double) async throws -> ReadingLocation {
        try await reads.run { try $0.readerLocation(id, percentage: percentage) }
    }

    func search(_ id: String, query: String, regex: Bool, caseSensitive: Bool, range: SearchRange? = nil) async throws
        -> any ReadingSearchJob
    {
        try await reads.run {
            try $0.startSearch(bookId: id, query: query, regularExpression: regex, caseSensitive: caseSensitive, range: range)
        }
    }

    func chapter(bookID: String, offset: UInt64) async throws -> ChapterInfo? {
        try await reads.run { try $0.readerChapter(bookID, offset: offset) }
    }

    func adjacentChapter(_ id: String, offset: UInt64, forward: Bool) async throws -> ChapterInfo? {
        try await reads.run { try $0.readerChapter(id, offset: offset, adjacent: forward) }
    }

    func chapterStructure(_ id: String) async throws -> ChapterOutline {
        try await reads.run { try $0.readerChapterStructure(id) }
    }

    func rebuildChapters(_ id: String) async throws -> any ChapterRebuildJob {
        try await reads.run(requiresUsers: false, lane: BlockingWork.interactive) { try $0.rebuildChapters(bookId: id) }
    }

    func advanceRebuild(_ job: any ChapterRebuildJob) async throws -> ChapterRebuildProgress {
        // The job owns cancellation and stages each completed batch.
        try await Task.detached(executorPreference: BlockingWork.interactive, priority: .userInitiated) { try job.nextBatch() }.value
    }

    func rebuildPreview(_ job: any ChapterRebuildJob) async throws -> [ChapterInfo] {
        try await BlockingWork.interactive.run { try job.preview() }
    }

    func applyRebuild(_ job: any ChapterRebuildJob) async throws {
        let service = try facade.requireService()
        // Always report a committed index change, even if the waiting view closes.
        try await Task.detached(executorPreference: BlockingWork.interactive, priority: .userInitiated) { try job.apply() }.value
        await service.dataChanged()
    }

    func observeChapterCoverage(
        _ id: String, receive: @escaping @MainActor @Sendable (Result<ChapterOutline?, Error>) -> Void
    ) async throws {
        try await reads.observeChapterCoverage(id, receive: receive)
    }

    func readingCompatibilityNotice(_ id: String) async throws -> String? {
        try await reads.run { index in
            let identity = try index.resolveBookIdentity(bookId: id).key
            let blocked = try index.hasReaderCompatibilityBarrier(keys: [identity.storageKey, ReadingKey.pending(bookId: id).storageKey])
            return blocked ? UserSyncCompatibilityError().localizedDescription : nil
        }
    }

    // The facade retains lease, write and publication admission.
    func releaseReading(_ id: String) async { await facade.service?.releaseReading(id) }

    func openReading(_ id: String, diagnostic: ReaderOpenTrace?) async throws -> ReadingLease {
        try await facade.requireService().openReading(id, diagnostic: diagnostic)
    }

    func openSourceFile(_ file: SourceFile, diagnostic: ReaderOpenTrace?, progress: (@Sendable (Double?) -> Void)?) async throws
        -> ReadingLease
    {
        try await importer.openSourceFile(file, diagnostic: diagnostic, progress: progress, on: facade.requireService())
    }

    func restartImport(_ id: String, encoding: String?) async throws -> ReadingLease {
        try await importer.restartImport(id, encoding: encoding, on: facade.requireService())
    }

    func resumeImport(_ id: String) async throws { try await importer.resumeImport(id, on: facade.requireService()) }
    func waitForImportFinish(_ id: String) async throws { try await importer.waitForImportFinish(id, on: facade.requireService()) }
    func readingDecoding(_ id: String) async -> String? {
        guard let service = facade.service else { return nil }
        return await importer.readingDecoding(id, on: service)
    }
    func readingChangeRevision(_ id: String) async -> UInt64 { importer.readingChangeRevision(id) }

    func waitForChange(
        _ id: String, after: UInt64, timeout: Duration, sleep: @escaping @Sendable (Duration) async throws -> Void
    ) async throws {
        try await importer.waitForChange(id, after: after, timeout: timeout, sleep: sleep)
    }

    func correctChapter(_ id: String, offset: UInt64, title: String, level: UInt32, excluded: Bool) async throws {
        try await facade.requireService().correctChapter(id, offset: offset, title: title, level: level, excluded: excluded)
    }

    func restoreChapterCorrections(_ id: String) async throws { try await facade.requireService().restoreChapterCorrections(id) }

    func annotationWindow(_ id: String, start: UInt64, end: UInt64) async throws -> ReaderAnnotationWindow {
        try await facade.requireService().annotationWindow(id, start: start, end: end)
    }

    func annotationEditingBundle(_ edit: AnnotationEdit) async throws -> [String: [AnnotationCandidate]] {
        try await facade.requireService().annotationEditingBundle(edit)
    }

    func prepareAnnotation(_ id: String, start: UInt64, end: UInt64, admission: DataSessionLease?) async throws -> AnnotationEdit {
        try await facade.requireService().prepareAnnotation(id, start: start, end: end, admission: admission)
    }

    func resolveAnnotation(_ edit: AnnotationEdit, expected: [String: [AnnotationCandidate]], content: AnnotationContent?) async throws {
        try await facade.requireService().resolveAnnotation(edit, expected: expected, content: content)
    }

    func saveNote(_ edit: AnnotationEdit, text: String) async throws -> ReaderMark {
        try await facade.requireService().saveNote(edit, text: text)
    }

    func mark(_ id: String) async throws -> ReaderMark { try await facade.requireService().mark(id) }

    func marks(_ id: String, kind: MarkKind, offset: UInt32, snapshot: NoteCandidates?) async throws -> MarkPage {
        try await facade.requireService().marks(id, kind: kind, offset: offset, snapshot: snapshot)
    }

    func noteCandidates(_ id: String) async throws -> NoteCandidates { try await facade.requireService().noteCandidates(id) }

    func deleteMarks(_ ids: [String], deleted: Bool, expected: NoteCandidates?) async throws {
        try await facade.requireService().deleteMarks(ids, deleted: deleted, expected: expected)
    }

    func deleteNoteSelection(_ id: String, expected: NoteCandidates, ids: Set<String>) async throws {
        try await facade.requireService().deleteNoteSelection(id, expected: expected, ids: ids)
    }

    func bookmarkPositions(_ id: String, start: UInt64, end: UInt64) async throws -> [UInt64] {
        try await facade.requireService().bookmarkPositions(id, start: start, end: end)
    }

    func toggleBookmark(_ id: String, at offset: UInt64, admission: DataSessionLease?) async throws -> Bool {
        try await facade.requireService().toggleBookmark(id, at: offset, admission: admission)
    }

    func hasBookmark(_ id: String, at offset: UInt64) async throws -> Bool {
        try await facade.requireService().hasBookmark(id, at: offset)
    }

    func details(bookID: String) async throws -> BookDetails { try await facade.requireService().details(bookID: bookID) }

    func coverImage(_ cover: BookCoverAsset, pixels: Int, exactSize: Bool) async throws -> UIImage? {
        try await facade.requireService().coverImage(cover, pixels: pixels, exactSize: exactSize)
    }

    func recordBookOpened(_ id: String, at milliseconds: Int64, admission: DataSessionLease?) async throws {
        try await facade.requireService().recordBookOpened(id, at: milliseconds, admission: admission)
    }

    func systemReadingBegan(_ bookID: String) async { await facade.service?.systemReadingBegan(bookID) }

    func writePosition(
        _ id: String, offset: UInt64, at: Int64?, expectedConfiguration: UUID?, admission: DataSessionLease?
    ) async throws {
        try await facade.requireService().writePosition(
            id, offset: offset, at: at, expectedConfiguration: expectedConfiguration, admission: admission)
    }

    func savePosition(bookID: String, offset: UInt64, at: Int64?, admission: DataSessionLease?) async throws {
        try await facade.requireService().savePosition(bookID: bookID, offset: offset, at: at, admission: admission)
    }

    func statisticsPreferences() async -> StatisticsPreferences {
        await facade.service?.statisticsPreferences() ?? StatisticsPreferences(enabled: false, generation: 0)
    }

    func readingSegmentAuthor(_ lease: ReadingLease) async throws -> ReadingSegmentAuthor {
        try await facade.requireService().readingSegmentAuthor(lease)
    }

    func saveReadingSegments(_ batch: ReadingSegmentBatch) async throws {
        try await facade.requireService().saveReadingSegments(batch)
    }
}
