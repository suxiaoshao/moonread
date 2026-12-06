import GRDB
import MoonreadCoreBindings
import MoonreadDataTypes

/// The fixed book-card selection is shared by both grouping modes. Tag
/// mode adds one narrow read of visible members within the same snapshot.
public enum CatalogueRead {
    public struct Books: Equatable, Sendable {
        public let shelfBookCards: [Card]
    }

    public struct Card: Equatable, Sendable {
        public let file: LibraryQueryFile
        public let lastRead: Int64
        public let book: LibraryQueryBookCard
    }

    public struct Groups: Equatable, Sendable {
        public let shelfTagGroups: [Group]
    }

    public struct Group: Equatable, Sendable {
        public let kind: LibraryTagGroupKind
        public let tag: String
        public let fileIDs: [String]
    }

    public struct Input: Equatable, Sendable {
        public let books: Books
        public let tags: [String: [String]]?
    }

    public static func fetch(_ db: Database, scope: DataScope, shelfID: String, grouping: LibraryGrouping) throws -> Input {
        let tags: [String: [String]]?
        if grouping == .tags {
            tags = try Row.fetchAll(db, sql: tagSQL, arguments: [shelfID, scope.key]).reduce(into: [:]) {
                let key: String = $1["book_key"]
                let tag: String? = $1["tag_text"]
                if let tag { $0[key, default: []].append(tag) } else if $0[key] == nil { $0[key] = [] }
            }
        } else {
            tags = nil
        }
        let cards = try Row.fetchAll(db, sql: bookSQL, arguments: [shelfID, scope.key]).map { row in
            let key: String? = row["book_key"]
            return try card(row, includesTagMetadata: key.map { tags?[$0] != nil } ?? false)
        }
        return .init(books: .init(shelfBookCards: cards), tags: tags)
    }

    private static let shelf = """
        WITH display_books AS MATERIALIZED (
            SELECT id FROM main.library_files WHERE shelf_id=?1 AND directory=0
        ),
        """

    private static let bookSQL =
        shelf + """
            \(LibraryCardSQL.currentFiles(scopeParameter: "?2", includeCardPosition: true)), lengths AS (
                SELECT content_sha256,max(utf8_bytes) AS bytes FROM main.source_identities
                WHERE content_sha256 IN (SELECT book_key FROM identity_keys) GROUP BY content_sha256
            )
            SELECT c.id,c.shelf_id,s.name AS shelf_name,c.relative_path,c.parent_path,c.name,
                   c.size,c.modified,c.needs_download,f.book_key,f.body_id,
                   coalesce(p.position_updated_ms,0) AS last_read,
                   \(LibraryCardSQL.columns)
            FROM files f JOIN main.library_files c ON c.id=f.id
            JOIN main.library_shelves s ON s.id=c.shelf_id
            \(LibraryCardSQL.joins())
            ORDER BY c.id
            """

    private static let tagSQL =
        shelf + """
            \(LibraryCardSQL.fileIdentities(scopeParameter: "?2", includeNames: false))
            SELECT t.book_key,c.tag_text
            FROM identity_keys k JOIN usr.tag_current t ON t.book_key=k.book_key
            JOIN usr.tag_candidate c ON c.partition=t.source_partition AND c.record_id=t.candidate_id
            ORDER BY t.book_key,t.member_key
            """

    private static func card(_ row: Row, includesTagMetadata: Bool) throws -> Card {
        let file = LibraryQueryFile(row: row)
        let metadata: LibraryQueryCardMetadata?
        if (row["has_card_metadata"] as Bool) || includesTagMetadata {
            let cover: LibraryQueryCover? =
                if let id: String = row["cover_id"], let sha: String = row["cover_sha"],
                    let ext: String = row["cover_format"], let width: Int = row["cover_width"], let height: Int = row["cover_height"]
                {
                    .init(id: id, sha256: sha, fileExtension: ext, width: width, height: height)
                } else { nil }
            metadata = .init(author: row["author"] ?? "", cover: cover)
        } else {
            metadata = nil
        }
        let book = LibraryQueryBookCard(
            readingKey: row["book_key"], bodyID: row["body_id"],
            position: try LibraryCardSQL.position(row), byteCount: row["byte_count"],
            preferred: row["preferred"], chapterTitle: row["chapter_title"], metadata: metadata)
        return .init(file: file, lastRead: row["last_read"], book: book)
    }

    public struct Ordered: Sendable {
        public let entries: [LibraryEntry]
        public let groups: Groups?
    }

    /// Formatting and the published natural file/tag ordering do not hold
    /// a database snapshot or run on the UI actor.
    public static func order(_ input: Input) throws -> Ordered {
        let entries = try input.books.shelfBookCards.map(entry)
        let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        let rows = entries.map {
            DirectorySortEntry(
                id: $0.id, name: $0.name, relativePath: $0.relativePath,
                folderDescendants: nil, lastRead: 0, modified: 0)
        }
        let ordered = libraryDirectoryOrder(rows: rows, sort: .name).compactMap { byID[$0] }
        let groups = input.tags.map { byKey in
            let tags = catalogueTagMemberships(
                rows: ordered.map { entry in
                    let key = entry.readingKey
                    return .init(fileId: entry.id, identified: key != nil, tags: key.flatMap { byKey[$0] } ?? [])
                })
            return Groups(shelfTagGroups: tags.map { Group(kind: $0.kind, tag: $0.tag, fileIDs: $0.fileIds) })
        }
        return .init(entries: ordered, groups: groups)
    }

    private static func entry(_ card: Card) throws -> LibraryEntry {
        let file = card.file, book = card.book
        let resolution: BookResolution
        if let key = book.readingKey {
            resolution = .resolved(
                record: .init(
                    key: try parseReadingKey(value: key),
                    body: book.bodyID.map { .associated(bookId: $0) } ?? .absent, aliases: []))
        } else {
            resolution = .unidentified(fileId: file.id)
        }
        let metadata = try book.metadata.map { details in
            LibraryCardMetadata(author: details.author, cover: try details.cover?.asset())
        }
        return .init(
            id: file.id, shelfId: file.shelfID, shelfName: file.shelfName, relativePath: file.relativePath,
            parentPath: file.parentPath, name: file.name, size: file.size, modified: file.modified, lastRead: card.lastRead,
            item: .book(
                row: .init(
                    resolution: resolution, needsDownload: file.needsDownload, positionUtf8: book.position,
                    byteCount: book.byteCount, chapterTitle: book.chapterTitle, preferred: book.preferred,
                    metadata: nil, cardMetadata: metadata)))
    }

}

extension ReaderIndex {
    public func catalogue(_ shelfID: String, grouping: LibraryGrouping) throws -> CatalogueRead.Ordered {
        let snapshot = try session.readUsers(lease) {
            try CatalogueRead.fetch($0, scope: self.lease.scope, shelfID: shelfID, grouping: grouping)
        }
        return try CatalogueRead.order(snapshot)
    }
}

extension ReaderIndex {
    public func catalogueUpdates<Snapshot: Sendable>(
        _ shelfID: String, grouping: LibraryGrouping,
        snapshot: @escaping @Sendable (CatalogueRead.Ordered) throws -> Snapshot
    ) throws -> AsyncThrowingStream<Snapshot, Error> {
        try Task.checkCancellation()
        let scope = lease.scope
        let (stream, sink) = AsyncThrowingStream.makeStream(of: Snapshot.self, bufferingPolicy: .bufferingNewest(1))
        let observation = ValueObservation.tracking { try CatalogueRead.fetch($0, scope: scope, shelfID: shelfID, grouping: grouping) }
            .removeDuplicates()
        let token = try session.observeUsers(lease, observation) { result in
            do { sink.yield(try snapshot(CatalogueRead.order(result.get()))) } catch { sink.finish(throwing: error) }
        }
        sink.onTermination = { _ in token.cancel() }
        return stream
    }
}
