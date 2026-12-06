import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadReader
import UIKit

actor ReaderDataCoordinator: ReaderDataAccess {
    private nonisolated let executor = BlockingActorExecutor("moonread.data.reader")
    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    let reads: ScopedReads
    let readingWork: ReadingWorkGate
    let userDataGate: UserDataWriteGate
    let restorations: RestorationHandle
    let defaults: DataSourceDefaults
    var sourceDefaults: UserDefaults { defaults.value }
    var shownCandidates: [String: MarkBaseline] = [:]
    var undoCandidates: [String: MarkUndo] = [:]
    var scope: DataScopeAuthority { reads.scope }
    var userDevice: String { scope.deviceAuthor }
    var userCloudConfigurationRevision: UUID { scope.configuration }

    let facade: ReaderFacadeLink
    let importer: ImportCoordinator

    init(
        reads: ScopedReads, facade: ReaderFacadeLink, importer: ImportCoordinator,
        readingWork: ReadingWorkGate, userDataGate: UserDataWriteGate, restorations: RestorationHandle, defaults: DataSourceDefaults
    ) {
        self.readingWork = readingWork
        self.userDataGate = userDataGate
        self.restorations = restorations
        self.defaults = defaults
        self.reads = reads
        self.facade = facade
        self.importer = importer
    }

    func resetScope() {
        shownCandidates.removeAll()
        undoCandidates.removeAll()
    }

    func indexStore() async throws -> ReaderIndex { try await reads.admission(requiresUsers: false).index }
    func relationalUserIndex() async throws -> ReaderIndex { try await reads.admission().index }

    func lease(for offered: DataSessionLease?) async throws -> DataSessionLease {
        if let offered { return offered }
        return try await indexStore().lease
    }

    func acquireUserDataOperation() async { await userDataGate.acquire() }
    func acquireCancellableUserDataOperation() async throws { try await userDataGate.acquireCancellable() }
    func releaseUserDataOperation() { userDataGate.release() }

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
        // Always report a committed index change, even if the waiting view closes.
        try await Task.detached(executorPreference: BlockingWork.interactive, priority: .userInitiated) { try job.apply() }.value
        publishReadingDataChange()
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
    func restartImport(_ id: String, encoding: String?) async throws -> ReadingLease {
        try await importer.restartImport(id, encoding: encoding)
    }

    func resumeImport(_ id: String) async throws { try await importer.resumeImport(id) }
    func waitForImportFinish(_ id: String) async throws { try await importer.waitForImportFinish(id) }
    func readingDecoding(_ id: String) async -> String? { await importer.readingDecoding(id) }
    func readingChangeRevision(_ id: String) async -> UInt64 { importer.readingChangeRevision(id) }

    func waitForChange(
        _ id: String, after: UInt64, timeout: Duration, sleep: @escaping @Sendable (Duration) async throws -> Void
    ) async throws {
        try await importer.waitForChange(id, after: after, timeout: timeout, sleep: sleep)
    }

    func details(bookID: String) async throws -> BookDetails {
        try await facade.requireService().metadata.details(bookID: bookID)
    }

    func coverImage(_ cover: BookCoverAsset, pixels: Int, exactSize: Bool) async throws -> UIImage? {
        try await facade.requireService().metadata.coverImage(cover, pixels: pixels, exactSize: exactSize)
    }

    func systemReadingBegan(_ bookID: String) async { await facade.service?.publication.systemReadingBegan(bookID) }

    func sample() async throws -> BookInfo {
        let text = try await reads.run { try $0.prepareSample() }
        return try await book(text.id)
    }
    func book(_ id: String) async throws -> BookInfo { try await snapshot(id).book }
    func correctChapter(_ id: String, offset: UInt64, title: String, level: UInt32, excluded: Bool = false) async throws {
        guard level <= 1, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.count <= 80,
            !title.contains("\n"), !title.contains("\r")
        else { throw ReaderError.InvalidRange }
        let admission = try await indexStore().lease
        try await acquireCancellableUserDataOperation()
        defer { releaseUserDataOperation() }
        try Task.checkCancellation()
        let index = try await relationalUserIndex()
        guard admission == index.lease else { throw CancellationError() }
        try index.correctChapter(
            bookID: id, offset: offset, title: title, level: level, excluded: excluded,
            device: userDevice, now: { currentUserValueClock() })
        publishReadingDataChange()
    }
    func restoreChapterCorrections(_ id: String) async throws {
        let admission = try await indexStore().lease
        try await acquireCancellableUserDataOperation()
        defer { releaseUserDataOperation() }
        try Task.checkCancellation()
        let index = try await relationalUserIndex()
        guard admission == index.lease else { throw CancellationError() }
        try index.restoreChapterCorrections(bookID: id, device: userDevice, now: { currentUserValueClock() })
        publishReadingDataChange()
    }
    func savePosition(bookID: String, offset: UInt64, at now: Int64? = nil, admission: DataSessionLease? = nil) async throws {
        try await writePosition(bookID, offset: offset, at: now, admission: admission)
    }

    func window(book: BookInfo, offset: UInt64) async throws -> ReadingWindow {
        let frame = try await frame(book.id, offset: offset)
        return ReadingWindow(frame: frame)
    }

    func snapshot(_ id: String) async throws -> ReadingSnapshot {
        try await reads.snapshot(id, on: reads.admission())
    }

    func marks(_ id: String, kind: MarkKind, offset: UInt32, snapshot: NoteCandidates? = nil) async throws -> MarkPage {
        let values = try await userMarks(id, kind: kind, snapshot: snapshot), start = min(Int(offset), values.count),
            end = min(start + 60, values.count)
        return MarkPage(items: Array(values[start..<end]), hasMore: end < values.count)
    }
    func annotations(_ id: String, start: UInt64, end: UInt64) async throws -> [ReaderMark] {
        try await annotationWindow(id, start: start, end: end).marks
    }
    func bookmarkPositions(_ id: String, start: UInt64, end: UInt64) async throws -> [UInt64] {
        try await userMarks(id, kind: .bookmark).filter { $0.startUtf8 >= start && $0.startUtf8 < end }.map(\.startUtf8)
    }
    func toggleBookmark(_ id: String, at offset: UInt64, admission: DataSessionLease? = nil) async throws -> Bool {
        try await changeBookmark(id, offset: offset, ensure: false, admission: admission) != nil
    }
    func ensureBookmark(_ id: String, at offset: UInt64, admission: DataSessionLease? = nil) async throws -> ReaderMark {
        guard let mark = try await changeBookmark(id, offset: offset, ensure: true, admission: admission)
        else { throw ReaderError.InvalidRange }
        return mark
    }
    func hasBookmark(_ id: String, at offset: UInt64) async throws -> Bool {
        try await userMarks(id, kind: .bookmark).contains { $0.startUtf8 == offset }
    }
    func textContext(_ id: String, at offset: UInt64, before: UInt32, after: UInt32) async throws -> TextRange {
        try await reads.run(requiresUsers: false) {
            try $0.textContext(bookId: id, offsetUtf8: offset, beforeParagraphs: before, afterParagraphs: after)
        }
    }
    func paragraph(_ id: String, containing offset: UInt64) async throws -> TextRange {
        try await reads.run(requiresUsers: false) {
            try $0.paragraphRange(bookId: id, containingUtf8: offset)
        }
    }
    func annotate(_ id: String, start: UInt64, end: UInt64, admission: DataSessionLease? = nil) async throws -> ReaderMark {
        let edit = try await prepareUserAnnotation(id, start: start, end: end, admission: admission)
        if edit.baselines.values.contains(where: AnnotationReduction.conflicts) {
            throw UserDataConflict(candidates: edit.baselines.values.flatMap { $0 })
        }
        return try await saveUserNote(edit, text: edit.note)
    }
    func mark(_ id: String) async throws -> ReaderMark { try await readAnnotationMark(id) }
    func prepareAnnotation(_ id: String, start: UInt64, end: UInt64, admission: DataSessionLease? = nil) async throws -> AnnotationEdit {
        try await prepareUserAnnotation(id, start: start, end: end, admission: admission)
    }
    func saveNote(_ edit: AnnotationEdit, text: String) async throws -> ReaderMark { try await saveUserNote(edit, text: text) }
    func deleteMarks(_ ids: [String], deleted: Bool, expected: NoteCandidates? = nil) async throws {
        try await userDeleteMarks(ids, deleted: deleted, expected: expected)
    }
    /// Verify access for callers that need the original without opening a reader.
    func prepareSourceFile(_ file: SourceFile, progress: @escaping @Sendable (Double?) -> Void = { _ in }) async throws {
        try await facade.requireService().withForegroundOpening {
            try await self.importer.prepareOriginalSourceFile(file, progress: progress)
        }
    }

    func openSourceFile(
        _ file: SourceFile, diagnostic: ReaderOpenTrace? = nil,
        progress: (@Sendable (Double?) -> Void)? = nil
    ) async throws -> ReadingLease {
        try await importer.openSourceFile(file, diagnostic: diagnostic, progress: progress)
    }

    func openSourceFile(_ file: SourceFile, trackReadingSource: Bool) async throws -> ReadingLease {
        readingWork.holdOpening()
        restorations.cancelCurrentWork()
        defer { readingWork.releaseOpening() }
        return try await importer.readSourceForOpening(file, trackReadingSource: trackReadingSource, progress: nil)
    }

    func prepareColdLaunchReading(_ record: ColdLaunchReading.Record) async throws -> (LibraryEntry, ReadingLease) {
        try await facade.requireService().withForegroundOpening {
            try await self.readColdLaunchSource(record)
        }
    }

    func prepareContinuation(
        _ file: SourceFile, expectedSHA: String, progress: (@Sendable (Double?) -> Void)? = nil
    ) async throws -> ReadingLease {
        try await facade.requireService().withForegroundOpening {
            let admission = try await self.reads.admission(requiresUsers: false)
            return try await self.prepareMatchingSource(file, expectedSHA: expectedSHA, admission: admission, progress: progress)
        }
    }

    private func readColdLaunchSource(_ record: ColdLaunchReading.Record) async throws -> (LibraryEntry, ReadingLease) {
        let admission = try await reads.admission(requiresUsers: false)
        let index = admission.index
        guard record.environment == facade.service?.readingCloudEnvironment, record.source.scope == index.lease.scope,
            scope.allowsColdLaunch(admission)
        else { throw ReaderError.NotFound }
        let sources = try await reads.run { try $0.systemBookSources(sha: record.source.sha) }
        guard let entry = sources.first(where: { $0.entry.id == record.source.fileID && !$0.reconnect })?.entry,
            scope.allowsColdLaunch(admission)
        else { throw ReaderError.NotFound }
        let lease = try await prepareMatchingSource(
            entry.source, expectedSHA: record.source.sha, admission: admission, currentCopyOnly: true)
        guard scope.allowsColdLaunch(admission) else { throw ReaderError.NotFound }
        return (entry, lease)
    }

    private func prepareMatchingSource(
        _ file: SourceFile, expectedSHA: String, admission: DataScopeAuthority.Admission,
        progress: (@Sendable (Double?) -> Void)? = nil, currentCopyOnly: Bool = false
    ) async throws -> ReadingLease {
        let lease = try await importer.readSourceForOpening(
            file, trackReadingSource: true, progress: progress, currentCopyOnly: currentCopyOnly)
        try scope.validate(admission)
        guard lease.writeAdmission == admission.index.lease else { throw CancellationError() }
        try await waitForImportFinish(lease.id)
        let prepared = try await reads.snapshot(lease.id, on: admission)
        try Task.checkCancellation()
        try scope.validate(admission)
        if let failure = prepared.preparation.failure { throw failure }
        if prepared.preparation.isPaused { throw ReaderError.Paused }
        guard prepared.preparation.isComplete else { throw ReaderError.ImportBusy }
        guard prepared.readablePrefix == .readable else { throw ReaderError.EmptyBook }
        guard let actualSHA = prepared.book.readingKey.formalSHA256 else { throw ReaderError.NotFound }
        guard actualSHA == expectedSHA else { throw SystemReadingRouteError.contentChanged }
        return lease
    }

    func openReading(_ id: String, diagnostic: ReaderOpenTrace? = nil) async throws -> ReadingLease {
        readingWork.holdOpening()
        restorations.cancelCurrentWork()
        defer { readingWork.releaseOpening() }
        diagnostic?.mark("lease.actor.begin")
        defer { diagnostic?.mark("lease.actor.return") }
        // Check the body and register its lease in the same admission as a source open.
        let admission = try await reads.admission(requiresUsers: false)
        return try importer.withSourceAdmission {
            guard !scope.changing else { throw CancellationError() }
            try scope.validate(admission)
            let index = admission.index
            _ = try index.importStatus(bookId: id)
            return retainReading(id, index: index)
        }
    }

    func retainReading(_ id: String, index: ReaderIndex, sourceFileID: String? = nil) -> ReadingLease {
        readingWork.holdReader(id, sourceFileID: sourceFileID)
        restorations.cancelCurrentWork()
        return ReadingLease(id: id, service: self, writeAdmission: index.lease)
    }

    func releaseReading(_ id: String) async {
        await importer.releaseReading(id)
        facade.service?.restoration.requestSchedule()
    }

}
