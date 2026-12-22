import AISDKProvider
import AISDKProviderUtils
import AuthenticationServices
import CryptoKit
import Foundation
import Litext
import MarkdownView
import MoonreadCoreBindings
import Security
import SwiftAISDK
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import MoonreadAI

final class AIProviderAdapterAgentRuntimeTests: AgentRuntimeFixture {
    // S045: 应用需要回放的 provider 元数据经存储后仍在下一请求中；一个自有转换 adapter 样例，删除 SDK wire 与提示词逐字断言。
    func testResponsesSummaryInstructionsAndPhaseSurviveReload() async throws {
        let content = ModelMessage.assistant(
            .init(
                content: .parts([
                    .reasoning(
                        .init(
                            text: "摘要",
                            providerOptions: ["openai": ["reasoningEncryptedContent": .string("opaque")]])),
                    .text(.init(text: "回答", providerOptions: ["openai": ["phase": .string("final_answer")]])),
                ])))
        let entry = AIAgentEntry(
            sequence: 0, turn: "metadata", provider: "fixture", model: "m",
            message: try AIAgentEntry.json(content))
        let repository = try await makeRepository("metadata")
        try await AIAgentStore(repository: repository).commit(
            "metadata", head: .init(), entries: [entry])
        let history = try await repository.history("metadata")
        let reloaded = try XCTUnwrap(history.first)
        let replay = try reloaded.project(provider: "fixture", model: "m", tools: true)
        if case .assistant(let assistant) = replay, case .parts(let parts) = assistant.content {
            guard parts.count == 2, case .reasoning(let reasoning) = parts[0],
                case .text(let answer) = parts[1]
            else { return XCTFail("Stored provider metadata lost its visible parts") }
            XCTAssertEqual(
                reasoning.providerOptions?["openai"]?["reasoningEncryptedContent"], .string("opaque"))
            XCTAssertEqual(answer.providerOptions?["openai"]?["phase"], .string("final_answer"))
        } else {
            XCTFail("Stored metadata must replay through the application adapter")
        }
    }
}

final class AIProviderAdapterAuthenticationTests: AuthenticationFixture {
    // S069: 自有错误适配保留 code/parameter，失败不重试同一请求；保留一个结构化失败和一个普通失败。
    func testResponsesFailuresPreserveCodeAndParameterWithoutRetryingSameRequest() async throws {
        let codes = ["subscription_sharing_route_not_supported"]
        for code in codes {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [ChatGPTURLProtocol.self]
            let event: [String: Any] = [
                "type": "response.failed", "response": ["error": ["code": code, "param": "tools[0]"]],
            ]
            let bytes =
                Data("data: ".utf8) + (try JSONSerialization.data(withJSONObject: event))
                + Data("\n\n".utf8)
            ChatGPTURLProtocol.fixture.set { _ in (200, bytes) }
            let transport = AITransport(configuration: config)
            transport.network.bind(TestAI.available())
            let connection = AIProviderPreset.all.first { $0.auth == .chatGPT }!.connection()
            let request = try AIProviderRequest(
                connection: connection, model: .init(id: "available", name: "Available", thinking: []),
                credential: .init(
                    storage: .init(
                        accessToken: "synthetic", refreshToken: "", expires: .distantFuture,
                        accountID: "synthetic"), method: .chatGPT), thinking: nil, conversationID: "synthetic", instructions: "Read",
                transport: transport)
            do {
                _ = try await request.model.doGenerate(
                    options: .init(
                        prompt: [
                            .user(content: [.text(.init(text: "Synthetic source"))], providerOptions: nil)
                        ], providerOptions: request.options))
                XCTFail("Failed response succeeded")
            } catch {
                guard
                    case .responseFailure(let actual, let parameter, _) = AIChatGPTResponses.failure(error)
                else {
                    XCTFail("Lost structured failure: \(error)")
                    continue
                }
                XCTAssertEqual(actual, code)
                XCTAssertEqual(parameter, "tools[0]")
                let message = AIRequestError.message(error)
                XCTAssertTrue(message.contains(code))
                XCTAssertTrue(message.contains("tools[0]"))
                XCTAssertNotEqual(message, AIChatGPTError.incomplete.localizedDescription)
            }
            XCTAssertEqual(
                ChatGPTURLProtocol.fixture.requestCount, 1, "Do not retry an unchanged invalid request")
        }
        let ordinary = AIRequestError.message(URLError(.networkConnectionLost))
        XCTAssertFalse(
            ordinary.contains("tools[0]"),
            "ordinary errors must not borrow another request's private fields")
    }

    // S075: 自有流结束检查要求 completed，晚到失败不得被已收到正文掩盖；两段最小事件流。
    func testSSERequiresCompletedAndPreservesLateFailure() async throws {
        func source(_ text: String) -> AsyncThrowingStream<Data, Error> {
            AsyncThrowingStream {
                $0.yield(Data(text.utf8))
                $0.finish()
            }
        }
        let delta = "data: {\"type\":\"response.output_text.delta\",\"delta\":\"Hello\"}\n\n"
        for suffix in [
            "", "data: {\"type\":\"response.incomplete\"}\n\n",
            "data: {\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"subscription_sharing_usage_limit_exceeded\"}}}\n\n",
        ] {
            do {
                for try await _ in AIChatGPTResponses.checked(source(delta + suffix)) {}
                XCTFail("Incomplete stream succeeded")
            } catch is AIChatGPTError {}
        }
        var count = 0
        for try await _ in AIChatGPTResponses.checked(
            source(
                delta
                    + "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"fixture\",\"status\":\"completed\"}}\n\n"
            ))
        { count += 1 }
        XCTAssertEqual(count, 2)
    }
}

final class AIProviderAdapterAIProviderContractTests: AIProviderContractFixture {
    // S227: 自有 reasoning 配置适配不虚构能力且预算不越模型上限；effort 与 token-budget 各一例，删逐服务商 SDK 最终 JSON 矩阵。
    func testDeclaredReasoningControlsAndBudgets() {
        let effort = AIReasoningControl.levels([.init(type: "effort", values: ["low", "high"])])
        XCTAssertEqual(effort, ["low", "high"])
        XCTAssertEqual(
            AIReasoningControl.budget("high", parameter: .init(minimum: nil, maximum: 8000)), 8000,
            "token budget must not exceed the model limit")
        XCTAssertTrue(
            AIReasoningControl.levels([.init(type: "unknown_control")]).isEmpty,
            "unmapped controls must not invent efforts")
    }
}

extension AIProviderAdapterAgentRuntimeTests {
    func testChatGPTStablePrefixAndReportedCacheAcrossResponses() async throws {
        let owner = UUID().uuidString
        let store = try await makeRepository(owner)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AITestURLProtocol.self]
        let transport = AITransport(configuration: config)
        transport.network.bind(TestAI.available())
        defer { transport.finish() }
        let request = try AIProviderRequest(
            connection: AIProviderPreset.all.first { $0.auth == .chatGPT }!.connection(),
            model: .init(id: "fixture-model", name: "Fixture", thinking: []),
            credential: .init(
                storage: .init(accessToken: "synthetic", refreshToken: "", expires: .distantFuture, accountID: "synthetic"),
                method: .chatGPT),
            thinking: nil, conversationID: owner, instructions: "Stable book rules", transport: transport)
        let configuration = AIAgentConfiguration(
            provider: "fixture", modelID: "fixture-model", model: request.model, system: request.system, options: request.options,
            contextWindow: 100_000, supportsTools: true)
        let runtime = try await AIAgentRuntime(
            id: owner, store: .init(repository: store), tools: AIInteractiveGuide.tools, resolve: { configuration })
        let cases: [(String, Int?)] = [("missing-cache", nil), ("complete", 0), ("positive-cache", 8)]
        var prefix: [JSONValue] = []
        defer { AITestURLProtocol.state.reset("complete") }
        for (mode, expected) in cases {
            AITestURLProtocol.state.reset(mode)
            try await runtime.enqueue(mode)
            await runtime.wait()
            XCTAssertEqual(runtime.head.status, .completed)
            let body = try JSONDecoder().decode(JSONValue.self, from: XCTUnwrap(AITestURLProtocol.state.requestBody)).object
            XCTAssertNil(body["instructions"])
            XCTAssertEqual(body["prompt_cache_key"], .string(owner))
            let input = try XCTUnwrap(body["input"]?.array)
            XCTAssertEqual(input.first?.object["role"], .string("developer"))
            XCTAssertEqual(input.first?.object["content"], .string("Stable book rules"))
            XCTAssertEqual(input.filter { $0.object["role"] == .string("developer") }.count, 1)
            XCTAssertTrue(input.starts(with: prefix))
            prefix = input
            let history = try await runtime.history()
            let entry = try XCTUnwrap(history.last)
            XCTAssertEqual(entry.inputTokens, 10)
            XCTAssertEqual(entry.cacheReadTokens, expected)
        }
    }
}

private actor ResponseSocketFixture: AIResponseSocket {
    nonisolated var isClosed: Bool { false }
    var sent: [String] = []
    var events: [String]
    init(_ events: [String]) { self.events = events }
    func open() async throws {}
    func send(_ text: String) async throws { sent.append(text) }
    func receive() async throws -> Data {
        guard !events.isEmpty else { throw URLError(.networkConnectionLost) }
        return Data(events.removeFirst().utf8)
    }
    nonisolated func close() {}
}

extension AIProviderAdapterAuthenticationTests {
    func testResponsesCacheDistinguishesMissingZeroAndInvalidValues() {
        func read(_ field: JSONValue) -> Int? {
            LanguageModelUsage(
                inputTokens: 12, raw: ["input_tokens_details": .object(["cached_tokens": field])]
            ).reportedCacheRead(options: ["openai": ["promptCacheKey": .string("local")]], trace: nil, step: 0)
        }
        XCTAssertEqual(read(.number(0)), 0)
        XCTAssertEqual(read(.number(7)), 7)
        for invalid: JSONValue in [.number(-1), .number(7.2), .number(13), .string("7"), .null] {
            XCTAssertNil(read(invalid))
        }
    }

    func testChatGPTKeyAndCanonicalPrefixSurviveToolReplay() throws {
        var request = URLRequest(url: URL(string: AIChatGPTProtocol.resource + "/responses")!)
        let question: [String: Any] = ["role": "user", "content": "example"]
        let thought: [String: Any] = ["type": "reasoning", "id": "rs", "encrypted_content": "opaque", "summary": []]
        let call = ["type": "function_call", "namespace": "moonread", "call_id": "c", "name": "read", "arguments": #"{"b":2,"a":1}"#]
        let tool = ["type": "function_call_output", "call_id": "c", "output": "verified"]
        let tools: [[String: Any]] = [["type": "function", "name": "read", "parameters": ["type": "object"]]]
        func prepare(_ input: [[String: Any]], model: String = "test") throws -> URLRequest {
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "prompt_cache_key": "stable", "previous_response_id": "bogus", "model": model, "input": input, "tools": tools,
            ])
            return try AIChatGPTResponses.prepare(request).request
        }
        let first = try prepare([question])
        XCTAssertEqual(first.value(forHTTPHeaderField: "session-id"), "stable")
        XCTAssertEqual(first.httpBody, try prepare([question]).httpBody)
        let before = try XCTUnwrap(first.httpBody)
        let continuation = try XCTUnwrap(
            AIResponsesContinuation(request: before, completed: ["id": "r1", "output": [thought, call]]))
        var replay = call
        replay["arguments"] = #"{"a":1, "b":2}"#
        let next = try prepare([question, thought, replay, tool])
        let packet = try AIResponsesContinuation.payload(XCTUnwrap(next.httpBody), after: continuation)
        let frame = try JSONDecoder().decode(JSONValue.self, from: Data(packet.text.utf8)).object
        XCTAssertEqual(frame["previous_response_id"], .string("r1"))
        XCTAssertEqual(frame["input"]?.array?.count, 1)
        XCTAssertEqual(frame["input"]?.array?.first?.object["output"], .string("verified"))
        XCTAssertNil(frame["stream"])
        XCTAssertEqual(frame["store"], .bool(false))
        replay["arguments"] = #"{"a":1,"b":3}"#
        for mismatch in [
            try prepare([question, thought, replay, tool]),
            try prepare([question, thought, call, tool], model: "other"),
            try prepare([question, call, tool]),
            try prepare([question, thought.merging(["encrypted_content": "other"]) { $1 }, call, tool]),
            try prepare([["role": "user", "content": "different"], thought, call, tool]),
        ] {
            let full = try AIResponsesContinuation.payload(XCTUnwrap(mismatch.httpBody), after: continuation)
            XCTAssertFalse(full.incremental)
            XCTAssertFalse(full.text.contains("previous_response_id"))
        }
    }

    func testSocketDoesNotReplayPartialOutput() async throws {
        let delta = #"{"type":"response.output_text.delta","delta":"partial"}"#
        var request = URLRequest(url: URL(string: AIChatGPTProtocol.resource + "/responses")!)
        request.setValue("Bearer synthetic", forHTTPHeaderField: "Authorization")
        request.setValue("fixture", forHTTPHeaderField: "session-id")
        request.httpBody = Data(#"{"store":false,"stream":true,"input":[{"role":"user","content":"hi"}]}"#.utf8)
        let broken = ResponseSocketFixture([delta])
        let other = AIResponseChannel { _ in broken }
        let partial = try await other.start(request, trace: nil)
        do {
            for try await _ in AIChatGPTResponses.checked(try XCTUnwrap(partial).body.makeStream()) {}
            XCTFail("A stream lost after dispatch must fail")
        } catch let error as URLError { XCTAssertEqual(error.code, .networkConnectionLost) }
        let attempts = await broken.sent
        XCTAssertEqual(attempts.count, 1)
    }

    func testExpiredSocketReferenceResendsOnlyFullHTTPHistory() async throws {
        let completed =
            #"{"type":"response.completed","response":{"id":"r1","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}]}}"#
        let socket = ResponseSocketFixture([completed, #"{"type":"error","code":"previous_response_not_found"}"#])
        let channel = AIResponseChannel { _ in socket }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AITestURLProtocol.self]
        let transport = AITransport(configuration: config)
        let availability = TestAI.available()
        try transport.protect(using: availability)
        transport.channel = channel
        AITestURLProtocol.state.reset("complete")
        defer {
            transport.finish()
            AITestURLProtocol.state.reset("complete")
        }
        var request = URLRequest(url: URL(string: AIChatGPTProtocol.resource + "/responses")!)
        request.httpMethod = "POST"
        request.setValue("Bearer fixture", forHTTPHeaderField: "Authorization")
        var input = [["role": "user", "content": "hi"]]
        for step in 0...2 {
            if step == 1 { input += [["role": "assistant", "content": "ok"], ["role": "user", "content": "again"]] }
            if step == 2 { input += [["role": "assistant", "content": "reply"], ["role": "user", "content": "last"]] }
            request.httpBody = try JSONSerialization.data(withJSONObject: ["prompt_cache_key": "local", "stream": true, "input": input])
            let result = try await AIChatGPTResponses.fetch(request, transport: transport)
            for try await _ in result.body.makeStream() {}
        }
        let sent = await socket.sent
        XCTAssertEqual(sent.count, 2)
        XCTAssertTrue(sent.last?.contains("previous_response_id") == true)
        XCTAssertEqual(AITestURLProtocol.state.requestBodies.count, 2)
        for (i, body) in AITestURLProtocol.state.requestBodies.enumerated() {
            let replay = try JSONDecoder().decode(JSONValue.self, from: body).object
            XCTAssertEqual(replay["input"]?.array?.count, i == 0 ? 3 : 5)
            XCTAssertNil(replay["previous_response_id"])
            XCTAssertEqual(replay["stream"], .bool(true))
            XCTAssertEqual(replay["store"], .bool(false))
        }
    }
}
