import AISDKProvider
import MoonreadCoreBindings
import MoonreadDataTypes
import SwiftData
import XCTest

@testable import MoonreadAI
@testable import MoonreadData

@MainActor final class AIReadingToolsTests: XCTestCase {
    func testFilterShelfResolutionKeepsAmbiguityAndResolvesOnlyLocalIDs() throws {
        let input = try JSONDecoder().decode(
            AIBookFilterInput.self,
            from: Data(
                """
                {"nodes":[{"kind":"group","relation":"all"},{"kind":"shelf","parent":0,"values":["Fixture"]}],"sorts":[]}
                """.utf8))
        let first = LibraryShelf(
            id: "first", name: "Fixture", bookmark: Data(), location: "external", builtin: false, error: nil, bookCount: 0)
        let second = LibraryShelf(
            id: "second", name: "Fixture", bookmark: Data(), location: "icloud", builtin: false, error: nil, bookCount: 0)
        let unresolved = AIBookFilterSuggestion(filter: input, shelves: [])
        let choices = unresolved.resolveShelves([first, second])
        XCTAssertFalse(choices.complete)
        XCTAssertEqual(choices.choices.first?.candidates.map(\.id), [first.id, second.id])
        let selection = unresolved.resolveShelves([first, second], selected: [Data("Fixture".utf8): second.id])
        XCTAssertEqual(try selection.configuration(unresolved).root.children.first?.values, [.text(second.id)])
        let saved = AIBookFilterSuggestion(
            filter: input, shelves: [.init(name: first.name, reference: AIBookFilterSuggestion.shelfReference(first))])
        XCTAssertEqual(try saved.resolveShelves([first, second]).configuration(saved).root.children.first?.values, [.text(first.id)])
        XCTAssertFalse(saved.resolveShelves([second]).complete, "A same-name replacement needs a new local choice")
        XCTAssertEqual(saved.resolveShelves([]).unavailable, [first.name])
    }

    // S131: AI 准备未完整书籍必须列出准确确认对象，不遗漏或重复授权范围。
    func testPreparationConfirmationIncludesEveryIncompleteBookOnce() async throws {
        var visited: [String] = []
        let prompt = try await AIReadingTools.preparationConfirmation(["a", "ready", "b", "a"]) { ref in
            visited.append(ref)
            return ref == "ready" ? nil : (ref == "a" ? "第一本" : "第二本")
        }
        XCTAssertEqual(visited, ["a", "ready", "b"])
        XCTAssertTrue(try XCTUnwrap(prompt).contains("《第一本》、《第二本》"))
        let unnecessary = try await AIReadingTools.preparationConfirmation(["ready"]) { _ in nil }
        XCTAssertNil(unnecessary)
    }
}
