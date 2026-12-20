import CryptoKit
import GRDB
import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadLibrary
import MoonreadSearchText
import Observation
import SQLite3
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import Moonread
@testable import MoonreadData
@testable import MoonreadReader

final class ReaderQueryAdapterRecentReadingRestorationTests: RecentReadingRestorationFixture {
    // S276: 未开书但已知 SHA 的记录仍按内容键传给详情/隐藏操作；只测 Swift 输入边界，排序计算在 Rust。
    func testIndexedOnlyRecentHideAndDetailsUseContentSHA() async throws {
        let text = "第一話 星港\n只用于验证索引身份的原创正文。\n"
        let f = try await fixture(["indexed.txt": Data(text.utf8)])
        defer { f.clean() }
        try await scan(f)
        let file = try XCTUnwrap(f.core.pendingIdentityFiles(shelfId: "builtin").first)
        let identity = try SourceIdentityProbe().identify(
            filePath: f.directory.appendingPathComponent(file.relativePath).path, decoding: file.decoding)
        XCTAssertTrue(try f.core.publishSourceIdentity(file: file, identity: identity))
        try await position(f, key: identity.contentSha256, hint: nil, offset: identity.utf8Bytes / 2)
        let base = try await f.service.metadata.details(sha: identity.contentSha256).metadata
        var edited = base
        edited.author = "原创作者"
        edited.tags = ["星港"]
        try await f.service.metadata.saveMetadata(base: base, edited: edited)
        let recent = try await f.service.scopedReads.recentLibrary()
        XCTAssertEqual(recent.map(\.readingKey), [identity.contentSha256])
        let entry = try XCTUnwrap(recent.first)
        XCTAssertNil(entry.bookId)
        let fraction = Double(identity.utf8Bytes / 2) / Double(identity.utf8Bytes)
        XCTAssertEqual(entry.libraryProgress, fraction.formatted(.percent.precision(.fractionLength(1))))
        let model = BookInformationModel(service: f.service)
        await model.load(
            StatisticsRoute(
                target: .file(fileId: entry.id), title: entry.title
            ).informationTarget)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.entry?.positionUtf8, identity.utf8Bytes / 2)
        XCTAssertEqual(model.details?.metadata.tags, ["星港"])
        XCTAssertEqual(model.details?.metadata.author, "原创作者")
        try await f.service.writes.hideRecent(try XCTUnwrap(entry.readingKey))
        let hidden = try await f.service.scopedReads.recentLibrary()
        XCTAssertTrue(hidden.isEmpty)
        XCTAssertNil(try f.core.sourceFileSnapshots(fileId: file.id).first?.bookId)
    }
}

final class LibraryFixedQueryAdapterTests: LibraryFixedQueryAdapterFixture {

    @MainActor func testBookInformationObservationSurvivesFormalIsolation() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "InformationTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let index = try prepareFolder(at: root)
        defer { try? index.session.close() }
        let sha = String(repeating: "a", count: 64)
        try index.session.writeUsers(index.lease) { db in
            try Self.addFile(db, id: "direct", path: "a.txt", key: sha)
            try Self.metadata(db, book: sha, field: "author", value: "\"Formal author\"")
        }
        let service = AppDataService(core: index)
        let updates = try await service.scopedReads.bookInformationUpdates(
            .file(fileId: "direct"), fileID: "direct", includeRecordSource: true)
        let initial = expectation(description: "detail snapshot")
        let blocked = expectation(description: "formal isolation result")
        let restored = expectation(description: "repaired snapshot from the same observation")
        let observing = Task {
            do {
                var iterator = updates.makeAsyncIterator()
                let firstValue = try await iterator.next()
                let first = try XCTUnwrap(firstValue)
                XCTAssertEqual(try first.resolved().1.requireIdentified().metadata.author, "Formal author")
                initial.fulfill()
                let isolatedValue = try await iterator.next()
                let isolated = try XCTUnwrap(isolatedValue)
                guard case .incompatibleMetadata = isolated else { return XCTFail("Formal isolation must hide prior editable data") }
                blocked.fulfill()
                let recoveredValue = try await iterator.next()
                let recovered = try XCTUnwrap(recoveredValue)
                XCTAssertEqual(try recovered.resolved().1.requireIdentified().metadata.author, "Restored author")
                restored.fulfill()
            } catch { XCTFail(String(describing: error)) }
        }
        defer { observing.cancel() }
        await fulfillment(of: [initial], timeout: 2)
        try index.session.writeUsers(index.lease) { db in
            try db.execute(
                sql: """
                    INSERT INTO usr.quarantined_record(partition,source,source_id,source_type,record_id,book_key,logical_key,
                        raw_format,raw_bytes,digest,reason,completeness)
                    VALUES(0,'fixture','formal','metadata_text_candidate','future',?,?,'fixture',X'00','opaque','future','complete')
                    """, arguments: [sha, "metadata/" + sha + "/author"])
            try CurrentUserRows.settleMetadata(db, book: sha)
        }
        await fulfillment(of: [blocked], timeout: 2)
        try index.session.writeUsers(index.lease) { db in
            try db.execute(sql: "DELETE FROM usr.quarantined_record WHERE record_id='future'")
            try Self.metadata(db, book: sha, field: "author", value: "\"Restored author\"", now: 2)
        }
        await fulfillment(of: [restored], timeout: 2)
    }

    @MainActor func testUntaggedBookCountMatchesTheUnscopedFilter() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "UntaggedTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let index = try prepareFolder(at: root)
        defer { try? index.session.close() }
        let tagged = String(repeating: "a", count: 64)
        let untagged = String(repeating: "b", count: 64)
        try index.session.writeUsers(index.lease) { db in
            try Self.addFile(db, id: "tagged", path: "tagged.txt", key: tagged)
            try Self.addFile(db, id: "untagged", path: "untagged.txt", key: untagged)
            try Self.addFile(db, id: "copy", path: "copy.txt")
            try Self.addFile(db, id: "unknown", path: "unknown.txt")
            try db.execute(
                sql: """
                    UPDATE main.library_files SET directory=0,book_id='body-untagged' WHERE id='copy';
                    UPDATE main.library_files SET directory=0 WHERE id='unknown'
                    """)
            try Self.metadata(db, book: tagged, field: "tag-example", value: UserSyncJSON.encode("Example"))
        }
        let service = AppDataService(core: index)
        let rule = BookSearchNode(kind: .rule(.untagged))
        let configuration = BookSearchConfiguration(root: .init(kind: .group(.all, [rule])))
        let outcome = try await service.scopedReads.searchLibrary(query: "", configuration: configuration)
        let count = try await service.scopedReads.untaggedBookCount()
        XCTAssertEqual(Set(outcome.entries.map(\.id)), ["untagged", "copy"])
        XCTAssertEqual(outcome.unknownCount, 1)
        XCTAssertEqual(count, outcome.entries.count)
    }

    @MainActor func testSystemBatchGateDefersBooksWithoutBlockingStatisticsOrOpening() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SystemBatch-\(UUID())")
        let suite = "SystemBatch.\(UUID())"
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let index = try prepareFolder(at: root)
        defer { try? index.session.close() }
        let service = AppDataService(core: index, libraryDirectory: root, sourceDefaultsSuite: suite)
        let sha = String(repeating: "a", count: 64)
        try index.session.writeUsers(index.lease) { try Self.addFile($0, id: "file", path: "file.txt", key: sha) }
        let output = SystemReadingSnapshotFile(directory: root.appending(path: "System"))
        await service.publication.installSystemReadingFixture(output)
        let outer = await service.publication.beginSystemReadingBatch()
        let nested = await service.publication.beginSystemReadingBatch()
        await service.publication.scheduleSystemReadingCatalog(immediate: true)
        await service.publication.scheduleSystemWidgetStatistics(immediate: true)
        await service.publication.waitForStatisticsFixture()
        let direct = try await service.publication.resolveSystemReadingBook(.init(sha: sha))
        XCTAssertEqual(direct.id, "file")
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.url.path))
        let stats = try output.readStatistics()

        await service.publication.endSystemReadingBatch(nested, committed: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.url.path))
        await service.publication.endSystemReadingBatch(outer, committed: false)
        await service.publication.waitForSystemReadingCatalog()
        let books = try output.read()
        XCTAssertEqual(books.books.map(\.id), [SystemReadingLink.bookIDPrefix + sha])
        XCTAssertEqual(try output.readStatistics(), stats)

        await service.publication.resetSystemReadingCatalog()
        XCTAssertTrue(try output.read().books.isEmpty)
        XCTAssertNil(try output.readStatistics().statistics)
        XCTAssertNotEqual(try output.readStatistics().storeScope, stats.storeScope)
    }
}

private extension SystemPublicationCoordinator {
    func installSystemReadingFixture(_ file: SystemReadingSnapshotFile) { systemPublication.catalog = .init(file: file) }
    func waitForStatisticsFixture() async { await systemPublication.catalog?[.statistics].task?.value }

}

final class ReaderQueryAdapterReaderIntegrationTests: ReaderIntegrationFixture {
    @MainActor func testClearingChapterSearchPreservesFoldsUntilExplicitJump() async throws {
        let (root, service, core, suite) = try introductionFixture()
        defer {
            try? core.session.close()
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let source = root.appendingPathComponent("outline.txt")
        try "第一卷 起\n第一章 起点\n正文\n第二卷 终\n第二章 终点\n正文\n".write(to: source, atomically: true, encoding: .utf8)
        let book = try importBookFixture(core, filePath: source.path, title: "Directory fixture")
        let model = ReaderToolsModel(service: service.reader)
        await model.prepare(bookID: book.id, currentChapter: 0, library: true)
        let first = try XCTUnwrap(model.chapterSnapshot.first { $0.title.contains("起点") })
        let parent = try XCTUnwrap(first.parentUtf8)
        let second = try XCTUnwrap(model.chapterSnapshot.last?.parentUtf8)
        XCTAssertNotEqual(parent, second)
        model.showChapter(first.startUtf8)
        let revision = model.chapterJumpRevision
        model.toggleVolume(parent)
        model.toggleVolume(second)
        let folded = model.chapters
        model.filterChapters("起点")
        XCTAssertEqual(model.chapters, [first])
        await model.refreshChapters()
        XCTAssertEqual(model.chapters, [first])
        model.filterChapters("不存在")
        XCTAssertTrue(model.chapters.isEmpty)
        model.filterChapters("")
        model.filterChapters("")
        XCTAssertEqual(model.chapters, folded)
        XCTAssertEqual(model.collapsedVolumes, [parent, second])
        XCTAssertEqual(model.chapterJumpRevision, revision)
        model.filterChapters("终点")
        model.showChapter(first.startUtf8)
        XCTAssertTrue(model.chapterFilter.isEmpty)
        XCTAssertEqual(model.collapsedVolumes, [second])
        XCTAssertEqual(model.chapterTarget, first.startUtf8)
        XCTAssertEqual(model.chapterJumpRevision, revision + 1)
    }

    @MainActor func testSearchUsesEffectiveChapterHeadings() async throws {
        let (root, service, core, suite) = try introductionFixture()
        defer {
            try? core.session.close()
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let firstHeading = "Chapter 1\n"
        let firstSection = firstHeading + "marker one\n"
        let secondSection = "Chapter 2\nmarker two\n"
        let source = root.appendingPathComponent("search-fixture.txt")
        try (firstSection + secondSection + "Manual section\nmarker three\n").write(to: source, atomically: true, encoding: .utf8)
        let book = try importBookFixture(core, filePath: source.path, title: "Search fixture")
        try await service.reader.correctChapter(book.id, offset: 0, title: "Renamed", level: 1)
        try await service.reader.correctChapter(
            book.id, offset: UInt64(firstSection.utf8.count), title: "Chapter 2", level: 1, excluded: true)
        try await service.reader.correctChapter(
            book.id, offset: UInt64((firstSection + secondSection).utf8.count), title: "Manual", level: 1)

        let job = try await service.reader.search(
            book.id, query: "marker", regex: false, caseSensitive: true,
            range: .init(startUtf8: UInt64(firstHeading.utf8.count), endUtf8: book.byteCount))
        var hits: [SearchHit] = []
        while true {
            let batch = try job.nextBatch()
            hits.append(contentsOf: batch.hits)
            if batch.done { break }
        }
        XCTAssertEqual(hits.map(\.chapter), ["Renamed", "Renamed", "Manual"])
    }

    @MainActor func testDirectoryCompletesWithPendingImportInFolderCover() async throws {
        let (root, service, core, _, _, _, suite) = try singleBookFixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        try core.scanLibraryShelf(
            shelfId: "builtin",
            items: [
                .init(relativePath: "folder", directory: true, size: 0, modified: 0, needsDownload: false),
                .init(relativePath: "folder/fixture.txt", directory: false, size: 10, modified: 0, needsDownload: false),
            ])
        let file = try XCTUnwrap(core.sourceFiles(shelfId: "builtin").first { !$0.directory })
        let job = try core.createImport(title: "Synthetic")
        let key = ReadingKey.pending(bookId: job.bookId())
        try core.linkLibraryFile(fileId: file.id, bookId: job.bookId())
        let location = LibraryLocation(shelfID: "builtin")
        let entries = try await service.scopedReads.libraryEntries(location)
        XCTAssertEqual(entries.first?.folderRow?.childBookCount, 1)
        XCTAssertEqual(entries.first?.folderRow?.coverPreviews.map(\.readingKey), [key])
        let nested = try await service.scopedReads.libraryEntries(.init(shelfID: "builtin", path: "folder"))
        XCTAssertEqual(nested.first?.readingIdentity, key)
        XCTAssertEqual(try core.importStatus(bookId: job.bookId()).text.readingKey, key)
    }

    @MainActor func testMetadataEditNotificationRoutesOnlyRelevantVisibleInputs() async throws {
        let (root, service, _, _, first, second, suite) = try singleBookFixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let keys: Set<String> = [first.fixtureSHA256]
        let otherKeys: Set<String> = [second.fixtureSHA256]
        let notices = expectation(description: "Existing book metadata signal carries two concrete field changes")
        notices.expectedFulfillmentCount = 2
        let changes = QueryAttemptCounter()
        let token = NotificationCenter.default.addObserver(forName: .bookMetadataChanged, object: nil, queue: nil) { note in
            guard (note.userInfo?["keys"] as? [String]) == [first.fixtureSHA256] else { return }
            let refresh = note.affectsLibraryMetadata(.card, keys: keys)
            let sameDomainWrongBook = note.affectsLibraryMetadata(.card, keys: otherKeys)
            XCTAssertFalse(sameDomainWrongBook)
            if refresh {
                Task {
                    _ = await changes.next()
                    notices.fulfill()
                }
            } else {
                notices.fulfill()
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        let base = try await service.metadata.details(sha: first.fixtureSHA256).metadata
        var synopsis = base
        synopsis.synopsis = "Not displayed on the card"
        try await service.metadata.saveMetadata(base: base, edited: synopsis)
        var author = synopsis
        author.author = "Visible author"
        try await service.metadata.saveMetadata(base: synopsis, edited: author)
        await fulfillment(of: [notices], timeout: 2)
        let count = await changes.count
        XCTAssertEqual(count, 1)
        let cards = try await service.scopedReads.libraryEntries(.init(shelfID: "builtin"))
        XCTAssertEqual(cards.first { $0.readingKey == first.fixtureSHA256 }?.displayMetadata?.author, "Visible author")
        XCTAssertTrue(Notification(name: .bookMetadataChanged).affectsLibraryMetadata(.card, keys: keys))
    }

    @MainActor func testOpeningIsPersistedSeparatelyWithoutMovingReadingPosition() async throws {
        let (root, service, core, _, book, _, suite) = try singleBookFixture()
        defer {
            try? core.session.close()
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let before = try await service.reader.snapshot(book.id)
        try await service.reader.recordBookOpened(book.id, at: 12345)
        let opened = try core.session.readUsers(core.lease) {
            try Int64.fetchOne($0, sql: "SELECT opened_ms FROM usr.opened_candidate WHERE book_key=?", arguments: [book.fixtureSHA256])
        }
        XCTAssertEqual(opened, 12345)
        let after = try await service.reader.snapshot(book.id)
        XCTAssertEqual(before.book.positionUtf8, after.book.positionUtf8)
        XCTAssertEqual(before.hasStarted, after.hasStarted)
        XCTAssertNil(try UserRowsFixture(index: core).positionToken(book.fixtureSHA256))
    }
}

actor QueryAttemptCounter {
    var count = 0
    func next() -> Int {
        count += 1
        return count
    }
}
