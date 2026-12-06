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

class LibraryFixedQueryAdapterFixture: XCTestCase {
    static let location = LibraryLocation(shelfID: "builtin")

    func prepareFolder(at root: URL) throws -> ReaderIndex {
        let session = try DataSession(layout: .init(applicationSupport: root))
        let lease = try session.activate(.unknown).0
        try session.prepareIndex(root.appending(path: "reader.sqlite3"), token: lease)
        try session.prepareUsers(lease) { nil }
        let index = ReaderIndex(session: session, lease: lease)
        try session.writeIndex(lease) { db in
            try db.execute(sql: "INSERT INTO main.library_shelves VALUES('builtin','Fixture',X'','local',1,NULL)")
        }
        return index
    }

    func withFolder(_ exercise: (ReaderIndex) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "FolderTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let index = try prepareFolder(at: root)
        defer { try? index.session.close() }
        try exercise(index)
    }

    static func addFile(
        _ db: Database, id: String, path: String, parent: String = "", key: String? = nil,
        name: String? = nil
    ) throws {
        // A key gives the file a small, valid completed body but no automatic
        // chapter. The domain writer supplies a manual heading where needed.
        let text = "Chapter\nBody\n"
        let bodyID = key.map { _ in "body-" + id }
        if let key, let bodyID {
            try db.execute(
                sql: """
                    INSERT INTO main.books(id,title,content_sha256,encoding,byte_count,chunk_count,projection_end)
                    VALUES(?, ?, ?, 'utf-8', ?, 1, ?)
                    """, arguments: [bodyID, id, key, text.utf8.count, text.utf8.count])
            try db.execute(
                sql: "INSERT INTO main.chunks VALUES(?,0,0,?,?,0,11)",
                arguments: [bodyID, text.utf8.count, text])
        }
        try db.execute(
            sql: """
                INSERT INTO main.library_files(id,shelf_id,relative_path,parent_path,name,directory,size,modified,needs_download,book_id)
                VALUES(?,'builtin',?,?,?,?,?,0,0,?)
                """, arguments: [id, path, parent, name ?? id, key == nil, key == nil ? 0 : text.utf8.count, bodyID])
    }

    static func chapterZero(_ db: Database, key: String, title: String, level: UInt32 = 0) throws {
        let value = ChapterValue(content_key: key, offset: 0, title: title, level: level, excluded: false)
        try UserValueRows.put(db, key: .init("chapter/\(key)/0"), value: UserSyncJSON.encode(value), device: "fixture", now: 1)
    }

    static func metadata(_ db: Database, book: String, field: String, value: String, now: Int64 = 1) throws {
        try UserValueRows.put(db, key: .init("metadata/\(book)/\(field)"), value: value, device: "fixture", now: now)
    }

    func assertMissingDetails(_ result: BookDetailsResult) {
        guard case .missing = result else { return XCTFail("Expected missing identity") }
    }

}
