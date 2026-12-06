import Foundation
import GRDB
import os

enum AIConversationStoreError: Error {
    case incompatible
    case newerVersion(found: Int, supported: Int)
    case migrationFailed(Error)
}

enum AIConversationDatabase {
    private static let currentVersion = 1
    private static let logger = Logger(subsystem: "dev.moonread.Moonread", category: "AIConversationImport")

    static func open(
        inMemory: Bool, url: URL?, session: String?, defaults: UserDefaults,
        afterImportPage: ((AIConversationLegacyImport.Page) throws -> Void)?
    ) throws -> DatabaseQueue {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        configuration.busyMode = .timeout(5)
        configuration.prepareDatabase { db in
            db.add(
                function: DatabaseFunction("ai_localized_standard_contains", argumentCount: 2, pure: false) { values in
                    guard let text = String.fromDatabaseValue(values[0]), let term = String.fromDatabaseValue(values[1]) else {
                        return false
                    }
                    return text.localizedStandardContains(term)
                })
        }

        let database: DatabaseQueue
        let legacy: URL?
        if inMemory {
            database = try DatabaseQueue(configuration: configuration)
            legacy = nil
        } else {
            let location: URL
            if let url {
                location = url
            } else {
                let directory = URL.applicationSupportDirectory.appending(path: "Moonread", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                location = directory.appending(path: session.map { "ai-ui-\($0).sqlite" } ?? "ai-conversations.sqlite")
            }
            let source = location.deletingPathExtension().appendingPathExtension("store")
            guard source != location else { throw AIConversationStoreError.incompatible }
            legacy = source
            if (try? exists(location)) == true {
                // Closing a writable connection can checkpoint a newer store
                // even when the only statement was reading its user_version.
                var probe = Configuration()
                probe.readonly = true
                probe.busyMode = configuration.busyMode
                do {
                    _ = try DatabaseQueue(path: location.path, configuration: probe).read(readVersion)
                } catch AIConversationStoreError.newerVersion(let found, let supported) {
                    throw AIConversationStoreError.newerVersion(found: found, supported: supported)
                } catch {
                    // A hot rollback journal needs a writable connection.
                    // Let the normal open recover the store or report its error.
                }
            }
            database = try DatabaseQueue(path: location.path, configuration: configuration)
        }

        try database.writeWithoutTransaction { db in
            try prepareSchema(db)
            do {
                try db.inTransaction(.immediate) {
                    guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM import_state WHERE singleton = 1)") == false else {
                        return .commit
                    }
                    let imported: ImportState
                    if let legacy, try exists(legacy) {
                        imported = try AIConversationLegacyImport.copy(
                            from: legacy, into: db,
                            rewriteTools: defaults.integer(forKey: toolNamesKey(legacy)) < AIToolNameMigration.version,
                            afterPage: afterImportPage)
                    } else {
                        imported = ImportState(source: "none")
                    }
                    try imported.save(in: db)
                    return .commit
                }
            } catch {
                throw AIConversationStoreError.migrationFailed(error)
            }
            if legacy != nil { try db.execute(sql: "PRAGMA journal_mode=WAL") }
        }
        if let legacy { cleanup(legacy, defaults: defaults) }
        return database
    }

    private static func prepareSchema(_ db: Database) throws {
        guard try readVersion(db) == 0 else { return }
        if try !isFresh(db) {
            // A concurrent opener may have created the schema after the first version read.
            guard try readVersion(db) == currentVersion else { throw AIConversationStoreError.incompatible }
            return
        }
        // SQLite ignores changes to auto_vacuum inside a transaction on a new database.
        try db.execute(sql: "PRAGMA auto_vacuum=INCREMENTAL")
        try db.inTransaction(.immediate) {
            // An opener on another connection may have initialized it while we waited.
            if try readVersion(db) == 0 {
                guard try isFresh(db) else { throw AIConversationStoreError.incompatible }
                try db.execute(sql: schemaV1)
                try db.execute(sql: "PRAGMA user_version=1")
            }
            return .commit
        }
    }

    private static func readVersion(_ db: Database) throws -> Int {
        let version = try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
        if version > currentVersion { throw AIConversationStoreError.newerVersion(found: version, supported: currentVersion) }
        guard version == 0 || version == currentVersion else { throw AIConversationStoreError.incompatible }
        return version
    }

    private static func isFresh(_ db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT NOT EXISTS(SELECT 1 FROM sqlite_master WHERE name NOT GLOB 'sqlite_*')") == true
    }

    private static func exists(_ url: URL) throws -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            return true
        } catch let error as CocoaError where isMissing(error) {
            return false
        }
    }

    private static func isMissing(_ error: CocoaError) -> Bool {
        error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile
    }

    private static func toolNamesKey(_ legacy: URL) -> String { "Moonread.ai.toolNames." + legacy.lastPathComponent }

    private static func cleanup(_ legacy: URL, defaults: UserDefaults) {
        let directory = legacy.deletingLastPathComponent()
        let name = legacy.lastPathComponent
        let stem = legacy.deletingPathExtension().lastPathComponent
        var clean = true
        for filename in [name, name + "-wal", name + "-shm", name + "-journal", "." + name + "_SUPPORT", "." + stem + "_SUPPORT"] {
            do {
                try FileManager.default.removeItem(at: directory.appending(path: filename))
            } catch let error as CocoaError where isMissing(error) {
                continue
            } catch {
                clean = false
                let info = error as NSError
                logger.error("Legacy AI store cleanup failed: \(info.domain, privacy: .public) / \(info.code, privacy: .public)")
            }
        }
        if clean { defaults.removeObject(forKey: toolNamesKey(legacy)) }
    }

    struct ImportState {
        let source: String
        var conversations = 0
        var heads = 0
        var entries = 0
        var assets = 0
        var skipped = 0

        fileprivate func save(in db: Database) throws {
            try db.execute(
                sql: """
                    INSERT INTO import_state (singleton, source, conversations, heads, entries, assets, skipped, completed)
                    VALUES (1, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [source, conversations, heads, entries, assets, skipped, Date().timeIntervalSinceReferenceDate])
        }
    }

    private static let schemaV1 = """
        CREATE TABLE conversation (
            id TEXT PRIMARY KEY NOT NULL,
            title TEXT NOT NULL,
            updated REAL NOT NULL,
            context BLOB NOT NULL,
            origin BLOB,
            kind BLOB,
            listed INTEGER NOT NULL CHECK (listed IN (0,1)),
            allows_automatic_title INTEGER NOT NULL CHECK (allows_automatic_title IN (0,1))
        );

        CREATE TABLE head (
            conversation_id TEXT PRIMARY KEY NOT NULL REFERENCES conversation(id) ON DELETE CASCADE,
            payload BLOB NOT NULL
        );

        CREATE TABLE entry (
            entry_row INTEGER PRIMARY KEY,
            conversation_id TEXT NOT NULL REFERENCES conversation(id) ON DELETE CASCADE,
            sequence INTEGER NOT NULL,
            payload BLOB NOT NULL,
            search_text TEXT NOT NULL
        );
        CREATE INDEX entry_by_sequence ON entry(conversation_id, sequence);

        CREATE TABLE asset (
            session_id TEXT NOT NULL REFERENCES conversation(id) ON DELETE CASCADE,
            id TEXT NOT NULL,
            mime_type TEXT NOT NULL,
            width INTEGER NOT NULL,
            height INTEGER NOT NULL,
            bytes BLOB NOT NULL,
            PRIMARY KEY (session_id, id)
        );

        CREATE TABLE import_state (
            singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
            source TEXT NOT NULL CHECK (source IN ('none','swiftdata-v1','swiftdata-v2')),
            conversations INTEGER NOT NULL,
            heads INTEGER NOT NULL,
            entries INTEGER NOT NULL,
            assets INTEGER NOT NULL,
            skipped INTEGER NOT NULL,
            completed REAL NOT NULL
        );
        """
}
