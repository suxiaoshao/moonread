import Foundation
import GRDB
import MoonreadCoreBindings
import MoonreadDataTypes

/// Both point and directory reads join only the already settled correction.
public enum ReaderChapterRead {
    public struct Structure: Equatable, Sendable {
        public let complete: Bool
        public let entries: [Entry]
    }

    public struct Entry: Equatable, Sendable {
        public let heading: ChapterInfo
        public let wordCount: UInt64
        public let countComplete: Bool
        public let parentStart: UInt64?
        public let parentTitle: String?
    }

    public enum Bound {
        case atOrBefore, before, after

        var comparison: String {
            switch self {
            case .atOrBefore: "<="
            case .before: "<"
            case .after: ">"
            }
        }
        public var order: String { self == .after ? "ASC" : "DESC" }
    }

    /// Expressions are internal SQL references, never bound user input.
    /// Keep the top-1 in each arm: point reads need not load the directory.
    public static func headingSQL(body: String, key: String, offset: String, bound: Bound = .atOrBefore) -> String {
        let order = "ORDER BY start \(bound.order) LIMIT 1"
        return """
            SELECT start,title,level FROM (
                SELECT * FROM (
                    \(detected(body: body, key: key,
                        where: "AND ch.start_utf8 \(bound.comparison) \(offset)")) \(order)
                )
                UNION ALL
                SELECT * FROM (
                    \(manual(body: body, key: key,
                        where: "AND ov.offset \(bound.comparison) printf('%020lld',\(offset))")) \(order)
                )
            ) \(order)
            """
    }

    private static func detected(body: String, key: String, where range: String = "") -> String {
        """
        SELECT ch.start_utf8 AS start,coalesce(co.title,ch.title) AS title,coalesce(co.level,ch.level) AS level,
               ch.start_char_count,ch.body_char_count
        FROM main.import_chapters ch
        LEFT JOIN usr.chapter_override_current ov ON ov.book_key=\(key) AND ov.offset=printf('%020lld',ch.start_utf8)
        LEFT JOIN usr.chapter_override_candidate co ON co.partition=ov.source_partition AND co.record_id=ov.candidate_id
        WHERE ch.book_id=\(body) AND coalesce(co.excluded,0)=0 \(range)
        """
    }

    private static func manual(body: String, key: String, where range: String = "") -> String {
        """
        SELECT CAST(ov.offset AS INTEGER) AS start,co.title,co.level,NULL AS start_char_count,NULL AS body_char_count
        FROM usr.chapter_override_current ov JOIN usr.chapter_override_candidate co
            ON co.partition=ov.source_partition AND co.record_id=ov.candidate_id
        WHERE \(body) IS NOT NULL AND ov.book_key=\(key) AND co.excluded=0 \(range)
          AND NOT EXISTS(SELECT 1 FROM main.import_chapters ch
              WHERE ch.book_id=\(body) AND ch.start_utf8=CAST(ov.offset AS INTEGER))
        """
    }

    public static func point(_ db: Database, body: IndexedBookBody, offset: UInt64, bound: Bound = .atOrBefore) throws -> ChapterInfo? {
        let row = try Row.fetchOne(
            db, sql: headingSQL(body: "?1", key: "?2", offset: "?3", bound: bound),
            arguments: [body.id, body.sha, Int64(clamping: offset)])
        return try row.map(heading)
    }

    /// A directory jump targets the chapter token, while a page turn targets
    /// the physical line start. Both must select the same chapter. Keep raw
    /// offsets for edits, synchronization, and the actual reading position.
    static func readingPoint(_ db: Database, body: IndexedBookBody, offset: UInt64, bound: Bound = .atOrBefore) throws -> ChapterInfo? {
        let result = try point(db, body: body, offset: offset, bound: bound)
        guard let volume = result, volume.level == 0,
            let child = try point(db, body: body, offset: volume.startUtf8, bound: .after),
            child.level == 1, child.startUtf8 - volume.startUtf8 <= 4096
        else { return result }
        let line = try chapterCorrectionLine(db, body: body, offset: volume.startUtf8)
        guard child.startUtf8 - volume.startUtf8 < UInt64(line.bytes.count) else { return result }
        if case .before = bound {
            return try point(db, body: body, offset: volume.startUtf8, bound: .before)
        }
        return child
    }

    private static func heading(_ row: Row) throws -> ChapterInfo {
        guard let start = UInt64(exactly: row["start"] as Int64),
            let level = UInt32(exactly: row["level"] as Int64)
        else { throw DataError.invalidRange }
        return .init(title: row["title"], startUtf8: start, level: level)
    }

    public static func inRange(_ db: Database, body: IndexedBookBody, range: SourceSpan) throws -> [ChapterInfo] {
        try Row.fetchAll(
            db,
            sql: """
                \(detected(body: "?1", key: "?2", where: "AND ch.start_utf8>=?3 AND ch.start_utf8<?4"))
                UNION ALL
                \(manual(body: "?1", key: "?2", where: "AND ov.offset>=printf('%020lld',?3) AND ov.offset<printf('%020lld',?4)"))
                ORDER BY start
                """, arguments: [body.id, body.sha, range.startUtf8, range.endUtf8]
        ).map(heading)
    }

    public static func chapterCount(_ db: Database, body: IndexedBookBody) throws -> UInt64 {
        try UInt64.fetchOne(
            db,
            sql: """
                SELECT count(*) FROM (
                    \(detected(body: "?1", key: "?2"))
                    UNION ALL \(manual(body: "?1", key: "?2"))
                ) WHERE level=1
                """, arguments: [body.id, body.sha]) ?? 0
    }

    public static func fetchStructure(_ db: Database, body: IndexedBookBody) throws -> Structure {
        try geometry(db, body: body).0
    }

    public static func geometry(_ db: Database, body: IndexedBookBody) throws -> (Structure, [SourceSpan]) {
        // A completed alias uses its canonical body's index and completeness.
        let complete =
            try Bool.fetchOne(
                db,
                sql: """
                    SELECT NOT EXISTS(SELECT 1 FROM main.import_jobs WHERE book_id=? AND phase<>'complete')
                    """, arguments: [body.id]) == true
        let total =
            try UInt64.fetchOne(
                db,
                sql: """
                    SELECT end_char_count FROM main.chunks WHERE book_id=? ORDER BY chunk_index DESC LIMIT 1
                    """, arguments: [body.id]) ?? 0
        let rows = try Row.fetchAll(
            db,
            sql: """
                \(detected(body: "?1", key: "?2"))
                UNION ALL \(manual(body: "?1", key: "?2"))
                ORDER BY start
                """, arguments: [body.id, body.sha])
        let headings = try rows.map { row -> (ChapterInfo, UInt64, UInt64) in
            let info = try heading(row)
            if let start: UInt64 = row["start_char_count"], let end: UInt64 = row["body_char_count"] {
                // A title/level correction does not change the actual source line.
                return (info, start, end)
            }
            let counts = try chapterCorrectionCounts(db, body: body, offset: info.startUtf8)
            return (info, counts.start, counts.body)
        }
        var parent: ChapterInfo?
        var bounds: [SourceSpan] = []
        let items: [Entry] = try headings.enumerated().map { index, value in
            let (info, start, titleEnd) = value
            let hasNext = index + 1 < headings.count
            let end = hasNext ? headings[index + 1].1 : total
            // A synced inline correction can precede a local rebuild of an older,
            // one-heading-per-line cache. Never count either title as body text.
            guard end >= start, titleEnd <= end || (hasNext && titleEnd == headings[index + 1].2)
            else { throw DataError.invalidRange }
            let bodyStart = min(titleEnd, end)
            bounds.append(.init(startUtf8: bodyStart, endUtf8: end))
            if info.level == 0 { parent = nil }
            let result = Entry(
                heading: info,
                wordCount: end - bodyStart, countComplete: hasNext || complete,
                parentStart: parent?.startUtf8, parentTitle: parent?.title)
            if info.level == 0 { parent = info }
            return result
        }
        return (.init(complete: complete, entries: items), bounds)
    }

    public static func outline(_ result: Structure) -> ChapterOutline {
        .init(
            items: result.entries.map { item in
                .init(
                    startUtf8: item.heading.startUtf8, title: item.heading.title, wordCount: item.wordCount,
                    countComplete: item.countComplete, level: item.heading.level,
                    parentUtf8: item.parentStart, parentTitle: item.parentTitle, coveredCharacters: nil)
            }, isComplete: result.complete)
    }
}

extension ReaderChapterRead {
    /// Check the released chapter-correction line constraints from the
    /// published body, using at most the preceding/current/next chunks.
    public static func validateChapterCorrection(_ db: Database, body: IndexedBookBody, offset: UInt64) throws {
        _ = try chapterCorrectionLine(db, body: body, offset: offset)
    }

    private static func chapterCorrectionLine(_ db: Database, body: IndexedBookBody, offset: UInt64) throws -> (
        chunk: TextChunk, bytes: Data
    ) {
        guard offset < body.bytes else { throw DataError.invalidRange }
        let text = try IndexedBookBody.chunk(db, id: body.id, at: offset)
        let bytes = text.text.utf8, relative = Int(offset - text.startUtf8)
        guard relative < bytes.count else { throw DataError.invalidRange }
        let start = bytes.index(bytes.startIndex, offsetBy: relative)
        let atLineStart: Bool
        if relative == 0 {
            if text.index > 0 {
                guard let previous = try IndexedBookBody.chunks(db, id: body.id, from: text.index - 1, limit: 1).first,
                    previous.index == text.index - 1
                else { throw DataError.invalidRange }
                atLineStart = previous.text.utf8.last == 10
            } else {
                atLineStart = true
            }
        } else {
            atLineStart = bytes[bytes.index(before: start)] == 10
        }
        if !atLineStart {
            // Only an existing inline heading can be edited here. Manual additions
            // still require a line start, including on devices with an older cache.
            guard bytes[start] & 0xc0 != 0x80,
                try Bool.fetchOne(
                    db,
                    sql: """
                        SELECT EXISTS(SELECT 1 FROM main.import_chapters WHERE book_id=? AND start_utf8=?)
                            OR EXISTS(SELECT 1 FROM usr.chapter_override_current WHERE book_key=? AND offset=printf('%020lld',?))
                        """, arguments: [body.id, offset, body.sha, offset]) == true
            else { throw DataError.invalidRange }
        }
        let tail = bytes[start...]
        var line = Data(tail.prefix { $0 != 10 })
        if line.count == tail.count, text.index + 1 < body.count {
            guard let next = try IndexedBookBody.chunks(db, id: body.id, from: text.index + 1, limit: 1).first,
                next.index == text.index + 1
            else { throw DataError.invalidRange }
            let prefix = next.text.utf8.prefix { $0 != 10 }
            guard prefix.count < next.text.utf8.count || text.index + 2 >= body.count else { throw DataError.invalidRange }
            line.append(contentsOf: prefix)
        }
        guard line.count <= 4096 else { throw DataError.invalidRange }
        let scalars = String(decoding: line, as: UTF8.self).unicodeScalars
        let title = scalars.drop(while: { $0.properties.isWhitespace }).reversed().drop(while: { $0.properties.isWhitespace })
        guard !title.isEmpty, title.count <= 80 else { throw DataError.invalidRange }
        return (text, line)
    }

    public static func chapterCorrectionCounts(_ db: Database, body: IndexedBookBody, offset: UInt64) throws -> (
        start: UInt64, body: UInt64
    ) {
        let (text, line) = try chapterCorrectionLine(db, body: body, offset: offset)
        let bytes = text.text.utf8
        let start = bytes.index(bytes.startIndex, offsetBy: Int(offset - text.startUtf8))
        guard
            let prefix = try UInt64.fetchOne(
                db,
                sql: """
                    SELECT start_char_count FROM main.chunks WHERE book_id=? AND chunk_index=?
                    """, arguments: [body.id, text.index])
        else { throw DataError.sourceChanged }
        let counts = chapterTextCounts(
            blockPrefix: prefix, linePrefix: String(decoding: bytes[..<start], as: UTF8.self),
            title: String(decoding: line, as: UTF8.self))
        return (counts.titleStart, counts.bodyStart)
    }
}

extension ReaderIndex {
    public func readerChapter(_ id: String, offset: UInt64, adjacent: Bool? = nil) throws -> ChapterInfo? {
        try session.readUsers(lease) { db in
            let body = try IndexedBookBody.fetch(db, id: id, scope: self.lease.scope.key)
            let current = try ReaderChapterRead.readingPoint(db, body: body, offset: offset)
            guard let adjacent else { return current }
            return try ReaderChapterRead.readingPoint(
                db, body: body, offset: current?.startUtf8 ?? 0,
                bound: adjacent ? .after : .before)
        }
    }

    public func readerChapterStructure(_ id: String) throws -> ChapterOutline {
        let value = try session.readUsers(lease) { db in
            let body = try IndexedBookBody.fetch(db, id: id, scope: self.lease.scope.key)
            return try ReaderChapterRead.fetchStructure(db, body: body)
        }
        return ReaderChapterRead.outline(value)
    }
}

/// §11.7. Compare selected identities and committed geometry; keep versioned
/// exposure TEXT and endpoint chunk bytes out of the invalidation read.
public enum ChapterCoverageRead {
    public struct Head: Equatable, Sendable {
        let kind: Int
        let id: String
        let partition: Int
        let session: String
        let visit: String
        let start: Int64
        let end: Int64
        let revision: String
        let trim: UInt64
    }

    public struct Stamp: Equatable, Sendable {
        public let body: IndexedBookBody
        let projectionRevision: UInt64
        let projectionEnd: UInt64
        let importGeneration: Int64?
        public let keys: [String]
        public let outline: ChapterOutline
        public let bounds: [SourceSpan]
        public let heads: [Head]
        public let incomplete: Bool
        public let unknownClear: Bool
    }

    private static let selected = """
        FROM usr.reading_fact_current h WHERE h.book_key IN (SELECT value FROM json_each(?1))
        """
    private static let selectedSegments = """
        FROM usr.reading_segment_current h WHERE h.book_key IN (SELECT value FROM json_each(?1))
        """

    public static func stamp(_ db: Database, id: String, scope: DataScope) throws -> Stamp {
        let body = try IndexedBookBody.fetch(db, id: id, scope: scope.key)
        guard
            let boundary = try Row.fetchOne(
                db,
                sql: """
                    SELECT b.projection_revision,b.projection_end,j.generation
                    FROM main.books b LEFT JOIN main.import_jobs j ON j.book_id=b.id WHERE b.id=?
                    """, arguments: [body.id])
        else { throw DataError.notFound }
        let aliases = try String.fetchAll(
            db,
            sql: """
                SELECT alias FROM (\(ReadingIdentitySQL.verifiedReadingAliasPairs(scopeParameter: "?1"))) WHERE book_key=?2 ORDER BY alias
                """, arguments: [scope.key, body.sha])
        let keys = [body.sha] + aliases
        let encoded = try UserSyncJSON.encode(keys)
        let (structure, bounds) = try ReaderChapterRead.geometry(db, body: body)
        var incomplete = false, unknownClear = false
        do { incomplete = try HistoryCompatibility.incomplete(db, encodedKeys: encoded) } catch is UserSyncCompatibilityError {
            unknownClear = true
        }
        let heads: [Head] =
            try incomplete || unknownClear
            ? []
            : Row.fetchAll(
                db,
                sql: """
                    SELECT 0 AS kind,h.fact_id AS id,h.source_partition,h.session_id AS session_id,h.visit_id AS visit_id,
                        h.started_ms AS started_ms,h.ended_ms,'' AS revision,0 AS trim \(selected)
                    UNION ALL
                    SELECT 1,h.segment_id,h.source_partition,h.session_id AS session_id,h.visit_id AS visit_id,
                        h.started_ms AS started_ms,h.ended_ms,h.revision,h.trim_prefix_ms \(selectedSegments)
                    ORDER BY session_id,visit_id,started_ms,kind,id
                    """, arguments: [encoded]
            ).map {
                .init(
                    kind: $0["kind"], id: $0["id"], partition: $0["source_partition"],
                    session: $0["session_id"], visit: $0["visit_id"], start: $0["started_ms"],
                    end: $0["ended_ms"], revision: $0["revision"], trim: $0["trim"])
            }
        return .init(
            body: body, projectionRevision: boundary["projection_revision"], projectionEnd: boundary["projection_end"],
            importGeneration: boundary["generation"], keys: keys, outline: ReaderChapterRead.outline(structure),
            bounds: bounds, heads: heads, incomplete: incomplete, unknownClear: unknownClear)
    }

    public static func exposures(_ db: Database, stamp: Stamp) throws -> [CoverageExposureText] {
        // Join only the winner from each current head. The SQL order is also
        // the continuity order used by Rust; spaces between sessions never join.
        try Row.fetchAll(
            db,
            sql: """
                WITH wanted(key) AS (SELECT value FROM json_each(?1))
                SELECT 0 AS kind,h.fact_id AS id,h.session_id AS session_id,h.visit_id AS visit_id,h.started_ms AS started_ms,h.ended_ms,
                    0 AS trim,r.exposure_version,r.exposures_text
                FROM wanted JOIN usr.reading_fact_current h ON h.book_key=wanted.key
                JOIN usr.reading_fact r ON r.partition=h.source_partition AND r.fact_id=h.fact_id
                UNION ALL
                SELECT 1,h.segment_id,h.session_id,h.visit_id,h.started_ms,h.ended_ms,
                    h.trim_prefix_ms,r.exposure_version,r.exposures_text
                FROM wanted JOIN usr.reading_segment_current h ON h.book_key=wanted.key
                JOIN usr.reading_segment r ON r.partition=h.source_partition AND r.segment_id=h.segment_id
                ORDER BY session_id,visit_id,started_ms,kind,id
                """, arguments: [UserSyncJSON.encode(stamp.keys)]
        ).map {
            .init(
                session: $0["session_id"], visit: $0["visit_id"], startedMs: $0["started_ms"], endedMs: $0["ended_ms"],
                version: $0["exposure_version"], trimPrefixMs: $0["trim"], text: $0["exposures_text"])
        }
    }

    public static func chunks(_ db: Database, body: IndexedBookBody, ranges: [SourceSpan]) throws -> [CoveragePrefixChunk] {
        guard !ranges.isEmpty, body.count > 0 else { return [] }
        // Find the indexed chunk for each distinct endpoint, then fetch each
        // selected text once while preserving endpoints (including duplicates).
        let offsets = ranges.flatMap { [min($0.startUtf8, body.bytes), min($0.endUtf8, body.bytes)] }
        let rows = try Row.fetchAll(
            db,
            sql: """
                WITH points AS MATERIALIZED (
                    SELECT key AS ordinal, value AS offset FROM json_each(?2)
                ), positions AS MATERIALIZED (
                    SELECT ordinal,offset,(SELECT c.chunk_index FROM main.chunks c
                        WHERE c.book_id=?1 AND c.start_utf8<=points.offset
                        ORDER BY c.start_utf8 DESC,c.chunk_index DESC LIMIT 1) AS idx
                    FROM points
                ), selected AS (
                    SELECT idx,min(ordinal) AS first FROM positions GROUP BY idx
                )
                SELECT c.start_utf8,c.start_char_count,c.text,
                       (SELECT json_group_array(offset) FROM (SELECT offset FROM positions WHERE idx=selected.idx ORDER BY ordinal)) AS offsets
                FROM selected JOIN main.chunks c ON c.book_id=?1 AND c.chunk_index=selected.idx
                ORDER BY selected.first
                """, arguments: [body.id, UserSyncJSON.encode(offsets)])
        let chunks = try rows.map { row -> CoveragePrefixChunk in
            let json: String = row["offsets"]
            let points = try JSONDecoder().decode([UInt64].self, from: Data(json.utf8))
            return .init(startUtf8: row["start_utf8"], prefix: row["start_char_count"], text: row["text"], endpoints: points)
        }
        guard chunks.reduce(0, { $0 + $1.endpoints.count }) == offsets.count else { throw DataError.sourceChanged }
        return chunks
    }

    public static func outline(_ stamp: Stamp, counts: [UInt64]?) -> ChapterOutline {
        guard let counts else { return stamp.outline }
        var outline = stamp.outline
        for i in outline.items.indices where outline.items[i].countComplete {
            outline.items[i].coveredCharacters = counts[i]
        }
        return outline
    }

    public static func events(_ index: ReaderIndex) throws -> AsyncThrowingStream<Void, Error> {
        let (stream, sink) = AsyncThrowingStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let sql = [
            "SELECT id,content_sha256,byte_count,chunk_count,projection_revision FROM main.books",
            "SELECT book_id,canonical_id,pending_owner,purpose,phase,final_sha,generation FROM main.import_jobs",
            "SELECT book_id,chunk_index,start_utf8,end_utf8,start_char_count,end_char_count FROM main.chunks",
            "SELECT * FROM main.import_chapters",
            "SELECT * FROM usr.chapter_override_current", "SELECT title,level,excluded FROM usr.chapter_override_candidate",
            "SELECT * FROM usr.reading_fact_current", "SELECT * FROM usr.reading_segment_current",
            "SELECT schema_version,book_key FROM usr.statistics_clear",
            "SELECT source_type,book_key FROM usr.quarantined_record",
        ]
        let token = try index.session.observePublicationCommits(
            index.lease,
            DatabaseRegionObservation(tracking: sql.map { SQLRequest<Row>(sql: $0) }),
            changed: { sink.yield(()) }, failed: { sink.finish(throwing: $0) })
        sink.onTermination = { _ in token.cancel() }
        sink.yield(())
        return stream
    }
}

extension ReaderIndex {
    public func noteLocationDetails(_ id: String, offsets: [UInt64]) throws -> [UInt64: (ChapterInfo?, Double?)] {
        try session.readUsers(lease) { db in
            let body = try IndexedBookBody.fetch(db, id: id, scope: self.lease.scope.key)
            let total = try ReaderIndex.normalizedLength(db, sha: body.sha)
            let headings = try ReaderChapterRead.inRange(db, body: body, range: .init(startUtf8: 0, endUtf8: Int64.max.magnitude))
            var i = 0
            return Dictionary(
                uniqueKeysWithValues: Set(offsets).sorted().map { offset in
                    while i < headings.count, headings[i].startUtf8 <= offset { i += 1 }
                    return (offset, (i == 0 ? nil : headings[i - 1], total.map { ReadingProgress.percentage(offset, of: $0) }))
                })
        }
    }
}

extension ReaderIndex {
    public func chapterCoverageStamp(_ id: String) async throws -> ChapterCoverageRead.Stamp {
        try await session.readUsersForPublication(lease) { try ChapterCoverageRead.stamp($0, id: id, scope: self.lease.scope) }
    }

    public func chapterCoverageExposures(_ id: String, matching stamp: ChapterCoverageRead.Stamp) async throws -> [CoverageExposureText]? {
        try await session.readUsersForPublication(lease) { db in
            guard try ChapterCoverageRead.stamp(db, id: id, scope: self.lease.scope) == stamp else { return nil }
            return try ChapterCoverageRead.exposures(db, stamp: stamp)
        }
    }

    public func chapterCoverageChunks(
        _ id: String, matching stamp: ChapterCoverageRead.Stamp,
        ranges: [SourceSpan]
    ) async throws -> [CoveragePrefixChunk]? {
        try await session.readUsersForPublication(lease) { db in
            guard try ChapterCoverageRead.stamp(db, id: id, scope: self.lease.scope) == stamp else { return nil }
            return try ChapterCoverageRead.chunks(db, body: stamp.body, ranges: ranges)
        }
    }
}
