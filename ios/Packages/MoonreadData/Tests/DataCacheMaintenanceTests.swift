import Foundation
import GRDB
import MoonreadCoreBindings
import MoonreadDataTypes
import UIKit
import XCTest

@testable import MoonreadData

@MainActor final class CacheManagementTests: XCTestCase {
    func testUserDatabaseMaintenanceReclaimsOnlyTheAttachedUserDatabase() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let index = try makeReaderIndexFixture(at: root)
        defer {
            try? index.session.close()
            try? FileManager.default.removeItem(at: root)
        }
        let payload = Data(repeating: 0x61, count: 262_144)
        let kept = UUID().uuidString, orphan = UUID().uuidString, sha = DataIdentity.sha(payload)
        try index.session.writeUsers(index.lease) { db in
            try UserValueRows.attach(db, id: orphan, sha: sha, bytes: payload)
            try UserValueRows.attach(db, id: kept, sha: sha, bytes: payload)
            let key = try UserValueRows.Key("metadata/\(String(repeating: "a", count: 64))/cover")
            let cover = UserValueRows.Cover(id: kept, sha256: sha, format: "png", width: 8, height: 8)
            try UserValueRows.put(db, key: key, value: UserSyncJSON.encode(cover), device: "fixture", now: 1)
            try db.execute(sql: "CREATE TABLE main.storage_fixture (contents BLOB)")
            try db.execute(sql: "INSERT INTO main.storage_fixture VALUES (?)", arguments: [payload])
            try db.execute(sql: "DELETE FROM main.storage_fixture")
        }
        let mainPages = try index.read { try Int.fetchOne($0, sql: "PRAGMA main.freelist_count") }
        let result = try index.session.organizeUserDatabase(index.lease)
        XCTAssertFalse(result.incomplete)
        XCTAssertEqual(result.coversRemoved, 1)
        XCTAssertGreaterThan(result.bytesRecovered, 0)
        try index.session.readUsers(index.lease) { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "PRAGMA main.freelist_count"), mainPages)
            XCTAssertEqual(try Int.fetchOne(db, sql: "PRAGMA usr.freelist_count"), 0)
            XCTAssertNil(try UserValueRows.coverBytes(db, id: orphan, sha: sha))
            XCTAssertEqual(try UserValueRows.coverBytes(db, id: kept, sha: sha), payload)
        }
    }

    func testUnknownMetadataPackageOwnershipKeepsTheSource() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let index = try makeReaderIndexFixture(at: root)
        defer {
            try? index.session.close()
            try? FileManager.default.removeItem(at: root)
        }
        let packages = root.appending(path: "MetadataImport", directoryHint: .isDirectory)
        let active = UUID(), obsolete = UUID()
        for id in [active, obsolete] {
            let directory = packages.appending(path: id.uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 8).write(to: directory.appending(path: "input.moonread-metadata"))
        }
        let peer = DataLayout(applicationSupport: root, environment: .development).index
        try FileManager.default.createDirectory(at: peer.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            let queue = try DatabaseQueue(path: peer.path)
            try queue.write { db in
                try db.execute(sql: "CREATE TABLE metadata_import_task(task_id TEXT)")
                try db.execute(sql: "INSERT INTO metadata_import_task VALUES (?)", arguments: [active.uuidString])
            }
            try queue.close()
        }
        let review = try index.session.obsoleteMetadataPackages(index.lease, directory: packages)
        XCTAssertEqual(review.retained, 8)
        XCTAssertEqual(review.obsolete.map { $0.url.lastPathComponent }, [obsolete.uuidString])
        let result = try index.session.obsoleteMetadataPackages(index.lease, directory: packages, remove: review.obsolete)
        XCTAssertEqual(result.removed, 8)
        XCTAssertTrue(FileManager.default.fileExists(atPath: packages.appending(path: active.uuidString).path))

        try FileManager.default.removeItem(at: peer)
        try Data("unreadable schema".utf8).write(to: peer)
        let unknown = try index.session.obsoleteMetadataPackages(index.lease, directory: packages)
        XCTAssertTrue(unknown.unverified)
        XCTAssertTrue(unknown.obsolete.isEmpty)
        XCTAssertEqual(unknown.retained, 8)
    }
}
