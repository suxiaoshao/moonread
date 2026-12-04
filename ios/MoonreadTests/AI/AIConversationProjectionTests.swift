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

final class AIConversationProjectionBookAITests: BookAIFixture {
    // S102: 结果卡只从已加载且有效的所属消息投影，跨页无调用消息也保留结果自身 owner。
    func testLoadedResultProjectionRetainsOwnerAndDropsChangedInvalidPayload() throws {
        let owner = "loaded-owner"
        let conversation = AIConversation(.init(id: "loaded-owner", title: "Loaded"))
        let proposal = AIMetadataProposal(
            proposalRef: "loaded", bookRef: "b:" + String(repeating: "a", count: 64), author: "Original")
        var message = entry(
            try AIAgentEntry.json(AIToolResponse(data: AIProposalSnapshot.metadata(proposal))),
            name: "propose_book_metadata")
        conversation.mergeEntries([message])
        let value = try XCTUnwrap(conversation.turns.flatMap(\.results).first)
        XCTAssertEqual(value.sessionID, owner)
        conversation.partialText = "Streaming activity"
        conversation.activity.reasoning = "Reasoning"
        XCTAssertEqual(conversation.turns.flatMap(\.results).map(\.id), [value.id])
        message.outcome = .failed
        conversation.mergeEntries([message])
        XCTAssertEqual(
            conversation.turns.flatMap(\.results).map(\.id), [value.id],
            "A terminal-only change does not invalidate an already committed result")
        let old = message
        message.message =
            entry(.object(["status": .string("error")]), name: "propose_book_metadata").message
        conversation.mergeEntries([message])
        XCTAssertTrue(conversation.turns.flatMap(\.results).isEmpty)
        conversation.mergeEntries([old], updatingExisting: false)
        XCTAssertTrue(
            conversation.turns.flatMap(\.results).isEmpty,
            "A stale page cannot revive a result invalidated by a newer payload")
        let page = entry(
            try AIAgentEntry.json(AIToolResponse(data: AIProposalSnapshot.metadata(proposal))),
            name: "propose_book_metadata", sequence: 50)
        let pageResults = AICommittedResultDecoder.results(page, sessionID: owner)
        let pageTurns = AIConversationTurn.project(
            [page], head: .init(), running: false, resultsByEntry: [page.id: pageResults])
        XCTAssertEqual(pageTurns.first?.results.first?.sessionID, owner)
        XCTAssertTrue(
            pageTurns.first?.process.isEmpty == true, "unloaded earlier call is not fabricated")
    }
}

final class AIConversationProjectionConversationTests: ConversationFixture {
    func testCompletedTurnAutomaticallyCollapsesItsProcessAndKeepsTheReply() throws {
        let (conversation, entry) = runningProcessTurn()
        XCTAssertEqual(processToggle(in: conversation), true)
        XCTAssertTrue(hasReasoning(in: conversation))
        let reply = try XCTUnwrap(conversation.messageRows.first { $0.nativeText != nil })

        setProcessOutcome(.completed, for: conversation, entry: entry)

        XCTAssertEqual(processToggle(in: conversation), false)
        XCTAssertFalse(hasReasoning(in: conversation))
        XCTAssertEqual(conversation.messageRows.first { $0.nativeText != nil }?.id, reply.id)
    }

    func testCompletedTurnKeepsAnExplicitProcessChoiceUntilReopened() {
        for expanded in [false, true] {
            let (conversation, entry) = runningProcessTurn()
            conversation.toggleProcessItem(.turn(entry.turn))
            XCTAssertEqual(processToggle(in: conversation), false)
            if expanded { conversation.toggleProcessItem(.turn(entry.turn)) }
            XCTAssertEqual(processToggle(in: conversation), expanded)

            setProcessOutcome(.completed, for: conversation, entry: entry)

            XCTAssertEqual(processToggle(in: conversation), expanded)
            XCTAssertEqual(hasReasoning(in: conversation), expanded)
            conversation.beginMessagePresentation()
            XCTAssertEqual(processToggle(in: conversation), false)
        }
    }

    func testFailureStopAndConfirmationKeepTheProcessVisible() {
        for outcome in [AIAgentStatus.failed, .stopped, .waitingConfirmation] {
            let (conversation, entry) = runningProcessTurn()
            conversation.toggleProcessItem(.turn(entry.turn))
            XCTAssertFalse(hasReasoning(in: conversation))

            setProcessOutcome(outcome, for: conversation, entry: entry)

            XCTAssertTrue(hasReasoning(in: conversation), outcome.rawValue)
            XCTAssertNil(processToggle(in: conversation), outcome.rawValue)
        }
    }

    private func runningProcessTurn() -> (AIConversation, AIAgentEntry) {
        let conversation = AIConversation(.init(id: "conversation", title: "Process"))
        let entry = AIAgentEntry(
            sequence: 0, turn: "turn", provider: "fixture", model: "fixture",
            message: .object([
                "role": .string("assistant"),
                "content": .object([
                    "parts": .array([
                        .object(["type": .string("reasoning"), "text": .string("Check the source")]),
                        .object(["type": .string("text"), "text": .string("Answer")]),
                        .object([
                            "type": .string("tool-call"), "toolCallId": .string("call"),
                            "toolName": .string("search_text"), "input": .object([:]),
                        ]),
                    ])
                ]),
            ]))
        conversation.head.currentTurn = entry.turn
        conversation.head.status = .running
        conversation.running = true
        conversation.mergeEntries([entry])
        return (conversation, entry)
    }

    private func setProcessOutcome(_ outcome: AIAgentStatus, for conversation: AIConversation, entry: AIAgentEntry) {
        var entry = entry
        entry.outcome = outcome
        conversation.head.status = outcome
        conversation.running = outcome == .waitingConfirmation
        conversation.mergeEntries([entry])
    }

    private func processToggle(in conversation: AIConversation) -> Bool? {
        for row in conversation.messageRows {
            if case .processToggle(let expanded, _) = row.content { return expanded }
        }
        return nil
    }

    private func hasReasoning(in conversation: AIConversation) -> Bool {
        conversation.messageRows.contains { row in
            guard case .block(let block, _, _) = row.content else { return false }
            return block.items.contains { $0.kind == .reasoning }
        }
    }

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
        service.loadLater("long")
        await wait { conversation.entries.last?.sequence == 106 }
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
        service.loadEarlier(value.id)
        await wait { value.entries.count == 51 }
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

    // S239: 流式显示单调追加且不拆 Unicode，结束 flush 不丢尾字；固定事件序列，不验证逐帧追赶速度。
    func testStreamDisplayPreservesGraphemesAndFlushesBoundaries() {
        func row(_ text: String, status: AIAgentStatus = .running) -> AIMessageViewportRow {
            AIMessageRow(
                id: "text", turnID: "turn",
                content: .block(.init(items: [.init(id: "text", kind: .text, text: text)]), status)
            ).viewportRow
        }
        let buffer = AIStreamDisplayBuffer()
        let text = "你好👨‍👩‍👧‍👦e\u{301}结束"
        buffer.receive([], enabled: true, now: 0)
        var previous = ""
        for (index, prefix) in ["你好", "你好👨‍👩‍👧‍👦", text].enumerated() {
            buffer.receive([row(prefix)], enabled: true, now: Double(index + 1))
            buffer.advance(now: Double(index + 1) + 0.01)
            XCTAssertTrue(prefix.hasPrefix(buffer.displayed), "display must not split a grapheme")
            XCTAssertTrue(buffer.displayed.hasPrefix(previous), "displayed text must not go backwards")
            previous = buffer.displayed
        }
        buffer.receive([row(text, status: .completed)], enabled: true, now: 4)
        XCTAssertFalse(buffer.pending)
        XCTAssertEqual(buffer.project([row(text, status: .completed)])[0].nativeText?.text, text)
    }
}
