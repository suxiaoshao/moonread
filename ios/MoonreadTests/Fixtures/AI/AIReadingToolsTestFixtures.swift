import AISDKProvider
import MoonreadCoreBindings
import MoonreadDataTypes
import SwiftData
import XCTest

@testable import Moonread
@testable import MoonreadAI
@testable import MoonreadData

@MainActor class AIReadingToolsFixture: XCTestCase {
    func fixture(paragraphs: Int = 8, text: String? = nil) async throws -> (
        URL, AppDataService, ImportText, UserRowsFixture, AIReadingTools
    ) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("book.txt")
        try (text ?? ("第一章 月\n\n" + String(repeating: "甲乙丙丁你好。\n", count: paragraphs) + "第二章 星\n再次阅读\n")).write(
            to: file, atomically: true, encoding: .utf8)
        let core = try makeReaderIndexFixture(at: root.appendingPathComponent("db"))
        let book = try importBookFixture(core, filePath: file.path, title: "Book")
        let store = UserRowsFixture(index: core)
        let reader = AppDataService(
            core: core, sourceDefaultsSuite: "AI-\(root.lastPathComponent)")
        let shelf = try await reader.shelf.registerLibraryShelf(root)
        try await reader.shelf.refreshLibraryShelf(shelf)
        let fileEntry = try await reader.scopedReads.allLibraryBooks(shelf).first!
        try core.linkLibraryFile(fileId: fileEntry.id, bookId: book.id)
        return (root, reader, book, store, AIReadingTools(reader: reader))
    }
    func invoke(_ tools: AIReadingTools, _ name: String, _ args: [String: JSONValue])
        async throws -> JSONValue
    {
        let tool = try XCTUnwrap(tools.definitions().first { $0.name == name })
        let value = JSONValue.object(args)
        let validation = await tool.sdkTool.inputSchema.resolve().validate(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)))
        if case .failure(let error) = validation { throw error }
        guard let execute = tool.sdkTool.execute else { throw AIAgentFailure.invalidTool }
        do {
            return try await execute(value, .init(toolCallId: UUID().uuidString, messages: [])).resolve()
        } catch let error as AIToolError {
            return AIAgentRuntime.errorResult(error.code, field: error.field, message: error.message)
        } catch let error where ReaderError(bridging: error) == .InvalidRange { return AIAgentRuntime.errorResult("invalid_argument") }

    }

}
