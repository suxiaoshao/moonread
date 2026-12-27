import AISDKProvider
import GRDB
import SQLite3
import SwiftData
import XCTest

@testable import MoonreadAI

final class AIConversationMigrationTests: AIRepositoryFixture {
    func testReleasedSchemaUpgradesOnceAndPreservesAssets() async throws {
        let url = try fixtureURL()
        let (suite, defaults) = defaults(for: url)
        let bytes = pixels()
        let large = Data(repeating: 0x79, count: 1_572_864)
        let updated = try writeV1(at: legacyURL(for: url), bytes: bytes, large: large)
        XCTAssertTrue(try oldFiles(at: url).contains(where: { $0.hasSuffix("_SUPPORT") }))

        let repository = try await AIRepository.open(url: url, defaultsSuite: suite)
        let sessions = try await repository.sessions()
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0.title) }),
            [
                "general": "General", "same": "Old question", "different": "Existing title",
                "empty": AIConversationTitle.untitled, "task": "Synthetic", "corrupt": "Synthetic",
            ])
        XCTAssertTrue(sessions.allSatisfy { $0.updated == updated && $0.allowsAutomaticTitle == false })
        let task = try XCTUnwrap(sessions.first(where: { $0.id == "task" }))
        XCTAssertFalse(task.listed)
        XCTAssertEqual(task.kind, .metadata)
        let saved = try await repository.assetBytes("legacy-image", sessionID: "same")
        let savedLarge = try await repository.assetBytes("large-image", sessionID: "same")
        XCTAssertEqual(saved, bytes)
        XCTAssertEqual(savedLarge, large)
        let entries = try await repository.history("same", limit: nil)
        XCTAssertEqual(entries.first?.readingAttachments.first?.attachmentRef, "legacy-image")
        let heads = try await repository.head("same")
        XCTAssertEqual(heads.pendingCalls.map(\.name), ["search_text"])

        let names = entries.flatMap { entry in
            (entry.message.object["content"]?.array ?? []).compactMap { $0.object["toolName"]?.string }
        }
        XCTAssertEqual(names, ["search_text", "list_marks", "find_books"])
        let input = entries.last?.message.object["content"]?.array?.first?.object["input"]
        XCTAssertEqual(input?.object["filter"]?.object["match"], .string("all"))
        XCTAssertEqual(input?.object["filter"]?.object["rules"]?.array?.first?.object["tags"], .array([.string("推理")]))
        XCTAssertEqual(input?.object["sorts"]?.array?.first?.object["field"], .string("recent"))
        let output = entries[1].message.object["content"]?.array?.first?.object["output"]?.object["value"]?.object["data"]?.object["text"]
        XCTAssertEqual(output, .string("原文"))

        try readDatabase(url) { db in
            let damaged = try Data.fetchOne(db, sql: "SELECT payload FROM entry WHERE conversation_id = 'corrupt'")
            XCTAssertEqual(damaged, Data("broken".utf8))
            try assertImport(db, source: "swiftdata-v1", counts: [6, 6, 8, 2, 0])
        }
        try assertCleaned(url, defaults: defaults)
        _ = try await repository.rename("same", title: "Synthetic")
        let reopened = try await AIRepository.open(url: url, defaultsSuite: suite)
        let renamed = try await reopened.session("same")
        XCTAssertEqual(renamed.title, "Synthetic")
        XCTAssertEqual(renamed.updated, updated)
    }

    func testV2PreservesBytesTitleEligibilityAndPaging() async throws {
        let url = try fixtureURL()
        let (suite, defaults) = defaults(for: url)
        defaults.set(3, forKey: marker(for: url))
        let legacy = legacyURL(for: url)
        let fixture = try autoreleasepool { try writeV2(at: legacy, irregularRows: true) }
        var readOnly = Configuration()
        readOnly.readonly = true
        readOnly.busyMode = .timeout(5)
        try await DatabaseQueue(path: legacy.path, configuration: readOnly).read { db in
            let timestamps = try Double.fetchAll(
                db, sql: "SELECT ZUPDATED FROM ZAICONVERSATIONRECORD WHERE ZID = 'automatic' ORDER BY Z_PK")
            let automatic = try XCTUnwrap(fixture.sessions.first { $0.id == "automatic" })
            XCTAssertEqual(timestamps, [automatic.updated.timeIntervalSinceReferenceDate, 450_000.5])
        }
        let repository = try await AIRepository.open(url: url, defaultsSuite: suite)
        let sessions = try await repository.sessions()
        XCTAssertEqual(sessions.map(\.id), fixture.sessions.sorted(by: { $0.updated > $1.updated }).map(\.id))
        for expected in fixture.sessions {
            let actual = try XCTUnwrap(sessions.first(where: { $0.id == expected.id }))
            XCTAssertEqual(actual.title, expected.id == "legacy-title" ? "V2 first question" : expected.title)
            XCTAssertEqual(actual.updated, expected.updated)
            XCTAssertEqual(actual.context, expected.context)
            XCTAssertEqual(actual.origin, expected.origin)
            XCTAssertEqual(actual.kind, expected.kind)
            XCTAssertEqual(actual.listed, expected.listed)
            XCTAssertEqual(actual.allowsAutomaticTitle, expected.allowsAutomaticTitle ?? false)
        }
        let page = try await repository.history("automatic", limit: 50)
        let previous = try await repository.history("automatic", before: 70, limit: 50)
        XCTAssertEqual(page.map(\.sequence), Array(70..<120))
        XCTAssertEqual(previous.map(\.sequence), Array(20..<70))
        XCTAssertEqual(page.last?.message.object["content"]?.array?.first?.object["toolName"], .string("rg"))

        let asset = try await repository.assetBytes("v2-image", sessionID: "automatic")
        XCTAssertEqual(asset, fixture.asset)
        try readDatabase(url) { db in
            let heads = try Row.fetchAll(db, sql: "SELECT conversation_id, payload FROM head")
            XCTAssertEqual(
                Dictionary(uniqueKeysWithValues: heads.map { ($0["conversation_id"] as String, $0["payload"] as Data) }), fixture.heads)
            let entries = try Row.fetchAll(
                db,
                sql: """
                    SELECT payload, search_text FROM entry WHERE conversation_id = 'automatic' ORDER BY sequence
                    """)
            XCTAssertEqual(entries.map { $0["payload"] as Data }, fixture.entries.map(\.payload))
            XCTAssertEqual(entries.map { $0["search_text"] as String }, fixture.entries.map(\.searchText))
            try assertImport(db, source: "swiftdata-v2", counts: [4, 4, 121, 1, 7])
        }
        try assertCleaned(url, defaults: defaults)
    }

    func testReopeningKeepsOneImportAndDeletesResidualStore() async throws {
        let url = try fixtureURL()
        let (suite, defaults) = defaults(for: url)
        let legacy = legacyURL(for: url)
        _ = try writeV2(at: legacy)
        let repository = try await AIRepository.open(url: url, defaultsSuite: suite)
        var fresh = AISessionValue(id: "fresh", title: "New conversation")
        fresh.updated = Date(timeIntervalSinceReferenceDate: 0)
        try await repository.create(fresh)
        let first = try completion(in: url)

        _ = try writeV2(at: legacy, includeResidualSession: true)
        defaults.set(3, forKey: marker(for: url))
        let reopened = try await AIRepository.open(url: url, defaultsSuite: suite)
        let sessions = try await reopened.sessions()
        XCTAssertEqual(Set(sessions.map(\.id)), ["automatic", "fixed", "legacy-title", "task", "fresh"])
        XCTAssertEqual(sessions.first(where: { $0.id == "fresh" })?.updated, fresh.updated)
        let entries = try await reopened.history("automatic", limit: nil)
        XCTAssertEqual(entries.count, 120)
        XCTAssertEqual(try completion(in: url), first)
        try assertCleaned(url, defaults: defaults)
    }

    func testInterruptedImportRollsBackAndRetriesWithoutEditingTheSource() async throws {
        enum Interruption: Error { case afterFirstEntryPage }
        let url = try fixtureURL()
        let (suite, defaults) = defaults(for: url)
        let legacy = legacyURL(for: url)
        let fixture = try writeV2(at: legacy)
        let toolNameKey = marker(for: url)
        let oldToolNameVersion = AIToolNameMigration.version - 1
        defaults.set(oldToolNameVersion, forKey: toolNameKey)
        do {
            _ = try await AIRepository.open(url: url, defaultsSuite: suite) { page in
                if case .entries = page { throw Interruption.afterFirstEntryPage }
            }
            XCTFail("The injected interruption must abort the import")
        } catch AIConversationStoreError.migrationFailed(let error) {
            XCTAssertTrue(error is Interruption)
        }

        try readDatabase(url) { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "PRAGMA user_version"), 1)
            for table in ["conversation", "head", "entry", "asset", "import_state"] {
                XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)"), 0, table)
            }
        }
        XCTAssertEqual(defaults.object(forKey: toolNameKey) as? Int, oldToolNameVersion)
        // A WAL checkpoint can change the main file's bytes while preserving its records.
        var readOnly = Configuration()
        readOnly.readonly = true
        let originalTimes = try await DatabaseQueue(path: legacy.path, configuration: readOnly).read { db in
            try Double.fetchAll(db, sql: "SELECT ZUPDATED FROM ZAICONVERSATIONRECORD ORDER BY ZID")
        }
        let expectedSessions = fixture.sessions.sorted { $0.id < $1.id }
        XCTAssertEqual(originalTimes, expectedSessions.map { $0.updated.timeIntervalSinceReferenceDate })
        try autoreleasepool {
            let schema = Schema(versionedSchema: AIConversationSchemaV2.self)
            let container = try ModelContainer(
                for: schema, configurations: [ModelConfiguration(schema: schema, url: legacy, allowsSave: false, cloudKitDatabase: .none)])
            let context = ModelContext(container)
            let sessions = try context.fetch(FetchDescriptor<AIConversationRecord>(sortBy: [SortDescriptor(\.id)]))
            XCTAssertEqual(sessions.map(\.id), expectedSessions.map(\.id))
            XCTAssertEqual(sessions.map(\.title), expectedSessions.map(\.title))
            XCTAssertEqual(sessions.map(\.allowsAutomaticTitle), expectedSessions.map(\.allowsAutomaticTitle))

            let heads = try context.fetch(FetchDescriptor<AIAgentHeadRecord>())
            XCTAssertEqual(heads.map(\.conversationID).sorted(), fixture.heads.keys.sorted())
            for head in heads {
                XCTAssertEqual(head.payload, fixture.heads[head.conversationID])
            }

            let entries = try context.fetch(FetchDescriptor<AIAgentEntryRecord>(sortBy: [SortDescriptor(\.sequence)]))
            XCTAssertEqual(entries.count, fixture.entries.count + 1)
            let automatic = entries.filter { $0.conversationID == "automatic" }
            XCTAssertEqual(automatic.map(\.sequence), Array(fixture.entries.indices))
            XCTAssertEqual(automatic.map(\.payload), fixture.entries.map(\.payload))
            XCTAssertEqual(automatic.map(\.searchText), fixture.entries.map(\.searchText))
            let firstQuestion = try XCTUnwrap(entries.first(where: { $0.conversationID == "legacy-title" && $0.sequence == 0 }))
            XCTAssertEqual(firstQuestion.payload, fixture.legacyTitlePayload)

            let assets = try context.fetch(FetchDescriptor<AIAssetRecord>())
            XCTAssertEqual(assets.map(\.id), ["v2-image"])
            XCTAssertEqual(assets.first?.bytes, fixture.asset)
        }
        let repository = try await AIRepository.open(url: url, defaultsSuite: suite)
        let history = try await repository.history("automatic", limit: nil)
        XCTAssertEqual(history.last?.message.object["content"]?.array?.first?.object["toolName"], .string("search_text"))
        try readDatabase(url) { try assertImport($0, source: "swiftdata-v2", counts: [4, 4, 121, 1, 0]) }
        try assertCleaned(url, defaults: defaults)
    }

    func testInvalidLegacyTimestampRollsBackAndRetriesWhenOriginalValueIsAvailable() async throws {
        let url = try fixtureURL()
        let (suite, defaults) = defaults(for: url)
        let legacy = legacyURL(for: url)
        let fixture = try autoreleasepool { try writeV2(at: legacy) }
        // SwiftData may still be checkpointing its WAL when the fixture switches to GRDB.
        var configuration = Configuration()
        configuration.busyMode = .timeout(5)
        let toolNameKey = marker(for: url)
        defaults.set(AIToolNameMigration.version, forKey: toolNameKey)

        let writer = try DatabaseQueue(path: legacy.path, configuration: configuration)
        let original = try await writer.write { db in
            let lastRow = try XCTUnwrap(
                Row.fetchOne(db, sql: "SELECT Z_PK, ZUPDATED FROM ZAICONVERSATIONRECORD ORDER BY Z_PK DESC LIMIT 1"))
            let key: Int64 = lastRow["Z_PK"]
            let seconds: Double = lastRow["ZUPDATED"]
            try db.execute(sql: "UPDATE ZAICONVERSATIONRECORD SET ZUPDATED = 'invalid' WHERE Z_PK = ?", arguments: [key])
            return (key, seconds)
        }
        try writer.close()
        do {
            _ = try await AIRepository.open(url: url, defaultsSuite: suite)
            XCTFail("A conversation without a readable timestamp must abort the import")
        } catch AIConversationStoreError.migrationFailed(let error) {
            guard case .incompatible? = error as? AIConversationStoreError else { throw error }
        }

        let rolledBack = try DatabaseQueue(path: url.path, configuration: configuration)
        try await rolledBack.read { db in
            for table in ["conversation", "head", "entry", "asset", "import_state"] {
                XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)"), 0, table)
            }
        }
        try rolledBack.close()
        XCTAssertEqual(defaults.integer(forKey: toolNameKey), AIToolNameMigration.version)
        let repair = try DatabaseQueue(path: legacy.path, configuration: configuration)
        try await repair.write { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ZAICONVERSATIONRECORD"), 4)
            XCTAssertEqual(
                try String.fetchOne(db, sql: "SELECT ZUPDATED FROM ZAICONVERSATIONRECORD WHERE Z_PK = ?", arguments: [original.0]),
                "invalid")
            try db.execute(sql: "UPDATE ZAICONVERSATIONRECORD SET ZUPDATED = ? WHERE Z_PK = ?", arguments: [original.1, original.0])
        }
        try repair.close()
        let repository = try await AIRepository.open(url: url, defaultsSuite: suite)
        let sessions = try await repository.sessions()
        let expected = fixture.sessions.sorted { $0.updated > $1.updated }
        XCTAssertEqual(sessions.map(\.id), expected.map(\.id))
        XCTAssertEqual(sessions.map(\.updated), expected.map(\.updated))
        try assertCleaned(url, defaults: defaults)
    }

    func testNewerDatabaseLeavesBothStoresUntouched() async throws {
        let url = try fixtureURL()
        let (suite, defaults) = defaults(for: url)
        defaults.set(3, forKey: marker(for: url))
        let legacy = legacyURL(for: url)
        // The newer database must be rejected before the legacy store is opened.
        let legacyWriter = try DatabaseQueue(path: legacy.path)
        try await legacyWriter.write { db in
            try db.execute(sql: "CREATE TABLE legacy_marker(value INTEGER NOT NULL); INSERT INTO legacy_marker VALUES (1)")
        }
        try legacyWriter.close()
        let oldBytes = try Data(contentsOf: legacy)

        // Capture a committed newer database before its writer can checkpoint.
        let seed = url.appendingPathExtension("seed")
        let writer = try DatabaseQueue(path: seed.path)
        try await writer.writeWithoutTransaction { try $0.execute(sql: "PRAGMA journal_mode=WAL") }
        try await writer.write { db in
            try db.execute(sql: "PRAGMA user_version=2; CREATE TABLE future(x); INSERT INTO future VALUES(1)")
        }
        for suffix in ["", "-wal"] {
            try FileManager.default.copyItem(atPath: seed.path + suffix, toPath: url.path + suffix)
        }
        try writer.close()
        let wal = URL(fileURLWithPath: url.path + "-wal")
        let newBytes = try Data(contentsOf: url)
        let walBytes = try Data(contentsOf: wal)
        XCTAssertGreaterThan(walBytes.count, 32, "The test needs committed WAL frames")
        do {
            _ = try await AIRepository.open(url: url, defaultsSuite: suite)
            XCTFail("A database from a newer version must fail before opening the legacy source")
        } catch AIConversationStoreError.newerVersion(let found, let supported) {
            XCTAssertEqual(found, 2)
            XCTAssertEqual(supported, 1)
        }
        XCTAssertEqual(try Data(contentsOf: url), newBytes)
        XCTAssertEqual(try Data(contentsOf: wal), walBytes)
        XCTAssertEqual(try Data(contentsOf: legacy), oldBytes)
        XCTAssertEqual(defaults.integer(forKey: marker(for: url)), 3)
        var readOnly = Configuration()
        readOnly.readonly = true
        try await DatabaseQueue(path: url.path, configuration: readOnly).read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "PRAGMA user_version"), 2)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT x FROM future"), 1)
            XCTAssertEqual(try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'"), ["future"])
        }
    }

    func testOpeningRecoversHotJournalFromInterruptedLegacyImport() async throws {
        let url = try fixtureURL()
        let (suite, defaults) = defaults(for: url)
        let legacy = legacyURL(for: url)
        let large = Data(repeating: 0x79, count: 512 * 1024)
        _ = try writeV1(at: legacy, bytes: pixels(), large: large)

        // Copy the real import transaction after dirty pages spill but before commit.
        let seed = url.appendingPathExtension("seed")
        let writer = try AIConversationDatabase.open(inMemory: false, url: seed, session: nil, defaults: defaults, afterImportPage: nil)
        try await writer.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; DELETE FROM import_state")
            try db.inTransaction(.immediate) {
                _ = try AIConversationLegacyImport.copy(from: legacy, into: db, rewriteTools: true, afterPage: nil)
                XCTAssertEqual(sqlite3_db_cacheflush(db.sqliteConnection), SQLITE_OK)
                for suffix in ["", "-journal"] {
                    try FileManager.default.copyItem(atPath: seed.path + suffix, toPath: url.path + suffix)
                }
                return .rollback
            }
        }
        try writer.close()

        var readOnly = Configuration()
        readOnly.readonly = true
        do {
            _ = try await DatabaseQueue(path: url.path, configuration: readOnly).read { try Int.fetchOne($0, sql: "PRAGMA user_version") }
            XCTFail("The fixture must need rollback recovery")
        } catch let error as DatabaseError {
            XCTAssertEqual(error.extendedResultCode, .SQLITE_READONLY_ROLLBACK)
        }

        let repository = try await AIRepository.open(url: url, defaultsSuite: suite)
        let saved = try await repository.assetBytes("large-image", sessionID: "same")
        XCTAssertEqual(saved, large)
        try readDatabase(url) { try assertImport($0, source: "swiftdata-v1", counts: [6, 6, 8, 2, 0]) }
        try assertCleaned(url, defaults: defaults)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path + "-journal"))
    }

    private func legacyURL(for url: URL) -> URL { url.deletingPathExtension().appendingPathExtension("store") }

    private func marker(for url: URL) -> String { "Moonread.ai.toolNames." + legacyURL(for: url).lastPathComponent }

    private func defaults(for url: URL) -> (String, UserDefaults) {
        let suite = "Moonread.AIImport." + url.deletingLastPathComponent().lastPathComponent
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return (suite, defaults)
    }

    private func oldFiles(at url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
            .filter { $0.contains(".store") || $0.hasSuffix("_SUPPORT") }
    }

    private func assertCleaned(_ url: URL, defaults: UserDefaults) throws {
        XCTAssertTrue(try oldFiles(at: url).isEmpty)
        XCTAssertNil(defaults.object(forKey: marker(for: url)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    private func completion(in url: URL) throws -> Double {
        try readDatabase(url) { db in try XCTUnwrap(Double.fetchOne(db, sql: "SELECT completed FROM import_state")) }
    }

    private func assertImport(_ db: Database, source: String, counts: [Int]) throws {
        XCTAssertEqual(try Int.fetchOne(db, sql: "PRAGMA user_version"), 1)
        XCTAssertEqual(try String.fetchOne(db, sql: "PRAGMA journal_mode"), "wal")
        XCTAssertEqual(try Int.fetchOne(db, sql: "PRAGMA auto_vacuum"), 2)
        let marker = try XCTUnwrap(Row.fetchOne(db, sql: "SELECT * FROM import_state"))
        XCTAssertEqual(marker["source"], source)
        XCTAssertEqual(["conversations", "heads", "entries", "assets", "skipped"].map { marker[$0] as Int }, counts)
    }

    private func question(_ text: String, sequence: Int = 0) -> AIAgentEntry {
        var entry = AIAgentEntry(
            sequence: sequence, turn: "first", provider: "fixture", model: "model",
            message: .object(["role": .string("user"), "content": .object(["value": .string(text)])]))
        entry.userText = text
        return entry
    }

    private func writeV1(at url: URL, bytes: Data, large: Data) throws -> Date {
        typealias V1 = AIConversationSchemaV1
        let schema = Schema(V1.models)
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)])
        let context = ModelContext(container)
        let updated = Date(timeIntervalSinceReferenceDate: 100_000.123_456_789)
        let book = AIContext(contentSHA: "synthetic", title: "Synthetic")
        for id in ["general", "same", "different", "empty", "task", "corrupt"] {
            let title = id == "general" ? "General" : id == "different" ? "Existing title" : "Synthetic"
            var value = AISessionValue(
                id: id, title: title, context: id == "general" ? .general : book,
                kind: id == "task" ? .metadata : nil, listed: id != "task")
            value.updated = updated
            let row = try V1.AIConversationRecord(value)
            context.insert(row)
            var input = question("  Old question \n More detail")
            var head = AIAgentHead(status: .completed, currentTurn: "first")
            if id == "same" {
                let image = AIImageAttachment(attachmentRef: "legacy-image", mimeType: "image/png", width: 2, height: 3)
                let largeImage = AIImageAttachment(attachmentRef: "large-image", mimeType: "image/png", width: 1024, height: 1024)
                input.readingAttachments = [.init(kind: .image, origin: "fixture", title: "Image", attachmentRef: image.id)]
                context.insert(V1.AIAssetRecord(.init(sessionID: id, attachment: image, bytes: bytes), session: row))
                context.insert(V1.AIAssetRecord(.init(sessionID: id, attachment: largeImage, bytes: large), session: row))
                let output: JSONValue = .object(["status": .string("ok"), "data": .object(["text": .string("原文")])])
                let flat: JSONValue = .object([
                    "filter": .object([
                        "nodes": .array([
                            .object(["kind": .string("group"), "relation": .string("all")]),
                            .object([
                                "kind": .string("tag"), "parent": .number(0), "relation": .string("any"),
                                "values": .array([.string("推理")]),
                            ]),
                        ]),
                        "sorts": .array([.object(["field": .string("recent"), "descending": .bool(true)])]),
                    ])
                ])
                let call = AIAgentEntry(
                    sequence: 3, turn: "first", provider: "fixture", model: "model",
                    message: .object([
                        "role": .string("assistant"),
                        "content": .array([
                            .object([
                                "type": .string("tool-call"), "toolCallId": .string("old-filter"),
                                "toolName": .string("query_books_by_filter"),
                                "input": flat,
                            ])
                        ]),
                    ]))
                for entry in [
                    toolEntry(sequence: 1, name: "rg", output: output), toolEntry(sequence: 2, name: "get_mark", output: output), call,
                ] {
                    context.insert(try V1.AIAgentEntryRecord(id, entry, session: row))
                }
                head.pendingCalls = [.init(id: "old", name: "rg", input: .object([:]))]
            }
            if id != "empty" {
                let entry = try V1.AIAgentEntryRecord(id, input, session: row)
                if id == "corrupt" { entry.payload = Data("broken".utf8) }
                context.insert(entry)
                head.nextSequence = id == "same" ? 4 : 1
            }
            context.insert(try V1.AIAgentHeadRecord(id, head, session: row))
        }
        try context.save()
        return updated
    }

    private struct V2Fixture {
        var sessions: [AISessionValue] = []
        var heads: [String: Data] = [:]
        var entries: [(payload: Data, searchText: String)] = []
        var legacyTitlePayload: Data?
        var asset: Data
    }

    private func writeV2(at url: URL, irregularRows: Bool = false, includeResidualSession: Bool = false) throws -> V2Fixture {
        let schema = Schema(versionedSchema: AIConversationSchemaV2.self)
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)])
        let context = ModelContext(container)
        var fixture = V2Fixture(asset: pixels())
        let book = AIContext(contentSHA: "synthetic", title: "Synthetic")
        var ids = ["automatic", "fixed", "legacy-title", "task"]
        if includeResidualSession { ids.append("residual") }
        for (index, id) in ids.enumerated() {
            var value = AISessionValue(
                id: id, title: id == "legacy-title" ? "Synthetic" : id, context: id == "legacy-title" ? book : .general,
                origin: id == "task" ? .init(fileRef: "f:fixture") : nil, kind: id == "task" ? .metadata : nil, listed: id != "task")
            let seconds = irregularRows && id == "fixed" ? 0 : 500_000.123_456_789 + Double(index)
            value.updated = Date(timeIntervalSinceReferenceDate: seconds)
            value.allowsAutomaticTitle = id == "legacy-title" ? nil : id == "automatic"
            let row = try AIConversationRecord(value)
            row.allowsAutomaticTitle = value.allowsAutomaticTitle
            context.insert(row)
            fixture.sessions.append(value)
            if id == "legacy-title" {
                let record = try AIAgentEntryRecord(id, question("V2 first question"), session: row)
                fixture.legacyTitlePayload = record.payload
                context.insert(record)
            }
            var head = AIAgentHead(currentTurn: "first")
            if id == "automatic" {
                head.queue = [.init(text: "Queued", mode: .steering)]
                let image = AIImageAttachment(attachmentRef: "v2-image", mimeType: "image/png", width: 2, height: 3)
                context.insert(AIAssetRecord(.init(sessionID: id, attachment: image, bytes: fixture.asset), session: row))
                for sequence in 0..<120 {
                    let entry =
                        sequence == 119
                        ? toolEntry(sequence: sequence, name: "rg", output: .object(["status": .string("ok")]))
                        : question("Message \(sequence)", sequence: sequence)
                    let record = try AIAgentEntryRecord(id, entry, session: row)
                    fixture.entries.append((record.payload, record.searchText))
                    context.insert(record)
                }
            }
            let state = try AIAgentHeadRecord(id, head, session: row)
            fixture.heads[id] = state.payload
            context.insert(state)
        }
        try context.save()
        if irregularRows {
            // Commit the first records before inserting duplicates so storage order is explicit.
            var older = AISessionValue(id: "automatic", title: "Stale duplicate")
            older.updated = Date(timeIntervalSinceReferenceDate: 450_000.5)
            let duplicate = try AIConversationRecord(older)
            context.insert(duplicate)
            let taskIndex = try XCTUnwrap(fixture.sessions.firstIndex { $0.id == "task" })
            var newer = fixture.sessions[taskIndex]
            newer.title = "Newer duplicate"
            newer.updated = Date(timeIntervalSinceReferenceDate: 800_000_099.25)
            newer.origin = .init(fileRef: "f:newer")
            context.insert(try AIConversationRecord(newer))
            fixture.sessions[taskIndex] = newer
            context.insert(try AIAgentHeadRecord(older.id, .init(), session: duplicate))
            let image = AIImageAttachment(attachmentRef: "v2-image", mimeType: "image/png", width: 2, height: 3)
            context.insert(AIAssetRecord(.init(sessionID: older.id, attachment: image, bytes: Data([0])), session: duplicate))
            context.insert(try AIAgentHeadRecord("orphan", .init(), session: duplicate))
            context.insert(try AIAgentEntryRecord("orphan", question("Orphan"), session: duplicate))
            context.insert(AIAssetRecord(.init(sessionID: "orphan", attachment: image, bytes: Data([1])), session: duplicate))
            try context.save()
        }
        return fixture
    }
}
