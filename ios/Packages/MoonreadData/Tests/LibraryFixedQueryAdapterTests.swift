import CryptoKit
import GRDB
import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadSearchText
import Observation
import SQLite3
import SwiftUI
import UIKit
import XCTest

@testable import MoonreadData

final class LibraryFixedQueryAdapterTests: LibraryFixedQueryAdapterFixture {
    func testReadingProgressAtZeroAndEnd() {
        XCTAssertEqual(ReadingProgress.fraction(0, of: 0), 0)
        XCTAssertEqual(ReadingProgress.fraction(0, of: 9), 0)
        XCTAssertEqual(ReadingProgress.percentage(9, of: 9), 100)
    }

    func testFixedDirectoryFollowsPublishedCoverSelection() throws {
        try withFolder { index in
            let direct = String(repeating: "a", count: 64)
            try index.session.writeUsers(index.lease) { db in
                try Self.addFile(db, id: "folder", path: "nested")
                try Self.addFile(db, id: "deeper", path: "nested/deeper", parent: "nested")
                try Self.addFile(db, id: "direct", path: "a.txt", key: direct)
                try Self.metadata(db, book: direct, field: "author", value: "\"Direct author\"")
                _ = try ReadingPositionRows.recordPosition(
                    db, book: direct, offset: 3, hint: nil,
                    file: nil, device: "fixture", now: 10, token: "direct")
                try Self.chapterZero(db, key: direct, title: "Synthetic correction")
                for (n, digit) in Array("bcdef").enumerated() {
                    let ordinal = n + 1
                    let key = String(repeating: String(digit), count: 64)
                    let path = "nested/deeper/\(ordinal).txt"
                    try Self.addFile(db, id: "child-\(ordinal)", path: path, parent: "nested/deeper", key: key)
                    let author = ordinal == 2 ? "Unselected" : path
                    try Self.metadata(db, book: key, field: "author", value: UserSyncJSON.encode(author))
                    // These clocks define the frozen published order: 20,5,4,3; 2 loses.
                    _ = try ReadingPositionRows.recordPosition(
                        db, book: key, offset: 3, hint: nil,
                        file: nil, device: "fixture", now: ordinal == 1 ? 20 : Int64(ordinal), token: "child-\(ordinal)")
                }
            }
            let entries = try index.folderEntries(Self.location, sort: .reading)
            XCTAssertEqual(entries.map(\.id), ["folder", "direct"])
            XCTAssertEqual(entries.map(\.lastRead), [20, 10])
            let folder = try XCTUnwrap(entries.first?.folderRow)
            XCTAssertEqual(folder.childBookCount, 5)
            XCTAssertEqual(folder.coverPreviews.map(\.fileId), ["child-1", "child-5", "child-4", "child-3"])
            XCTAssertEqual(folder.coverPreviews.compactMap(\.author), [1, 5, 4, 3].map { "nested/deeper/\($0).txt" })
            XCTAssertEqual(entries.last?.displayMetadata?.author, "Direct author")
            XCTAssertNil(entries.last?.metadata)
            XCTAssertEqual(entries.last?.positionUtf8, 3)
            XCTAssertEqual(entries.last?.chapterTitle, "Synthetic correction")
        }
    }

    func testFixedDirectoryKeepsWholeMetadataWinnerAcrossStores() throws {
        try withFolder { index in
            let masked = String(repeating: "a", count: 64), isolated = String(repeating: "b", count: 64)
            let digest = String(repeating: "c", count: 64)
            let cover = BookCoverAsset(id: "formal-cover", sha256: digest, extension: "jpg", width: 10, height: 12)
            try index.session.writeUsers(index.lease) { db in
                try db.execute(sql: "INSERT INTO usr.cover_asset VALUES('asset',?,X'1234',?,'available')", arguments: [cover.id, digest])
                for (id, key) in [("masked", masked), ("isolated", isolated)] {
                    try Self.addFile(db, id: id, path: id + ".txt", key: key)
                    try Self.metadata(db, book: key, field: "author", value: "\"Formal\"")
                    try db.execute(
                        sql: """
                            INSERT INTO usr.cover_candidate VALUES(0,?,1,?,?,'fixture',6,'cover',0,'asset',?,'jpg',10,12)
                            """, arguments: ["cover-" + id, key, "metadata/" + key + "/cover", digest])
                }
                try db.execute(
                    sql: """
                        INSERT INTO usr.metadata_text_candidate VALUES(1,'pending-synopsis',1,?,?,'synopsis','fixture',7,'pending','Pending synopsis only')
                        """, arguments: [masked, "metadata/" + masked + "/synopsis"])
                try db.execute(
                    sql: """
                        INSERT INTO usr.quarantined_record(partition,source,source_id,source_type,record_id,book_key,logical_key,
                            raw_format,raw_bytes,digest,reason,completeness)
                        VALUES(1,'fixture','pending','metadata_text_candidate','future',?,?,'fixture',X'00','opaque','future','complete')
                        """, arguments: [isolated, "metadata/" + isolated + "/synopsis"])
                for key in [masked, isolated] { try CurrentUserRows.settleMetadata(db, book: key) }
            }
            let before = try index.folderEntries(Self.location, sort: .reading)
            XCTAssertEqual(before.first { $0.id == "masked" }?.displayMetadata?.author, "")
            XCTAssertNil(before.first { $0.id == "masked" }?.displayMetadata?.cover)
            XCTAssertEqual(
                before.first { $0.id == "isolated" }?.displayMetadata?.cover, cover,
                "An isolated field does not create a pending object")
            XCTAssertTrue(before.allSatisfy { $0.metadata == nil })
            try index.session.writeUsers(index.lease) { db in
                try Self.metadata(db, book: isolated, field: "synopsis", value: "\"Unrelated synopsis\"", now: 8)
            }
            XCTAssertEqual(try index.folderEntries(Self.location, sort: .reading), before)
            try index.session.writeUsers(index.lease) { db in
                try Self.metadata(db, book: isolated, field: "author", value: "\"New author\"", now: 9)
            }
            let refreshed = try index.folderEntries(Self.location, sort: .reading)
            XCTAssertEqual(refreshed.first { $0.id == "isolated" }?.displayMetadata?.author, "New author")
        }
    }

    func testFixedDirectoryUsesManualChapterZeroOnlyWithEffectivePosition() throws {
        try withFolder { index in
            let key = String(repeating: "a", count: 64)
            try index.session.writeUsers(index.lease) { db in
                try Self.addFile(db, id: "direct", path: "a.txt", key: key)
                try ReadingPositionRows.recordOpened(db, book: key, openedAt: 450, file: nil, device: "fixture", now: 450, token: "opened")
                try Self.chapterZero(db, key: key, title: "Manual zero")
            }
            func card() throws -> LibraryEntry {
                try XCTUnwrap(index.folderEntries(Self.location, sort: .reading).first)
            }
            let unread = try card()
            XCTAssertEqual(unread.lastRead, 0, "Opened does not rank a directory")
            XCTAssertNil(unread.chapterTitle, "Absent position does not match a manual chapter at 0")
            try index.session.writeUsers(index.lease) { db in
                _ = try ReadingPositionRows.recordPosition(
                    db, book: key, offset: 0, hint: nil,
                    file: nil, device: "fixture", now: 451, token: "at-zero")
            }
            let atZero = try card()
            XCTAssertEqual(atZero.positionUtf8, 0)
            XCTAssertEqual(atZero.lastRead, 451)
            XCTAssertEqual(atZero.chapterTitle, "Manual zero", "An explicit zero position is valid")
            try index.session.writeUsers(index.lease) { db in
                try db.execute(
                    sql: """
                        INSERT INTO usr.quarantined_record(partition,source,source_id,source_type,record_id,book_key,logical_key,
                            raw_format,raw_bytes,digest,reason,completeness)
                        VALUES(0,'fixture','formal','position_candidate','future',?,?,'fixture',X'00','opaque','future','complete')
                        """, arguments: [key, "position/" + key])
                try ReadingPositionRows.settleCurrent(db, book: key)
            }
            XCTAssertNil(try card().chapterTitle, "An isolated position also supplies no chapter anchor")
        }
    }

    func testFixedCatalogueKeepsPhysicalCopiesAndPublishedTagGroups() throws {
        try withFolder { index in
            let tagged = String(repeating: "a", count: 64), masked = String(repeating: "b", count: 64)
            try index.session.writeUsers(index.lease) { db in
                try Self.addFile(db, id: "file-2", path: "Novel 2.txt", key: tagged, name: "Novel 2.txt")
                try Self.addFile(db, id: "file-3", path: "Novel 3.txt", key: masked, name: "Novel 3.txt")
                try Self.addFile(db, id: "sub", path: "sub")
                try db.execute(
                    sql: """
                        INSERT INTO main.library_files(id,shelf_id,relative_path,parent_path,name,directory,size,modified,needs_download,book_id)
                        VALUES('file-10','builtin','sub/Novel 10.txt','sub','Novel 10.txt',0,13,0,0,'body-file-2'),
                              ('unindexed','builtin','Unknown.txt','','Unknown.txt',0,10,0,0,NULL)
                        """)
                try Self.metadata(db, book: tagged, field: "tag-1", value: "\"Group 10\"")
                try Self.metadata(db, book: tagged, field: "tag-2", value: "\"Group 2\"")
                try Self.metadata(db, book: masked, field: "tag-1", value: "\"Masked group\"")
                try Self.metadata(db, book: masked, field: "author", value: "\"Formal author\"")
                try db.execute(
                    sql: """
                        INSERT INTO usr.metadata_text_candidate
                        VALUES(1,'pending-catalogue-synopsis',1,?,?,'synopsis','fixture',7,'pending','Pending synopsis only')
                        """, arguments: [masked, "metadata/" + masked + "/synopsis"])
                try CurrentUserRows.settleMetadata(db, book: masked)
            }
            let named = try index.catalogue(Self.location.shelfID, grouping: .name)
            XCTAssertEqual(named.entries.map(\.id), ["file-2", "file-3", "file-10", "unindexed"])
            XCTAssertNil(named.entries.first?.displayMetadata, "Only tag fields exist; name grouping has no tag read")
            XCTAssertNil(named.groups)
            let traces = try index.session.readUsers(index.lease) { db -> [String] in
                var statements: [String] = []
                db.trace { statements.append($0.description) }
                defer { db.trace() }
                _ = try CatalogueRead.fetch(db, scope: index.lease.scope, shelfID: Self.location.shelfID, grouping: .name)
                return statements
            }
            XCTAssertTrue(traces.contains { $0.contains("library_files") })
            XCTAssertFalse(traces.contains { $0.contains("tag_candidate") || $0.contains("tag_current") })
            let grouped = try index.catalogue(Self.location.shelfID, grouping: .tags)
            let groups = try XCTUnwrap(grouped.groups).shelfTagGroups
            XCTAssertEqual(groups.map(\.kind), [.tag, .tag, .untagged, .unindexed])
            XCTAssertEqual(groups.map(\.tag), ["Group 2", "Group 10", "", ""])
            XCTAssertEqual(groups.map(\.fileIDs), [["file-2", "file-10"], ["file-2", "file-10"], ["file-3"], ["unindexed"]])
            XCTAssertEqual(grouped.entries.map(\.id), named.entries.map(\.id))
            XCTAssertEqual(grouped.entries.first?.displayMetadata?.author, "", "Readable tag-only metadata has published defaults")
            XCTAssertEqual(
                grouped.entries.first { $0.id == "file-3" }?.displayMetadata?.author, "",
                "Pending synopsis suppresses both the formal author and formal tag")
            XCTAssertTrue(grouped.entries.allSatisfy { $0.metadata == nil })
        }
    }

    func testFixedBookInformationKeepsPublishedSourceOrderAndPartialIdentity() throws {
        try withFolder { index in
            let sha = String(repeating: "a", count: 64), indexed = String(repeating: "b", count: 64)
            let raw = String(repeating: "c", count: 64)
            let target = BookTarget.record(key: .formal(sha256: sha))
            try index.session.writeUsers(index.lease) { db in
                try Self.addFile(db, id: "direct", path: "a.txt", key: sha, name: "a.txt")
                try db.execute(
                    sql: """
                        INSERT INTO main.library_files(id,shelf_id,relative_path,parent_path,name,directory,size,modified,needs_download,book_id)
                        VALUES('copy','builtin','z-copy.txt','','z-copy.txt',0,13,100,1,'body-direct'),
                              ('relinked','builtin','indexed.txt','','indexed.txt',0,13,200,0,'body-direct'),
                              ('loose','builtin','loose.txt','','loose.txt',0,12,0,0,NULL)
                        """)
                try db.execute(sql: "INSERT INTO main.source_identities VALUES(?,'auto',?,'utf-8',42,40)", arguments: [raw, indexed])
                try db.execute(sql: "INSERT INTO main.library_identities VALUES('relinked',?,'auto',13,200)", arguments: [raw])
                try Self.metadata(db, book: sha, field: "synopsis", value: "\"Full details\"")
                try Self.metadata(db, book: indexed, field: "author", value: "\"Index author\"")
                try Self.chapterZero(db, key: sha, title: "Manual heading", level: 1)
            }
            let unread = try index.bookInformation(target, includeRecordSource: true).resolved()
            XCTAssertEqual(unread.0?.id, "copy", "Unread copies sort by modified time; a mismatched cached body is excluded")
            XCTAssertEqual(unread.0?.needsDownload, true)
            XCTAssertEqual(try unread.1.requireIdentified().metadata.status, .unread)
            try index.session.writeUsers(index.lease) { db in
                _ = try ReadingPositionRows.recordPosition(
                    db, book: sha, offset: 3, hint: nil,
                    file: "copy", device: "fixture", now: 20, token: "read")
            }
            let read = try index.bookInformation(target, includeRecordSource: true).resolved()
            XCTAssertEqual(read.0?.id, "direct", "Copies share reading time; natural order wins over preference")
            XCTAssertEqual(read.0?.positionUtf8, 3)
            XCTAssertEqual(read.0?.byteCount, 13)
            XCTAssertNil(read.0?.metadata)
            XCTAssertNil(read.0?.chapterTitle)
            let details = try read.1.requireIdentified()
            XCTAssertEqual(details.metadata.synopsis, "Full details")
            XCTAssertEqual(details.metadata.status, .reading)
            XCTAssertEqual(details.body?.wordCount, 11)
            XCTAssertEqual(details.body?.chapterCount, 1)
            XCTAssertEqual(details.body?.currentChapter, "Manual heading")
            let explicit = try index.bookInformation(target, fileID: "copy", includeRecordSource: true).resolved()
            XCTAssertEqual(explicit.0?.id, "copy")
            XCTAssertEqual(explicit.0?.preferred, true)
            XCTAssertNil(try index.bookInformation(target).resolved().0, "Reader-origin detail does not choose a copy")
            let relinked = try index.bookInformation(.file(fileId: "relinked"), fileID: "relinked").resolved()
            let indexedDetails = try relinked.1.requireIdentified()
            XCTAssertNil(indexedDetails.body)
            XCTAssertEqual(indexedDetails.metadata.sha, indexed)
            XCTAssertEqual(indexedDetails.metadata.author, "Index author")
            XCTAssertEqual(relinked.0?.byteCount, 42)
            let loose = try index.bookInformation(.file(fileId: "loose"), fileID: "loose").resolved()
            XCTAssertEqual(loose.0?.id, "loose")
            guard case .unidentified(let id) = loose.1 else { return XCTFail("A real unindexed file retains its action envelope") }
            XCTAssertEqual(id, "loose")
            assertMissingDetails(try index.bookInformation(.file(fileId: "vanished")).resolved().1)
            XCTAssertThrowsError(try index.bookInformation(target, fileID: "vanished").resolved()) { error in
                guard case DataError.notFound = error else { return XCTFail("Missing explicit source: \(error)") }
            }
        }
    }

    func testFixedBookInformationKeepsChosenMetadataAndFormalBarrier() throws {
        try withFolder { index in
            let sha = String(repeating: "a", count: 64)
            let target = BookTarget.cached(bookId: "body-direct")
            try index.session.writeUsers(index.lease) { db in
                try Self.addFile(db, id: "direct", path: "a.txt", key: sha)
                try Self.metadata(db, book: sha, field: "author", value: "\"Formal author\"")
                try Self.metadata(db, book: sha, field: "tag-1", value: "\"Formal tag\"")
                try db.execute(
                    sql: """
                        INSERT INTO usr.metadata_text_candidate
                        VALUES(1,'detail-pending-synopsis',1,?,?,'synopsis','fixture',7,'pending','Pending synopsis')
                        """, arguments: [sha, "metadata/" + sha + "/synopsis"])
                try CurrentUserRows.settleMetadata(db, book: sha)
            }
            let shown = try index.bookInformation(target).resolved().1.requireIdentified()
            XCTAssertEqual(shown.metadata.synopsis, "Pending synopsis")
            XCTAssertEqual(shown.metadata.author, "")
            XCTAssertTrue(shown.metadata.tags.isEmpty)
            try index.session.writeUsers(index.lease) { db in
                try db.execute(
                    sql: """
                        INSERT INTO usr.quarantined_record(partition,source,source_id,source_type,record_id,book_key,logical_key,
                            raw_format,raw_bytes,digest,reason,completeness)
                        VALUES(0,'fixture','formal','metadata_text_candidate','future',?,?,'fixture',X'00','opaque','future','complete')
                        """, arguments: [sha, "metadata/" + sha + "/author"])
                try CurrentUserRows.settleMetadata(db, book: sha)
            }
            let barrier = try index.bookInformation(target)
            guard case .incompatibleMetadata = barrier else { return XCTFail("Formal isolation also blocks a readable pending object") }
            XCTAssertThrowsError(try barrier.resolved()) { XCTAssertTrue($0 is UserSyncCompatibilityError) }
            try index.session.writeUsers(index.lease) { db in
                try db.execute(sql: "DELETE FROM usr.quarantined_record WHERE record_id='future'")
                try CurrentUserRows.settleMetadata(db, book: sha)
            }
            XCTAssertEqual(try index.bookInformation(target).resolved().1.requireIdentified().metadata.synopsis, "Pending synopsis")
        }
    }

    func testScopedSortUsesFileFactsAndKnownZeroProgressBeforeUnknown() throws {
        try withFolder { index in
            let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64)
            try index.session.writeUsers(index.lease) { db in
                try Self.addFile(db, id: "root", path: "set")
                try Self.addFile(db, id: "a", path: "set/one.txt", parent: "set", key: a, name: "one.txt")
                try Self.addFile(db, id: "b", path: "set/sub/one.txt", parent: "set/sub", key: b, name: "one.txt")
                try Self.addFile(db, id: "other", path: "set2/one.txt", parent: "set2", name: "one.txt")
                try Self.addFile(db, id: "unknown", path: "set/x.txt", parent: "set", name: "x.txt")
                try db.execute(
                    sql: """
                        UPDATE main.library_files SET directory=0 WHERE id IN ('other','unknown');
                        UPDATE main.library_files SET size=30,modified=2 WHERE id='a';
                        UPDATE main.library_files SET size=20,modified=6 WHERE id='b';
                        """)
                _ = try ReadingPositionRows.recordPosition(
                    db, book: a, offset: 0, hint: nil, file: nil, device: "fixture", now: 10, token: "zero")
                _ = try ReadingPositionRows.recordPosition(
                    db, book: b, offset: 4, hint: nil, file: nil, device: "fixture", now: 20, token: "some")
            }
            func ids(_ field: BookSearchSortField, _ descending: Bool) throws -> [String] {
                let configuration = BookSearchConfiguration(sorts: [.init(field: field, descending: descending)])
                return try index.searchCatalogue(
                    .shelf(shelfId: "builtin", parentPath: "set", recursive: true),
                    spec: .init(profile: .library, configuration: configuration)
                ).entries.map(\.id)
            }
            XCTAssertEqual(try ids(.progress, false), ["a", "b", "unknown"])
            XCTAssertEqual(try ids(.progress, true), ["b", "a", "unknown"])
            XCTAssertEqual(try ids(.modified, true), ["b", "a", "unknown"])
            XCTAssertEqual(try ids(.size, true), ["a", "b", "unknown"])
            XCTAssertEqual(try ids(.size, false), ["b", "a", "unknown"])
        }
    }

    func testFixedSearchPreservesCopyRankingUnknownsAndAIBarrier() throws {
        try withFolder { index in
            let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64)
            try index.session.writeUsers(index.lease) { db in
                try Self.addFile(db, id: "root", path: "fixture", name: "Fixture")
                try Self.addFile(db, id: "nested", path: "fixture/sub", parent: "fixture", name: "Fixture Sub")
                try Self.addFile(db, id: "a", path: "fiction.txt", key: a, name: "Fixture 2.txt")
                try Self.addFile(db, id: "b", path: "fixture/sub/b.txt", parent: "fixture/sub", key: b, name: "远航.txt")
                try Self.addFile(db, id: "a-copy", path: "fixture/sub/a.txt", parent: "fixture/sub", name: "Fixture 10.txt")
                try Self.addFile(db, id: "unidentified", path: "unidentified.txt", name: "Fixture 1.txt")
                try db.execute(
                    sql: """
                        UPDATE main.library_files SET directory=0,book_id='body-a' WHERE id='a-copy';
                        UPDATE main.library_files SET directory=0 WHERE id='unidentified'
                        """)
                try Self.metadata(db, book: a, field: "author", value: "\"Synthetic Writer\"")
                try Self.metadata(db, book: a, field: "tag-1", value: "\"Group 2\"")
                try Self.metadata(db, book: a, field: "tag-2", value: "\"Group 10\"")
                try Self.metadata(db, book: b, field: "synopsis", value: "\"Unique synopsis token\"")
                try Self.metadata(db, book: b, field: "tag-1", value: "\"Group 2\"")
                _ = try ReadingPositionRows.recordPosition(
                    db, book: a, offset: 3, hint: nil,
                    file: nil, device: "fixture", now: 10, token: "read")
                // A restored legacy position can have a nonzero offset and a zero clock.
                try ReadingPositionRows.mergeBackup(
                    db, book: b,
                    incoming: .init(
                        value: .init(content_key: b, offset: 4, source_hint: nil), updated: 0, token: "legacy", device: "fixture"))
            }
            let filtered = BookSearchConfiguration(
                root: .init(
                    kind: .group(
                        .all,
                        [
                            .init(kind: .rule(.status([.reading]))),
                            .init(kind: .rule(.tag(.all, [.text("Group 10")]))),
                            .init(kind: .rule(.author(["Synthetic Writer"]))),
                        ])), sorts: [.init(field: .author)])
            let results = try index.searchCatalogue(.all, spec: .init(profile: .library, query: "fixture", configuration: filtered))
            XCTAssertEqual(results.entries.map(\.id), ["a", "a-copy"])
            XCTAssertEqual(results.unknownCount, 1)
            XCTAssertTrue(results.entries.allSatisfy { $0.metadata == nil && $0.displayMetadata?.author == "Synthetic Writer" })
            let authorHits = try index.searchCatalogue(.all, spec: .init(profile: .library, query: "writer"))
            XCTAssertEqual(authorHits.entries.map(\.id), ["a", "a-copy"])
            let author = "Synthetic Writer"
            XCTAssertEqual(
                authorHits.matches,
                [
                    "a": .author(author, author.range(of: "Writer")), "a-copy": .author(author, author.range(of: "Writer")),
                ])
            let folders = try index.searchCatalogue(.all, spec: .init(profile: .library, query: "fixture")).entries.filter(\.directory)
            XCTAssertEqual(folders.map(\.id), ["root", "nested"])
            XCTAssertEqual(folders.compactMap { $0.folderRow?.childBookCount }, [2, 2])
            XCTAssertEqual(folders.map { $0.folderRow?.coverPreviews.count }, [2, 2])
            XCTAssertEqual(try index.searchCatalogue(.all, spec: .init(profile: .library, query: "yuanhang")).entries.map(\.id), ["b"])
            let unread = try index.searchCatalogue(.all, spec: .init(profile: .library, query: "yuanhang", status: "unread"))
            XCTAssertEqual(unread.entries.map(\.id), ["b"])
            XCTAssertTrue(
                try index.searchCatalogue(.all, spec: .init(profile: .library, query: "yuanhang", status: "reading")).entries.isEmpty)
            XCTAssertTrue(try index.searchCatalogue(.all, spec: .init(profile: .library, query: "synopsis token")).entries.isEmpty)
            let ai = LibraryQueryRules.SearchSpec(profile: .ai, query: "synopsis token")
            let hits = try index.searchCatalogue(.all, spec: ai).entries
            XCTAssertEqual(hits.map(\.id), ["b"])
            XCTAssertEqual(hits.first?.metadata?.synopsis, "Unique synopsis token")
            XCTAssertEqual(hits.first?.positionUtf8, 4, "The position itself remains usable")
            XCTAssertEqual(hits.first?.metadata?.status, .unread)
            let root = try index.aiCatalogue(
                .shelf(shelfId: "builtin", parentPath: "", recursive: false),
                folder: .init(shelfID: "builtin"), sort: .name)
            XCTAssertEqual(root.map(\.id), ["root", "unidentified", "a"])
            XCTAssertEqual(root.last?.metadata?.author, "Synthetic Writer")
            let picker = try index.aiCatalogue(.shelf(shelfId: "builtin", parentPath: "", recursive: true), folder: nil, sort: .name)
            XCTAssertEqual(picker.map(\.id), ["unidentified", "a", "a-copy", "b"])
            let options = try index.session.readUsers(index.lease) { db in
                try LibrarySearchRead.options(db, scope: index.lease.scope, shelfID: "builtin")
            }
            XCTAssertEqual(options.authors, ["Synthetic Writer"])
            XCTAssertEqual(options.tags.map(\.name), ["Group 10", "Group 2"])
            XCTAssertEqual(options.tags.map(\.bookCount), [1, 2])

            try index.session.writeUsers(index.lease) { db in
                try db.execute(
                    sql: """
                        INSERT INTO usr.quarantined_record(partition,source,source_id,source_type,record_id,book_key,logical_key,
                          raw_format,raw_bytes,digest,reason,completeness)
                        VALUES(0,'fixture','formal','metadata_text_candidate','future',?,?,'fixture',X'00','opaque','future','complete')
                        """, arguments: [b, "metadata/\(b)/synopsis"])
                try CurrentUserRows.settleMetadata(db, book: b)
            }
            XCTAssertThrowsError(try index.searchCatalogue(.all, spec: ai)) { XCTAssertTrue($0 is UserSyncCompatibilityError) }
            XCTAssertEqual(try index.searchCatalogue(.all, spec: .init(profile: .library, query: "yuanhang")).entries.map(\.id), ["b"])
            try index.session.readUsers(index.lease) { db in
                try LibrarySearchRead.requireAIReadable(
                    db, scope: index.lease.scope,
                    catalogue: .shelf(shelfId: "builtin", parentPath: "", recursive: false))
            }
        }
    }

    @MainActor func testSearchAndOptionsObserveAnAttachedMetadataCommit() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SearchTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let index = try prepareFolder(at: root)
        defer { try? index.session.close() }
        // Observe through the production data session. No main table commit
        // accompanies the author edit, and no manual invalidation is sent.
        let book = String(repeating: "a", count: 64)
        try index.session.writeUsers(index.lease) { try Self.addFile($0, id: "a", path: "a.txt", key: book) }
        let spec = LibraryQueryRules.SearchSpec(profile: .library, query: "Fresh Writer")
        let searchReady = expectation(description: "Search observation registered")
        let optionsReady = expectation(description: "Initial filter options")
        let searchChanged = expectation(description: "Attached write refreshes search")
        let optionsChanged = expectation(description: "Attached write refreshes filter options")
        let invalidations = try index.searchInvalidations(spec)
        let options = try index.metadataOptionsUpdates(shelfID: "builtin")
        let searchTask = Task {
            var changes = invalidations.makeAsyncIterator()
            guard try await changes.next() != nil else { return }
            XCTAssertTrue(try index.searchCatalogue(.all, spec: spec).entries.isEmpty)
            searchReady.fulfill()
            guard try await changes.next() != nil else { return }
            XCTAssertEqual(try index.searchCatalogue(.all, spec: spec).entries.map(\.id), ["a"])
            searchChanged.fulfill()
        }
        let optionsTask = Task {
            var changes = options.makeAsyncIterator()
            guard let first = try await changes.next() else { return }
            XCTAssertTrue(first.authors.isEmpty)
            optionsReady.fulfill()
            guard let updated = try await changes.next() else { return }
            XCTAssertEqual(updated.authors, ["Fresh Writer"])
            optionsChanged.fulfill()
        }
        defer {
            searchTask.cancel()
            optionsTask.cancel()
        }
        await fulfillment(of: [searchReady, optionsReady], timeout: 2)
        try index.session.writeUsers(index.lease) { try Self.metadata($0, book: book, field: "author", value: "\"Fresh Writer\"") }
        await fulfillment(of: [searchChanged, optionsChanged], timeout: 2)
    }

    func testSystemCatalogueAndPointSourcesShareThePreferredCopy() throws {
        try withFolder { index in
            let sha = String(repeating: "a", count: 64), scope = index.lease.scope
            try index.session.writeUsers(index.lease) { db in
                try Self.addFile(db, id: "a", path: "a.txt", key: sha, name: "Fixture 2.txt")
                try Self.addFile(db, id: "z", path: "z.txt", name: "Fixture 10.txt")
                try Self.addFile(db, id: "unidentified", path: "unidentified.txt")
                try db.execute(
                    sql: """
                        INSERT INTO main.library_shelves VALUES('other','Other',X'','local',0,'not-connected');
                        UPDATE main.library_files SET directory=0 WHERE id='unidentified';
                        UPDATE main.library_files SET directory=0,book_id='body-a',shelf_id='other',needs_download=1 WHERE id='z';
                        """)
                _ = try ReadingPositionRows.recordPosition(
                    db, book: sha, offset: 3, hint: nil, file: "z",
                    device: "fixture", now: 10, token: "position")
                try Self.metadata(db, book: sha, field: "author", value: "\"Author\"")
                try Self.metadata(db, book: sha, field: "tag-1", value: "\"Tag\"")
                try Self.chapterZero(db, key: sha, title: "Changed chapter")
            }
            let input = try index.session.readUsers(index.lease) { try SystemReadingRead.catalogue($0, scope: scope) }
            let cards = SystemReadingRead.project(input).systemBookCatalogue
            XCTAssertEqual(cards.count, 1)
            let first = try XCTUnwrap(cards.first)
            XCTAssertEqual(first.title, "Fixture 10")
            XCTAssertEqual(first.tags, ["Tag"])
            XCTAssertEqual(first.author, "Author")
            XCTAssertEqual(first.sourceShelfIDs, ["builtin", "other"])
            XCTAssertEqual(first.sourceCount, 2)
            XCTAssertEqual(first.recentRank, 0)
            XCTAssertEqual(first.chapterTitle, "Changed chapter")
            XCTAssertEqual(try XCTUnwrap(first.percentage), 3.0 / 13 * 100, accuracy: 0.0001)
            XCTAssertFalse(first.reconnectRequired, "At least one copy is connected")
            XCTAssertTrue(first.needsDownload, "The representative copy keeps its own state")
            let sources = try index.session.readUsers(index.lease) { try SystemReadingRead.sources($0, scope: scope, sha: sha) }
            XCTAssertEqual(sources.map { $0.entry.id }, ["z", "a"])
            XCTAssertEqual(sources.map(\.reconnect), [true, false])
        }
    }

    func testManualChapterAndCoverageShareStoredScalarCoordinates() throws {
        try withFolder { index in
            let sha = String(repeating: "a", count: 64)
            let texts = ["1234567\n", "甲 \n \u{00a0}e", "\u{0301}🦉\u{3000}\n尾"]
            let titleOffset = UInt64(texts[0].utf8.count + "甲 \n".utf8.count)
            let textLength = UInt64(texts.joined().utf8.count)
            let tailOffset = textLength - UInt64("尾".utf8.count)
            try index.session.writeUsers(index.lease) { db in
                try Self.addFile(db, id: "scalars", path: "scalars.txt", key: sha)
                try db.execute(sql: "DELETE FROM main.chunks WHERE book_id='body-scalars'")
                try db.execute(
                    sql: """
                        UPDATE main.books SET byte_count=?,chunk_count=?,projection_end=? WHERE id='body-scalars'
                        """, arguments: [textLength, texts.count, textLength])
                let counts = [0, 7, 9, 12]
                var start = 0
                for (i, text) in texts.enumerated() {
                    let end = start + text.utf8.count
                    try db.execute(
                        sql: "INSERT INTO main.chunks VALUES('body-scalars',?,?,?,?,?,?)",
                        arguments: [i, start, end, text, counts[i], counts[i + 1]])
                    start = end
                }
            }
            try index.session.readUsers(index.lease) { db in
                let body = try IndexedBookBody.fetch(db, id: "body-scalars", scope: index.lease.scope.key)
                let counts = try ReaderChapterRead.chapterCorrectionCounts(db, body: body, offset: titleOffset)
                XCTAssertEqual(counts.start, 8)
                XCTAssertEqual(counts.body, 11)
                let chapter = SourceSpan(startUtf8: counts.body, endUtf8: 12)
                let partial = try ChapterCoverageRead.chunks(
                    db, body: body,
                    ranges: [.init(startUtf8: titleOffset, endUtf8: tailOffset + 1)])
                XCTAssertEqual(try chapterCoverageCounts(chunks: partial, chapters: [chapter]), [0])
                let complete = try ChapterCoverageRead.chunks(
                    db, body: body,
                    ranges: [.init(startUtf8: titleOffset, endUtf8: textLength)])
                XCTAssertEqual(try chapterCoverageCounts(chunks: complete, chapters: [chapter]), [1])
            }
            let location = try index.readerLocation(
                "body-scalars",
                percentage: Double(tailOffset + 1) / Double(textLength) * 100)
            XCTAssertEqual(location.offsetUtf8, tailOffset, "Jump aligns to the start of a UTF-8 scalar")
        }
    }

    func testSystemCommitStampsRespectTheTwoPublicationDomains() throws {
        try withFolder { index in
            let sha = String(repeating: "a", count: 64)
            try index.session.writeUsers(index.lease) { try Self.addFile($0, id: "x", path: "x.txt", key: sha) }
            let books = try SystemReadingRead.changes(index, statistics: false)
            let stats = try SystemReadingRead.changes(index, statistics: true)
            defer { withExtendedLifetime((books.events, stats.events)) {} }
            try index.session.writeUsers(index.lease) { db in
                try db.execute(
                    sql: "INSERT INTO usr.reading_day VALUES(?,1,?,1,1000,1100,1100)",
                    arguments: [sha, DataIdentity.unsigned(100)])
            }
            XCTAssertEqual(books.commits.value, 0)
            XCTAssertEqual(stats.commits.value, 1)
            try index.session.writeUsers(index.lease) { try Self.metadata($0, book: sha, field: "author", value: "\"Updated\"") }
            XCTAssertEqual(books.commits.value, 1)
            XCTAssertEqual(stats.commits.value, 1)
            XCTAssertThrowsError(
                try index.session.writeUsers(index.lease) { db in
                    try db.execute(sql: "DELETE FROM usr.reading_day")
                    throw ReaderError.InvalidSettings
                })
            XCTAssertEqual(stats.commits.value, 1, "Rollback is not publication input")
        }
    }

    @MainActor func testPublicationReadDoesNotHoldLifecycleLockForOpening() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SystemReader-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let index = try prepareFolder(at: root)
        defer { try? index.session.close() }
        let sha = String(repeating: "a", count: 64), scope = index.lease.scope
        try index.session.writeUsers(index.lease) { try Self.addFile($0, id: "x", path: "x.txt", key: sha) }
        let entered = expectation(description: "Publication holds its own read transaction")
        let opened = expectation(description: "Target lookup returns ahead of publisher")
        let release = DispatchSemaphore(value: 0)
        let publication = Task.detached {
            try await index.session.readUsersForPublication(index.lease) { db in
                _ = try Int.fetchOne(db, sql: "SELECT count(*) FROM usr.reading_current")
                entered.fulfill()
                guard release.wait(timeout: .now() + 5) == .success else { throw ReaderError.InvalidSettings }
            }
        }
        await fulfillment(of: [entered], timeout: 2)
        let pointRead = Task.detached {
            let result = try index.session.readUsers(index.lease) { try SystemReadingRead.sources($0, scope: scope, sha: sha) }
            XCTAssertEqual(result.first?.entry.id, "x")
            opened.fulfill()
        }
        await fulfillment(of: [opened], timeout: 2)
        release.signal()
        try await pointRead.value
        try await publication.value
    }
}
