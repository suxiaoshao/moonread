import Foundation
import GRDB
import MoonreadCoreBindings
import MoonreadDataTypes
import XCTest

@testable import Moonread
@testable import MoonreadData
@testable import MoonreadReader

@MainActor final class SourceDecodingTests: RecentReadingRestorationFixture {
    func testColdLaunchRequiresItsOriginalSourceAndDataScope() async throws {
        let f = try await fixture(["sample.txt": Data("Chapter 1\nA synthetic reading source.\n".utf8)])
        defer { f.clean() }
        try await scan(f)
        let file = try XCTUnwrap(f.core.sourceFileSnapshots(fileId: nil).first)
        let url = f.directory.appendingPathComponent(file.relativePath)
        let identity = try SourceIdentityProbe().identify(filePath: url.path, decoding: file.decoding)
        XCTAssertTrue(try f.core.publishSourceIdentity(file: file, identity: identity))
        let record = ColdLaunchReading.Record(
            source: .init(fileID: file.id, sha: identity.contentSha256, scope: f.core.lease.scope),
            environment: .production)
        let (opened, lease) = try await f.service.reader.prepareColdLaunchReading(record)
        XCTAssertEqual(opened.id, file.id)
        let wrongScope = ColdLaunchReading.Record(
            source: .init(
                fileID: file.id, sha: identity.contentSha256,
                scope: .account(String(repeating: "a", count: 64))),
            environment: .production)
        do {
            _ = try await f.service.reader.prepareColdLaunchReading(wrongScope)
            XCTFail("An account change must invalidate the saved destination")
        } catch ReaderError.NotFound {}
        try FileManager.default.moveItem(at: url, to: f.directory.appendingPathComponent("moved.txt"))
        do {
            _ = try await f.service.reader.prepareColdLaunchReading(record)
            XCTFail("Cached text must not replace a missing original")
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {}
        withExtendedLifetime(lease) {}
    }

    func testContinuationRequiresMatchingPreparedTextEvenWithAnOldIndex() async throws {
        let f = try await fixture(["sample.txt": Data("Chapter 1\nSynthetic original.\n".utf8)])
        defer { f.clean() }
        try await scan(f)
        let file = try XCTUnwrap(f.core.sourceFileSnapshots(fileId: nil).first)
        let url = f.directory.appendingPathComponent(file.relativePath)
        let original = try SourceIdentityProbe().identify(filePath: url.path, decoding: file.decoding)
        XCTAssertTrue(try f.core.publishSourceIdentity(file: file, identity: original))
        let source = SourceFile(id: file.id, shelfID: file.shelfId, relativePath: file.relativePath)

        try Data("Chapter 1\r\nSynthetic original.\r\n".utf8).write(to: url)
        let continued = try await f.service.reader.prepareContinuation(source, expectedSHA: original.contentSha256)
        let unchanged = try await f.service.reader.snapshot(continued.id)
        XCTAssertEqual(unchanged.book.readingKey.formalSHA256, original.contentSha256)

        try Data("Chapter 1\nA different synthetic body.\n".utf8).write(to: url)
        do {
            _ = try await f.service.reader.prepareContinuation(source, expectedSHA: original.contentSha256)
            XCTFail("A visible history item must not open another body.")
        } catch SystemReadingRouteError.contentChanged {}

        let direct = try await f.service.reader.openSourceFile(source)
        try await f.service.importer.waitForImportFinish(direct.id)
        let changed = try await f.service.reader.snapshot(direct.id)
        let changedSHA = try XCTUnwrap(changed.book.readingKey.formalSHA256)
        XCTAssertNotEqual(changedSHA, original.contentSha256)
    }

    func testCompleteAndReusedReadingPublishSameIdentityAsBatch() async throws {
        let bytes = Data("Chapter 1\nA synthetic source for identity indexing.\n".utf8)
        let f = try await fixture(["decode.txt": bytes, "reuse.txt": bytes, "batch.txt": bytes])
        defer { f.clean() }
        try await scan(f)
        let files = try f.core.sourceFileSnapshots(fileId: nil)
        let decode = try XCTUnwrap(files.first { $0.relativePath == "decode.txt" })
        let reuse = try XCTUnwrap(files.first { $0.relativePath == "reuse.txt" })
        let batch = try XCTUnwrap(files.first { $0.relativePath == "batch.txt" })
        let batchIdentity = try SourceIdentityProbe().identify(
            filePath: f.directory.appendingPathComponent(batch.relativePath).path, decoding: batch.decoding)
        XCTAssertEqual(try f.core.libraryIdentityInventory(shelfId: "builtin").pending.count, 3)

        let first = try await f.service.reader.openSourceFile(
            .init(id: decode.id, shelfID: decode.shelfId, relativePath: decode.relativePath))
        try await f.service.importer.waitForImportFinish(first.id)
        XCTAssertEqual(Set(try f.core.libraryIdentityInventory(shelfId: "builtin").pending.map(\.id)), [reuse.id, batch.id])

        let second = try await f.service.reader.openSourceFile(
            .init(id: reuse.id, shelfID: reuse.shelfId, relativePath: reuse.relativePath))
        try await f.service.importer.waitForImportFinish(second.id)
        XCTAssertEqual(try f.core.sourceFileLocation(fileId: reuse.id).bookId, first.id)
        XCTAssertEqual(try f.core.importSourceByteCount(bookId: second.id), 0, "Reuse should not stream the source again")
        XCTAssertEqual(try f.core.libraryIdentityInventory(shelfId: "builtin").pending.map(\.id), [batch.id])
        XCTAssertTrue(try f.core.publishSourceIdentity(file: batch, identity: batchIdentity))
        XCTAssertTrue(try f.core.libraryIdentityInventory(shelfId: "builtin").pending.isEmpty)
        XCTAssertEqual(Set(try f.core.indexedSourcePolicies(shelfId: "builtin").map(\.rawSha256)), [batchIdentity.rawSha256])
        withExtendedLifetime((first, second)) {}
    }

    func testRecheckRejectsReplacementBetweenHashAndCachedIdentityReuse() async throws {
        let f = try await fixture(["sample.txt": Data("Synthetic A".utf8)])
        defer {
            try? f.core.session.close()
            f.clean()
        }
        let url = f.directory.appendingPathComponent("sample.txt")
        let date = Date(timeIntervalSince1970: 1_750_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        try await scan(f)
        let file = try XCTUnwrap(f.core.sourceFileSnapshots(fileId: nil).first)
        let reader = SourceDecodingRead()
        let raw = try await reader.hash(at: url)
        let identity = try await reader.identify(at: url, raw: raw, decoding: file.decoding)
        XCTAssertTrue(try f.core.publishSourceIdentity(file: file, identity: identity))
        let cached = try XCTUnwrap(f.core.cachedIdentity(rawSHA: raw.sha, decoding: file.decoding, size: raw.size))
        XCTAssertEqual(cached, identity)
        XCTAssertNil(try f.core.cachedIdentity(rawSHA: raw.sha, decoding: "gb18030", size: raw.size))
        try Data("Synthetic B".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        do {
            _ = try await reader.identify(at: url, raw: raw, decoding: file.decoding, currentCopyOnly: true, cached: cached)
            XCTFail("A cached result must still match the bytes at the second read")
        } catch ReaderError.SourceChanged {}
    }

    func testStaleOpenedCopyCannotResolveFromCachedBodyUntilVerified() async throws {
        let f = try await fixture(["sample.txt": Data("Synthetic body".utf8)])
        defer {
            try? f.core.session.close()
            f.clean()
        }
        try await scan(f)
        let file = try XCTUnwrap(f.core.sourceFileSnapshots(fileId: nil).first)
        let lease = try await f.service.reader.openSourceFile(.init(id: file.id, shelfID: file.shelfId, relativePath: file.relativePath))
        try await f.service.importer.waitForImportFinish(lease.id)
        let items = try AppDataService.libraryDirectoryItems(f.directory)
        let shelf = file.shelfId
        let verified = try await f.service.scopedReads.libraryEntries(.init(shelfID: shelf))
        XCTAssertNotNil(verified.first?.readingKey)
        try f.core.scanLibraryShelfPartial(shelfId: shelf, items: items, failedPaths: [], staleCloudPaths: [Data(file.relativePath.utf8)])
        let pending = try await f.service.scopedReads.libraryEntries(.init(shelfID: shelf))
        XCTAssertEqual(pending.count, 1)
        XCTAssertNil(pending.first?.readingKey)
        XCTAssertEqual(try f.core.indexWork(shelfId: shelf).recheckIDs, [file.id])
        withExtendedLifetime(lease) {}
    }

    func testDownloadedIndexAcceptsMatchingScanButRejectsThirdVersion() async throws {
        let f = try await fixture(["cloud.txt": Data("Old".utf8)])
        defer {
            try? f.core.session.close()
            f.clean()
        }
        var items = try AppDataService.libraryDirectoryItems(f.directory)
        items[0].needsDownload = true
        try f.core.scanLibraryShelf(shelfId: "builtin", items: items)
        let file = try XCTUnwrap(f.core.sourceFileSnapshots(fileId: nil).first)
        let url = f.directory.appendingPathComponent(file.relativePath)
        let reader = SourceDecodingRead()
        let cachedURL = url
        _ = try cachedURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        try Data("Updated".utf8).write(to: URL(fileURLWithPath: url.path))
        let raw = try await reader.hash(at: cachedURL, currentCopyOnly: true)
        XCTAssertEqual(raw.size, 7)
        let identity = try await reader.identify(at: cachedURL, raw: raw, decoding: file.decoding, currentCopyOnly: true)
        let bookmark = Data(try f.core.libraryShelf("builtin").bookmark)
        let latest = try AppDataService.libraryDirectoryItems(f.directory)
        items[0].size = 13
        try f.core.scanLibraryShelf(shelfId: "builtin", items: items)
        func publish() throws -> Bool {
            try f.core.publishSourceIdentity(
                file: file, identity: identity, bookmark: bookmark, downloadedModified: raw.modifiedMilliseconds)
        }
        XCTAssertFalse(try publish())
        try f.core.scanLibraryShelf(shelfId: "builtin", items: latest)
        try f.core.setSourceDecoding(fileId: file.id, decoding: "gb18030")
        XCTAssertFalse(try publish())
        try f.core.setSourceDecoding(fileId: file.id, decoding: file.decoding)
        XCTAssertTrue(try publish())
        XCTAssertEqual(try f.core.indexedSourcePolicies(shelfId: "builtin").map(\.rawSha256), [raw.sha])
    }

    func testStaleCopyRetiresIdentityAndRejectsAnEarlierRead() async throws {
        let f = try await fixture(["sample.txt": Data("Synthetic index fixture.\n".utf8)])
        defer { f.clean() }
        try await scan(f)
        let file = try XCTUnwrap(f.core.sourceFileSnapshots(fileId: nil).first)
        let identity = try SourceIdentityProbe().identify(
            filePath: f.directory.appendingPathComponent(file.relativePath).path, decoding: file.decoding)
        XCTAssertTrue(try f.core.publishSourceIdentity(file: file, identity: identity))

        let stale = ScannedLibraryItem(
            relativePath: file.relativePath, directory: false, size: file.size,
            modified: file.modified, needsDownload: true)
        try f.core.scanLibraryShelfPartial(
            shelfId: file.shelfId, items: [stale], failedPaths: [],
            staleCloudPaths: [Data(file.relativePath.utf8)])
        XCTAssertFalse(try f.core.publishSourceIdentity(file: file, identity: identity))

        // Reporting the same stamp after download cannot revive the retired mapping.
        try await scan(f)
        let pending = try XCTUnwrap(f.core.libraryIdentityInventory(shelfId: file.shelfId).pending.first)
        XCTAssertEqual(pending.id, file.id)
        XCTAssertTrue(try f.core.publishSourceIdentity(file: pending, identity: identity))
    }

    func testOlderFastOpenCacheRetiresConflictingIdentityAtSameSizeAndTime() async throws {
        let f = try await fixture(["sample.txt": Data("Synthetic A\n".utf8)])
        defer { f.clean() }
        let url = f.directory.appendingPathComponent("sample.txt")
        let date = Date(timeIntervalSince1970: 1_750_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        try await scan(f)
        let file = try XCTUnwrap(f.core.sourceFileSnapshots(fileId: nil).first)
        let old = try SourceIdentityProbe().identify(filePath: url.path, decoding: file.decoding)
        XCTAssertTrue(try f.core.publishSourceIdentity(file: file, identity: old))
        try Data("Synthetic B\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)

        let cached = try f.core.createImport(title: "Old cache")
        let raw = try f.core.hashImportSource(control: cached, filePath: url.path)
        try f.core.streamImport(control: cached, filePath: url.path, expectedRawSha256: raw, encodingOverride: nil)
        let canonical = try f.core.finishImport(control: cached)
        XCTAssertEqual(try f.core.indexedSourcePolicies(shelfId: file.shelfId).first?.rawSha256, old.rawSha256)

        let lease = try await f.service.reader.openSourceFile(.init(id: file.id, shelfID: file.shelfId, relativePath: file.relativePath))
        try await f.service.importer.waitForImportFinish(lease.id)
        XCTAssertEqual(try f.core.sourceFileLocation(fileId: file.id).bookId, canonical)
        XCTAssertEqual(try f.core.importSourceByteCount(bookId: lease.id), 0)
        XCTAssertEqual(try f.core.libraryIdentityInventory(shelfId: file.shelfId).pending.map(\.id), [file.id])
        withExtendedLifetime(lease) {}
    }

    private func queue(_ f: Fixture, file: SourceFileSnapshot, raw: String) throws {
        try f.core.write { db in
            try db.execute(
                sql: "INSERT INTO main.source_decoding_migration VALUES(?,?,?,?,?,'gb18030',?)",
                arguments: [file.id, file.shelfId, file.relativePath, file.size, file.modified, raw])
        }
    }
    func testMigratesKnownRawIdentityWithoutOpeningOriginal() async throws {
        let f = try await fixture(["original.txt": Data("Chapter 1\nAn original migration sample.\n".utf8)])
        defer { f.clean() }
        try await scan(f)
        let file = try XCTUnwrap(f.core.sourceFileSnapshots(fileId: nil).first)
        let url = f.directory.appendingPathComponent(file.relativePath)
        let raw = try await SourceDecodingRead().hash(at: url)
        try queue(f, file: file, raw: raw.sha)
        try FileManager.default.removeItem(at: url)
        try await f.service.importer.migrateKnownSourceDecodings()
        XCTAssertTrue(try f.core.sourceDecodingMigrations().isEmpty)
        let resolved = try await f.service.importer.resolveSourceDecoding(rawSHA: raw.sha)
        XCTAssertEqual(resolved, try normalizeSourceDecoding(decoding: "gb18030"))
        try f.rows.seedValue("source-decoding/" + raw.sha, value: UserSyncJSON.encode(SourceDecodingValue(decoding: "auto")))
        try queue(f, file: file, raw: raw.sha)
        try await f.service.importer.migrateKnownSourceDecodings()
        let replay = try await f.service.importer.resolveSourceDecoding(rawSHA: raw.sha)
        XCTAssertEqual(replay, "auto", "An epoch seed must not override an explicit later policy")
    }
}
