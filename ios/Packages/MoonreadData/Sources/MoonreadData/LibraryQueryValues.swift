import GRDB
import MoonreadCoreBindings
import MoonreadDataTypes

public struct LibraryQueryFile: Equatable, Sendable, FetchableRecord {
    public let id, shelfID, shelfName, relativePath, parentPath, name: String
    public let size: UInt64
    public let modified: Int64
    public let needsDownload: Bool

    public init(row: Row) {
        id = row["id"]
        shelfID = row["shelf_id"]
        shelfName = row["shelf_name"]
        relativePath = row["relative_path"]
        parentPath = row["parent_path"]
        name = row["name"]
        size = row["size"]
        modified = row["modified"]
        needsDownload = row["needs_download"]
    }
}

public struct LibraryQueryCover: Equatable, Sendable {
    public let id, sha256, fileExtension: String
    public let width, height: Int

    public func asset() throws -> BookCoverAsset {
        guard let width = UInt32(exactly: width), let height = UInt32(exactly: height) else { throw DataError.invalidRange }
        return .init(id: id, sha256: sha256, extension: fileExtension, width: width, height: height)
    }
}

public struct LibraryQueryBookCard: Equatable, Sendable {
    public let readingKey, bodyID: String?
    public let position, byteCount: UInt64
    public let preferred: Bool
    public let chapterTitle: String?
    public let metadata: LibraryQueryCardMetadata?
}

public struct LibraryQueryCardMetadata: Equatable, Sendable {
    public let author: String
    public let cover: LibraryQueryCover?
}
