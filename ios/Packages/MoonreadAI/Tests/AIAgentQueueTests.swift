import AISDKProvider
import AISDKProviderUtils
import Litext
import MarkdownView
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import MoonreadAI

final class AIAgentQueueAgentRuntimeTests: AgentRuntimeFixture {
    // S002: 停止/重新启用后的队列交接只消费已提交输入一次；正常交接与停止发生在提交中各一个受控调度。
    func testStopThenImmediateEnqueueRunsPersistedInputOnce() async throws {
        // Normal handoff and cancellation while the new input is being persisted.
        try await assertStoppedRunHandoff(toggleAvailability: true, disableBeforeExit: false)
        try await assertStoppedRunHandoff(
            toggleAvailability: false, disableBeforeExit: false, stopDuringPublication: true)
    }

    // S011: 停止确认等待保留尚未消费队列，当前工具以取消结果闭合且不执行。
    func testStopConfirmationKeepsQueueAndRepairsPair() async throws {
        let repository = try await makeRepository("stop")
        let counter = AgentCounter()
        let model = AgentModel([call()])
        let configuration = config(model)
        let runtime = try await AIAgentRuntime(
            id: "stop", store: AIAgentStore(repository: repository),
            tools: [tool(counter: counter, confirmation: "Download?")], resolve: { configuration })
        try await runtime.enqueue("读正文")
        runtime.setObserver { _ in TestFixtureEvents.changed() }
        await awaitState { runtime.head.status == .waitingConfirmation }
        try await runtime.enqueue("随后再做", mode: .followUp)
        runtime.stop()
        await runtime.wait()
        XCTAssertEqual(runtime.head.status, .stopped)
        XCTAssertEqual(runtime.head.queue.count, 1)
        let count = await counter.count
        XCTAssertEqual(count, 0)
        let encoded = String(
            decoding: try JSONEncoder().encode(try await runtime.history()), as: UTF8.self)
        XCTAssertTrue(encoded.contains("cancelled"))
        XCTAssertTrue(encoded.contains("tool-result"))
    }

    // S014: 后续输入/模型选择只在当前工作边界生效，已开始请求不被改写；一个受控双步模型。
    func testModelSwitchAndSteeringAtToolBoundary() async throws {
        let repository = try await makeRepository("switch")
        let first = AgentModel([call()])
        let second = AgentModel([text("新模型回答")])
        let firstConfig = config(first)
        var secondConfig = config(second)
        secondConfig.system = nil
        var selected = firstConfig
        var requestID: String?
        let runtime = try await AIAgentRuntime(
            id: "switch", store: AIAgentStore(repository: repository),
            tools: [tool(counter: AgentCounter(), confirmation: "Prepare?")], resolve: { selected },
            observe: {
                defer { TestFixtureEvents.changed() }
                requestID = $0.confirmation?.id ?? requestID
            })
        try await runtime.enqueue("初始")
        await awaitState { !(requestID == nil) }
        try await runtime.enqueue("新要求")
        selected = secondConfig
        runtime.answer(requestID ?? "", approved: true)
        await runtime.wait()
        XCTAssertEqual(runtime.head.status, .completed)
        let one = await first.count
        let two = await second.count
        XCTAssertEqual(one, 1)
        XCTAssertEqual(two, 1)
        let prompt = await second.requests.first?.prompt
        XCTAssertFalse(try XCTUnwrap(prompt).contains { if case .system = $0 { true } else { false } })
        let entries = try await runtime.history()
        let json = String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)
        XCTAssertEqual(entries.filter { $0.userText == "新要求" }.count, 1)
    }
}
