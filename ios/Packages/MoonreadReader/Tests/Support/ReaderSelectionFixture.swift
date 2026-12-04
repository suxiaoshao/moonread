import GRDB
import MoonreadCoreBindings
import MoonreadDataTypes
import Observation
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import MoonreadData
@testable import MoonreadReader

@MainActor class ReaderSelectionFixture: XCTestCase {
    #if READER_OPEN_DIAGNOSTICS
    #endif

    func window(_ text: String) throws -> ReadingWindow {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("合成空行.txt")
        try Data(text.utf8).write(to: file)
        let core = try makeReaderIndexFixture(at: root.appendingPathComponent("db"))
        let book = try importBookFixture(core, filePath: file.path, title: "合成空行")
        let frame = try core.readerFrame(book.id, offset: 0)
        return ReadingWindow(frame: frame)
    }

}
