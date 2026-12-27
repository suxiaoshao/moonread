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

final class LibraryIdentityAdapterTests: ReaderIntegrationFixture {
    // S378: 重命名/删除再恢复不删除 SwiftData 旧阅读事实，重新解析 SHA 后正确重连；Rust 身份算法不在 Swift 重复枚举。
    func testExternalRenameReopensCanonicalAndChangedBytesPreserveOldUserData() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "ExternalSHA-\(UUID().uuidString)"
        defer {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? fm.removeItem(at: root)
        }
        let local = root.appendingPathComponent("local")
        try fm.createDirectory(at: local, withIntermediateDirectories: true)
        let source = local.appendingPathComponent("book.txt")
        let moved = local.appendingPathComponent("moved.txt")
        try Data("第一章 合成\n原始正文甲。".utf8).write(to: source)
        let core = try makeReaderIndexFixture(at: root.appendingPathComponent("db"))
        defer { try? core.session.close() }
        let service = AppDataService(core: core, libraryDirectory: local, sourceDefaultsSuite: suite)
        try await service.shelf.prepareLibrary()
        try await service.shelf.scanLibraryShelf("builtin")
        let first = try XCTUnwrap(
            core.catalogue("builtin", grouping: .name).entries.first)
        guard case .book(let row) = first.item, case .unidentified = row.resolution else {
            return XCTFail("A new file is still a book before its text identity is resolved")
        }
        let disconnected = LibraryShelf(
            id: "disconnected", name: "Fixture", bookmark: Data(), location: "local",
            builtin: false, error: nil, bookCount: 0)
        guard case .external(.needsAuthorization) = try await service.shelf.shelfSource(disconnected) else {
            return XCTFail("A disconnected external shelf must not resolve to the managed root")
        }
        let lease = try await service.aiPreparation.aiPrepare(first.source)
        let original = try await service.reader.snapshot(lease.id).book
        try await service.reader.savePosition(bookID: lease.id, offset: 9)
        _ = try await service.reader.toggleBookmark(original.id, at: 9)
        try fm.moveItem(at: source, to: moved)
        try await service.shelf.refreshLibraryShelf("builtin")
        XCTAssertThrowsError(try core.sourceFileLocation(fileId: first.id))
        let renamed = try XCTUnwrap(
            core.catalogue("builtin", grouping: .name).entries.first)
        XCTAssertNil(renamed.bookId)
        let reopened = try await service.aiPreparation.aiPrepare(renamed.source)
        let same = try await service.reader.snapshot(reopened.id).book
        XCTAssertEqual(same.fixtureSHA256, original.fixtureSHA256)
        XCTAssertEqual(same.positionUtf8, 9)
        try Data("第一章 合成\n替换正文乙。".utf8).write(to: moved)
        // The replacement has the same length. Give the scan an unambiguous version change.
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_750_000_000)], ofItemAtPath: moved.path)
        try await service.shelf.refreshLibraryShelf("builtin")
        let stale = try await service.scopedReads.libraryEntry(renamed.id)
        XCTAssertNil(stale.bookId, "A changed file must not expose its old book while awaiting recheck")
        let replacement = try await service.aiPreparation.aiPrepare(stale.source)
        let changed = try await service.reader.snapshot(replacement.id).book
        XCTAssertNotEqual(changed.fixtureSHA256, original.fixtureSHA256)
        let verified = try await service.scopedReads.libraryEntry(renamed.id)
        XCTAssertEqual(verified.bookId, changed.id)
        let old = try await service.reader.snapshot(original.id)
        XCTAssertEqual(old.book.positionUtf8, 9)
        let kept = try await service.reader.hasBookmark(original.id, at: 9)
        XCTAssertTrue(kept)
        withExtendedLifetime([lease, reopened, replacement]) {}
        do {

            let (temporary, core, service, entries) = try await makeLibraryFileFixture(deletion: {
                url, _ in
                let trash = url.deletingLastPathComponent().appendingPathComponent(".Trash")
                try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
                try FileManager.default.moveItem(
                    at: url, to: trash.appendingPathComponent(url.lastPathComponent))
            })
            defer {
                try? core.session.close()
                try? fm.removeItem(at: temporary)
            }
            let original = entries[0]
            let lease = try await service.reader.openSourceFile(original.source)
            try await service.importer.waitForImportFinish(lease.id)
            let bookID = try XCTUnwrap(core.sourceFileLocation(fileId: original.id).bookId)
            try await service.reader.savePosition(bookID: bookID, offset: 9)
            _ = try await service.reader.toggleBookmark(bookID, at: 9)
            let range = try core.paragraphRange(bookId: bookID, offsetUtf8: 9)
            let edit = try await service.reader.prepareAnnotation(
                bookID, start: range.startUtf8, end: range.endUtf8)
            _ = try await service.reader.saveNote(edit, text: "删除后保留的笔记")
            let deleted = try await service.shelf.deleteLibraryItem(original)
            XCTAssertNil(deleted.refreshError)
            let root = temporary.appendingPathComponent("library")
            try FileManager.default.moveItem(
                at: root.appendingPathComponent(".Trash/a.txt"), to: root.appendingPathComponent("a.txt"))
            try await service.shelf.scanLibraryShelf("builtin")
            let restoredEntries = try await service.scopedReads.libraryEntries(LibraryLocation(shelfID: "builtin"))
            let restored = try XCTUnwrap(restoredEntries.first)
            XCTAssertNotEqual(restored.id, original.id)
            XCTAssertNil(restored.bookId)
            let reopened = try await service.reader.openSourceFile(restored.source)
            try await service.importer.waitForImportFinish(reopened.id)
            let linked = try await service.scopedReads.libraryEntry(restored.id)
            XCTAssertEqual(linked.bookId, bookID)
            XCTAssertEqual(linked.positionUtf8, 9)
            let bookmark = try await service.reader.hasBookmark(bookID, at: 9)
            XCTAssertTrue(bookmark)
            let marks = try await service.reader.marks(bookID, kind: .annotation, offset: 0).items
            XCTAssertTrue(marks.contains { $0.note == "删除后保留的笔记" })
            withExtendedLifetime([lease, reopened]) {}

        }
    }

    // S395: 同正文多副本重启后仍打开用户选中那个文件，不由 SHA 去重偷换来源。
    func testRestartedImportPreservesPreferredFileAmongIdenticalCopies() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "Moonread-RestartSource-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suite)
        }
        let root = directory.appendingPathComponent("books")
        for folder in ["a", "b"] {
            let parent = root.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            try "Chapter 1\nThe same story in two folders.\n".write(
                to: parent.appendingPathComponent("story.txt"), atomically: true, encoding: .utf8)
        }
        let core = try makeReaderIndexFixture(at: directory.appendingPathComponent("db"))
        let service = AppDataService(core: core, libraryDirectory: root, sourceDefaultsSuite: suite)
        try await service.shelf.prepareLibrary()
        try await service.shelf.refreshLibrary()
        let entries = try core.catalogue("builtin", grouping: .name).entries
        let first = try XCTUnwrap(entries.first { $0.relativePath == "a/story.txt" })
        let second = try XCTUnwrap(entries.first { $0.relativePath == "b/story.txt" })
        func waitForComplete(_ id: String) async throws {
            try await service.importer.waitForImportFinish(id)
            XCTAssertEqual(try core.importStatus(bookId: id).phase, .complete)
        }
        let firstLease = try await service.reader.openSourceFile(first.source)
        try await waitForComplete(firstLease.id)
        try await service.reader.savePosition(bookID: firstLease.id, offset: 10)
        let secondLease = try await service.reader.openSourceFile(second.source)
        try await waitForComplete(secondLease.id)
        // Restart uses the same descriptor path for failed, paused and completed tasks.
        // Keep leases alive so the descriptor remains available for this explicit restart.
        let restarted = try await service.reader.restartImport(secondLease.id, encoding: "gb18030")
        try await waitForComplete(restarted.id)
        try await service.reader.savePosition(bookID: restarted.id, offset: 20)
        let snapshot = try await service.reader.snapshot(restarted.id)
        let preference = try core.session.readUsers(core.lease) {
            try LocalReadingRead.preferredFile($0, book: snapshot.book.fixtureSHA256)
        }
        XCTAssertEqual(preference, second.id)
        let recent = try await service.scopedReads.recentLibrary()
        XCTAssertEqual(recent.count, 1)
        XCTAssertEqual(recent.first?.id, second.id)
        let reopened = try await service.reader.openSourceFile(try XCTUnwrap(recent.first).source)
        try await waitForComplete(reopened.id)
        let reopenedSnapshot = try await service.reader.snapshot(reopened.id)
        XCTAssertEqual(reopenedSnapshot.book.positionUtf8, snapshot.book.positionUtf8)
        withExtendedLifetime((firstLease, secondLease, restarted, reopened)) {}
    }

    // S396: 回收已结束导入授权/任务时保留正文用户记录，不让重复开书积累旧任务。
    func testRepeatedOpeningReclaimsTasksAndBookmarksButKeepsReadingData() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "Moonread-LifetimeTest-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suite)
        }
        let core = try makeReaderIndexFixture(at: directory.appendingPathComponent("db"))
        let service = AppDataService(
            core: core, libraryDirectory: directory.appendingPathComponent("books"),
            sourceDefaultsSuite: suite)
        try await service.shelf.prepareLibrary()
        try await service.shelf.refreshLibrary()
        let entry = try await service.scopedReads.libraryEntries(LibraryLocation(shelfID: "builtin"))[0]
        var canonical: String?
        var position: UInt64 = 0
        for index in 0..<6 {
            var lease: ReadingLease? = try await service.reader.openSourceFile(entry.source)
            let id = try XCTUnwrap(lease?.id)
            try await service.importer.waitForImportFinish(id)
            let snapshot = try await service.reader.snapshot(id)
            XCTAssertTrue(snapshot.preparation.isComplete)
            if index == 0 {
                canonical = id
                try await service.reader.savePosition(bookID: id, offset: 90)
                position = try await service.reader.snapshot(id).book.positionUtf8
                _ = try await service.reader.toggleBookmark(id, at: position)
            } else {
                XCTAssertEqual(snapshot.book.positionUtf8, position)
                let bookmarked = try await service.reader.hasBookmark(id, at: position)
                XCTAssertTrue(bookmarked)
            }
            if index == 0 {
                var overlapping: ReadingLease? = try await service.reader.openReading(id)
                let released = try XCTUnwrap(overlapping?.released)
                overlapping = nil
                for await _ in released {}
                let stillProtected = service.importer.protectedBookIDs
                XCTAssertTrue(stillProtected.contains(id))
                try await service.importer.reclaimImports(core)
            }
            XCTAssertNotNil(try core.importSource(id))
            withExtendedLifetime(lease) {}
            lease = nil
            try await service.waitForReadingIdle()
            XCTAssertNil(try core.importSource(id))
            XCTAssertNil(try core.fileImportDraft(entry.id))
            XCTAssertTrue(try core.reclaimCompletedImports(retainedBookIds: []).isEmpty)
            let recentlyOpened = try await service.scopedReads.recentLibrary()
            XCTAssertEqual(recentlyOpened.count, 1)
            XCTAssertEqual(
                try core.sourceFileLocation(fileId: entry.id).bookId, canonical)
            let bookmarkedCanonical = try await service.reader.hasBookmark(
                try XCTUnwrap(canonical), at: position)
            XCTAssertTrue(bookmarkedCanonical)
            if index > 0 {
                XCTAssertThrowsError(try core.readerSnapshot(id))
            }
        }

    }
}
