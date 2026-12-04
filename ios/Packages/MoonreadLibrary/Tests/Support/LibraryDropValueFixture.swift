import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadLibrary
import UniformTypeIdentifiers
import XCTest

@testable import MoonreadData

@MainActor class LibraryDropValueFixture: XCTestCase {
    func entry(_ path: String, directory: Bool = false) -> LibraryEntry {
        .init(
            id: path, shelfId: "builtin", shelfName: "Builtin", relativePath: path,
            parentPath: (path as NSString).deletingLastPathComponent,
            name: (path as NSString).lastPathComponent,
            size: 0, modified: 0, lastRead: 0,
            item: directory
                ? .folder(row: .init(childBookCount: 0, coverPreviews: []))
                : .book(
                    row: .init(
                        resolution: .unidentified(fileId: path), needsDownload: false,
                        positionUtf8: 0, byteCount: 0, chapterTitle: nil, preferred: false, metadata: nil, cardMetadata: nil)))
    }
}
