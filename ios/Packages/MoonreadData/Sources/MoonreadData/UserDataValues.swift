import CoreData
import Foundation
import MoonreadCoreBindings
import MoonreadDataTypes
import SwiftData

public struct StoredValue: Codable, Sendable {
    public var updated: Int64
    public var token: String
    public var value: String

    public init(updated: Int64, token: String, value: String) {
        self.updated = updated
        self.token = token
        self.value = value
    }
}
public struct PositionSourceHint: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case managedICloud = "managed_icloud", managedLocal = "managed_local", external }
    public var source_kind: Kind
    public var relative_path: String
    public var file_name: String
    public var byte_size: UInt64?
    public var decoding: String
    var hasValidShape: Bool {
        (try? validateRelativePath(path: relative_path, allowRoot: false)) != nil && relative_path.utf8.count <= 4096
            && relative_path.split(separator: "/").last.map(String.init) == file_name && file_name.utf8.count <= 1024
            && decoding.utf8.count <= 64 && file_name.lowercased().hasSuffix(".txt") && (byte_size.map { $0 <= UInt64(Int64.max) } ?? true)
    }
    public var isValid: Bool { hasValidShape && (try? normalizeSourceDecoding(decoding: decoding)) == decoding }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: UserSyncJSON.Key.self)
        try c.encode(source_kind, forKey: .init("source_kind"))
        try c.encode(relative_path, forKey: .init("relative_path"))
        try c.encode(file_name, forKey: .init("file_name"))
        try c.encode(byte_size, forKey: .init("byte_size"))
        try c.encode(decoding, forKey: .init("decoding"))
    }

    public init(source_kind: Kind, relative_path: String, file_name: String, byte_size: UInt64? = nil, decoding: String) {
        self.source_kind = source_kind
        self.relative_path = relative_path
        self.file_name = file_name
        self.byte_size = byte_size
        self.decoding = decoding
    }
}
public struct PositionValue: Codable, Equatable, Sendable {
    public var content_key: String
    public var offset: UInt64
    var source_hint: PositionSourceHint? = nil
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: UserSyncJSON.Key.self)
        try c.encode(content_key, forKey: .init("content_key"))
        try c.encode(offset, forKey: .init("offset"))
        try c.encode(source_hint, forKey: .init("source_hint"))
    }

    public init(content_key: String, offset: UInt64, source_hint: PositionSourceHint? = nil) {
        self.content_key = content_key
        self.offset = offset
        self.source_hint = source_hint
    }
}
/// The only position candidate/reduction used before and after pending promotion.
/// Keep the original StoredValue when it wins; reads must not rewrite sync payloads.
public struct PositionCandidate: Sendable {
    public let stored: StoredValue
    public let value: PositionValue
    let sourceKey: String
    public init(_ stored: StoredValue) throws {
        self.stored = stored
        value = try UserSyncJSON.decode(PositionValue.self, stored.value, as: UserSyncJSON.position, envelope: false)
        sourceKey = value.content_key
    }
    public init(projection: [String: Any]) throws {
        guard let updated = projection["updated"] as? NSNumber, let token = projection["token"] as? String else {
            throw UserSyncCompatibilityError()
        }
        var body = projection
        body.removeValue(forKey: "updated")
        body.removeValue(forKey: "token")
        try self.init(
            StoredValue(
                updated: updated.int64Value, token: token,
                value: String(decoding: JSONSerialization.data(withJSONObject: body), as: UTF8.self)))
    }
    private init(stored: StoredValue, value: PositionValue, sourceKey: String) {
        self.stored = stored
        self.value = value
        self.sourceKey = sourceKey
    }
    public func rekeyed(to key: String) throws -> Self {
        guard key != value.content_key else { return self }
        var value = value
        value.content_key = key
        var stored = stored
        stored.value = try UserSyncJSON.encode(value)
        return Self(stored: stored, value: value, sourceKey: sourceKey)
    }
    public static func sameUpdate(_ previous: StoredValue, _ incoming: StoredValue) throws -> Bool {
        guard previous.updated == incoming.updated else { return false }
        return try Self(previous).value == Self(incoming).value
    }
    public static func winner(_ previous: Self?, _ incoming: Self) -> Self {
        guard let previous else { return incoming }
        return (previous.stored.updated, previous.stored.token) >= (incoming.stored.updated, incoming.stored.token) ? previous : incoming
    }
    public static func reduce(_ candidates: [Self]) -> [String: Self] {
        candidates.reduce(into: [:]) { result, candidate in
            let key = candidate.value.content_key
            result[key] = winner(result[key], candidate)
        }
    }
    public func projection() throws -> [String: Any] {
        var row = try JSONSerialization.jsonObject(with: Data(stored.value.utf8)) as! [String: Any]
        row["updated"] = stored.updated
        row["token"] = stored.token
        return row
    }
}

public struct ChapterValue: Codable, Sendable {
    public var content_key: String
    public var offset: UInt64
    public var title: String
    public var level: UInt32
    public var excluded: Bool

    public init(content_key: String, offset: UInt64, title: String, level: UInt32, excluded: Bool) {
        self.content_key = content_key
        self.offset = offset
        self.title = title
        self.level = level
        self.excluded = excluded
    }
}
public struct ClearValue: Codable, Sendable {
    public var book: String?
    public var session: String?
    public var through: Int64
    public var ids: Set<String>
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: UserSyncJSON.Key.self)
        try c.encode(book, forKey: .init("book"))
        try c.encode(session, forKey: .init("session"))
        try c.encode(through, forKey: .init("through"))
        try c.encode(ids.sorted(), forKey: .init("ids"))
    }

    public init(book: String? = nil, session: String? = nil, through: Int64, ids: Set<String>) {
        self.book = book
        self.session = session
        self.through = through
        self.ids = ids
    }
}
