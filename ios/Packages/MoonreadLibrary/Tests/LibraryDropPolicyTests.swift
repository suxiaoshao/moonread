import MoonreadCoreBindings
import MoonreadDataTypes
import UniformTypeIdentifiers
import XCTest

@testable import MoonreadLibrary

final class LibraryDropTests: LibraryDropValueFixture {
    // S253: 文件移动目标不能为自身/后代或不可用源；当前 Swift policy 未与 Rust 共享，保留到生产规则迁移完成，禁止提前删覆盖。
    func testMovePolicyUsesPathSegments() {
        let folder = entry("a", directory: true)
        for path in ["", "a", "a/child"] {
            XCTAssertFalse(
                LibraryDropPolicy.canMove(
                    folder, to: .init(shelfID: "builtin", path: path), available: true))
        }
        XCTAssertTrue(
            LibraryDropPolicy.canMove(folder, to: .init(shelfID: "builtin", path: "ab"), available: true))
        XCTAssertTrue(
            LibraryDropPolicy.canMove(folder, to: .init(shelfID: "external", path: "a"), available: true))
        XCTAssertFalse(
            LibraryDropPolicy.canMove(folder, to: .init(shelfID: "external"), available: false))
        XCTAssertFalse(
            LibraryDropPolicy.canMove(
                entry("a/book.txt"), to: .init(shelfID: "builtin", path: "a"), available: true))
    }
}
