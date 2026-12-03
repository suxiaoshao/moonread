import GRDB
import MoonreadCoreBindings
import MoonreadDataTypes
import XCTest

@testable import Moonread
@testable import MoonreadData

final class ReaderErrorBridgeTests: XCTestCase {
    func testDataErrorsPersistAndReadAsReleased() throws {
        let samples: [(DataError, String)] = [
            (.notFound, #"{"kind":"not_found"}"#),
            (.invalidRange, #"{"kind":"invalid_range"}"#),
            (.invalidValue, #"{"kind":"invalid_settings"}"#),
            (.sourceChanged, #"{"kind":"source_changed"}"#),
            (.importBusy, #"{"kind":"import_busy"}"#),
            (.paused, #"{"kind":"paused"}"#),
            (.emptyBook, #"{"kind":"empty_book"}"#),
            (.textCapacityExceeded, #"{"kind":"text_capacity_exceeded"}"#),
            (.metadataExchange(message: "封面文件缺失"), #"{"kind":"metadata_exchange","message":"封面文件缺失"}"#),
        ]
        for (error, json) in samples {
            let released = try decodeImportError(json: json)
            let bridged = try XCTUnwrap(ReaderError(bridging: error))
            XCTAssertEqual(try encodeImportError(error: bridged), json)
            XCTAssertEqual(DataError(released), error)
            XCTAssertEqual(ReaderError(bridging: released), released)
            XCTAssertEqual(ReaderMessages.error(error), ReaderMessages.error(released))
            XCTAssertEqual(error.localizedDescription, released.localizedDescription)
        }

        let databaseError = DatabaseError(resultCode: .SQLITE_FULL)
        let fileError = CocoaError(.fileReadNoPermission)
        XCTAssertNil(ReaderError(bridging: fileError))
        XCTAssertNil(DataError(.BinaryContent))
        XCTAssertEqual(
            try encodeImportError(error: ReaderIndex.streamImportFailure(databaseError, cancelled: false)),
            #"{"kind":"storage","message":"DatabaseError"}"#)
        XCTAssertEqual(ReaderIndex.streamImportFailure(DataError.sourceChanged, cancelled: true), .Paused)
        XCTAssertEqual(
            try encodeImportError(error: SourceImportWork.importFailure(fileError)),
            #"{"kind":"io","message":"NSCocoaErrorDomain:257"}"#)
        XCTAssertEqual(SourceImportWork.importFailure(DataError.importBusy), .ImportBusy)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("synthetic.txt")
        try Data("Chapter 1\nSynthetic text.\n".utf8).write(to: source)
        let index = try makeReaderIndexFixture(at: root.appendingPathComponent("db"))
        let control = try index.createImport(title: "Synthetic")
        // A mismatched digest fails inside the stream while this generation can still write its error row.
        let priorDigest = String(repeating: "0", count: 64)
        XCTAssertThrowsError(
            try index.streamImport(control: control, filePath: source.path, expectedRawSha256: priorDigest, encodingOverride: "utf-8")
        ) { error in
            XCTAssertEqual(error as? ReaderError, .SourceChanged)
        }
        let stored = try index.read { db in
            try String.fetchOne(db, sql: "SELECT error FROM main.import_jobs WHERE book_id=?", arguments: [control.bookId()])
        }
        XCTAssertEqual(stored, #"{"kind":"source_changed"}"#)
        let preparation = try index.importState(bookId: control.bookId()).preparation
        guard case .failed(detail: .reported(error: .SourceChanged)) = preparation else {
            return XCTFail("The saved variant must still produce the released preparation failure")
        }
    }
}
