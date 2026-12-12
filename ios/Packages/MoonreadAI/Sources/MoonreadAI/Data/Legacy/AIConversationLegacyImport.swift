import CoreData
import Foundation
import GRDB
import SwiftData

/// Read-only access to the 1.9–1.11 stores. All new writes belong to the caller's transaction.
enum AIConversationLegacyImport {
    enum Page: Sendable { case conversations, heads, entries, assets }

    static func copy(
        from url: URL, into db: Database, rewriteTools: Bool, afterPage: ((Page) throws -> Void)?
    ) throws -> AIConversationDatabase.ImportState {
        try autoreleasepool {
            let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
                ofType: NSSQLiteStoreType, at: url, options: [NSReadOnlyPersistentStoreOption: true])
            if compatible(AIConversationSchemaV2.self, with: metadata) {
                let schema = Schema(versionedSchema: AIConversationSchemaV2.self)
                return try copy(
                    open(schema, at: url), from: url, into: db, source: "swiftdata-v2", rewriteTools: rewriteTools, afterPage: afterPage,
                    models: (AIConversationRecord.self, AIAgentHeadRecord.self, AIAgentEntryRecord.self, AIAssetRecord.self))
            }
            typealias V1 = AIConversationSchemaV1
            guard compatible(V1.self, with: metadata) else { throw AIConversationStoreError.incompatible }
            // 1.9 opened these models without a VersionedSchema.
            return try copy(
                open(Schema(V1.models), at: url), from: url, into: db, source: "swiftdata-v1", rewriteTools: rewriteTools,
                afterPage: afterPage,
                models: (V1.AIConversationRecord.self, V1.AIAgentHeadRecord.self, V1.AIAgentEntryRecord.self, V1.AIAssetRecord.self))
        }
    }

    private static func compatible(_ schema: any VersionedSchema.Type, with metadata: [String: Any]) -> Bool {
        NSManagedObjectModel.makeManagedObjectModel(for: schema.models)?
            .isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) == true
    }

    private static func open(_ schema: Schema, at url: URL) throws -> ModelContainer {
        let configuration = ModelConfiguration(schema: schema, url: url, allowsSave: false, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private static func copy<Conversation: LegacyConversation, Head: LegacyHead, Entry: LegacyEntry, Asset: LegacyAsset>(
        _ container: ModelContainer, from url: URL, into db: Database, source: String, rewriteTools: Bool,
        afterPage: ((Page) throws -> Void)?, models: (Conversation.Type, Head.Type, Entry.Type, Asset.Type)
    ) throws -> AIConversationDatabase.ImportState {
        var result = AIConversationDatabase.ImportState(source: source)
        let titles = try copyConversations(models.0, from: container, at: url, into: db, result: &result, afterPage: afterPage)
        try pages(models.1, in: container, size: 200) { rows in
            let insert = try db.cachedStatement(
                sql: """
                    INSERT OR IGNORE INTO head (conversation_id, payload)
                    SELECT ?, ? WHERE EXISTS(SELECT 1 FROM conversation WHERE id = ?)
                    """)
            for row in rows {
                let rewritten = rewriteTools ? AIToolNameMigration.rewritten(row.payload, key: "name", under: "pendingCalls") : nil
                try insert.execute(arguments: [row.conversationID, rewritten ?? row.payload, row.conversationID])
                result.heads += db.changesCount
                result.skipped += 1 - db.changesCount
            }
            try afterPage?(.heads)
        }
        try pages(models.2, in: container, size: 100) { rows in
            let insert = try db.cachedStatement(
                sql: """
                    INSERT INTO entry (conversation_id, sequence, payload, search_text)
                    SELECT ?, ?, ?, ? WHERE EXISTS(SELECT 1 FROM conversation WHERE id = ?)
                    """)
            for row in rows {
                let rewritten = rewriteTools ? AIToolNameMigration.rewritten(row.payload) : nil
                try insert.execute(arguments: [
                    row.conversationID, row.sequence, rewritten ?? row.payload, row.searchText, row.conversationID,
                ])
                result.entries += db.changesCount
                result.skipped += 1 - db.changesCount
            }
            try afterPage?(.entries)
        }
        try copyAssets(models.3, from: container, into: db, result: &result, afterPage: afterPage)
        try organizeTitles(titles, in: db)
        return result
    }

    private static func copyConversations<Model: LegacyConversation>(
        _ type: Model.Type, from container: ModelContainer, at url: URL, into db: Database,
        result: inout AIConversationDatabase.ImportState, afterPage: ((Page) throws -> Void)?
    ) throws -> Set<String> {
        var titles: Set<String> = []
        let existing = try db.cachedStatement(sql: "SELECT updated FROM conversation WHERE id = ?")
        let insert = try db.cachedStatement(
            sql: """
                INSERT INTO conversation (id, title, updated, context, origin, kind, listed, allows_automatic_title)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET title = excluded.title, updated = excluded.updated, context = excluded.context,
                    origin = excluded.origin, kind = excluded.kind, listed = excluded.listed,
                    allows_automatic_title = excluded.allows_automatic_title
                WHERE excluded.updated > conversation.updated
                """)
        let expectedCount = try ModelContext(container).fetchCount(FetchDescriptor<Model>())
        var configuration = Configuration()
        configuration.readonly = true
        configuration.busyMode = .timeout(5)
        // iOS 18 can decode a stored SwiftData Date as zero. Read each physical
        // row with its original timestamp, including committed WAL frames.
        try DatabaseQueue(path: url.path, configuration: configuration).read { legacy in
            let entities = try Int64.fetchAll(legacy, sql: "SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'AIConversationRecord'")
            guard entities.count == 1, let entity = entities.first, entity > 0 else {
                throw AIConversationStoreError.incompatible
            }
            let automaticColumn = Model.hasAutomaticTitleColumn ? "ZALLOWSAUTOMATICTITLE" : "NULL"
            let rows = try Row.fetchCursor(
                legacy,
                sql: """
                    SELECT Z_ENT, ZID, ZTITLE, ZUPDATED, ZCONTEXT, ZORIGIN, ZKIND, ZLISTED, \(automaticColumn) AS automatic
                    FROM ZAICONVERSATIONRECORD ORDER BY Z_PK
                    """)
            var count = 0
            while let record = try rows.next() {
                let row = try ConversationRow(record, entity: entity)
                let previous = try Double.fetchOne(existing, arguments: [row.id])
                if previous == nil { result.conversations += 1 } else { result.skipped += 1 }
                try insert.execute(arguments: [
                    row.id, row.title, row.updated, row.context, row.origin, row.kind, row.listed, row.automatic == true,
                ])
                if db.changesCount == 1 {
                    if row.automatic == nil, row.kind == nil { titles.insert(row.id) } else { titles.remove(row.id) }
                }
                count += 1
                if count.isMultiple(of: 200) { try afterPage?(.conversations) }
            }
            guard count == expectedCount else { throw AIConversationStoreError.incompatible }
            if !count.isMultiple(of: 200) { try afterPage?(.conversations) }
        }
        return titles
    }

    private struct ConversationRow {
        let id: String
        let title: String
        let updated: Double
        let context: Data
        let origin: Data?
        let kind: Data?
        let listed: Bool
        let automatic: Bool?

        init(_ row: Row, entity: Int64) throws {
            let storedEntity: DatabaseValue = row["Z_ENT"]
            let storedTime: DatabaseValue = row["ZUPDATED"]
            let seconds: Double? =
                switch storedTime.storage {
                case .double(let value): value
                case .int64(let value): Double(exactly: value)
                default: nil
                }
            guard case .int64(let storedID) = storedEntity.storage, storedID == entity, let seconds, seconds.isFinite else {
                throw AIConversationStoreError.incompatible
            }
            updated = seconds
            do {
                id = try row.decode(forColumn: "ZID")
                title = try row.decode(forColumn: "ZTITLE")
                context = try row.decode(forColumn: "ZCONTEXT")
                origin = try row.decode(forColumn: "ZORIGIN")
                kind = try row.decode(forColumn: "ZKIND")
                listed = try row.decode(forColumn: "ZLISTED")
                automatic = try row.decode(forColumn: "automatic")
            } catch is RowDecodingError {
                throw AIConversationStoreError.incompatible
            }
        }
    }

    private static func copyAssets<Model: LegacyAsset>(
        _ type: Model.Type, from container: ModelContainer, into db: Database,
        result: inout AIConversationDatabase.ImportState, afterPage: ((Page) throws -> Void)?
    ) throws {
        let shouldCopy = try db.cachedStatement(
            sql: """
                SELECT EXISTS(SELECT 1 FROM conversation WHERE id = ?1)
                   AND NOT EXISTS(SELECT 1 FROM asset WHERE session_id = ?1 AND id = ?2)
                """)
        let insert = try db.cachedStatement(
            sql: """
                INSERT INTO asset (session_id, id, mime_type, width, height, bytes) VALUES (?, ?, ?, ?, ?, ?)
                """)
        var fetch = FetchDescriptor<Model>()
        fetch.fetchLimit = 100
        // Supply the concrete key paths from the frozen models so SwiftData can project them.
        fetch.propertiesToFetch = Model.metadataProperties
        var offset = 0
        while true {
            fetch.fetchOffset = offset
            let page = try autoreleasepool {
                let context = ModelContext(container)
                return try context.fetch(fetch).map {
                    (modelID: $0.persistentModelID, owner: $0.sessionID, id: $0.id, mime: $0.mimeType, width: $0.width, height: $0.height)
                }
            }
            guard !page.isEmpty else { return }
            for row in page {
                guard try Bool.fetchOne(shouldCopy, arguments: [row.owner, row.id]) == true else {
                    result.skipped += 1
                    continue
                }
                try autoreleasepool {
                    let context = ModelContext(container)
                    guard let model = context.model(for: row.modelID) as? Model else {
                        throw AIConversationStoreError.incompatible
                    }
                    try insert.execute(arguments: [row.owner, row.id, row.mime, row.width, row.height, model.bytes])
                }
                result.assets += 1
            }
            try afterPage?(.assets)
            if page.count < 100 { return }
            offset += page.count
        }
    }

    private static func pages<Model: PersistentModel>(
        _ type: Model.Type, in container: ModelContainer, size: Int, visit: ([Model]) throws -> Void
    ) throws {
        var fetch = FetchDescriptor<Model>()
        fetch.fetchLimit = size
        var offset = 0
        while true {
            fetch.fetchOffset = offset
            let count = try autoreleasepool {
                let context = ModelContext(container)
                let rows = try context.fetch(fetch)
                if !rows.isEmpty { try visit(rows) }
                return rows.count
            }
            if count < size { return }
            offset += count
        }
    }

    private static func organizeTitles(_ ids: Set<String>, in db: Database) throws {
        let select = try db.cachedStatement(sql: "SELECT title, context FROM conversation WHERE id = ?")
        let update = try db.cachedStatement(sql: "UPDATE conversation SET title = ? WHERE id = ?")
        let decoder = JSONDecoder()
        for (index, id) in ids.sorted().enumerated() {
            guard let row = try Row.fetchOne(select, arguments: [id]) else { continue }
            let replacement: String
            do {
                let context = try decoder.decode(AIContext.self, from: row["context"])
                guard AIConversationTitle.legacyMatchesBook(title: row["title"], context: context) else { continue }
                replacement = AIConversationTitle.temporary(try AIRepository.firstUserEntry(db, id)?.inputText)
            } catch {
                AIPersistedJSON.skipped("AIConversationLegacyImport.organizeTitles", index: index)
                continue
            }
            try update.execute(arguments: [replacement, id])
        }
    }
}

private protocol LegacyConversation: PersistentModel {
    static var hasAutomaticTitleColumn: Bool { get }
}

extension AIConversationSchemaV1.AIConversationRecord: LegacyConversation {
    fileprivate static var hasAutomaticTitleColumn: Bool { false }
}

extension AIConversationRecord: LegacyConversation {
    fileprivate static var hasAutomaticTitleColumn: Bool { true }
}

private protocol LegacyHead: PersistentModel {
    var conversationID: String { get }
    var payload: Data { get }
}

extension AIConversationSchemaV1.AIAgentHeadRecord: LegacyHead {}
extension AIAgentHeadRecord: LegacyHead {}

private protocol LegacyEntry: LegacyHead {
    var sequence: Int { get }
    var searchText: String { get }
}

extension AIConversationSchemaV1.AIAgentEntryRecord: LegacyEntry {}
extension AIAgentEntryRecord: LegacyEntry {}

private protocol LegacyAsset: PersistentModel {
    static var metadataProperties: [PartialKeyPath<Self>] { get }
    var id: String { get }
    var sessionID: String { get }
    var mimeType: String { get }
    var width: Int { get }
    var height: Int { get }
    var bytes: Data { get }
}

extension AIConversationSchemaV1.AIAssetRecord: LegacyAsset {
    fileprivate static var metadataProperties: [PartialKeyPath<AIConversationSchemaV1.AIAssetRecord>] {
        [\.id, \.sessionID, \.mimeType, \.width, \.height]
    }
}

extension AIAssetRecord: LegacyAsset {
    fileprivate static var metadataProperties: [PartialKeyPath<AIAssetRecord>] {
        [\.id, \.sessionID, \.mimeType, \.width, \.height]
    }
}
