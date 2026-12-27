import Foundation
import GRDB
import MoonreadCoreBindings
import MoonreadDataTypes

/// One current, stored value per content identity. Never infer a manual status from reading progress.
public struct ManagedBookMetadata: Identifiable, Equatable, Sendable {
    public var id: String { value.sha }
    public let value: BookMetadata
    public let lease: DataSessionLease
    public let names: [String]
    public let previousName: String?
    public let historicalTitle: String?
    public let hasPosition: Bool

    public var title: String {
        if let name = names.first { return URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent }
        if let historicalTitle, !historicalTitle.isEmpty { return historicalTitle }
        if let previousName { return URL(fileURLWithPath: previousName).deletingPathExtension().lastPathComponent }
        return ""
    }

    public static func identifiers(for books: [Self]) -> [String: String] {
        var result = [String: String]()
        for (title, group) in Dictionary(grouping: books, by: \.title) where title.isEmpty || group.count > 1 {
            var length = 6
            while length < 64 && Set(group.map { $0.id.prefix(length) }).count != group.count { length += 2 }
            for item in group { result[item.id] = String(item.id.prefix(length)).uppercased() }
        }
        return result
    }

    public func matches(_ query: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty
            || ([title, id, previousName ?? "", historicalTitle ?? "", value.author, value.synopsis] + names + value.tags)
                .contains { $0.localizedStandardContains(text) }
    }
}

extension ReaderIndex {
    public func managedBookMetadata() throws -> [ManagedBookMetadata] {
        try session.readUsers(lease) { db in
            let keys = try String.fetchAll(
                db,
                sql: """
                    SELECT book_key FROM usr.metadata_current
                    WHERE source_partition=0 AND length(book_key)=64 AND book_key NOT GLOB '*[^0-9a-f]*'
                    """)
            guard !keys.isEmpty else { return [] }
            let json = try UserSyncJSON.encode(keys)
            let current = try MetadataExchangeRows.current(db, keys: json)
            var names = [String: [String]]()
            for row in try Row.fetchAll(
                db,
                sql: """
                    SELECT * FROM (SELECT \(Self.indexedSourceSHA) AS sha,f.name FROM main.library_files f WHERE f.directory=0)
                    WHERE sha IN (SELECT value FROM json_each(?)) ORDER BY name
                    """, arguments: [json])
            {
                names[row["sha"], default: []].append(row["name"])
            }
            let hints = try Row.fetchAll(
                db,
                sql: """
                    SELECT k.value AS sha,p.file_name,r.position_updated_ms,
                      (SELECT CASE n.kind WHEN 'fact' THEN f.title_at_reading ELSE s.title_at_reading END
                       FROM usr.reading_contribution_head n
                       LEFT JOIN usr.reading_fact f ON n.kind='fact' AND f.partition=n.source_partition AND f.fact_id=n.id
                       LEFT JOIN usr.reading_segment s ON n.kind='segment' AND s.partition=n.source_partition AND s.segment_id=n.id
                       WHERE n.book_key=k.value ORDER BY n.started_ms DESC,n.kind,n.id LIMIT 1) AS title
                    FROM json_each(?) k
                    LEFT JOIN usr.reading_current r ON r.book_key=k.value
                    LEFT JOIN usr.position_candidate p ON p.partition=r.position_partition AND p.record_id=r.position_id
                    """, arguments: [json])
            var result = [ManagedBookMetadata]()
            for row in hints {
                let sha: String = row["sha"]
                guard let item = current[sha], item.value != .emptyMetadata(sha) else { continue }
                result.append(
                    .init(
                        value: item.value, lease: self.lease, names: names[sha] ?? [],
                        previousName: row["file_name"], historicalTitle: row["title"],
                        hasPosition: (row["position_updated_ms"] as Int64? ?? 0) > 0))
            }
            return result.sorted {
                let order = $0.title.localizedStandardCompare($1.title)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
        }
    }

    public func clearBookMetadata(_ items: [ManagedBookMetadata], device: String, now: () -> Int64) throws
        -> ([BookMetadataEditPlan], [UserValueRows.CoverCopy])
    {
        try session.writeUsers(lease) { db in
            try validateManagedMetadata(db, items)
            let plans = try items.map { try BookMetadataEditPlan.make(base: $0.value, edited: .emptyMetadata($0.id)) }
            let copies = try UserValueRows.putMetadata(
                db, plans.map { .init(plan: $0, cover: nil) },
                device: device, now: now(), scope: lease.scope)
            return (plans, copies)
        }
    }

    func validateManagedMetadata(_ db: Database, _ items: [ManagedBookMetadata]) throws {
        guard !items.isEmpty, items.allSatisfy({ $0.lease == lease }) else { throw ReadingDataError.changed }
        let json = try UserSyncJSON.encode(items.map(\.id))
        guard try FormalMetadataRead.formalMetadataBarriers(db, keys: json).isEmpty else { throw UserSyncCompatibilityError() }
        let current = try MetadataExchangeRows.current(db, keys: json)
        for item in items {
            guard let row = current[item.id], row.partition == 0, row.value == item.value else { throw ReadingDataError.changed }
            if case .other = row.value.status { throw UserSyncCompatibilityError() }
        }
    }
}

extension BookMetadata {
    static func emptyMetadata(_ sha: String) -> Self {
        .init(sha: sha, author: "", synopsis: "", tags: [], cover: nil, status: .unread)
    }
}
