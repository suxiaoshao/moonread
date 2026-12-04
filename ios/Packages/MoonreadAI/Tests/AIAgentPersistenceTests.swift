import AISDKProvider
import AISDKProviderUtils
import Litext
import MarkdownView
import MoonreadCoreBindings
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import MoonreadAI

final class AIAgentPersistenceAgentRuntimeTests: AgentRuntimeFixture {
    func testBookListThumbnailCommitsLocallyAndNeverReplaysToModel() async throws {
        let owner = UUID().uuidString
        let repository = try await makeRepository(owner)
        let store = AIAgentStore(repository: repository)
        let ref = AIReference.make("f", "fixture")
        let bytes = imageBytes()
        let model = AgentModel([
            [
                .streamStart(warnings: []),
                .toolCall(.init(toolCallId: "books", toolName: "show_books", input: "{\"refs\":[\"\(ref)\"]}")),
                .finish(finishReason: .init(unified: .toolCalls), usage: .init(), providerMetadata: nil),
            ], text("完成"),
        ])
        let definition = AIAgentTool(
            name: "show_books", description: "Book list fixture", input: AIShowBookListInput.self,
            executeBookList: { input in
                let attachment = try await AIImageStore.shared.save(bytes, owner: owner)
                let item = AIShownBooksResult.Item(ref: input.refs[0], title: "Fixture", author: nil)
                return (
                    .init(data: .init(items: [item])),
                    [.init(book: item, needsDownload: false, progress: 0.37, coverSeed: nil, thumbnail: attachment.id)]
                )
            })
        let configuration = config(model)
        let runtime = try await AIAgentRuntime(id: owner, store: store, tools: [definition], resolve: { configuration })
        try await runtime.enqueue("展示")
        await runtime.wait()
        XCTAssertEqual(runtime.head.status, .completed)
        let entries = try await store.all(owner)
        let results = entries.flatMap { AICommittedResultDecoder.results($0, sessionID: owner) }
        guard case .bookList(let books) = try XCTUnwrap(results.first).body else { return XCTFail("Expected a committed book list") }
        let item = try XCTUnwrap(books.first)
        let thumbnail = try XCTUnwrap(item.thumbnail)
        XCTAssertEqual(item.book.ref, ref)
        let read = try await repository.assetBytes(thumbnail, sessionID: owner)
        XCTAssertEqual(read, bytes)
        let requests = await model.requests
        let replay = String(decoding: try JSONEncoder().encode(try XCTUnwrap(requests.last).prompt), as: UTF8.self)
        XCTAssertTrue(replay.contains(ref))
        XCTAssertFalse(replay.contains(thumbnail))
        XCTAssertFalse(replay.contains("0.37"))
        try await repository.delete(owner)
        await AIImageStore.shared.forget(owner)
    }

    // S006: 一次工具回合提交成对调用/结果并可重载；只用假模型，不重跑四协议 wire 循环。
    func testToolLoopPersistsPairsAndCanReload() async throws {
        let repository = try await makeRepository("one")
        let counter = AgentCounter()
        let store = AIAgentStore(repository: repository)
        let model = AgentModel([call(), text("答案")])
        let configuration = config(model)
        let runtime = try await AIAgentRuntime(
            id: "one", store: store, tools: [tool(counter: counter)], resolve: { configuration })
        try await runtime.enqueue("问题")
        await runtime.wait()
        XCTAssertEqual(runtime.head.status, .completed)
        let count = await counter.count
        XCTAssertEqual(count, 1)
        let requests = await model.count
        XCTAssertEqual(requests, 2)
        let history = try await runtime.history()
        XCTAssertEqual(history.count, 4)
        let encoded = String(decoding: try JSONEncoder().encode(history), as: UTF8.self)
        XCTAssertTrue(encoded.contains("tool-call"))
        XCTAssertTrue(encoded.contains("tool-result"))
        XCTAssertTrue(encoded.contains("答案"))
        let reload = try await AIAgentRuntime(
            id: "one", store: store, tools: [], resolve: { configuration })
        XCTAssertFalse(reload.isRunning)
        let storedHistory2 = try await reload.history()
        XCTAssertEqual(storedHistory2.count, 4)
    }

    // S019: 重启只修复中断记录，不自动执行已落盘的待办工具或发送；分页断言移入 S171。
    func testRestartRepairsDurablePendingCallWithoutExecuting() async throws {
        let repository = try await makeRepository("crash")
        let store = AIAgentStore(repository: repository)
        var head = AIAgentHead()
        head.status = .waitingConfirmation
        head.pendingCalls = [.init(id: "c", name: "lookup", input: .object([:]))]
        try await store.commit("crash", head: head)
        let configuration = config(AgentModel([text("unused")]))
        let runtime = try await AIAgentRuntime(
            id: "crash", store: store, tools: [], resolve: { configuration })
        XCTAssertEqual(runtime.head.status, .interrupted)
        XCTAssertTrue(runtime.head.pendingCalls.isEmpty)
        let storedHistory6 = try await runtime.history()
        XCTAssertEqual(storedHistory6.count, 2)
    }

    // S036: 运行中转为普通会话不重放工具，原队列和附件仍归原会话；这是实际重复写入风险。
    func testListingKeepsRuntimeQueueToolCallAndCommittedImageWithoutReplay() async throws {
        let id = UUID().uuidString
        let repository = try await makeRepository(id)
        let store = AIAgentStore(repository: repository)
        let gate = SessionToolGate()
        let counter = AgentCounter()
        let model = AgentModel([call(), text("finished")])
        let configuration = config(model)
        let bytes = imageBytes()
        let tool = AIAgentTool(
            name: "lookup", description: "held image tool", input: AgentEmptyInput.self,
            execute: { _ in
                await counter.increment()
                await gate.park()
                return AIToolResponse(
                    data: SessionImageOutput(attachment: try await AIImageStore.shared.save(bytes, owner: id))
                )
            })
        let runtime = try await AIAgentRuntime(
            id: id, store: store, tools: [tool], resolve: { configuration })
        try await runtime.enqueue("first")
        await gate.whenStarted()
        let started = await gate.started
        XCTAssertTrue(started)
        XCTAssertTrue(runtime.isRunning)
        let originalIDs = try await store.all(id).map(\.id)
        try await runtime.enqueue("next", mode: .followUp)
        try await repository.list(id)
        let listed = try await repository.session(id)
        let queued = try await store.head(id)
        XCTAssertTrue(listed.listed)
        XCTAssertNil(listed.origin)
        XCTAssertEqual(queued.queue.first?.text, "next")
        XCTAssertEqual(queued.pendingCalls.first?.id, "call")
        await gate.release()
        await runtime.wait()
        let executions = await counter.count
        let requests = await model.count
        XCTAssertEqual(executions, 1)
        XCTAssertEqual(requests, 3)
        XCTAssertEqual(runtime.head.status, .completed)
        let entries = try await store.all(id)
        XCTAssertEqual(Array(entries.prefix(originalIDs.count).map(\.id)), originalIDs)
        XCTAssertEqual(entries.filter { $0.userText == "next" }.count, 1)
        let output = try XCTUnwrap(
            AIConversationTurn.project(entries, head: runtime.head, running: false).flatMap(\.process)
                .first { $0.kind == .tool }?.output)
        let imageRef = try XCTUnwrap(
            output.object["data"]?.object["attachment"]?.object["attachmentRef"]?.string)
        let actual = try await repository.assetBytes(imageRef, sessionID: id)
        XCTAssertEqual(actual, bytes)
        try await repository.delete(id)
        await AIImageStore.shared.forget(id)
    }
}
