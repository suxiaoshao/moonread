import Dispatch
import Foundation
import GRDB
import MoonreadDataTypes

public struct AISessionValue: Codable, Sendable, Identifiable {
    public let id: String
    public var title: String
    public var updated: Date
    public var context: AIContext
    public var origin: AITaskOrigin?
    public var kind: AITaskKind?
    public var listed: Bool
    var allowsAutomaticTitle: Bool?
    var hasSentMessage: Bool?
    public init(
        id: String = UUID().uuidString, title: String, context: AIContext = .general,
        origin: AITaskOrigin? = nil, kind: AITaskKind? = nil, listed: Bool = true
    ) {
        self.id = id
        self.title = title
        self.context = context
        self.origin = origin
        self.kind = kind
        self.listed = listed
        updated = Date()
    }
}
public struct AIStagedAsset: Sendable {
    public let sessionID: String
    public let attachment: AIImageAttachment
    public let bytes: Data

    public init(sessionID: String, attachment: AIImageAttachment, bytes: Data) {
        self.sessionID = sessionID
        self.attachment = attachment
        self.bytes = bytes
    }
}

public actor AIRepository {
    private let database: DatabaseQueue
    private let queue: DispatchSerialQueue

    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private init(database: DatabaseQueue, queue: DispatchSerialQueue) {
        self.database = database
        self.queue = queue
    }

    public nonisolated static func open(inMemory: Bool = false, url: URL? = nil, launchEnvironment: LaunchEnvironment = .production)
        async throws -> AIRepository
    {
        try await open(inMemory: inMemory, url: url, launchEnvironment: launchEnvironment, defaultsSuite: nil, afterImportPage: nil)
    }

    nonisolated static func open(
        inMemory: Bool = false, url: URL? = nil, launchEnvironment: LaunchEnvironment = .production, defaultsSuite: String?,
        afterImportPage: (@Sendable (AIConversationLegacyImport.Page) throws -> Void)? = nil
    ) async throws -> AIRepository {
        let queue = DispatchSerialQueue(label: "Moonread.AIRepository", qos: .userInitiated)
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(
                    with: Result {
                        let defaults = defaultsSuite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
                        let database = try AIConversationDatabase.open(
                            inMemory: inMemory, url: url, session: launchEnvironment.sessionArgument, defaults: defaults,
                            afterImportPage: afterImportPage)
                        return AIRepository(database: database, queue: queue)
                    })
            }
        }
    }

    private static func recordIfPresent(_ db: Database, _ id: String) throws -> Row? {
        try Row.fetchOne(db, sql: "SELECT * FROM conversation WHERE id = ?", arguments: [id])
    }

    private static func record(_ db: Database, _ id: String) throws -> Row {
        guard let row = try recordIfPresent(db, id) else { throw AIToolError("not_found") }
        return row
    }

    private static func requireConversation(_ db: Database, _ id: String) throws {
        guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM conversation WHERE id = ?)", arguments: [id]) == true else {
            throw AIToolError("not_found")
        }
    }

    static func firstUserEntry(_ db: Database, _ id: String) throws -> AIAgentEntry? {
        let rows = try Data.fetchCursor(
            db, sql: "SELECT payload FROM entry WHERE conversation_id = ? ORDER BY sequence, entry_row", arguments: [id])
        let decoder = JSONDecoder()
        while let payload = try rows.next() {
            let entry = try decoder.decode(AIAgentEntry.self, from: payload)
            if entry.isUserInput { return entry }
        }
        return nil
    }

    private static func headPayload(_ db: Database, _ id: String) throws -> Data? {
        try Data.fetchOne(db, sql: "SELECT payload FROM head WHERE conversation_id = ?", arguments: [id])
    }

    private static func hasSentMessage(_ db: Database, _ id: String) throws -> Bool {
        if let payload = try headPayload(db, id), try !JSONDecoder().decode(AIAgentHead.self, from: payload).queue.isEmpty { return true }
        return try firstUserEntry(db, id) != nil
    }

    private static func value(_ db: Database, _ row: Row) throws -> AISessionValue {
        let decoder = JSONDecoder()
        var value = AISessionValue(
            id: row["id"], title: row["title"], context: try decoder.decode(AIContext.self, from: row["context"]), listed: row["listed"])
        value.updated = Date(timeIntervalSinceReferenceDate: row["updated"])
        value.origin = try (row["origin"] as Data?).map { try decoder.decode(AITaskOrigin.self, from: $0) }
        value.kind = try (row["kind"] as Data?).map { try decoder.decode(AITaskKind.self, from: $0) }
        value.allowsAutomaticTitle = row["allows_automatic_title"]
        do { value.hasSentMessage = try hasSentMessage(db, value.id) } catch {
            AIPersistedJSON.skipped("AIRepository.hasSentMessage", index: 0)
        }
        return value
    }

    public func sessions() throws -> [AISessionValue] {
        try database.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM conversation ORDER BY updated DESC, rowid ASC").enumerated().compactMap { index, row in
                do { return try Self.value(db, row) } catch {
                    AIPersistedJSON.skipped("AIRepository.sessions", index: index)
                    return nil
                }
            }
        }
    }

    public func session(_ id: String) throws -> AISessionValue {
        try database.read { db in try Self.value(db, Self.record(db, id)) }
    }

    public func create(_ value: AISessionValue, head: AIAgentHead = .init(), assets: [AIStagedAsset] = []) throws {
        try database.write { db in
            guard try Self.recordIfPresent(db, value.id) == nil else { throw AIError.storage }
            let encoder = JSONEncoder()
            try db.execute(
                sql: """
                    INSERT INTO conversation (id, title, updated, context, origin, kind, listed, allows_automatic_title)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    value.id, value.title, value.updated.timeIntervalSinceReferenceDate, try encoder.encode(value.context),
                    try value.origin.map(encoder.encode), try value.kind.map(encoder.encode), value.listed,
                    value.kind == nil && value.allowsAutomaticTitle == true && !head.queue.isEmpty,
                ])
            try Self.insertAssets(db, assets, sessionID: value.id)
            try db.execute(
                sql: "INSERT INTO head (conversation_id, payload) VALUES (?, ?)", arguments: [value.id, try encoder.encode(head)])
            try Self.validateAssetReferences(db, Array(AIAssetReferences.head(head)), sessionID: value.id)
        }
    }

    public func list(_ id: String) throws {
        try database.write { db in
            try Self.requireConversation(db, id)
            try db.execute(sql: "UPDATE conversation SET listed = 1, origin = NULL WHERE id = ?", arguments: [id])
        }
    }

    public func delete(_ id: String) throws {
        try database.write { db in
            try Self.requireConversation(db, id)
            try db.execute(sql: "DELETE FROM conversation WHERE id = ?", arguments: [id])
        }
        database.writeWithoutTransaction { db in
            try? db.execute(sql: "PRAGMA incremental_vacuum")
            try? db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
        }
    }

    func rename(_ id: String, title: String) throws -> String {
        try database.write { db in
            try Self.requireConversation(db, id)
            guard try Self.hasSentMessage(db, id) else { throw AIError.storage }
            let title = AIConversationTitle.manual(title)
            guard !title.isEmpty else { throw AIError.storage }
            try db.execute(sql: "UPDATE conversation SET title = ?, allows_automatic_title = 0 WHERE id = ?", arguments: [title, id])
            return title
        }
    }

    func finishAutomaticTitle(_ id: String, title: String?) throws -> Bool {
        try database.write { db in
            try db.execute(
                sql: """
                    UPDATE conversation SET title = COALESCE(?, title), allows_automatic_title = 0
                    WHERE id = ? AND allows_automatic_title = 1
                    """, arguments: [title, id])
            return db.changesCount == 1
        }
    }

    private static func insertAssets(_ db: Database, _ values: [AIStagedAsset], sessionID: String) throws {
        for value in values {
            guard value.sessionID == sessionID else { throw AIToolError("permission_denied") }
            let asset = value.attachment
            try db.execute(
                sql: "INSERT OR IGNORE INTO asset (session_id, id, mime_type, width, height, bytes) VALUES (?, ?, ?, ?, ?, ?)",
                arguments: [sessionID, asset.id, asset.mimeType, asset.width, asset.height, value.bytes])
        }
    }

    private static func validateAssetReferences(_ db: Database, _ refs: [String], sessionID: String) throws {
        for id in Set(refs) {
            guard
                try Bool.fetchOne(
                    db, sql: "SELECT EXISTS(SELECT 1 FROM asset WHERE session_id = ? AND id = ?)", arguments: [sessionID, id]) == true
            else { throw AIToolError("not_found", field: "attachmentRef") }
        }
    }

    public func asset(_ id: String, sessionID: String) throws -> AIImageAttachment {
        try database.read { db in
            try Self.requireConversation(db, sessionID)
            guard
                let row = try Row.fetchOne(
                    db, sql: "SELECT id, mime_type, width, height FROM asset WHERE session_id = ? AND id = ?", arguments: [sessionID, id])
            else { throw AIToolError("not_found", field: "attachmentRef") }
            return .init(attachmentRef: row["id"], mimeType: row["mime_type"], width: row["width"], height: row["height"])
        }
    }

    public func assetBytes(_ id: String, sessionID: String) throws -> Data {
        try database.read { db in
            try Self.requireConversation(db, sessionID)
            guard
                let bytes = try Data.fetchOne(
                    db, sql: "SELECT bytes FROM asset WHERE session_id = ? AND id = ?", arguments: [sessionID, id])
            else { throw AIToolError("not_found", field: "attachmentRef") }
            return bytes
        }
    }

    public func head(_ id: String) throws -> AIAgentHead {
        try database.read { db in
            try Self.requireConversation(db, id)
            guard let payload = try Self.headPayload(db, id) else { return .init() }
            return try JSONDecoder().decode(AIAgentHead.self, from: payload)
        }
    }

    @discardableResult public func commit(
        _ id: String, head: AIAgentHead, entries: [AIAgentEntry] = [], assets: [AIStagedAsset] = [], references: [String] = [],
        listed: Bool? = nil, sentAt: Date? = nil, finish: Bool = false
    ) throws -> [AIAgentEntry] {
        try commitTransition(
            id, head: head, entries: entries, assets: assets, references: references, listed: listed, sentAt: sentAt, finish: finish
        ).entries
    }

    func commitTransition(
        _ id: String, head: AIAgentHead, entries: [AIAgentEntry] = [], assets: [AIStagedAsset] = [], references: [String] = [],
        listed: Bool? = nil, sentAt: Date? = nil, finish: Bool = false
    ) throws -> AIAgentCommit {
        try database.write { db in
            var commit = AIAgentCommit(entries: entries)
            let session = try Self.record(db, id)
            let isTask = (session["kind"] as Data?) != nil
            var allowsTitle: Bool = session["allows_automatic_title"]
            try Self.insertAssets(db, assets, sessionID: id)
            try Self.validateAssetReferences(db, references, sessionID: id)
            let previousHead = try Self.headPayload(db, id)
            if listed == true, !(session["listed"] as Bool), !isTask,
                try !Self.hasSentMessage(db, id), let first = head.queue.first
            {
                let title = AIConversationTitle.temporary(first.text)
                try db.execute(sql: "UPDATE conversation SET title = ?, allows_automatic_title = 1 WHERE id = ?", arguments: [title, id])
                allowsTitle = true
                commit.initialTitle = title
            }
            let encoder = JSONEncoder()
            try db.execute(
                sql: """
                    INSERT INTO head (conversation_id, payload) VALUES (?, ?)
                    ON CONFLICT(conversation_id) DO UPDATE SET payload = excluded.payload
                    """, arguments: [id, try encoder.encode(head)])
            for entry in entries {
                try db.execute(
                    sql: "INSERT INTO entry (conversation_id, sequence, payload, search_text) VALUES (?, ?, ?, ?)",
                    arguments: [id, entry.sequence, try encoder.encode(entry), entry.searchableText])
            }
            if listed != nil || sentAt != nil {
                try db.execute(
                    sql: "UPDATE conversation SET listed = COALESCE(?, listed), updated = COALESCE(?, updated) WHERE id = ?",
                    arguments: [listed, sentAt?.timeIntervalSinceReferenceDate, id])
            }
            if finish, let entry = try Self.finishEntry(db, id, head: head) {
                if let index = commit.entries.firstIndex(where: { $0.id == entry.id }) {
                    commit.entries[index] = entry
                } else {
                    commit.entries.append(entry)
                }
            }
            if finish, !isTask, allowsTitle, let previousHead {
                commit.titleRequest = try Self.titleRequest(db, id, previous: previousHead, next: head)
            }
            return commit
        }
    }

    private static func finishEntry(_ db: Database, _ id: String, head: AIAgentHead) throws -> AIAgentEntry? {
        guard
            let row = try Row.fetchOne(
                db,
                sql: "SELECT entry_row, payload FROM entry WHERE conversation_id = ? ORDER BY sequence DESC, entry_row DESC LIMIT 1",
                arguments: [id])
        else { return nil }
        var entry = try JSONDecoder().decode(AIAgentEntry.self, from: row["payload"])
        guard entry.turn == head.currentTurn else { return nil }
        entry.outcome = head.status
        entry.error = head.error
        try db.execute(
            sql: "UPDATE entry SET payload = ? WHERE entry_row = ?",
            arguments: [try JSONEncoder().encode(entry), row["entry_row"] as Int64])
        return entry
    }

    private static func titleRequest(_ db: Database, _ id: String, previous: Data, next: AIAgentHead) throws -> AIConversationTitleRequest?
    {
        do {
            let old = try JSONDecoder().decode(AIAgentHead.self, from: previous)
            guard old.currentTurn == next.currentTurn, !old.status.isTerminal, next.status.isTerminal else { return nil }
            let first = try firstUserEntry(db, id)
            guard first == nil || first?.turn == next.currentTurn else { return nil }
            if next.status == .completed, let first, let selection = next.selection {
                let entries = try history(db, id, before: Int.max, after: first.sequence, through: Int.max, limit: nil)
                let reply = AIConversationTurn.committed([first] + entries.filter { $0.turn == next.currentTurn }).first?.answer ?? ""
                let answer = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                if !answer.isEmpty {
                    return .init(
                        id: id, selection: selection, question: String(first.inputText.prefix(500)), answer: String(answer.prefix(1000)))
                }
            }
        } catch {
            AIPersistedJSON.skipped("AIRepository.titleRequest", index: 0)
        }
        try db.execute(sql: "UPDATE conversation SET allows_automatic_title = 0 WHERE id = ?", arguments: [id])
        return nil
    }

    /// The newest matching message of each of the given conversations.
    public func newestMatches(_ text: String, in ids: Set<String>) throws -> [String: AIAgentEntry] {
        guard !ids.isEmpty, !text.isEmpty else { return [:] }
        let encodedIDs = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        return try database.read { db in
            let cursor = try Row.fetchCursor(
                db,
                sql: """
                    SELECT conversation_id, entry_row FROM entry
                    WHERE conversation_id IN (SELECT value FROM json_each(?))
                      AND search_text <> '' AND ai_localized_standard_contains(search_text, ?)
                    ORDER BY conversation_id, sequence DESC, entry_row DESC
                    """, arguments: [encodedIDs, text])
            var latest: [String: Int64] = [:]
            while let row = try cursor.next() {
                let id: String = row["conversation_id"]
                if latest[id] == nil { latest[id] = row["entry_row"] }
            }
            let decoder = JSONDecoder()
            return try latest.mapValues { rowID in
                guard let payload = try Data.fetchOne(db, sql: "SELECT payload FROM entry WHERE entry_row = ?", arguments: [rowID]) else {
                    throw AIError.storage
                }
                return try decoder.decode(AIAgentEntry.self, from: payload)
            }
        }
    }

    public func history(_ id: String, before: Int = Int.max, after: Int = -1, through: Int = Int.max, limit: Int? = 50) throws
        -> [AIAgentEntry]
    {
        try database.read { db in
            try Self.requireConversation(db, id)
            return try Self.history(db, id, before: before, after: after, through: through, limit: limit)
        }
    }

    private static func history(_ db: Database, _ id: String, before: Int, after: Int, through: Int, limit: Int?) throws -> [AIAgentEntry] {
        let reverse = limit != nil && after < 0
        let order = reverse ? "DESC" : "ASC"
        let rows = try Data.fetchCursor(
            db,
            sql: """
                SELECT payload FROM entry WHERE conversation_id = ? AND sequence < ? AND sequence > ? AND sequence <= ?
                ORDER BY sequence \(order), entry_row \(order) LIMIT ?
                """,
            arguments: [id, before, after, through, limit.map { min(max($0, 1), 50) } ?? -1])
        let decoder = JSONDecoder()
        var entries: [AIAgentEntry] = []
        while let payload = try rows.next() { entries.append(try decoder.decode(AIAgentEntry.self, from: payload)) }
        return reverse ? Array(entries.reversed()) : entries
    }
}
