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

final class AIConversationProjectionAgentRuntimeTests: AgentRuntimeFixture {
    // S015: 提交与实时更新交错时同一回复只显示一次；只断言最终可见内容，不锁内部 normalize 顺序。
    func testReentrantSelectionCannotPublishCommittedTextBeforeLiveStepNormalization() async throws {
        let owner = "publication"
        let repository = try await makeRepository("publication")
        let gate = StepPublicationGate()
        let projection = AIConversation(.init(id: owner, title: "Publication"))
        let configuration = config(AgentModel([text("Answer")]))
        var runtime: AIAgentRuntime?
        let created = try await AIAgentRuntime(
            id: owner, store: AIAgentStore(repository: repository), tools: [], resolve: { configuration },
            observe: { activity in
                defer { TestFixtureEvents.changed() }
                projection.activity = activity
                projection.partialText = activity.text
                if let runtime {
                    projection.head = runtime.head
                    projection.running = runtime.isRunning
                }
            },
            committedEntries: { entries, head in
                projection.head = head
                projection.mergeEntries(entries)
            })
        runtime = created
        created.beforeStepPublication = { await gate.pause() }
        try await created.enqueue("Question")
        await awaitState { !(!gate.entered) }
        XCTAssertTrue(gate.entered)
        let durable = try await repository.history(owner, limit: nil)
        XCTAssertTrue(durable.contains { $0.message.object["role"]?.string == "assistant" })
        try await created.select(.init(connectionID: "fixture", modelID: "fixture"))
        XCTAssertFalse(
            projection.entries.contains { $0.message.object["role"]?.string == "assistant" },
            "The committed step waits for its own live-text normalization")
        XCTAssertEqual(projection.turns.last?.answer, "Answer")
        XCTAssertEqual(
            projection.turns.last?.process.filter { $0.kind == .text && $0.text == "Answer" }.count, 1)
        created.beforeStepPublication = nil
        gate.release()
        await created.wait()
        XCTAssertEqual(projection.turns.last?.answer, "Answer")
        XCTAssertEqual(projection.entries.last?.outcome, .completed)
        XCTAssertEqual(
            projection.turns.last?.process.filter { $0.kind == .text && $0.text == "Answer" }.count, 1)
    }

    // S030: 实时工具过程与最终回答分离，终止后不再显示运行中；一条短事件序列覆盖空增量和终止，不锁行 ID 形状。
    func testTurnProjectionKeepsToolsOutsideFinalAnswer() async throws {
        let repository = try await makeRepository("presentation")
        let model = AgentModel([call(), text("最终回答")])
        let configuration = config(model)
        let runtime = try await AIAgentRuntime(
            id: "presentation", store: AIAgentStore(repository: repository),
            tools: [tool(counter: AgentCounter())], resolve: { configuration })
        try await runtime.enqueue("查原文")
        await runtime.wait()
        let turns = AIConversationTurn.project(
            try await runtime.history(), head: runtime.head, running: false)
        let turn = try XCTUnwrap(turns.first)
        XCTAssertEqual(turn.outcome, .completed)
        XCTAssertEqual(turn.answer, "最终回答")
        XCTAssertEqual(turn.process.filter { $0.kind == .tool }.count, 1)
        XCTAssertEqual(
            turn.process.first(where: { $0.kind == .tool })?.output?.object["value"], .string("正文"))
    }

    // S037: 流式→提交→重载保持文本/推理/工具顺序且无丢失，保留一段交错输入，不断言内部 step 数。
    func testOrderedPartsKeepIdentityAcrossToolCommitPaginationAndNextStep() throws {
        var head = AIAgentHead()
        head.currentTurn = "stable"
        head.currentStep = 7
        head.status = .running
        let text = AIAgentLivePart(kind: .text, spanID: "text", text: "先说明")
        let reason = AIAgentLivePart(kind: .reasoning, spanID: "reason", text: "再核对")
        let call = AIAgentLivePart(kind: .tool, spanID: "call")
        let first = AIConversationTurn.project([], head: head, parts: [text], running: true)[0]
        head.pendingCalls = [.init(id: "call", name: "lookup", input: .object([:]))]
        let live = AIConversationTurn.project(
            [], head: head, parts: [text, call, reason], reasoningActive: true, running: true)[0]
        XCTAssertEqual(first.process[0].text, live.process[0].text)
        let message = ModelMessage.assistant(
            .init(
                content: .parts([
                    .text(.init(text: text.text)),
                    .toolCall(.init(toolCallId: "call", toolName: "lookup", input: .object([:]))),
                    .reasoning(.init(text: reason.text)),
                ])))
        let entry = AIAgentEntry(
            sequence: 50, step: 7, turn: "stable", provider: "fixture", model: "fixture",
            message: try AIAgentEntry.json(message))
        head.currentStep = 8
        head.pendingCalls = []
        let committed = AIConversationTurn.project([entry], head: head, running: true)[0]
        XCTAssertEqual(live.process.map(\.text), committed.process.map(\.text))
        let reloaded = try JSONDecoder().decode(AIAgentEntry.self, from: JSONEncoder().encode(entry))
        for status in [AIAgentStatus.completed, .stopped, .interrupted] {
            head.status = status
            XCTAssertEqual(
                AIConversationTurn.project([reloaded], head: head, running: false)[0].process.map(\.text),
                live.process.map(\.text))
        }
        head.status = .running
        let next = AIConversationTurn.project(
            [entry], head: head, parts: [.init(kind: .text, spanID: "text", text: "下一步")], running: true)[
                0]
        XCTAssertEqual(next.process.dropLast().map(\.text), committed.process.map(\.text))
        XCTAssertEqual(next.process.last?.text, "下一步")
    }
}

final class AIToolHistoryPresentationTests: XCTestCase {
    func testSingleToolAndReasoningStayInSeparateRows() {
        let blocks = AIProcessBlock.project([
            .init(id: "reasoning", kind: .reasoning),
            .init(id: "tool", kind: .tool),
        ])

        XCTAssertEqual(blocks.map { $0.items.map(\.id) }, [["reasoning"], ["tool"]])
    }

    func testOnlyConsecutiveToolsAreGroupedAcrossReasoningAndMessages() {
        let blocks = AIProcessBlock.project([
            .init(id: "first", kind: .tool), .init(id: "second", kind: .tool),
            .init(id: "reasoning", kind: .reasoning), .init(id: "another-reasoning", kind: .reasoning),
            .init(id: "third", kind: .tool), .init(id: "fourth", kind: .tool),
            .init(id: "reply", kind: .text), .init(id: "fifth", kind: .tool),
            .init(id: "follow-up", kind: .input), .init(id: "sixth", kind: .tool),
            .init(id: "seventh", kind: .tool),
        ])

        XCTAssertEqual(
            blocks.map { $0.items.map(\.id) },
            [
                ["first", "second"], ["reasoning"], ["another-reasoning"], ["third", "fourth"],
                ["reply"], ["fifth"], ["follow-up"], ["sixth", "seventh"],
            ])
    }

    func testNotesGroupAtFirstSuggestionAndCountOnlyPendingSelections() {
        func result(_ id: String, _ turn: String, _ body: AIResultValue.Body) -> AIResultValue {
            .init(id: id, sessionID: "session", entryID: id, callID: id, turn: turn, sequence: 0, body: body)
        }
        let note: AIResultValue.Body = .note(
            .init(
                proposalRef: "note", bookRef: "b:fixture",
                kind: .note, startUtf8: 0, endUtf8: 1, note: "Comment"))
        let bookmark: AIResultValue.Body = .note(
            .init(
                proposalRef: "bookmark", bookRef: "b:fixture",
                kind: .bookmark, startUtf8: 0, endUtf8: 0, note: ""))
        var turn = AIConversationTurn(id: "turn")
        turn.results = [
            result("books", turn.id, .bookList([])), result("note", turn.id, note),
            result("metadata", turn.id, .metadata(.init(proposalRef: "meta", bookRef: "b:fixture"))),
            result("bookmark", turn.id, bookmark),
        ]
        let rows = AIMessageRow.project(turn, active: false, confirmations: [], expanded: false)
        XCTAssertEqual(rows.map(\.id), ["result/books", "turn/note-suggestions", "result/metadata"])
        guard rows.indices.contains(1), case .noteSuggestions(let group) = rows[1].content else {
            return XCTFail("Missing note group")
        }
        XCTAssertEqual(group.map(\.id), ["note", "bookmark"])

        var next = AIConversationTurn(id: "next")
        next.results = [result("next-note", next.id, note)]
        XCTAssertEqual(
            AIMessageRow.project(next, active: false, confirmations: [], expanded: false).map(\.id),
            ["next/note-suggestions"])

        let counts = AINoteReviewCounts([
            .init(draft: "selected"), .init(draft: "unselected", selected: false),
            .init(draft: "", status: .existingBookmark), .init(draft: "", status: .saved),
            .init(draft: "", status: .unavailable("Unavailable")),
        ])
        XCTAssertEqual(counts.pending, 2)
        XCTAssertEqual(counts.selected, 1)
    }

    @MainActor func testStoredMarkResultsWithRetiredFieldsDecodeAndOpen() async throws {
        let stored = [
            #"{"markRef":"old-mark","deleted":true}"#,
            #"{"markRef":"old-mark","hasConflict":true,"variants":[{"variantRef":"old-variant","deleted":true,"noteSnippet":""}]}"#,
        ]
        for json in stored {
            let bytes = Data(json.utf8)
            XCTAssertNoThrow(try JSONDecoder().decode(AIMarkResult.self, from: bytes))
            let payload = try JSONDecoder().decode(JSONValue.self, from: bytes)
            let item = AIProcessItem(
                id: "mark", kind: .tool, name: "list_marks",
                output: .object(["status": .string("ok"), "data": payload]))
            let detail = AIToolResultDetails(item: item, outcome: .completed, hasReplyResult: false)
            XCTAssertTrue(detail.opensDetail)
            _ =
                AIToolDetailView(item: item, result: detail, conversationID: nil) { _ in
                    AnyView(EmptyView())
                }.body
        }
    }

    func testToolRequestsUseOnlyEarlierCommittedNamesInTheTurn() throws {
        let bookOutput = try JSONDecoder().decode(
            JSONValue.self,
            from: Data(
                #"{"status":"ok","data":{"items":[{"bookRef":"b","title":"Earlier book","availability":"ready","files":[]}]}}"#.utf8))
        let chapterOutput = try JSONDecoder().decode(
            JSONValue.self,
            from: Data(
                #"{"status":"ok","data":{"bookRef":"b","outlineComplete":true,"items":[{"chapterRef":"chapter","title":"Earlier chapter","level":1,"range":{"startUtf8":0,"endUtf8":10},"wordCount":2,"countComplete":true}]}}"#
                    .utf8))
        let readInput: JSONValue = .object([
            "bookRef": .string("b"), "chapterRef": .string("chapter"),
            "maxBytes": .number(99), "cursor": .string("hidden"),
        ])
        let search = AIProcessItem(
            id: "search", kind: .tool, name: "find_books", output: bookOutput,
            callSequence: 1, resultSequence: 2)
        let chapters = AIProcessItem(
            id: "chapters", kind: .tool, name: "list_chapters", output: chapterOutput,
            callSequence: 3, resultSequence: 5)
        let parallel = AIProcessItem(
            id: "parallel", kind: .tool, name: "read_text", input: readInput,
            callSequence: 3)
        let later = AIProcessItem(id: "later", kind: .tool, name: "read_text", input: readInput, callSequence: 6)
        let names = AIToolRequestNames.preceding([search, chapters, parallel, later])
        let request = { (item: AIProcessItem, names: AIToolRequestNames) in
            AIToolResultDetails(item: item, outcome: .completed, hasReplyResult: false, names: names).request.map(\.text)
        }
        XCTAssertEqual(request(parallel, try XCTUnwrap(names[parallel.id])), ["Earlier book"])
        XCTAssertEqual(request(later, try XCTUnwrap(names[later.id])), ["Earlier book", "Earlier chapter"])
        XCTAssertTrue(AIToolRequestNames.preceding([later]).isEmpty)
        XCTAssertTrue(request(later, .init()).isEmpty)
    }

    func testChapterResultKeepsZeroWordChapterAndOmitsVolumeCount() throws {
        let output = try JSONDecoder().decode(
            JSONValue.self,
            from: Data(
                #"{"status":"ok","data":{"bookRef":"b","outlineComplete":true,"items":[{"chapterRef":"vol","title":"Volume","level":0,"range":{"startUtf8":0,"endUtf8":10},"wordCount":0,"countComplete":true},{"chapterRef":"ch","parentChapterRef":"vol","title":"Chapter","level":1,"range":{"startUtf8":1,"endUtf8":10},"wordCount":0,"countComplete":true}]},"page":{"complete":false}}"#
                    .utf8))
        let item = AIProcessItem(
            id: "chapters", kind: .tool, name: "list_chapters",
            input: .object(["limit": .number(2)]), output: output)
        let detail = AIToolResultDetails(item: item, outcome: .completed, hasReplyResult: false)
        let rows = try XCTUnwrap(detail.sections.first).rows
        XCTAssertEqual(rows.map(\.text), ["Volume", "Chapter"])
        XCTAssertNil(rows[0].subtitle)
        XCTAssertNotNil(rows[1].subtitle)
        XCTAssertEqual(rows[1].indent, 1)
        XCTAssertEqual(detail.request.map(\.text), ["2"])
        XCTAssertNil(detail.notice)
    }

    func testSearchCoverageUsesSavedScopeRatherThanPaginationStatus() throws {
        let completed = #"{"bookRef":"a","complete":true}"#
        let notScanned = #"{"bookRef":"b","complete":false,"status":"not_scanned"}"#
        func detail(_ coverage: String) throws -> AIToolResultDetails {
            let saved = """
                {"status":"partial","data":{"hits":[{"bookRef":"a","excerpt":"Saved match","chapterTitle":"Chapter",
                  "range":{"startUtf8":1,"endUtf8":2},"sourceRef":"s"}],"coverage":[\(coverage)],"truncated":true},
                  "page":{"complete":false}}
                """
            let item = AIProcessItem(
                id: "search_text", kind: .tool, name: "search_text",
                input: .object(["query": .string("text"), "bookRefs": .array([.string("a"), .string("b")])]),
                output: try JSONDecoder().decode(JSONValue.self, from: Data(saved.utf8)))
            return AIToolResultDetails(item: item, outcome: .completed, hasReplyResult: false)
        }
        let paged = try detail(completed)
        XCTAssertEqual(paged.sections.flatMap(\.rows).map(\.text), ["Saved match"])
        XCTAssertNil(paged.notice)
        let incomplete = try detail(completed + "," + notScanned)
        XCTAssertEqual(incomplete.sections.count, 2)
        XCTAssertEqual(incomplete.sections.first?.rows.first?.text, "Saved match")
        XCTAssertEqual(paged.sections.first?.id, incomplete.sections.first?.id)
        XCTAssertEqual(paged.sections.first?.rows.first?.id, incomplete.sections.first?.rows.first?.id)
        XCTAssertEqual(Set(incomplete.sections.map { $0.id }).count, 2)
        XCTAssertNotEqual(paged.summary, incomplete.summary)
    }

    func testToolDetailIdentityFollowsAttachmentsAcrossReorderingAndDuplicates() throws {
        func attachment(_ id: String, width: Int = 32) -> JSONValue {
            .object([
                "attachmentRef": .string(id), "mimeType": .string("image/png"),
                "width": .number(Double(width)), "height": .number(32),
            ])
        }
        func section(_ attachments: [JSONValue]) throws -> AIToolResultDetails.Section {
            let item = AIProcessItem(
                id: "image-call", kind: .tool, name: "generate_image",
                output: .object(["status": .string("ok"), "data": .object(["attachments": .array(attachments)])]))
            return try XCTUnwrap(AIToolResultDetails(item: item, outcome: .completed, hasReplyResult: false).sections.first)
        }
        let before = try section([attachment("a"), attachment("b"), attachment("a")])
        let after = try section([attachment("b"), attachment("inserted"), attachment("a", width: 64), attachment("a")])
        XCTAssertEqual(before.id, after.id)
        XCTAssertEqual(Set(before.rows.map { $0.id }).count, 3)
        XCTAssertEqual(Set(after.rows.map { $0.id }).count, 4)
        XCTAssertEqual(before.rows[1].id, after.rows[0].id)
        XCTAssertEqual(before.rows[0].id, after.rows[2].id)
        XCTAssertEqual(before.rows[2].id, after.rows[3].id)
    }

    func testReadDetailKeepsTheEntireStoredExcerpt() {
        let text = String(repeating: "Synthetic excerpt. ", count: 100) + "Final line."
        let output: JSONValue = .object([
            "status": .string("ok"),
            "data": .object([
                "bookRef": .string("book_not_in_library"), "sourceRef": .string("source_fixture"),
                "range": .object(["startUtf8": .number(0), "endUtf8": .number(Double(text.utf8.count))]),
                "text": .string(text),
            ]),
        ])
        let item = AIProcessItem(id: "read_text", kind: .tool, name: "read_text", output: output)
        let detail = AIToolResultDetails(item: item, outcome: .completed, hasReplyResult: false)
        XCTAssertEqual(detail.state, .available)
        XCTAssertEqual(detail.sections.flatMap(\.rows).map(\.text), [text])
    }
}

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

final class AIConversationProjectionAIReadingMoonTests: AIReadingMoonFixture {
    // S125: 只保留未读任务结果在打开会话后消费、不因刷新重复通知；删除月亮姿态/短暂完成动画/时长断言。
    func testReviewAndFailureStayUnseenUntilTheConversationOpens() throws {
        var presence = AIMoonPresence()
        presence.observe(snapshot(.running, running: true), chatOpen: false) { false }
        presence.observe(snapshot(.completed, running: false), chatOpen: false) { true }
        XCTAssertNotNil(presence.unseen, "review remains unread outside the conversation")
        _ = presence.reveal()
        presence.observe(snapshot(.completed, running: false), chatOpen: false) { true }
        XCTAssertNil(presence.reveal(), "refresh does not repeat an acknowledged notification")
        XCTAssertNotNil(presence.unseen)
        presence.chatOpened()
        XCTAssertNil(presence.unseen)
        presence.observe(snapshot(.running, running: true), chatOpen: false) { false }
        presence.observe(snapshot(.failed, running: false), chatOpen: false) { false }
        XCTAssertNotNil(presence.unseen, "failed tasks also remain unread")
        presence.chatOpened()
        XCTAssertNil(presence.unseen)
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
