import AISDKProvider
import AISDKProviderUtils
import Litext
import MarkdownView
import MoonreadCoreBindings
import MoonreadDataTypes
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import MoonreadAI

final class AIConversationProjectionAgentRuntimeTests: AgentRuntimeFixture {
    func testBookMarkersRequireTheCurrentTurnAndStreamWithoutExposingHandles() throws {
        let file = "f:" + String(repeating: "a", count: 64)
        let book = "b:" + String(repeating: "b", count: 64)
        let value: JSONValue = ["status": "partial", "data": ["items": [["fileRef": .string(file), "bookRef": .string(book)]]]]
        var turn = AIConversationTurn(id: "test")
        turn.process = [
            .init(id: "found", kind: .tool, name: "find_books", output: value, resultID: "committed"), .init(id: "answer", kind: .text),
        ]
        let marker = "[[books:\(file) \(book)]]"
        func rows() -> [AIMessageRow.Content] {
            AIMessageRow.project(turn, active: turn.outcome == .running, confirmations: [], expanded: false).map(\.content)
        }
        for end in "[[books:".count..<marker.count {
            turn.process[1].text = "清单\n" + marker.prefix(end)
            let projected = rows()
            XCTAssertFalse(
                projected.contains {
                    if case .books = $0 { return true }
                    return false
                })
            guard
                case .block(let text, _, _)? = projected.first(where: {
                    if case .block = $0 { return true }
                    return false
                })
            else {
                return XCTFail("Missing ordinary text")
            }
            XCTAssertEqual(text.items.first?.text, "清单")
        }
        turn.process[1].text = "清单\n" + marker
        XCTAssertTrue(rows().contains(.books([file])))
        turn.outcome = .interrupted
        XCTAssertFalse(rows().contains(.books([file])))
        turn.outcome = .completed
        var evidence = AIAnswerBooks(turn)
        XCTAssertEqual(evidence.take([file]), [file])
        let root = try AIWidgetNode(["tag": "VStack", "props": [:], "children": [["tag": "Book", "props": ["ref": book], "children": []]]])
        XCTAssertTrue(root.uniqueBooks(&evidence).children.isEmpty)
        turn.process[0].resultID = nil
        XCTAssertTrue(rows().contains(.books([])))
        turn.process[0].resultID = "committed"
        turn.process[0].name = "web_search"
        XCTAssertTrue(rows().contains(.books([])))
        turn.process.swapAt(0, 1)
        turn.process[1].name = "find_books"
        XCTAssertTrue(rows().contains(.books([])))
        XCTAssertNil(AIAnswerBooks.marker("    " + marker))
        XCTAssertNil(AIAnswerBooks.marker("~~~~\n~~~\n" + marker))
        XCTAssertNil(AIAnswerBooks.marker("正文 [[books:f:abc"))
    }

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

extension AIToolHistoryPresentationTests {
    func testSearchLinksRequireCommittedSourcesFromTheSameCall() throws {
        let first = try XCTUnwrap(AIWebSource.make(title: "甲", url: "https://example.org/a"))
        let second = try XCTUnwrap(AIWebSource.make(title: "乙", url: "https://example.org/b"))
        let firstResult = AINativeResult(
            data: .init(answer: "引文📖", connectionID: "1", modelID: "test", citedSourceRefs: [first.id, second.id]), sources: [first, first])
        let oldForm = AINativeResult(data: .init(answer: "检索", connectionID: "2", modelID: "test"), sources: [second])
        var turn = AIConversationTurn(id: "web")
        turn.outcome = .completed
        turn.process = [
            .init(id: "one", kind: .tool, name: "web_search", output: try AIAgentEntry.json(firstResult), resultID: "saved1"),
            .init(id: "two", kind: .tool, name: "web_search", output: try AIAgentEntry.json(oldForm), resultID: "saved2"),
            .init(id: "end", kind: .text, text: "https://example.org/forged"),
        ]
        func projected() -> [AIMessageRow.Content] {
            AIMessageRow.project(turn, active: false, confirmations: [], expanded: false).map(\.content)
        }
        XCTAssertTrue(projected().contains(.webSources(cited: [first], matches: [second])))
        turn.process[0].resultID = nil
        XCTAssertTrue(projected().contains(.webSources(cited: [], matches: [second])))
        var failed = oldForm
        failed.status = "error"
        turn.process[1].output = try AIAgentEntry.json(failed)
        XCTAssertFalse(
            projected().contains {
                if case .webSources = $0 { return true }
                return false
            })
    }
}
