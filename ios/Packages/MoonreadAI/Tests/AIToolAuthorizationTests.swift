import AISDKProvider
import AISDKProviderUtils
import MoonreadCoreBindings
import SwiftUI
import UIKit
import XCTest

@testable import MoonreadAI

final class AIToolAuthorizationTests: AgentRuntimeFixture {
    // S007: 拒绝执行确认后实际写入副作用为零；保留行为计数。
    func testConfirmationDenialDoesNotExecute() async throws {
        let repository = try await makeRepository("deny")
        let counter = AgentCounter()
        let model = AgentModel([call(), text("未下载")])
        let configuration = config(model)
        var requestID: String?
        let runtime = try await AIAgentRuntime(
            id: "deny", store: AIAgentStore(repository: repository),
            tools: [tool(counter: counter, confirmation: "Download?")], resolve: { configuration },
            observe: { event in
                defer { TestFixtureEvents.changed() }
                requestID = event.confirmation?.id ?? requestID
            })
        try await runtime.enqueue("读正文")
        await awaitState { !(requestID == nil) }
        XCTAssertNotNil(requestID)
        // Presentation relies on this: awaiting approval is still a running task.
        XCTAssertTrue(runtime.isRunning)
        XCTAssertEqual(runtime.head.status, .waitingConfirmation)
        runtime.answer(requestID ?? "", approved: false)
        await runtime.wait()
        let count = await counter.count
        XCTAssertEqual(count, 0)
        XCTAssertEqual(runtime.head.status, .completed)
    }

    // S008: 确认/去重作用域属于操作和回合，不因复用 call ID 继承旧批准或误吞合法新操作。
    func testToolCallIDReuseAcrossStepsExecutesAgain() async throws {
        do {

            let repository = try await makeRepository("reuse")
            let counter = AgentCounter()
            let configuration = config(AgentModel([call("same"), call("same"), text("完成")]))
            let runtime = try await AIAgentRuntime(
                id: "reuse", store: AIAgentStore(repository: repository),
                tools: [tool(counter: counter)], resolve: { configuration })
            try await runtime.enqueue("读取两次")
            await runtime.wait()
            XCTAssertEqual(runtime.head.status, .completed)
            let count = await counter.count
            XCTAssertEqual(count, 2)

        }
        // Denial never becomes a blanket decision for a later operation or user turn.
        for followUp in [false, true] {

            let repository = try await makeRepository("follow-denial")
            let counter = AgentCounter()
            let configuration = config(
                AgentModel(
                    followUp
                        ? [call("same"), text("未准备"), call("same"), text("已准备")]
                        : [call("first"), call("second"), text("已准备")]))
            var confirmations: [String] = []
            let runtime = try await AIAgentRuntime(
                id: "follow-denial", store: AIAgentStore(repository: repository),
                tools: [tool(counter: counter, confirmation: "Prepare?")], resolve: { configuration },
                observe: { event in
                    defer { TestFixtureEvents.changed() }
                    if let id = event.confirmation?.id, !confirmations.contains(id) {
                        confirmations.append(id)
                    }
                })
            try await runtime.enqueue("读正文")
            await awaitState { !(confirmations.isEmpty) }
            let first = try XCTUnwrap(confirmations.first)
            if followUp { try await runtime.enqueue("现在准备正文", mode: .followUp) }
            runtime.answer(first, approved: false)
            await awaitState { !(confirmations.count < 2) }
            guard confirmations.count == 2 else {
                runtime.stop()
                await runtime.wait()
                XCTFail("Follow-up must request fresh confirmation")
                return
            }
            runtime.answer(confirmations[1], approved: true)
            await runtime.wait()
            XCTAssertEqual(runtime.head.status, .completed)
            XCTAssertTrue(runtime.head.queue.isEmpty)
            let count = await counter.count
            XCTAssertEqual(count, 1)
            let users = try await runtime.history().filter { $0.userText != nil }
            XCTAssertEqual(users.count, followUp ? 2 : 1)
            if followUp { XCTAssertNotEqual(users[0].turn, users[1].turn) }

        }

        do {
            let repository = try await makeRepository("no-tools")
            let model = AgentModel([text("回答")])
            let configuration = config(model, tools: false)
            let runtime = try await AIAgentRuntime(
                id: "no-tools", store: AIAgentStore(repository: repository),
                tools: [tool(counter: AgentCounter())], resolve: { configuration })
            try await runtime.enqueue("你好")
            await runtime.wait()
            let requests = await model.requests
            XCTAssertTrue(
                requests.first?.tools?.isEmpty ?? true,
                "A model without declared tool support gets no tools")
        }

    }
}
extension AIToolAuthorizationTests {
    func testInteractiveGuideCombinesOnlyRequestedTopics() async throws {
        let tool = try XCTUnwrap(AIInteractiveGuide.tools.first)
        func guide(_ arguments: JSONValue) async throws -> String {
            let result = try await tool.run(arguments, options: .init(toolCallId: "guide", messages: []))
            return try XCTUnwrap(result.output.object["instructions"]?.string)
        }
        let mixed = try await guide(["kind": "graph", "also": "layout"])
        for tag in ["<Graph ", "<Card ", "<Grid>", "<Source "] { XCTAssertTrue(mixed.contains(tag)) }
        XCTAssertFalse(mixed.contains("<Flashcard "))
        XCTAssertFalse(mixed.contains("<Chart "))
        let practice = try await guide(["kind": "practice"])
        XCTAssertTrue(practice.contains("<Flashcard "))
        XCTAssertFalse(practice.contains("<Graph "))
        let repeated = try await guide(["kind": "practice", "also": "practice"])
        XCTAssertEqual(practice, repeated)
    }

    func testInteractiveGraphFitsCompactWidthAndRejectsAmbiguousIdentities() throws {
        func graph(_ vertices: [[String]]) throws -> AIWidgetGraph.Network {
            let node = try AIWidgetNode([
                "tag": "Graph", "props": ["nodes": vertices, "edges": [] as [[String]]], "children": [] as [[String: Any]],
            ])
            return try XCTUnwrap(AIWidgetGraph.Network(node))
        }
        XCTAssertThrowsError(try graph([["é", "甲"], ["e\u{301}", "乙"]]))
        for count in 1...8 {
            let network = try graph((0..<count).map { [String($0), String($0)] })
            let size = CGSize(width: AIWidgetGraph.Network.minimumWidth, height: network.height)
            let bounds = CGRect(origin: .zero, size: size)
            let target = AIWidgetGraph.Network.buttonSize
            let buttons = network.centers(in: size).map {
                CGRect(x: $0.x - target.width / 2, y: $0.y - target.height / 2, width: target.width, height: target.height)
            }
            for (i, button) in buttons.enumerated() {
                XCTAssertTrue(bounds.contains(button))
                XCTAssertFalse(buttons.prefix(i).contains(where: { $0.intersects(button) }))
            }
        }
    }

    func testInteractiveGuideRequiresToolResultInThisTurnAndPreservesPlainReplay() async throws {
        let owner = UUID().uuidString
        let repository = try await makeRepository(owner)
        let textReply = """
            调整阅读计划。
            ```moonui
            function update(state,event){const s=state||{n:20};if(event.id==="minutes"){s.n=event.value;}return s;}
            <VStack><Slider id="minutes" label="分钟" min={5} max={60} initial={s.n}/></VStack>
            ```
            """
        let model = AgentModel([
            [
                .streamStart(warnings: []),
                .toolCall(.init(toolCallId: "one", toolName: "interactive_guide", input: #"{"kind":"controls"}"#)),
                .finish(finishReason: .init(unified: .toolCalls), usage: .init(), providerMetadata: nil),
            ],
            text(textReply),
        ])
        let configuration = config(model)
        let runtime = try await AIAgentRuntime(
            id: owner, store: AIAgentStore(repository: repository),
            tools: AIInteractiveGuide.tools, resolve: { configuration })
        try await runtime.enqueue("请给我一个可调计划")
        await runtime.wait()
        let entries = try await runtime.history()
        let turn = try XCTUnwrap(AIConversationTurn.committed(entries).last)
        XCTAssertEqual(turn.outcome, .completed)
        XCTAssertEqual(turn.answer, textReply)
        let block = try XCTUnwrap(AIInteractiveBlock.split(turn, active: false))
        XCTAssertEqual(block.text, "调整阅读计划。")
        XCTAssertTrue(block.block.complete)
        XCTAssertFalse(block.block.live)
        let disabled = AIMessageRow.project(turn, active: false, confirmations: [], expanded: false)
        XCTAssertEqual(disabled.compactMap { $0.nativeText?.text }, [block.text])
        let enabled = AIMessageRow.project(turn, active: false, confirmations: [], expanded: false, interactiveEnabled: true)
        XCTAssertEqual(
            enabled.filter {
                if case .interactive = $0.content { return true }
                return false
            }.count, 1)
        var splitFence = turn
        let last = splitFence.process.count - 1
        for length in 1...4 {
            splitFence.process[last].text = String(textReply.dropLast(length))
            let streaming = try XCTUnwrap(AIInteractiveBlock.split(splitFence, active: true))
            XCTAssertEqual(streaming.block.source, block.block.source)
            XCTAssertFalse(streaming.block.complete)
            XCTAssertTrue(try XCTUnwrap(AIInteractiveBlock.split(splitFence, active: false)).block.interrupted)
        }
        var noGuide = turn
        noGuide.process.removeAll { $0.kind == .tool }
        XCTAssertNil(AIInteractiveBlock.split(noGuide, active: true))
        let calls = await model.count
        XCTAssertEqual(calls, 2)
    }
}
