import CryptoKit
import Foundation
import GRDB
import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadDesign
import SwiftData
import Synchronization
import UIKit
import XCTest

@testable import Moonread
@testable import MoonreadData
@testable import MoonreadLibrary

final class MetadataExchangeTests: ReaderIntegrationFixture {
    #if MOONREAD_INTERNAL_TOOLS
        @MainActor func testInternalCleanupRechecksScopeAndRestoresOnlySelectedInformation() async throws {
            let (root, service, core, _, first, second, suite) = try singleBookFixture()
            defer {
                try? core.session.close()
                UserDefaults.standard.removePersistentDomain(forName: suite)
                try? FileManager.default.removeItem(at: root)
            }
            let key = first.fixtureSHA256, other = second.fixtureSHA256
            let old = try core.catalogue("builtin", grouping: .name).entries
            let copies =
                old.map {
                    ScannedLibraryItem(
                        relativePath: $0.relativePath, directory: false, size: $0.size,
                        modified: $0.modified, needsDownload: $0.needsDownload)
                }
                + [.init(relativePath: "duplicate.txt", directory: false, size: first.byteCount, modified: 0, needsDownload: true)]
            try core.scanLibraryShelf(shelfId: "builtin", items: copies)
            let duplicate = try XCTUnwrap(core.sourceFiles(shelfId: "builtin").first { $0.relativePath == "duplicate.txt" })
            try core.linkLibraryFile(fileId: duplicate.id, bookId: first.id)
            try await service.reader.savePosition(bookID: first.id, offset: 12)
            try await service.reader.savePosition(bookID: second.id, offset: 10)

            let before = try await service.metadata.details(sha: key)
            let position = try XCTUnwrap(before.book?.positionUtf8)
            XCTAssertGreaterThan(position, 0)
            let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 6)).pngData {
                UIColor.blue.setFill()
                $0.fill(CGRect(x: 0, y: 0, width: 4, height: 6))
            }
            let cover = try await service.metadata.makeCover(image)
            var edited = before.metadata
            edited.author = "Fixture author"
            edited.synopsis = "Fixture synopsis"
            edited.tags = ["Fixture tag"]
            edited.cover = cover
            edited.status = .finished
            try await service.metadata.saveMetadata(base: before.metadata, edited: edited)
            let exported = try await service.metadata.exportMetadata(shelfID: nil, format: .jsonl)
            let inventory = try await service.metadata.metadataCleanupInventory()
            XCTAssertEqual(inventory.books.count, 2)
            XCTAssertEqual(inventory.books.first { $0.id == key }?.copies, 2)
            XCTAssertEqual(try inventory.confirmation(selected: [key, other], fields: [.readingState]).count, 1)
            XCTAssertEqual(try inventory.confirmation(selected: [], fields: [.cover]).count, 0)

            let model = MetadataExchangeModel(service: service)
            let coverOnly = try inventory.confirmation(selected: [key, other], fields: [.cover])
            model.review(try await service.metadata.previewMetadata(exported.file.urls[0]))
            do {
                _ = try await model.cleanMetadata(coverOnly, service: service)
                XCTFail("An import preview must exclude cleanup")
            } catch MetadataCleanupError.busy {}
            model.clear()
            let cleared = try await model.cleanMetadata(coverOnly, service: service)
            XCTAssertEqual(cleared, 1)
            let afterCover = try await service.metadata.details(sha: key)
            XCTAssertNil(afterCover.metadata.cover)
            XCTAssertEqual(afterCover.metadata.author, edited.author)
            XCTAssertEqual(afterCover.metadata.status, .finished)
            XCTAssertEqual(afterCover.book?.positionUtf8, position)
            let assets = try core.session.readUsers(core.lease) { db in
                try Int.fetchOne(db, sql: "SELECT count(*) FROM usr.cover_asset")
            }
            XCTAssertEqual(assets, 0)

            let beforeEdit = try await service.metadata.metadataCleanupInventory()
            let stale = try beforeEdit.confirmation(selected: [key], fields: [.author])
            var newer = afterCover.metadata
            newer.author = "Newer fixture author"
            try await service.metadata.saveMetadata(base: afterCover.metadata, edited: newer)
            do {
                _ = try await model.cleanMetadata(stale, service: service)
                XCTFail("A stale confirmation must never erase a newer edit")
            } catch ReadingDataError.changed {}
            let fresh = try await service.metadata.metadataCleanupInventory()
            let all = try fresh.confirmation(selected: [key, other], fields: Set(MetadataCleanupInventory.fields))
            let restoredToDefaults = try await model.cleanMetadata(all, service: service)
            XCTAssertEqual(restoredToDefaults, 1)
            let after = try await service.metadata.details(sha: key)
            XCTAssertEqual(after.metadata.status, .reading, "The default state still derives from position")
            XCTAssertEqual(after.book?.positionUtf8, position)
            XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("a.txt").path))

            var preview = try await service.metadata.previewMetadata(exported.file.urls[0])
            let match = try XCTUnwrap(preview.books.firstIndex { $0.id == key })
            preview.books[match].adopt(true)
            preview.books[match].validateSelection()
            let restored = await service.metadata.applyMetadata(preview) { _, _ in }
            XCTAssertNil(restored.failure)
            let final = try await service.metadata.details(sha: key)
            XCTAssertEqual(final.metadata.author, edited.author)
            XCTAssertEqual(final.metadata.tags, edited.tags)
            XCTAssertEqual(final.metadata.cover?.sha256, cover.sha256)
            XCTAssertEqual(final.book?.positionUtf8, position)
        }
    #endif

    @MainActor func testSavedImportRestoresAsInterruptedUsingTheFinalInputFile() throws {
        let (root, service, core, _, _, _, suite) = try singleBookFixture()
        defer {
            try? core.session.close()
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let id = UUID()
        let directory = root.appendingPathComponent("metadata-import")
        let taskDirectory = directory.appendingPathComponent(id.uuidString)
        try FileManager.default.createDirectory(at: taskDirectory, withIntermediateDirectories: true)
        let input = taskDirectory.appendingPathComponent("input.jsonl")
        for finalFileExists in [true, false] {
            if finalFileExists {
                try Data().write(to: input)
            } else {
                try FileManager.default.moveItem(at: input, to: input.appendingPathExtension("partial"))
            }
            let data = try JSONSerialization.data(withJSONObject: [
                "id": id.uuidString, "sourceExtension": "jsonl",
                "inputComplete": !finalFileExists, "hints": [String: Any](), "finished": false,
            ])
            try core.session.writeDeviceTask { db in
                try db.execute(
                    sql: """
                        INSERT OR REPLACE INTO main.metadata_import_task VALUES(1,?,?)
                        """, arguments: [id.uuidString, data])
            }
            let model = MetadataExchangeModel(service: service, directory: directory)
            try model.restoreTask(core.session)
            XCTAssertEqual(model.phase, .interrupted)
            XCTAssertEqual(model.hasCompleteInput, finalFileExists)
        }
    }

    @MainActor func testIndexOnlyImportConflictsUnreadAndReimportNoOp() async throws {
        let (root, service, _, store, first, second, suite) = try singleBookFixture()
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try await service.reader.savePosition(bookID: first.id, offset: 12)
        // A missing local original must not prevent a metadata-only preview/save.
        try FileManager.default.removeItem(at: root.appendingPathComponent("a.txt"))
        let input = root.appendingPathComponent("input.jsonl")
        let a: [String: Any] = [
            "v": 1, "content_sha256": first.fixtureSHA256, "author": "  林舟  ", "tags": ["海边", "海边"], "reading_state": "unread",
            "title": "New Name", "reference": ["files": [["path": "not-a-selector.txt"]]],
        ]
        try (JSONSerialization.data(withJSONObject: a) + Data([10])).write(to: input)
        let duplicateFixture = root.appendingPathComponent("duplicates.jsonl")
        let firstLine = try JSONSerialization.data(withJSONObject: a) + Data([10])
        var changed = a
        changed["author"] = "Another author"
        let nextLine = try JSONSerialization.data(withJSONObject: changed) + Data([10])
        try (firstLine + firstLine + Data("{bad}\n{bad}\n".utf8) + nextLine).write(to: duplicateFixture)
        let stagingRoot = root.appendingPathComponent("inspection")
        var document: MetadataImportDocument? = try MetadataImportDocument(input: duplicateFixture, stagingRoot: stagingRoot)
        let stageURL = try XCTUnwrap(document?.root)
        let summary = try XCTUnwrap(document?.summary())
        XCTAssertEqual(summary.books, 1)
        XCTAssertEqual(summary.variants, 2)
        let firstPage = try XCTUnwrap(document?.records(sha: first.fixtureSHA256, cursor: 0, count: 1))
        XCTAssertFalse(firstPage.done)
        XCTAssertEqual(firstPage.records.first?.duplicates, 2)
        XCTAssertEqual(firstPage.records.first?.sourceLine, 1)
        let lastPage = try XCTUnwrap(document?.records(sha: first.fixtureSHA256, cursor: firstPage.nextCursor, count: 1))
        XCTAssertTrue(lastPage.done)
        XCTAssertEqual(lastPage.records.first?.sourceLine, 5)
        let diagnosticPage = try XCTUnwrap(document?.diagnostics(cursor: 0, count: 1))
        XCTAssertFalse(diagnosticPage.done)
        let rest = try XCTUnwrap(document?.diagnostics(cursor: diagnosticPage.nextCursor, count: 100))
        XCTAssertTrue(rest.done)
        let diagnostics = diagnosticPage.diagnostics + rest.diagnostics
        XCTAssertEqual(diagnostics.filter { $0.code == "invalid_json" }.map(\.sourceLine), [3, 4])
        document = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: stageURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: duplicateFixture.path))
        // JSON starts at books[0], including the JSON manifest inside a cover package.
        let stage = root.appendingPathComponent("json-package", isDirectory: true)
        let covers = stage.appendingPathComponent("covers", isDirectory: true)
        try FileManager.default.createDirectory(at: covers, withIntermediateDirectories: true)
        var records: [[String: Any]] = []
        for (index, sha) in [first.fixtureSHA256, second.fixtureSHA256].enumerated() {
            let name = "covers/cover-\(index).jpg"
            let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 6)).image { context in
                (index == 0 ? UIColor.red : UIColor.blue).setFill()
                context.fill(CGRect(x: 0, y: 0, width: 4, height: 6))
            }
            try XCTUnwrap(image.jpegData(compressionQuality: 0.9)).write(to: stage.appendingPathComponent(name))
            records.append(["v": 1, "content_sha256": sha, "author": "Synthetic", "cover": name])
        }
        let json = stage.appendingPathComponent("metadata.json")
        try JSONSerialization.data(withJSONObject: ["format": "moonread-metadata", "version": 1, "books": records]).write(to: json)
        let package = root.appendingPathComponent("synthetic.moonread-metadata")
        try writeMetadataArchive(stagingDirectory: stage, destination: package)
        for url in [json, package] {
            let checked = try await service.metadata.previewMetadata(url)
            XCTAssertEqual(checked.books.count, 2)
            for (index, sha) in [first.fixtureSHA256, second.fixtureSHA256].enumerated() {
                let book = try XCTUnwrap(checked.books.first { $0.id == sha })
                XCTAssertEqual(book.fields.first { $0.field == .author }?.options.first?.sources, ["books[\(index)]"])
                if url == package {
                    let coverChoice = try XCTUnwrap(book.fields.first { $0.field == .cover })
                    XCTAssertNotNil(coverChoice.chosen?.cover)
                    XCTAssertEqual(book.coverFiles, ["covers/cover-\(index).jpg"])
                    XCTAssertFalse(book.coverUnavailable)
                    XCTAssertEqual(book.edited?.cover, coverChoice.chosen?.cover)
                    var retained = book
                    retained.fields[try XCTUnwrap(retained.fields.firstIndex { $0.field == .cover })].selected = nil
                    XCTAssertEqual(
                        retained.incomingCovers.first?.cover, coverChoice.chosen?.cover,
                        "Turning adoption off must not discard the comparison image")
                    XCTAssertEqual(retained.edited?.cover, retained.base?.cover, "The list reflects the unselected import result")
                    XCTAssertFalse(retained.changedFields.contains(.cover))
                }
            }
        }
        // Missing and corrupt images stay visible as unavailable, never as an editable nil cover.
        try Data("not an image".utf8).write(to: stage.appendingPathComponent("covers/cover-0.jpg"))
        records[1]["cover"] = "covers/missing.jpg"
        try JSONSerialization.data(withJSONObject: ["format": "moonread-metadata", "version": 1, "books": records]).write(to: json)
        try FileManager.default.removeItem(at: package)
        try writeMetadataArchive(stagingDirectory: stage, destination: package)
        let unavailable = try await service.metadata.previewMetadata(package)
        XCTAssertTrue(unavailable.books.allSatisfy { $0.coverUnavailable && $0.incomingCovers.isEmpty })
        XCTAssertTrue(unavailable.books.allSatisfy { !$0.fields.contains { $0.field == .cover } })
        XCTAssertEqual(metadataSourceDescription(sourceLine: nil, recordIndex: 0), "books[0]")
        XCTAssertNotNil(metadataSourceDescription(sourceLine: 1, recordIndex: 0))
        XCTAssertNil(metadataSourceDescription(sourceLine: nil, recordIndex: nil))
        var preview = try await service.metadata.previewMetadata(input)
        XCTAssertNotNil(preview.books[0].fields.first?.options.first?.sources.first)

        XCTAssertEqual(preview.books.count, 1)
        XCTAssertEqual(preview.books[0].disposition, .changes)
        XCTAssertFalse(preview.books[0].fields.contains { $0.field == .readingState })
        XCTAssertTrue(preview.books[0].messages.contains { $0.contains("不能改为未读") })
        XCTAssertNil(preview.books[0].renameName)
        let title = try XCTUnwrap(preview.books[0].fields.firstIndex { $0.field == .title })
        preview.books[0].fields[title].selected = preview.books[0].fields[title].options[0].id
        XCTAssertEqual(preview.books[0].renameName, "New Name.txt")
        let result = await service.metadata.applyMetadata(preview) { _, _ in }
        XCTAssertEqual(result.outcomes.filter(\.saved).count, 1)
        XCTAssertNotNil(result.outcomes[0].message, "Rename failure must not roll back saved metadata")
        let metadata = try await service.metadata.details(sha: first.fixtureSHA256).metadata
        XCTAssertEqual(metadata.author, "林舟")
        XCTAssertEqual(metadata.tags, ["海边"])
        let before = try store.metadataTokens()
        let repeated = try await service.metadata.previewMetadata(input)
        XCTAssertTrue(repeated.books.allSatisfy { $0.changedFields.isEmpty })
        _ = await service.metadata.applyMetadata(repeated) { _, _ in }
        let after = try store.metadataTokens()
        XCTAssertEqual(before, after)
        let model = MetadataExchangeModel(service: service)
        let matching: [String: Any] = ["v": 1, "content_sha256": first.fixtureSHA256, "author": metadata.author]
        try JSONSerialization.data(withJSONObject: matching).write(to: input)
        model.review(try await service.metadata.previewMetadata(input))
        XCTAssertEqual(model.reviewCompletion, .unchanged)
        var different = matching
        different["author"] = "另一位作者"
        try JSONSerialization.data(withJSONObject: different).write(to: input)
        model.review(try await service.metadata.previewMetadata(input))
        XCTAssertTrue(model.pending.isEmpty)
        XCTAssertEqual(model.reviewCompletion, .unselected(changedBooks: 1))
        var b = a
        b["author"] = "另一位作者"
        try (JSONSerialization.data(withJSONObject: a) + Data([10]) + JSONSerialization.data(withJSONObject: b)).write(to: input)
        var conflicted = try await service.metadata.previewMetadata(input)
        conflicted.books[0].adopt(true)
        let choice = try XCTUnwrap(conflicted.books[0].fields.first { $0.field == .author })
        XCTAssertEqual(choice.options.count, 2)
        XCTAssertNil(choice.selected)

        // An unmatched identity or an intentionally skipped state is not an unchanged book.
        let classifications: [[String: Any]] = [
            ["v": 1, "content_sha256": first.fixtureSHA256, "reading_state": "unread"],
            ["v": 1, "content_sha256": second.fixtureSHA256],
            ["v": 1, "content_sha256": String(repeating: "f", count: 64)],
        ]
        try classifications.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
            .joined(separator: "\n").write(to: input, atomically: true, encoding: .utf8)
        let mixed = try await service.metadata.previewMetadata(input)
        model.review(mixed)
        XCTAssertEqual(model.pending.count, 0)
        XCTAssertNil(model.reviewCompletion)
        XCTAssertEqual(model.unchangedCount, 1)
        XCTAssertEqual(model.unmatchedCount, 1)
        XCTAssertEqual(model.skippedCount, 1)
        XCTAssertEqual(model.visible(query: "", filter: 2).count, 3)
        XCTAssertEqual(mixed.books.first { $0.sourceCount == 0 }?.disposition, .unmatched)
    }
    @MainActor func testFailedBatchRollsBackAllBooksAndNewCover() async throws {
        let (root, service, _, store, first, second, suite) = try singleBookFixture()
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        func coverBytes(_ color: UIColor) throws -> Data {
            let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 6)).image { context in
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 4, height: 6))
            }
            return try XCTUnwrap(image.jpegData(compressionQuality: 0.9))
        }
        let existingDraft = try await service.metadata.makeCover(coverBytes(.blue))
        let oldMetadata = try await service.metadata.details(sha: second.fixtureSHA256).metadata
        var oldWithCover = oldMetadata
        oldWithCover.cover = existingDraft
        try await service.metadata.saveMetadata(base: oldMetadata, edited: oldWithCover)
        let committed = try await service.metadata.details(sha: second.fixtureSHA256).metadata
        let existingCover = try XCTUnwrap(committed.cover)
        let proposedCover = try await service.metadata.makeCover(coverBytes(.green))
        let firstBase = try await service.metadata.details(sha: first.fixtureSHA256).metadata
        var firstEdit = firstBase
        firstEdit.author = "Temporary author"
        firstEdit.cover = proposedCover
        let initialValues = try store.metadataTokens()
        let firstWrite = try BookMetadataEditPlan.make(base: firstBase, edited: firstEdit)
        let draft = await service.metadata.coverDraftURL(proposedCover)
        let validCover = try Data(contentsOf: draft)
        let badField = BookMetadataEditPlan(
            sha: second.fixtureSHA256,
            values: ["metadata/\(second.fixtureSHA256)/author": "not JSON"])
        do {
            try store.index.session.writeUsers(store.index.lease) {
                try UserValueRows.putMetadata(
                    $0,
                    [
                        .init(plan: firstWrite, cover: .init(id: proposedCover.id, bytes: validCover)),
                        .init(plan: badField, cover: nil),
                    ], device: "fixture", now: 1, scope: store.index.lease.scope)
            }
            XCTFail("Failure after inserting a cover and fields must roll back the whole batch")
        } catch {}
        let assetCount = try store.index.session.readUsers(store.index.lease) {
            try Int.fetchOne($0, sql: "SELECT count(*) FROM usr.cover_asset")
        }
        let after = try store.metadataTokens()
        XCTAssertEqual(assetCount, 1)
        XCTAssertEqual(initialValues, after)
        let input = root.appendingPathComponent("batch.jsonl")
        try [first, second].map { "{\"v\":1,\"content_sha256\":\"\($0.fixtureSHA256)\",\"author\":\"Imported\"}" }.joined(separator: "\n")
            .write(to: input, atomically: true, encoding: .utf8)
        var preview = try await service.metadata.previewMetadata(input)
        preview.books.sort { $0.id == first.fixtureSHA256 && $1.id != first.fixtureSHA256 }
        preview.session.retainDrafts([await service.metadata.coverDraftURL(proposedCover)])
        for index in preview.books.indices {
            preview.books[index].fields.append(
                .init(
                    field: .cover, options: [.init(id: "incoming-cover", cover: proposedCover, sources: ["synthetic"])],
                    selected: "incoming-cover"))
        }
        try store.quarantineValue("metadata/\(second.fixtureSHA256)/author", payload: "{\"v\":2}")
        let result = await service.metadata.applyMetadata(preview) { _, _ in }
        XCTAssertTrue(result.outcomes.isEmpty)
        XCTAssertNotNil(result.failure)
        XCTAssertEqual(result.remaining.count, 2)
        let saved = try await service.metadata.details(sha: first.fixtureSHA256).metadata
        XCTAssertTrue(saved.author.isEmpty)
        XCTAssertNil(saved.cover)
        let afterAssets = try store.index.session.readUsers(store.index.lease) {
            try Int.fetchOne($0, sql: "SELECT count(*) FROM usr.cover_asset")
        }
        XCTAssertEqual(afterAssets, 1)
        XCTAssertEqual(result.remaining.first { $0.id == second.fixtureSHA256 }?.cover, existingCover)
        let task = Task { () -> MetadataBatchResult in
            withUnsafeCurrentTask { $0?.cancel() }
            return await service.metadata.applyMetadata(preview) { _, _ in }
        }
        let cancelled = await task.value
        XCTAssertTrue(cancelled.cancelled)
        XCTAssertEqual(cancelled.remaining.count, 2)
        XCTAssertEqual(
            cancelled.remaining.first { $0.id == second.fixtureSHA256 }?.cover, existingCover,
            "An unprocessed book keeps its existing cover")
    }
    @MainActor func testMetadataImportSkipsBookDeletedAfterPreview() async throws {
        let (root, service, core, _, first, second, suite) = try singleBookFixture()
        let fm = FileManager.default
        defer {
            try? core.session.close()
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? fm.removeItem(at: root)
        }
        try await service.reader.savePosition(bookID: first.id, offset: 12)
        let input = root.appendingPathComponent("import.jsonl")
        let records: [[String: Any]] = [
            ["v": 1, "content_sha256": first.fixtureSHA256, "title": "Rename Fixture", "author": "Updated A"],
            ["v": 1, "content_sha256": second.fixtureSHA256, "author": "Updated B"],
        ]
        let jsonl = try records.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
        try jsonl.joined(separator: "\n").write(to: input, atomically: true, encoding: .utf8)

        var preview = try await service.metadata.previewMetadata(input)
        let book = try XCTUnwrap(preview.books.firstIndex { $0.id == first.fixtureSHA256 })
        let title = try XCTUnwrap(preview.books[book].fields.firstIndex { $0.field == .title })
        preview.books[book].fields[title].selected = preview.books[book].fields[title].options[0].id
        XCTAssertNotNil(preview.books[book].renameName)
        let model = MetadataExchangeModel(service: service)
        model.review(preview)

        _ = try await service.backup.deleteReadingData([first.fixtureSHA256])
        model.save()
        let deadline = ContinuousClock.now + .seconds(5)
        while model.result == nil, model.error == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(model.phase, .completed)
        XCTAssertEqual(model.savedCount, 1)
        XCTAssertEqual(model.skippedAfterDeletionCount, 1)
        let skipped = try XCTUnwrap(model.result?.outcomes.first { $0.id == first.fixtureSHA256 })
        XCTAssertTrue(skipped.skippedAfterDeletion)
        XCTAssertFalse(skipped.saved)
        XCTAssertFalse(skipped.renameAttempted)
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("a.txt").path))
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Rename Fixture.txt").path))
        let firstDetails = try await service.metadata.details(sha: first.fixtureSHA256)
        let secondDetails = try await service.metadata.details(sha: second.fixtureSHA256)
        XCTAssertEqual(firstDetails.metadata.author, "")
        XCTAssertEqual(secondDetails.metadata.author, "Updated B")
    }

    @MainActor func testMetadataImportSkipsRenameWhenSourceWasReplacedAfterPreview() async throws {
        let (root, service, _, _, first, second, suite) = try singleBookFixture()
        let fm = FileManager.default
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? fm.removeItem(at: root)
        }
        let input = root.appendingPathComponent("import.jsonl")
        let records =
            [
                ["v": 1, "content_sha256": first.fixtureSHA256, "title": "Rename Fixture", "author": "Updated A"],
                ["v": 1, "content_sha256": second.fixtureSHA256, "author": "Updated B"],
            ] as [[String: Any]]
        let jsonl = try records.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
        try jsonl.joined(separator: "\n").write(to: input, atomically: true, encoding: .utf8)
        var preview = try await service.metadata.previewMetadata(input)
        let book = try XCTUnwrap(preview.books.firstIndex { $0.id == first.fixtureSHA256 })
        let title = try XCTUnwrap(preview.books[book].fields.firstIndex { $0.field == .title })
        preview.books[book].fields[title].selected = preview.books[book].fields[title].options[0].id
        XCTAssertNotNil(preview.books[book].renameName)

        // Replace the physical file and leave the index on its old identity.
        let source = root.appendingPathComponent("a.txt")
        let replacement = Data("Replacement fixture bytes.\n".utf8)
        try replacement.write(to: source, options: .atomic)

        let result = await service.metadata.applyMetadata(preview) { _, _ in }
        let outcome = try XCTUnwrap(result.outcomes.first { $0.id == first.fixtureSHA256 })
        XCTAssertTrue(outcome.saved)
        XCTAssertFalse(outcome.renamed)
        XCTAssertEqual(outcome.message, String(localized: "小说信息已保存，文件未改名：原文件已变化", table: "MetadataExchange"))
        XCTAssertEqual(try? Data(contentsOf: source), replacement)
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Rename Fixture.txt").path))
        let firstDetails = try await service.metadata.details(sha: first.fixtureSHA256)
        let secondDetails = try await service.metadata.details(sha: second.fixtureSHA256)
        XCTAssertEqual(firstDetails.metadata.author, "Updated A")
        XCTAssertEqual(secondDetails.metadata.author, "Updated B")
    }

    @MainActor func testExportCountsUnindexedFilesAndRejectsRenameForGlobalDuplicates() async throws {
        let (root, service, core, _, first, second, suite) = try singleBookFixture()
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let old = try core.catalogue("builtin", grouping: .name).entries
        var items = old.map {
            ScannedLibraryItem(
                relativePath: $0.relativePath, directory: false, size: $0.size, modified: $0.modified, needsDownload: $0.needsDownload)
        }
        items.append(.init(relativePath: "duplicate.TXT", directory: false, size: first.byteCount, modified: 0, needsDownload: true))
        items.append(.init(relativePath: "unindexed.txt", directory: false, size: 1, modified: 0, needsDownload: false))
        try core.scanLibraryShelf(shelfId: "builtin", items: items)
        let duplicate = try XCTUnwrap(core.catalogue("builtin", grouping: .name).entries.first { $0.name == "duplicate.TXT" })
        try core.linkLibraryFile(fileId: duplicate.id, bookId: first.id)
        // Only the catalogue is needed: neither export nor preview reads originals.
        try FileManager.default.removeItem(at: root.appendingPathComponent("a.txt"))
        let (updates, continuation) = AsyncStream<(Int, Int)>.makeStream()
        let exported = try await service.metadata.exportMetadata(shelfID: nil, format: .jsonl) { done, total in
            continuation.yield((done, total))
        }
        continuation.finish()
        var progress: [(Int, Int)] = []
        for await update in updates { progress.append(update) }
        XCTAssertEqual(progress.map { $0.0 }, [0, 1, 2])
        XCTAssertEqual(progress.map { $0.1 }, [2, 2, 2], "Progress counts distinct indexed books, not source files")
        let cancelled = Task {
            try await service.metadata.exportMetadata(shelfID: nil, format: .jsonl) { done, _ in
                if done == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await cancelled.value
            XCTFail("A cancelled export must not return an unfinished file")
        } catch is CancellationError {}
        XCTAssertEqual(exported.count, 2)
        XCTAssertEqual(exported.skipped.map(\.path), ["unindexed.txt"])
        let document = try MetadataImportDocument(input: exported.file.urls[0], stagingRoot: root.appendingPathComponent("check"))
        let record = try XCTUnwrap(document.records(sha: first.fixtureSHA256, cursor: 0, count: 10).records.first)
        XCTAssertNil(record.book.reference, "Imports intentionally ignore the whole reference object")
        let rawLines = try String(contentsOf: exported.file.urls[0], encoding: .utf8).split(separator: "\n")
        let raw = try rawLines.map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
        let reference = try XCTUnwrap(raw.first { $0["content_sha256"] as? String == first.fixtureSHA256 }?["reference"] as? [String: Any])
        XCTAssertEqual((reference["files"] as? [[String: Any]])?.count, 2)
        let share = try exported.shareCopy()
        share.finish()
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: exported.file.urls[0].path),
            "Finishing a share must not remove the result retained for sharing again")
        XCTAssertNil(record.book.title)
        let input = root.appendingPathComponent("multi.jsonl")
        try "{\"v\":1,\"content_sha256\":\"\(first.fixtureSHA256)\",\"title\":\"Suggestion\",\"author\":\"Writer\"}".write(
            to: input, atomically: true, encoding: .utf8)
        let preview = try await service.metadata.previewMetadata(input)
        XCTAssertEqual(preview.books[0].sourceCount, 2)
        XCTAssertFalse(preview.books[0].fields.contains { $0.field == .title })

        // A real rename followed by an index failure is a partial success, not an unmoved file.
        try "{\"v\":1,\"content_sha256\":\"\(second.fixtureSHA256)\",\"title\":\"Renamed\",\"author\":\"Writer\"}".write(
            to: input, atomically: true, encoding: .utf8)
        var rename = try await service.metadata.previewMetadata(input)
        let title = try XCTUnwrap(rename.books[0].fields.firstIndex { $0.field == .title })
        rename.books[0].fields[title].selected = rename.books[0].fields[title].options[0].id
        try core.write { db in
            try db.execute(
                sql: """
                    CREATE TRIGGER main.fail_metadata_rename BEFORE UPDATE OF relative_path ON library_files
                    BEGIN SELECT RAISE(ABORT, 'synthetic relocation failure'); END
                    """)
        }
        let renamed = await service.metadata.applyMetadata(rename) { _, _ in }
        let outcome = try XCTUnwrap(renamed.outcomes.first)
        XCTAssertTrue(outcome.saved)
        XCTAssertTrue(outcome.renamed)
        XCTAssertNotNil(outcome.message)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Renamed.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("b.txt").path))
    }

    @MainActor func testNarrowExchangeMatchesCatalogueAndUsesFormalReadability() async throws {
        let (root, service, core, rows, first, second, suite) = try singleBookFixture()
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let sha = first.fixtureSHA256, blockedSHA = second.fixtureSHA256
        let alias = "pending:" + first.id
        try rows.seedPosition(alias, offset: 12, time: 10, token: "alias")
        try rows.quarantineValue("metadata/\(sha)/author", payload: "{\"v\":2}", partition: 1)
        try rows.seedValue("metadata/\(sha)/author", value: "\"Synthetic\"", device: "fixture")
        try rows.seedValue("opened/\(sha)", value: "500", device: "fixture")
        try rows.seedValue("metadata/\(blockedSHA)/synopsis", value: "\"Not in this request\"", device: "fixture")
        try rows.quarantineValue("metadata/\(blockedSHA)/author", payload: "{\"v\":2}")
        let old = try await service.metadata.details(sha: sha)
        let source = try XCTUnwrap(core.sourceFilesForSha(sha: sha).first)
        let configuration = await service.userCloudConfigurationRevision
        let narrow = try await service.metadata.metadataExchangeInputs(.import(shas: [sha]), configuration: configuration)
        let matched = try XCTUnwrap(narrow.read.books.first)
        XCTAssertEqual(narrow.read.books.count, 1)
        XCTAssertEqual(matched.metadata, old.metadata)
        XCTAssertEqual(matched.metadata.status, .reading, "Position under a catalogue alias must project the default status")
        XCTAssertTrue(matched.hasReadingPosition)
        XCTAssertEqual(matched.uniqueSource?.id, source.id)
        XCTAssertEqual(matched.firstSourceName, (source.relativePath as NSString).lastPathComponent)
        XCTAssertTrue(narrow.formalBlockedMetadata.isEmpty, "Pending does not supply the formal readability barrier")

        let missing = String(repeating: "f", count: 64)
        let input = root.appendingPathComponent("narrow.jsonl")
        try [sha, blockedSHA, missing].map { "{\"v\":1,\"content_sha256\":\"\($0)\",\"title\":\"Candidate\"}" }
            .joined(separator: "\n").write(to: input, atomically: true, encoding: .utf8)
        let preview = try await service.metadata.previewMetadata(input)
        XCTAssertEqual(preview.books.map(\.id), [sha, blockedSHA, missing].sorted())
        XCTAssertEqual(preview.books.first { $0.id == blockedSHA }?.disposition, .skipped)
        XCTAssertEqual(preview.books.first { $0.id == missing }?.disposition, .unmatched)
        XCTAssertTrue(preview.diagnostics.contains { $0.contentSha256 == blockedSHA && $0.code == "metadata_unreadable" })
        XCTAssertTrue(preview.diagnostics.contains { $0.contentSha256 == missing && $0.code == "book_not_found" })
        do {
            _ = try await service.metadata.exportMetadata(shelfID: "builtin", format: .jsonl)
            XCTFail("Export must fail for unreadable formal metadata")
        } catch is UserSyncCompatibilityError {}
    }

}

extension MetadataExchangeTests {
    @MainActor func testPreviewCoverOwnerPreservesEqualityAndBookPriority() async throws {
        let (root, service, _, _, _, _, suite) = try singleBookFixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: 37, height: 39), format: format).image { context in
            for i in 0..<37 {
                UIColor(red: Double(i * 7 % 39) / 39, green: Double(i * 3 % 37) / 37, blue: 0.37, alpha: 1).setFill()
                context.fill(CGRect(x: i, y: 0, width: 1, height: 39))
            }
        }
        let input = try XCTUnwrap(image.jpegData(compressionQuality: 0.65))
        let base1 = try await service.metadata.makeCover(input), base2 = try await service.metadata.makeCover(input)
        var drafts = [await service.metadata.coverDraftURL(base1), await service.metadata.coverDraftURL(base2)]
        defer { for url in drafts { try? FileManager.default.removeItem(at: url) } }
        let encoded = try Data(contentsOf: drafts[0])
        XCTAssertNotEqual(input, encoded)
        let again = try await service.metadata.makeCover(encoded)
        let againURL = await service.metadata.coverDraftURL(again)
        drafts.append(againURL)
        let encodedAgain = try Data(contentsOf: againURL)
        let jpegEqual = await service.metadata.sameCoverPixels(encoded, encodedAgain)
        XCTAssertFalse(jpegEqual, "Fixture needs a lossy re-encoding with genuinely different output pixels")

        var cache = BookMetadataCoordinator.PreviewCoverCache()
        var first = BookMetadataCoordinator.PreviewCoverCandidates(), second = BookMetadataCoordinator.PreviewCoverCandidates()
        let reads = Atomic<Int>(0)
        let firstResult = try await service.metadata.importedCover(
            path: "same", base: base1, cache: &cache, candidates: &first,
            read: {
                _ = reads.wrappingAdd(1, ordering: .relaxed)
                return encoded
            }, drafts: &drafts)
        let secondResult = try await service.metadata.importedCover(
            path: "same", base: base2, cache: &cache, candidates: &second,
            read: {
                _ = reads.wrappingAdd(1, ordering: .relaxed)
                return encoded
            }, drafts: &drafts)
        XCTAssertEqual(firstResult, base1)
        XCTAssertEqual(secondResult, base2)
        XCTAssertEqual(reads.load(ordering: .relaxed), 1)
        XCTAssertEqual(cache.normalizationCount, 0, "Exact valid old bytes never re-encode")

        // Pre-encode JPEG is already pixel-equal to base1, but the normalized
        // output from another PNG encoding of those pixels can be different.
        let decoded = try XCTUnwrap(UIImage(data: encoded))
        let equivalentPNG = try XCTUnwrap(decoded.pngData())
        let inputEqual = await service.metadata.sameCoverPixels(encoded, equivalentPNG)
        XCTAssertTrue(inputEqual)
        XCTAssertNotEqual(encoded, equivalentPNG)
        let expected = try await service.metadata.makeCover(equivalentPNG)
        let expectedURL = await service.metadata.coverDraftURL(expected)
        drafts.append(expectedURL)
        let expectedBytes = try Data(contentsOf: expectedURL)
        let oldMatchesOutput = await service.metadata.sameCoverPixels(encoded, expectedBytes)
        let result = try await service.metadata.importedCover(
            path: "pixel-equivalent-input", base: base1, cache: &cache, candidates: &first,
            read: { equivalentPNG }, drafts: &drafts)
        XCTAssertEqual(result == base1, oldMatchesOutput)
        XCTAssertEqual(result.sha256, oldMatchesOutput ? base1.sha256 : expected.sha256)

        // An opaque JPEG already written by the owner is not required here:
        // two encodings of an alpha-preserving input compare after PNG normalization.
        let alphaFormat = UIGraphicsImageRendererFormat()
        alphaFormat.scale = 1
        alphaFormat.opaque = false
        let alphaImage = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 18), format: alphaFormat).image { context in
            UIColor.green.withAlphaComponent(0.5).setFill()
            context.fill(CGRect(x: 2, y: 2, width: 6, height: 12))
        }
        let alpha = try XCTUnwrap(alphaImage.pngData())
        let alphaBase = try await service.metadata.makeCover(alpha)
        let alphaURL = await service.metadata.coverDraftURL(alphaBase)
        drafts.append(alphaURL)
        let alphaBytes = try Data(contentsOf: alphaURL)
        let alternate = alpha + Data([0, 0, 0, 0])
        XCTAssertNotEqual(alternate, alphaBytes)
        let equivalent = await service.metadata.sameCoverPixels(alphaBytes, alternate)
        XCTAssertTrue(equivalent)
        var alphaCandidates = BookMetadataCoordinator.PreviewCoverCandidates()
        let alphaResult = try await service.metadata.importedCover(
            path: "alpha", base: alphaBase, cache: &cache, candidates: &alphaCandidates,
            read: { alternate }, drafts: &drafts)
        XCTAssertEqual(alphaResult, alphaBase)

        try FileManager.default.removeItem(at: drafts[1])
        var fresh = BookMetadataCoordinator.PreviewCoverCandidates()
        let missingReplacement = try await service.metadata.importedCover(
            path: "same", base: base2, cache: &cache, candidates: &fresh,
            read: { encoded }, drafts: &drafts)
        XCTAssertNotEqual(missingReplacement.id, base2.id, "Missing assets must not be reused from a previous read")
    }

    @MainActor func testPreviewCoverPixelWorkIsLazyAndReusesLocalOldPixels() async throws {
        let (root, service, _, _, _, _, suite) = try singleBookFixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        func image(_ color: UIColor) throws -> Data {
            let value = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 22), format: format).image { ctx in
                color.withAlphaComponent(0.6).setFill()
                ctx.fill(CGRect(x: 2, y: 2, width: 16, height: 18))
            }
            return try XCTUnwrap(value.pngData())
        }
        let red = try image(.red), blue = try image(.blue), green = try image(.green)
        let count = Atomic<Int>(0)
        var cache = BookMetadataCoordinator.PreviewCoverCache(), candidates = BookMetadataCoordinator.PreviewCoverCandidates()
        var drafts: [URL] = []
        defer { for url in drafts { try? FileManager.default.removeItem(at: url) } }
        try await BookMetadataCoordinator.PreviewCoverCache.$pixelConversionFixture.withValue({
            _ = count.wrappingAdd(1, ordering: .relaxed)
        }) {
            let first = try await service.metadata.importedCover(
                path: "first", base: nil, cache: &cache, candidates: &candidates,
                read: { red }, drafts: &drafts)
            XCTAssertEqual(count.load(ordering: .relaxed), 0, "First new cover has no comparison target")
            let same = try await service.metadata.importedCover(
                path: "first", base: nil, cache: &cache, candidates: &candidates,
                read: { red }, drafts: &drafts)
            XCTAssertEqual(same, first)
            XCTAssertEqual(count.load(ordering: .relaxed), 0, "First exact candidate needs no pixel work")

            let oldBytes = red + Data([0, 0, 0, 0])
            let sha = SHA256.hash(data: oldBytes).map { String(format: "%02x", $0) }.joined()
            let old = BookCoverAsset(id: UUID().uuidString, sha256: sha, extension: "png", width: 20, height: 22)
            let oldURL = await service.metadata.coverDraftURL(old)
            try oldBytes.write(to: oldURL)
            drafts.append(oldURL)
            let result = try await service.metadata.importedCover(
                path: "first", base: old, cache: &cache, candidates: &candidates,
                read: { red }, drafts: &drafts)
            XCTAssertEqual(result, old, "Old pixel-equivalent asset beats the exact normalized candidate")
            XCTAssertEqual(count.load(ordering: .relaxed), 2, "First pixel match transforms each side exactly once")
            let exactOld = try await service.metadata.importedCover(
                path: "old-bytes", base: old, cache: &cache, candidates: &candidates,
                read: { oldBytes }, drafts: &drafts)
            XCTAssertEqual(exactOld, old)
            XCTAssertEqual(count.load(ordering: .relaxed), 2)

            // The first draft has not been indexed because all preceding calls
            // returned at the byte/base checks. Force a later search to index it.
            var fresh = BookMetadataCoordinator.PreviewCoverCandidates()
            let a = try await service.metadata.importedCover(
                path: "blue", base: nil, cache: &cache, candidates: &fresh,
                read: { blue }, drafts: &drafts)
            let b = try await service.metadata.importedCover(
                path: "green", base: nil, cache: &cache, candidates: &fresh,
                read: { green }, drafts: &drafts)
            let greenAgain = try await service.metadata.importedCover(
                path: "green", base: nil, cache: &cache, candidates: &fresh,
                read: { green }, drafts: &drafts)
            XCTAssertNotEqual(a, b)
            XCTAssertEqual(greenAgain, b)
            XCTAssertEqual(count.load(ordering: .relaxed), 4, "Build the deferred prefix only when a real comparison needs it")
        }
    }

    @MainActor func testPreviewCoverReuseOrderAndCancelledDraftCleanup() async throws {
        let (root, service, _, _, first, second, suite) = try singleBookFixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let staging = root.appendingPathComponent("cover-fixture", isDirectory: true)
        try FileManager.default.createDirectory(at: staging.appendingPathComponent("covers"), withIntermediateDirectories: true)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        func png(_ color: UIColor) throws -> Data {
            let image = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 32), format: format).image { context in
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 24, height: 32))
            }
            return try XCTUnwrap(image.pngData())
        }
        let red = try png(.red), blue = try png(.blue)
        for (name, data) in [("red", red), ("copy", red), ("blue", blue)] {
            try data.write(to: staging.appendingPathComponent("covers/\(name).png"))
        }
        let records: [[String: Any]] = [
            ["v": 1, "content_sha256": first.fixtureSHA256, "cover": "covers/red.png", "author": "First"],
            ["v": 1, "content_sha256": first.fixtureSHA256, "cover": "covers/blue.png", "author": "Second"],
            ["v": 1, "content_sha256": first.fixtureSHA256, "cover": "covers/red.png", "author": "Third"],
            ["v": 1, "content_sha256": first.fixtureSHA256, "cover": "covers/copy.png", "author": "Fourth"],
            ["v": 1, "content_sha256": second.fixtureSHA256, "cover": "covers/red.png"],
        ]
        try JSONSerialization.data(withJSONObject: ["format": "moonread-metadata", "version": 1, "books": records])
            .write(to: staging.appendingPathComponent("metadata.json"))
        let package = root.appendingPathComponent("cover-fixture.moonread-metadata")
        try writeMetadataArchive(stagingDirectory: staging, destination: package)
        let preview = try await service.metadata.previewMetadata(package)
        let a = try XCTUnwrap(preview.books.first { $0.id == first.fixtureSHA256 })
        let b = try XCTUnwrap(preview.books.first { $0.id == second.fixtureSHA256 })
        XCTAssertEqual(a.coverFiles, ["covers/red.png", "covers/blue.png", "covers/copy.png"])
        XCTAssertEqual(a.incomingCovers.map(\.sources), [["books[0]", "books[2]", "books[3]"], ["books[1]"]])
        let aRed = try XCTUnwrap(a.incomingCovers.first?.cover), bRed = try XCTUnwrap(b.incomingCovers.first?.cover)
        XCTAssertEqual(aRed.sha256, bRed.sha256)
        XCTAssertNotEqual(aRed.id, bRed.id, "The shared image calculation never shares final per-book draft selection")

        let survivor = await service.metadata.coverDraftURL(aRed)
        let cancelledDraft = root.appendingPathComponent("cancelled-draft-url")
        do {
            let cancelled = Task {
                try await BookMetadataCoordinator.PreviewCoverCache.$stagedFixture.withValue({ url in
                    try? url.absoluteString.write(to: cancelledDraft, atomically: true, encoding: .utf8)
                    withUnsafeCurrentTask { $0?.cancel() }
                }) {
                    try await service.metadata.metadataPreview(preview.session)
                }
            }
            _ = try await cancelled.value
            XCTFail("A cancellation after staging must not return a preview")
        } catch is CancellationError {}
        let url = try XCTUnwrap(URL(string: String(contentsOf: cancelledDraft, encoding: .utf8)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: survivor.path), "Failed refresh does not remove a previous preview's drafts")

        var cache = BookMetadataCoordinator.PreviewCoverCache()
        var one = BookMetadataCoordinator.PreviewCoverCandidates(), two = BookMetadataCoordinator.PreviewCoverCandidates()
        let reads = Atomic<Int>(0)
        var drafts: [URL] = []
        defer { for url in drafts { try? FileManager.default.removeItem(at: url) } }
        let a1 = try await service.metadata.importedCover(
            path: "red", base: nil, cache: &cache, candidates: &one,
            read: {
                _ = reads.wrappingAdd(1, ordering: .relaxed)
                return red
            }, drafts: &drafts)
        let a2 = try await service.metadata.importedCover(
            path: "copy", base: nil, cache: &cache, candidates: &one,
            read: {
                _ = reads.wrappingAdd(1, ordering: .relaxed)
                return red
            }, drafts: &drafts)
        let b1 = try await service.metadata.importedCover(
            path: "red", base: nil, cache: &cache, candidates: &two,
            read: {
                _ = reads.wrappingAdd(1, ordering: .relaxed)
                return red
            }, drafts: &drafts)
        XCTAssertEqual(a1, a2)
        XCTAssertNotEqual(a1.id, b1.id)
        XCTAssertEqual(reads.load(ordering: .relaxed), 2)
        XCTAssertEqual(cache.normalizationCount, 1)
    }
}

extension MetadataExchangeTests {
    @MainActor func testManagedMetadataGroupsCopiesKeepsNamesSeparateAndGuardsStaleImports() async throws {
        let (root, service, core, rows, first, second, suite) = try singleBookFixture()
        defer {
            try? core.session.close()
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let key = first.fixtureSHA256
        try core.scanLibraryShelf(
            shelfId: "builtin",
            items: [
                .init(relativePath: "a.txt", directory: false, size: first.byteCount, modified: 0, needsDownload: false),
                .init(relativePath: "copy.txt", directory: false, size: first.byteCount, modified: 0, needsDownload: false),
                .init(relativePath: "group/a.txt", directory: false, size: second.byteCount, modified: 0, needsDownload: false),
            ])
        for file in try core.sourceFiles(shelfId: "builtin") {
            try core.linkLibraryFile(fileId: file.id, bookId: file.relativePath == "group/a.txt" ? second.id : first.id)
        }
        try rows.seedValue("metadata/\(key)/author", value: UserSyncJSON.encode("First"))
        try rows.seedValue("metadata/\(second.fixtureSHA256)/synopsis", value: UserSyncJSON.encode("Second"))
        let list = try await service.metadata.managedBooks()
        XCTAssertEqual(list.map(\.title), ["a", "a"])
        let firstItem = try XCTUnwrap(list.first { $0.id == key })
        XCTAssertEqual(firstItem.names.count, 2)
        XCTAssertEqual(Set(ManagedBookMetadata.identifiers(for: list).values).count, 2)
        XCTAssertTrue(firstItem.matches("copy"))
        XCTAssertTrue(firstItem.matches("first"))
        let input = root.appendingPathComponent("import.jsonl")
        let record: [String: Any] = ["v": 1, "content_sha256": key, "tags": ["Import"]]
        try JSONSerialization.data(withJSONObject: record).write(to: input)
        let preview = try await service.metadata.previewMetadata(input)
        try await service.metadata.clearMetadata([firstItem])
        let result = await service.metadata.applyMetadata(preview)
        XCTAssertEqual(result.outcomes.first?.skippedAfterDeletion, true)
        XCTAssertEqual(try core.sourceFilesForSha(sha: key).count, 2)
        let remaining = try await service.metadata.managedBooks()
        XCTAssertEqual(remaining.map(\.id), [second.fixtureSHA256])
        XCTAssertEqual(remaining.first?.value.synopsis, "Second")
        XCTAssertTrue(ManagedBookMetadata.identifiers(for: remaining).isEmpty)
        try core.scanLibraryShelf(shelfId: "builtin", items: [])
        try core.scanLibraryShelf(
            shelfId: "builtin",
            items: [
                .init(relativePath: "again.txt", directory: false, size: first.byteCount, modified: 0, needsDownload: false)
            ])
        let file = try XCTUnwrap(core.sourceFiles(shelfId: "builtin").first)
        try core.linkLibraryFile(fileId: file.id, bookId: first.id)
        let reimported = try await service.metadata.details(sha: key)
        XCTAssertEqual(reimported.metadata.author, "")
        XCTAssertTrue(reimported.metadata.tags.isEmpty)
    }
}

@MainActor private final class ClearExecutionProbe {
    var kinds = [String]()
    var results = [Bool]()
    var expire: (@MainActor (DataExchangeExecution.PauseReason) -> Void)?
    var attached = false
    var progress = [Int64]()

    var execution: DataExchangeExecution {
        .init(
            begin: { kind, _, _, canAttach, didAttach, didExpire in
                self.kinds.append(kind)
                self.expire = didExpire
                if self.attached && canAttach() { didAttach() }
            },
            enterBackground: { if !self.attached { self.expire?(.unavailable) } },
            finish: { success in
                self.results.append(success)
                self.expire = nil
            },
            progress: { done, total, _ in
                XCTAssertEqual(total, 1)
                self.progress.append(done)
            })
    }
}

extension MetadataExchangeTests {
    @MainActor func testMetadataClearUsesConfirmedBatchAndRespectsBackgroundExpirationAroundCommit() async throws {
        let (root, service, core, rows, first, _, suite) = try singleBookFixture()
        defer {
            try? core.session.close()
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try rows.seedValue("metadata/\(first.fixtureSHA256)/author", value: UserSyncJSON.encode("A"))
        let batch = try await service.metadata.managedBooks()
        XCTAssertEqual(batch.count, 1)
        let probe = ClearExecutionProbe()
        var writes = 0
        let task = MetadataClearTask(execution: probe.execution, accountSource: service) { items in
            XCTAssertEqual(items, batch)
            writes += 1
            try await service.metadata.clearMetadata(items)
            // The write already committed when the system revoked the remaining time.
            probe.expire?(.expired)
        }
        XCTAssertFalse(task.startConfirmed([]))
        XCTAssertTrue(task.startConfirmed(batch))
        XCTAssertFalse(task.startConfirmed(batch))
        task.sceneDidEnterBackground()
        await task.waitForStop()
        XCTAssertTrue(task.canRetry)
        XCTAssertEqual(task.error, String(localized: "系统未提供后台执行资格。", table: "DataManagement"))
        probe.attached = true
        task.retry()
        task.retry()
        task.sceneDidEnterBackground()
        XCTAssertEqual(task.phase, .running)
        probe.expire?(.expired)
        await task.waitForStop()
        XCTAssertEqual(task.error, String(localized: "系统后台执行时间已结束。", table: "MetadataExchange"))
        XCTAssertTrue(task.canRetry)
        XCTAssertEqual(writes, 0)
        let unchanged = try await service.metadata.managedBooks()
        XCTAssertEqual(unchanged, batch)

        task.retry()
        await task.waitForStop()
        XCTAssertEqual(task.phase, .completed)
        XCTAssertEqual(task.count, 1)
        XCTAssertFalse(task.canRetry)
        task.retry()
        XCTAssertFalse(task.startConfirmed(batch))
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(probe.kinds, Array(repeating: "metadata-clear", count: 3))
        XCTAssertEqual(probe.results, [false, false, true])
        XCTAssertEqual(probe.progress, [0, 0])
        let remaining = try await service.metadata.managedBooks()
        XCTAssertTrue(remaining.isEmpty)
        task.finish()
        XCTAssertTrue(task.available)
        XCTAssertNil(task.count)
        let allowed = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String])
        XCTAssertTrue(allowed.contains(try XCTUnwrap(Bundle.main.bundleIdentifier) + ".metadata-clear.continued.*"))
    }

    @MainActor func testMetadataClearRetryNeverRetargetsChangedRowsOrAccount() async throws {
        let (root, service, core, rows, first, second, suite) = try singleBookFixture()
        defer {
            try? core.session.close()
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        for key in [first.fixtureSHA256, second.fixtureSHA256] {
            try rows.seedValue("metadata/\(key)/author", value: UserSyncJSON.encode("A"))
        }
        let batch = try await service.metadata.managedBooks()
        XCTAssertEqual(batch.count, 2)
        var attempts = 0
        let task = MetadataClearTask(execution: nil, accountSource: service) { items in
            attempts += 1
            if attempts == 1 { throw ReadingDataError.busy }
            try await service.metadata.clearMetadata(items)
        }
        XCTAssertTrue(task.startConfirmed(batch))
        await task.waitForStop()
        XCTAssertTrue(task.canRetry)
        var changed = batch[1].value
        changed.author = "B"
        try await service.metadata.saveMetadata(base: batch[1].value, edited: changed, expected: batch[1])
        task.retry()
        await task.waitForStop()
        XCTAssertEqual(task.phase, .failed)
        XCTAssertFalse(task.canRetry)
        task.retry()
        XCTAssertEqual(attempts, 2)
        let fresh = try await service.metadata.managedBooks()
        XCTAssertEqual(fresh.map(\.value), [batch[0].value, changed])
        XCTAssertFalse(task.startConfirmed(fresh))
        NotificationCenter.default.post(name: .readingContinuationInvalidated, object: service)
        XCTAssertTrue(task.available)
        task.retry()
        XCTAssertTrue(task.startConfirmed(fresh))
        NotificationCenter.default.post(name: .readingContinuationInvalidated, object: service)
        await task.waitForStop()
        XCTAssertEqual(task.phase, .idle)
        XCTAssertEqual(attempts, 2)
        let unchanged = try await service.metadata.managedBooks()
        XCTAssertEqual(unchanged, fresh)
    }
}
