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
    func testDiscoveryTakesEffectNextStepAndExpiresWithTask() async throws {
        let owner = UUID().uuidString
        let repository = try await makeRepository(owner)
        let counter = AgentCounter()
        let stats = AIAgentTool(name: "get_reading_statistics", description: "fixture", input: AgentEmptyInput.self) { _ in
            await counter.increment()
            return AgentLookupOutput(value: "15")
        }
        func request(_ id: String) -> LanguageModelV4StreamPart {
            .toolCall(.init(toolCallId: id, toolName: stats.name, input: "{}"))
        }
        let step = LanguageModelV4StreamPart.finish(finishReason: .init(unified: .toolCalls), usage: .init(), providerMetadata: nil)
        let model = AgentModel([
            [
                .streamStart(warnings: []), .toolCall(.init(toolCallId: "d", toolName: "discover", input: #"{"topics":["statistics"]}"#)),
                request("premature"), step,
            ],
            [.streamStart(warnings: []), request("allowed"), step], text("15"), text("下一轮"),
        ])
        let configuration = config(model)
        let runtime = try await AIAgentRuntime(
            id: owner, store: .init(repository: repository), tools: [stats, AIToolCatalog.discover],
            resolve: { configuration })
        try await runtime.enqueue("按天统计")
        await runtime.wait()
        XCTAssertEqual(runtime.head.status, .completed)
        let count = await counter.count
        XCTAssertEqual(count, 1)
        let history = try await runtime.history()
        let turn = try XCTUnwrap(AIConversationTurn.committed(history).last)
        XCTAssertEqual(turn.process.first { $0.id == "premature" }?.output?.object["error"]?.object["code"]?.string, "tool_error")
        XCTAssertEqual(turn.process.first { $0.id == "allowed" }?.output?.object["value"]?.string, "15")
        XCTAssertEqual(runtime.catalog.active, ["discover", stats.name])
        try await runtime.enqueue("新的任务")
        await runtime.wait()
        XCTAssertEqual(runtime.catalog.active, ["discover"])
        let sizes = await model.requests.map { $0.tools?.count ?? 0 }
        XCTAssertEqual(sizes, [1, 2, 2, 1])
    }

    func testDiscoveryStaysWithinAvailabilityAndSchema() throws {
        for topics in [[], ["library", "library"], ["forged"], ["library", "reading", "statistics", "proposals"]] {
            XCTAssertThrowsError(try AIToolCatalog.Request(topics: topics).validate())
        }
        var catalog = AIToolCatalog()
        let tools = [
            AIToolCatalog.discover, tool(counter: AgentCounter()),
            AIAgentTool(name: "web_search", description: "disabled", input: AgentEmptyInput.self, enabled: { false }) { _ in
                AgentLookupOutput(value: "")
            },
        ]
        let model = AgentModel([])
        _ = catalog.select(tools, for: config(model))
        catalog.receive(["topics": ["media"]])
        XCTAssertEqual(catalog.select(tools, for: config(model)).map(\.name), ["discover", "lookup"])
        XCTAssertTrue(catalog.select(tools, for: config(model, tools: false)).isEmpty)
    }

    func testInteractiveGuideCombinesOnlyRequestedTopics() async throws {
        let tool = try XCTUnwrap(AIInteractiveGuide.tools.first)
        func guide(_ arguments: JSONValue) async throws -> String {
            let result = try await tool.run(arguments, options: .init(toolCallId: "guide", messages: []))
            return try XCTUnwrap(result.output.object["instructions"]?.string)
        }
        let mixed = try await guide(["kind": "graph", "also": "layout"])
        for tag in ["<Drawing ", "<Point ", "<Link ", "<Label ", "<Path ", "<Card ", "<Grid>", "<Source "] {
            XCTAssertTrue(mixed.contains(tag))
        }
        XCTAssertFalse(mixed.contains("<Graph "))
        XCTAssertTrue(mixed.contains("<Chapter "))
        XCTAssertTrue(mixed.contains("<Book "))
        let diagram = try await guide(["kind": "drawing", "also": "layout"])
        XCTAssertEqual(mixed, diagram)
        XCTAssertFalse(mixed.contains("<Flashcard "))
        XCTAssertFalse(mixed.contains("<Chart "))
        let practice = try await guide(["kind": "practice"])
        XCTAssertTrue(practice.contains("<Flashcard "))
        XCTAssertFalse(practice.contains("<Drawing "))
        let repeated = try await guide(["kind": "practice", "also": "practice"])
        XCTAssertEqual(practice, repeated)
        func receipt(_ guide: String, turn: String = "one") -> AIAgentEntry {
            let data: JSONValue = ["version": .string(AIInteractiveGuide.version), "instructions": .string(guide)]
            let part: JSONValue = ["toolName": "interactive_guide", "output": ["type": "json", "value": data]]
            return .init(sequence: 1, turn: turn, provider: "fixture", model: "fixture", message: ["role": "tool", "content": [part]])
        }
        func instructions(_ entry: AIAgentEntry) -> String? {
            entry.message.object["content"]?.array?.first?.object["output"]?.object["value"]?.object["instructions"]?.string
        }
        var window = AIInteractiveGuide.Projection()
        XCTAssertEqual(instructions(window.project(receipt(mixed))), mixed)
        XCTAssertEqual(instructions(window.project(receipt(diagram))), "Already supplied in this task.")
        let addition = try XCTUnwrap(instructions(window.project(receipt(practice))))
        XCTAssertTrue(addition.contains("<Flashcard "))
        XCTAssertFalse(addition.contains("function update"))
        XCTAssertEqual(instructions(window.project(receipt(practice, turn: "two"))), practice)
        window = .init()
        XCTAssertEqual(instructions(window.project(receipt(practice, turn: "two"))), practice)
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
        let rows = AIMessageRow.project(turn, active: false, confirmations: [], expanded: false)
        XCTAssertEqual(rows.compactMap { $0.nativeText?.text }, [block.text])
        XCTAssertEqual(
            rows.filter {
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

extension AIToolAuthorizationTests {
    @MainActor func testDrawingKeepsThreeCharacterNamesInsidePhoneAndUsesStableKeysForCurveAndLabel() throws {
        let names = ["林遥", "陆星禾", "余青", "方明舟", "莫清秋", "顾若云", "林沐风", "刘山"]
        let positions: [[Double]] = [[180, 163], [37, 163], [72, 279], [72, 47], [180, 316], [323, 163], [288, 279], [288, 47]]
        let points = positions.enumerated().map { i, p in mark("Point", ["key": "p\(i)", "text": names[i], "at": p]) }
        let pairs = [(1, 0), (1, 2), (1, 3), (2, 0), (3, 0), (4, 0), (0, 5), (5, 7), (7, 0), (6, 0), (6, 5)]
        let bends: [Int: [Double]] = [1: [31.5, 229], 2: [31.5, 97], 7: [328.5, 97], 10: [328.5, 229]]
        let links = pairs.enumerated().map { i, pair in
            var props: [String: Any] = ["key": "r\(i)", "from": "p\(pair.0)", "to": "p\(pair.1)", "text": "同行"]
            props["via"] = bends[i]
            if i == 2 { props["at"] = [43.0, 101.0] }
            return mark("Link", props)
        }
        let drawing = try diagram(points + links)
        XCTAssertEqual(drawing.items.count, 19)
        XCTAssertFalse(drawing.related(to: "p2").contains("p3"))
        for width: CGFloat in [278, 300, 324, 350] {
            for labels in [true, false] {
                let layout = AIDrawingLayout(drawing, width: width, font: 13, labels: labels, selected: "r2")
                XCTAssertTrue(layout.fits, "width \(width)")
                XCTAssertEqual(layout.strokes.count, 11)
                XCTAssertEqual(layout.dots.map(\.text), names)
                for dot in layout.dots {
                    XCTAssertTrue(CGRect(origin: .zero, size: layout.size).contains(dot.hit))
                    XCTAssertEqual(layout.targets(at: .init(x: dot.frame.midX, y: dot.frame.midY)), [dot.key])
                }
                XCTAssertEqual(layout.targets(at: .init(x: 43 * width / 360, y: 101 * width / 360)), ["r2"])
            }
        }
    }
    @MainActor func testDrawingDefersMissingEndpointsRejectsOccludedEdgesAndDisambiguatesCrossings() throws {
        let a = mark("Point", ["key": "a", "text": "甲", "at": [40.0, 175]])
        let b = mark("Point", ["key": "b", "text": "乙", "at": [320.0, 175]])
        let link = mark("Link", ["key": "l", "from": "a", "to": "b"])
        XCTAssertEqual(try diagram([link, a]).items.map(\.id), ["a"])
        let middle = mark("Point", ["key": "c", "text": "丙", "at": [180.0, 175]])
        let crowded = AIDrawingLayout(try diagram([link, a, b, middle]), width: 360, font: 13, labels: true, selected: "c")
        XCTAssertFalse(crowded.fits)
        let path = mark("Path", ["key": "m", "d": [["M", 180, 40], ["L", 180, 320]] as [[Any]]])
        let crossing = AIDrawingLayout(try diagram([link, a, b, path]), width: 360, font: 13, labels: true, selected: "a")
        XCTAssertTrue(crossing.fits)
        XCTAssertEqual(crossing.targets(at: .init(x: 180, y: 175)), ["l", "m"])
        XCTAssertEqual(crossing.targets(at: .init(x: 50, y: 175)), ["a"])
    }
    private func mark(_ tag: String, _ props: [String: Any]) -> [String: Any] {
        ["tag": tag, "props": props, "children": [] as [[String: Any]]]
    }
    private func diagram(_ children: [[String: Any]]) throws -> AIDrawing {
        let raw: [String: Any] = ["tag": "Drawing", "props": ["size": [360.0, 350]], "children": children]
        return try AIDrawing(AIWidgetNode(raw))
    }
}

extension AIToolAuthorizationTests {
    @MainActor func testDrawingHeightInMessageUsesItsProposedWidthOnFirstMeasurement() throws {
        var points = [[String: Any]]()
        for i in 0..<12 {
            let position: [Double] = [Double(50 + i % 3 * 130), Double(52 + i / 3 * 136)]
            let name = i % 2 == 0 ? "示例甲" : "示例"
            points.append(mark("Point", ["key": "p\(i)", "at": position, "text": name]))
        }
        var links = [[String: Any]]()
        for i in 0..<12 {
            for step in [1, 3] where i + step < 12 && (step == 3 || i % 3 != 2) {
                links.append(mark("Link", ["key": "r\(links.count)", "from": "p\(i)", "to": "p\(i+step)", "text": "同行", "ref": "source"]))
            }
        }
        XCTAssertEqual(links.count, 17)
        func measure(width: CGFloat, marks: [[String: Any]]) throws -> CGFloat {
            let node = try AIWidgetNode([
                "tag": "Drawing", "props": ["id": "d", "label": "示意图", "size": [360.0, 512.0]], "children": marks,
            ])
            let presentation = AIMessagePresentation()
            let controller = AIMessageListController()
            controller.presentation = presentation
            controller.loadViewIfNeeded()
            controller.tableView.frame = CGRect(x: 0, y: 0, width: width, height: 680)
            let session = presentation.session(for: "answer")
            let row = AIMessageViewportRow(id: "answer", turnID: "t", version: 1, kind: .result, nativeText: nil)
            controller.update(
                rows: [row],
                render: { _, _ in
                    AnyView(AIWidgetDrawing(node: node, session: session, excerpts: [:]))
                }, background: .white, bottomInset: 0, request: .init(),
                appearance: .init(theme: .initial, typeSize: .large, highlightedTurn: nil))
            return controller.tableView(controller.tableView, heightForRowAt: IndexPath(row: 0, section: 0))
        }
        let all = points + links
        let initial = try measure(width: 390, marks: all)
        // Keep the label visibility button in both headers. Extra collapsed links must not add list rows.
        XCTAssertEqual(try measure(width: 390, marks: points + links.prefix(1)), initial, accuracy: 2)
        XCTAssertEqual(try measure(width: 430, marks: all) - initial, 40.0 * 512.0 / 360.0, accuracy: 2)
        // The item picker is now a sheet. A genuinely narrow message still renders all rows in place.
        XCTAssertGreaterThan(try measure(width: 240, marks: all), initial + 600)
        let crossing = mark("Link", ["key": "blocked", "from": "p0", "to": "p2", "text": "同行"])
        XCTAssertGreaterThan(try measure(width: 390, marks: all + [crossing]), initial + 600)
    }
}

extension AIToolAuthorizationTests {
    @MainActor func testDrawingCapsulesKeepSelectionLocalAndRemainTappableOnNarrowPhones() throws {
        let centers: [[Double]] = [
            [180, 196], [44, 34], [180, 34], [316, 34], [44, 146], [316, 146], [44, 270], [316, 270], [44, 382], [224, 351], [165, 440],
            [316, 444],
        ]
        let links: [(Int, Int, Double, Double)] = [
            (0, 1, 104, 107), (0, 2, 180, 103), (0, 3, 256, 107), (0, 4, 112, 171), (0, 5, 248, 171), (0, 6, 112, 233),
            (0, 8, 105, 298), (0, 9, 215, 264), (0, 10, 163, 299), (1, 2, 111, 34), (3, 5, 316, 90),
            (4, 6, 44, 208), (5, 7, 316, 208), (6, 8, 44, 326), (7, 11, 319, 351), (8, 10, 108, 414), (9, 11, 272, 397),
        ]
        var marks = [[String: Any]]()
        for (i, c) in centers.enumerated() {
            let text = i == 9 ? "四字名称" : [1, 3, 5, 10].contains(i) ? "名称" : "三字名"
            marks.append(mark("Point", ["key": "p\(i)", "text": text, "at": c]))
        }
        for (i, link) in links.enumerated() {
            var props: [String: Any] = [
                "key": "e\(i)", "from": "p\(link.0)", "to": "p\(link.1)", "at": [link.2, link.3], "text": i == 14 ? "四字关系" : "关系",
            ]
            if i == 7 { props["via"] = [229.0, 254] }
            if i == 8 { props["via"] = [153.0, 302] }
            marks.append(mark("Link", props))
        }
        let drawing = try AIDrawing(AIWidgetNode(["tag": "Drawing", "props": ["size": [360.0, 480]], "children": marks]))
        XCTAssertEqual(drawing.related(to: "p0"), Set((0..<9).map { "e\($0)" }))
        XCTAssertTrue(drawing.related(to: "e4").isEmpty)
        for width: CGFloat in [288, 296, 358, 370] {
            for selection in ["p0", "e4"] {
                let layout = AIDrawingLayout(drawing, width: width, font: 13, labels: true, selected: selection)
                XCTAssertTrue(layout.fits, "width \(width)")
                XCTAssertEqual(layout.captions.count, links.count, "width \(width) labels \(layout.captions.map(\.key))")
                for item in drawing.items {
                    XCTAssertEqual(layout.targets(at: layout.center(of: item.id)), [item.id])
                }
                for dot in layout.dots {
                    XCTAssertGreaterThanOrEqual(dot.hit.height, 44)
                    XCTAssertGreaterThanOrEqual(dot.hit.width, 44)
                    XCTAssertFalse(layout.captions.contains { $0.frame.intersects(dot.frame) })
                }
            }
        }
    }
}
