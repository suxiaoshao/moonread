import Foundation
import GRDB
import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadSearchText

/// A folder's direct children plus only the selected preview rows. The
/// movement picker shares the activity/count rules but never hydrates cards.
public enum FolderRead {
    public struct Page: Equatable, Sendable {
        public let folderPage: [Entry]
    }

    public struct Entry: Equatable, Sendable {
        public let file: LibraryQueryFile
        public let lastRead: Int64
        public let folder: Folder?
        public let book: LibraryQueryBookCard?
    }

    public struct Folder: Equatable, Sendable {
        public let descendantCount: UInt64
        public let previews: [Preview]
    }

    public struct Preview: Equatable, Sendable {
        public let fileID, name: String
        public let readingKey, author: String?
        public let cover: LibraryQueryCover?
    }

    public struct Destinations: Equatable, Sendable {
        public let folderDestinations: [Destination]
    }

    public struct Destination: Equatable, Sendable, FetchableRecord {
        public let id, shelfID, shelfName, relativePath, parentPath, name: String
        public let size, descendantCount: UInt64
        public let modified, lastRead: Int64

        public init(row: Row) {
            id = row["id"]
            shelfID = row["shelf_id"]
            shelfName = row["shelf_name"]
            relativePath = row["relative_path"]
            parentPath = row["parent_path"]
            name = row["name"]
            size = row["size"]
            descendantCount = row["child_count"]
            modified = row["modified"]
            lastRead = row["last_read"]
        }
    }

    public static func page(_ db: Database, scope: DataScope, location: LibraryLocation) throws -> Page {
        let rows = try Row.fetchAll(db, sql: pageSQL, arguments: [location.shelfID, location.path, scope.key])
        return try page(rows)
    }

    public static func hitCards(_ db: Database, scope: DataScope, ids: [String]) throws -> Page {
        guard !ids.isEmpty else { return .init(folderPage: []) }
        // Only IDs are bound here, never a serialized result or user record.
        let keys = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        return try page(Row.fetchAll(db, sql: hitSQL, arguments: [keys, scope.key]))
    }

    private static func page(_ rows: [Row]) throws -> Page {
        let covers = rows.reduce(into: [String: [Preview]]()) { groups, row in
            guard let owner: String = row["owner"] else { return }
            let author: String? = row["author"]
            groups[owner, default: []].append(
                .init(
                    fileID: row["id"], name: row["name"], readingKey: row["book_key"],
                    author: author.flatMap { $0.isEmpty ? nil : $0 },
                    cover: cover(row)))
        }
        let entries = try rows.compactMap { row -> Entry? in
            guard (row["owner"] as String?) == nil else { return nil }
            let id: String = row["id"], lastRead: Int64 = row["last_read"]
            let folder: Folder?
            let book: LibraryQueryBookCard?
            if row["directory"] as Bool {
                folder = .init(descendantCount: row["child_count"], previews: covers[id] ?? [])
                book = nil
            } else {
                folder = nil
                let metadata: LibraryQueryCardMetadata?
                if row["has_card_metadata"] as Bool {
                    metadata = .init(author: row["author"] ?? "", cover: cover(row))
                } else {
                    metadata = nil
                }
                book = .init(
                    readingKey: row["book_key"], bodyID: row["body_id"], position: try LibraryCardSQL.position(row),
                    byteCount: row["byte_count"], preferred: row["preferred"],
                    chapterTitle: row["chapter_title"], metadata: metadata)
            }
            return Entry(file: .init(row: row), lastRead: lastRead, folder: folder, book: book)
        }
        return Page(folderPage: entries)
    }

    private static func cover(_ row: Row) -> LibraryQueryCover? {
        guard let id: String = row["cover_id"], let digest: String = row["cover_sha"],
            let ext: String = row["cover_format"], let width: UInt32 = row["cover_width"],
            let height: UInt32 = row["cover_height"]
        else { return nil }
        return .init(id: id, sha256: digest, fileExtension: ext, width: Int(width), height: Int(height))
    }

    public static func destinations(_ db: Database, scope: DataScope, location: LibraryLocation) throws -> Destinations {
        try .init(
            folderDestinations: Destination.fetchAll(db, sql: destinationsSQL, arguments: [location.shelfID, location.path, scope.key]))
    }

    private static func scopeSQL(page: Bool, direct: String, scopeParameter: String) -> String {
        """
        WITH direct AS MATERIALIZED (\(direct)), members AS MATERIALIZED (
            SELECT f.id,d.id AS owner
            FROM direct d JOIN main.library_files f
              ON f.shelf_id=d.shelf_id AND f.relative_path>=d.relative_path||'/' AND f.relative_path<d.relative_path||'0'
            WHERE d.directory=1 AND f.directory=0
        ), display_books AS (
            SELECT DISTINCT id FROM members \(page ? "UNION SELECT id FROM direct WHERE directory=0" : "")
        ), \(LibraryCardSQL.currentFiles(scopeParameter: scopeParameter, includeCardPosition: page)), activity AS (
            SELECT m.owner,count(*) AS child_count,coalesce(max(p.position_updated_ms),0) AS last_read
            FROM members m JOIN files f ON f.id=m.id LEFT JOIN positions p ON p.book_key=f.book_key
            GROUP BY m.owner
        )
        """
    }

    private static let direct = """
        SELECT id,shelf_id,relative_path,directory FROM main.library_files WHERE shelf_id=?1 AND parent_path=?2
        """
    private static let pageSQL = scopeSQL(page: true, direct: direct, scopeParameter: "?3") + hydratedSQL
    private static let hitSQL =
        scopeSQL(
            page: true,
            direct: """
                SELECT id,shelf_id,relative_path,directory FROM main.library_files WHERE id IN (SELECT value FROM json_each(?1))
                """, scopeParameter: "?2") + hydratedSQL

    private static let hydratedSQL = """
        , cover_ranks AS (
            SELECT m.owner,m.id,row_number() OVER (PARTITION BY m.owner
                ORDER BY coalesce(p.position_updated_ms,0) DESC,f.modified DESC,f.name,f.id) AS ord
            FROM members m JOIN files f ON f.id=m.id LEFT JOIN positions p ON p.book_key=f.book_key
        ), displayed AS MATERIALIZED (
            SELECT NULL AS owner,id,0 AS ord FROM direct
            UNION ALL SELECT owner,id,ord FROM cover_ranks WHERE ord<=4
        ), direct_keys AS (
            SELECT DISTINCT f.book_key FROM direct d JOIN files f ON f.id=d.id WHERE f.book_key IS NOT NULL
        ), lengths AS (
            SELECT content_sha256,max(utf8_bytes) AS bytes FROM main.source_identities
            WHERE content_sha256 IN (SELECT book_key FROM direct_keys) GROUP BY content_sha256
        )
        SELECT d.owner,c.id,c.shelf_id,s.name AS shelf_name,c.relative_path,c.parent_path,c.name,c.directory,
               c.size,c.modified,c.needs_download,f.book_key,f.body_id,coalesce(a.child_count,0) AS child_count,
               CASE WHEN c.directory THEN coalesce(a.last_read,0) ELSE coalesce(p.position_updated_ms,0) END AS last_read,
               \(LibraryCardSQL.columns)
        FROM displayed d JOIN main.library_files c ON c.id=d.id
        JOIN main.library_shelves s ON s.id=c.shelf_id
        LEFT JOIN files f ON f.id=c.id
        \(LibraryCardSQL.joins(onlyWhen: "d.owner IS NULL"))
        LEFT JOIN activity a ON a.owner=c.id
        ORDER BY d.owner,d.ord,c.id
        """

    private static let destinationsSQL =
        scopeSQL(
            page: false,
            direct: """
                SELECT id,shelf_id,relative_path,parent_path,name,directory,size,modified
                FROM main.library_files WHERE shelf_id=?1 AND parent_path=?2 AND directory=1
                """, scopeParameter: "?3") + """
            SELECT d.id,d.shelf_id,s.name AS shelf_name,d.relative_path,d.parent_path,d.name,d.size,d.modified,
                   coalesce(a.last_read,0) AS last_read,coalesce(a.child_count,0) AS child_count
            FROM direct d JOIN main.library_shelves s ON s.id=d.shelf_id
            LEFT JOIN activity a ON a.owner=d.id
            ORDER BY d.id
            """
}

extension FolderRead {
    public static func entries(_ page: Page, sort: LibrarySort? = nil) throws -> [LibraryEntry] {
        let entries = try page.folderPage.map { entry -> LibraryEntry in
            let item: LibraryItem
            if let folder = entry.folder {
                item = try .folder(
                    row: .init(
                        childBookCount: folder.descendantCount,
                        coverPreviews: folder.previews.map { preview in
                            try .init(
                                fileId: preview.fileID, name: preview.name,
                                readingKey: preview.readingKey.map { try parseReadingKey(value: $0) },
                                author: preview.author, cover: preview.cover?.asset())
                        }))
            } else if let book = entry.book {
                let resolution: BookResolution
                if let key = book.readingKey {
                    resolution = .resolved(
                        record: .init(
                            key: try parseReadingKey(value: key),
                            body: book.bodyID.map { .associated(bookId: $0) } ?? .absent, aliases: []))
                } else {
                    resolution = .unidentified(fileId: entry.file.id)
                }
                let metadata = try book.metadata.map { meta in
                    LibraryCardMetadata(author: meta.author, cover: try meta.cover?.asset())
                }
                item = .book(
                    row: .init(
                        resolution: resolution, needsDownload: entry.file.needsDownload,
                        positionUtf8: book.position, byteCount: book.byteCount, chapterTitle: book.chapterTitle,
                        preferred: book.preferred, metadata: nil, cardMetadata: metadata))
            } else {
                throw DataError.invalidValue
            }
            let file = entry.file
            return .init(
                id: file.id, shelfId: file.shelfID, shelfName: file.shelfName, relativePath: file.relativePath,
                parentPath: file.parentPath, name: file.name, size: file.size, modified: file.modified, lastRead: entry.lastRead, item: item
            )
        }
        return sort.map { ordered(entries, sort: $0) } ?? entries
    }

    public static func entries(_ destinations: Destinations) -> [LibraryEntry] {
        let entries = destinations.folderDestinations.map { file in
            LibraryEntry(
                id: file.id, shelfId: file.shelfID, shelfName: file.shelfName, relativePath: file.relativePath,
                parentPath: file.parentPath, name: file.name, size: file.size, modified: file.modified, lastRead: file.lastRead,
                item: .folder(row: .init(childBookCount: file.descendantCount, coverPreviews: [])))
        }
        return ordered(entries, sort: .reading)
    }

    private static func ordered(_ entries: [LibraryEntry], sort: LibrarySort) -> [LibraryEntry] {
        let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        let rows = entries.map { entry in
            let descendants: UInt64?
            if case .folder(let row) = entry.item { descendants = row.childBookCount } else { descendants = nil }
            return DirectorySortEntry(
                id: entry.id, name: entry.name, relativePath: entry.relativePath,
                folderDescendants: descendants, lastRead: entry.lastRead, modified: entry.modified)
        }
        return libraryDirectoryOrder(rows: rows, sort: sort).compactMap { byID[$0] }
    }
}

extension ReaderIndex {
    public func folderEntries(_ location: LibraryLocation, sort: LibrarySort) throws -> [LibraryEntry] {
        try FolderRead.entries(
            session.readUsers(lease) { try FolderRead.page($0, scope: self.lease.scope, location: location) }, sort: sort)
    }

    public func folderDestinations(_ location: LibraryLocation) throws -> [LibraryEntry] {
        try FolderRead.entries(session.readUsers(lease) { try FolderRead.destinations($0, scope: self.lease.scope, location: location) })
    }
}

extension ReaderIndex {
    public func folderUpdates(_ location: LibraryLocation, sorts: [BookSearchSort]) throws -> AsyncThrowingStream<[LibraryEntry], Error> {
        try Task.checkCancellation()
        let scope = lease.scope
        let (stream, sink) = AsyncThrowingStream.makeStream(of: [LibraryEntry].self, bufferingPolicy: .bufferingNewest(1))
        let observation = ValueObservation.tracking { try FolderRead.page($0, scope: scope, location: location) }
            .removeDuplicates()
        let token = try session.observeUsers(lease, observation) { result in
            do {
                // The observation receiver runs outside the database writer.
                let entries = try FolderRead.entries(result.get(), sort: sorts.isEmpty ? .reading : nil)
                sink.yield(LibraryQueryRules.sortedDirectory(entries, sorts: sorts))
            } catch {
                sink.finish(throwing: error)
            }
        }
        sink.onTermination = { _ in token.cancel() }
        return stream
    }
}
