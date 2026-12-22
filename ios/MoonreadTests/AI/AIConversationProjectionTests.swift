import AISDKProvider
import AISDKProviderUtils
import Litext
import MarkdownView
import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadLibrary
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import Moonread
@testable import MoonreadAI
@testable import MoonreadReader

final class AIConversationProjectionConversationTests: AppConversationFixture {

    // S164: 会话搜索只命中可见消息并打开正确历史页，不读未授权私有准备。
    func testConversationSearchMatchesVisibleMessagesAndOpensHistoryWindows() async throws {
        let (service, _, connection, suite) = try await fixture()
        defer { cleanup(connection, suite: suite) }
        func message(_ role: String, _ text: String, sequence: Int, turn: String) -> AIAgentEntry {
            .init(
                sequence: sequence, turn: turn, provider: "fixture", model: "fixture",
                message: .object(["role": .string(role), "content": .object(["value": .string(text)])]),
                userText: role == "user" ? text : nil, outcome: role == "assistant" ? .completed : nil)
        }
        var long: [AIAgentEntry] = []
        for index in 0..<60 {
            long.append(
                message(
                    "user", index == 3 ? "灯塔在哪里？" : "第\(index)问", sequence: long.count, turn: "t\(index)"))
            long.append(message("assistant", "第\(index)答", sequence: long.count, turn: "t\(index)"))
        }
        try await service.installFixtureSession(AISessionValue(id: "long", title: "长对话"), entries: long)
        // Reasoning, text beside a tool call, unlisted tasks and drafts are not messages to find.
        let parts: JSONValue = .array([
            .object(["type": .string("reasoning"), "text": .string("推理灯塔")]),
            .object(["type": .string("text"), "text": .string("旁白灯塔")]),
            .object([
                "type": .string("tool-call"), "toolCallId": .string("c"), "toolName": .string("search"),
                "input": .object([:]),
            ]),
        ])
        try await service.installFixtureSession(
            AISessionValue(id: "process", title: "过程"),
            entries: [
                message("user", "普通问题", sequence: 0, turn: "p"),
                .init(
                    sequence: 1, turn: "p", provider: "fixture", model: "fixture",
                    message: .object(["role": .string("assistant"), "content": .object(["parts": parts])])),
            ])
        try await service.installFixtureSession(
            AISessionValue(id: "task", title: "任务", kind: .statistics, listed: false),
            entries: [message("user", "灯塔任务", sequence: 0, turn: "k")])
        try await service.installFixtureSession(
            AISessionValue(id: "titled", title: "灯塔笔记"),
            entries: [message("user", "无关", sequence: 0, turn: "n")])
        let draft = try await created(service)
        service.updateDraft(draft.id, text: "灯塔草稿")

        let hits = try await service.searchConversations(" 灯塔 ")
        XCTAssertEqual(Set(hits.map(\.id)), ["long", "titled"])
        let hit = try XCTUnwrap(hits.first { $0.id == "long" })
        XCTAssertTrue(hit.fromUser)
        XCTAssertEqual(hit.anchor, AIConversationAnchor(sequence: 6, turn: "t3"))
        XCTAssertEqual(hit.snippet, "灯塔在哪里？")
        XCTAssertNil(hits.first { $0.id == "titled" }?.snippet, "A title match keeps the list preview")
        let answer = try await service.searchConversations("第58答")
        XCTAssertEqual(answer.first?.anchor?.sequence, 117)
        XCTAssertEqual(answer.first?.fromUser, false)

        let conversation = try XCTUnwrap(service.conversation("long"))
        XCTAssertEqual(
            conversation.entries.first?.sequence, 70, "Opening normally shows the newest page")
        await service.showMessage("long", around: try XCTUnwrap(hit.anchor))
        XCTAssertEqual(conversation.entries.first?.sequence, 0)
        XCTAssertEqual(conversation.entries.last?.sequence, 56)
        XCTAssertTrue(conversation.hasLater)
        XCTAssertFalse(conversation.hasEarlier)
        XCTAssertTrue(conversation.turns.contains { $0.id == "t3" })
        await service.loadHistory("long", toward: .later)
        XCTAssertEqual(conversation.entries.last?.sequence, 106)
        XCTAssertTrue(conversation.hasLater)
        await service.showLatest("long")
        XCTAssertFalse(conversation.hasLater)
        XCTAssertEqual(conversation.entries.last?.sequence, 119)
        XCTAssertEqual(conversation.entries.first?.sequence, 70)
    }

    // S171: 加载旧页与新消息流并发不丢已加载历史、不重复页；吸收 S012 的 keyset 边界，两个小页面。
    func testLoadedHistoryPagesSurviveStreamingNewMessagesAndTerminalUpdates() async throws {
        let (service, repository, connection, suite) = try await fixture("text-wait")
        defer { cleanup(connection, suite: suite) }
        let session = AISessionValue(title: "Long conversation")
        let history = try (0..<51).map { sequence in
            AIAgentEntry(
                sequence: sequence, turn: "old-\(sequence)", provider: "fixture", model: "fixture-model",
                message: try AIAgentEntry.json(
                    ModelMessage.user(.init(content: .text("Old message \(sequence)")))),
                userText: "Old message \(sequence)")
        }
        try await service.installFixtureSession(session, entries: history)
        let value = try XCTUnwrap(service.conversation(session.id))
        XCTAssertEqual(value.entries.count, 50)
        XCTAssertEqual(value.entries.first?.sequence, 1)
        await service.loadHistory(value.id, toward: .earlier)
        XCTAssertEqual(value.entries.count, 51)
        XCTAssertFalse(value.hasEarlier)
        XCTAssertEqual(Set(value.entries.map(\.id)).count, 51)
        service.updateDraft(value.id, text: "New message")
        service.send(value.id)
        let submission = try XCTUnwrap(value.sendTask)
        await submission.value
        await wait {
            !value.partialText.isEmpty && value.entries.contains { $0.userText == "New message" }
        }
        let oldIDs = history.map(\.id)
        XCTAssertEqual(Array(value.entries.prefix(51)).map(\.id), oldIDs)
        XCTAssertEqual(value.entries.filter { $0.userText == "New message" }.count, 1)
        service.stop(value.id)
        await wait { !value.running }
        let stored = try await repository.history(value.id, limit: nil)
        XCTAssertEqual(value.entries.map(\.id), stored.map(\.id))
        XCTAssertEqual(value.entries.last?.outcome, .stopped)
        XCTAssertEqual(value.entries.last?.outcome, stored.last?.outcome)
        XCTAssertEqual(Array(value.entries.prefix(51)).map(\.id), oldIDs)
        // A page captured before terminal publication must not restore an old outcome.
        var stale = try XCTUnwrap(value.entries.last)
        stale.outcome = nil
        value.mergeEntries([stale], updatingExisting: false)
        XCTAssertEqual(value.entries.last?.outcome, .stopped)
    }

}
extension AIConversationProjectionConversationTests {
    func testInteractiveStreamKeepsInputsAndStateAndHistoryRequiresOpen() async throws {
        _ = try XCTUnwrap(AIInteractiveHost.make)
        let prefix = """
            function update(state,event){const s=state||{n:1}; if(event.id==="plus"){s.n+=1;}return s;}
            <VStack><Action id="plus" label="增加"/><Entry id="draft" label="提交" text="草稿"/><Metric value={s.n} label="总数"/>
            """
        func block(_ tail: String = "", live: Bool = true, final: Bool = false) -> AIInteractiveBlock {
            .init(source: prefix + tail, complete: final, live: live, interrupted: false, excerpts: [:])
        }
        let presentation = AIMessagePresentation()
        let session = presentation.session(for: "answer")
        func settle(_ session: AIInteractiveSession) async {
            let done = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in MainActor.assumeIsolated { !session.evaluating } }, object: nil)
            await fulfillment(of: [done], timeout: 5)
        }
        session.receive(block())
        await settle(session)
        XCTAssertNotNil(session.element?.control("plus"))
        session.drafts["draft"] = "保留"
        session.press("plus", "")
        let complete = block("<Text text=\"完成\"/></VStack>", live: false, final: true)
        session.receive(complete)
        await settle(session)
        XCTAssertEqual(session.element?.children.first(where: { $0.tag == "Metric" })?.number("value"), 2)
        XCTAssertEqual(session.drafts["draft"], "保留")
        XCTAssertTrue(presentation.session(for: "answer") === session)
        let history = AIInteractiveSession()
        history.receive(complete)
        XCTAssertFalse(history.activated)
        XCTAssertNil(history.element)
        history.receive(complete, open: true)
        await settle(history)
        XCTAssertEqual(history.element?.children.first(where: { $0.tag == "Metric" })?.number("value"), 1)
        let invalid = AIInteractiveSession()
        invalid.receive(
            .init(
                source: "function update(state,event){return globalThis;}\n<VStack><Text text=\"x\"/></VStack>", complete: true, live: true,
                interrupted: false, excerpts: [:]))
        await settle(invalid)
        XCTAssertNil(invalid.element)
        XCTAssertFalse(invalid.error.isEmpty)
    }
}

extension AIConversationProjectionConversationTests {
    func testDrawingResetFollowsBoundStateAndPreservesLocalSelection() async throws {
        let session = AIInteractiveSession()
        let points = #"<Point at={[50,50]} key="p" text="甲"/><Point at={[180,60]} key="q" text="乙"/>"#
        let source = """
            function update(state,event){const s=state||{pick:"p"}; if(event.id==="d"){s.pick=event.value;} if(event.id==="reset"){s.pick="p";}return s;}
            <VStack>
            <Drawing id="d" label="联动" size={[300,240]} initial={s.pick}>\(points)</Drawing>
            <Drawing id="other" label="独立" size={[300,240]}>\(points)</Drawing>
            <Action id="reset" label="重置"/>
            </VStack>
            """
        func settle() async {
            let done = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in MainActor.assumeIsolated { !session.evaluating } }, object: nil)
            await fulfillment(of: [done], timeout: 5)
        }
        func drawing(_ id: String) throws -> AIWidgetNode { try XCTUnwrap(session.element?.control(id)) }
        session.receive(.init(source: source, complete: true, live: true, interrupted: false, excerpts: [:]))
        await settle()
        session.selectDrawing(try drawing("d"), key: "q")
        session.selectDrawing(try drawing("other"), key: "q")
        await settle()
        XCTAssertEqual(session.drawingSelection(for: try drawing("d")), "q")
        session.press("reset", "")
        await settle()
        XCTAssertTrue(session.editError.isEmpty)
        XCTAssertEqual(session.drawingSelection(for: try drawing("d")), "p")
        XCTAssertEqual(session.drawingSelection(for: try drawing("other")), "q")
    }

    func testLiveDrawingKeepsSelectionThroughNewPointsAndInterruptedGeneration() async throws {
        _ = try XCTUnwrap(AIInteractiveHost.make)
        let prefix = """
            function update(state,event){const s=state||{pick:"p"}; if(event.id==="d"){s.pick=event.value;}return s;}
            <VStack><Drawing id="d" label="选择" size={[300,240]} initial={s.pick}><Point at={[50,50]} key="p" text="甲"/><Point at={[180,60]} key="q" text="乙"/>
            """
        let extra = #"<Link key="join" from="p" to="r" text="同行"/><Point at={[120,170]} key="r" text="丙"/>"#
        let session = AIInteractiveSession()
        func receive(_ body: String, interrupted: Bool = false) async {
            session.receive(.init(source: body, complete: false, live: true, interrupted: interrupted, excerpts: [:]))
            let done = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in MainActor.assumeIsolated { !session.evaluating } }, object: nil)
            await fulfillment(of: [done], timeout: 5)
        }
        await receive(prefix)
        XCTAssertEqual(session.element?.control("d")?.children.count, 2)
        session.selectDrawing(try XCTUnwrap(session.element?.control("d")), key: "q")
        await receive(prefix + extra)
        XCTAssertEqual(session.element?.control("d")?.string("initial"), "q")
        XCTAssertEqual(session.element?.control("d")?.children.count, 4)
        XCTAssertTrue(session.editError.isEmpty)
        await receive("", interrupted: true)
        XCTAssertFalse(session.error.isEmpty)
        XCTAssertEqual(session.element?.control("d")?.string("initial"), "q")
    }
}
