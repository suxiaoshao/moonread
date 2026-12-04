import AISDKProvider
import AISDKProviderUtils
import AuthenticationServices
import CryptoKit
import Foundation
import Litext
import MarkdownView
import MoonreadCoreBindings
import Security
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import Moonread
@testable import MoonreadAI

final class AIProviderAdapterConversationTests: ConversationFixture {
    // S185: 应用取消在未收到 header/静默 body 时也终止自有请求，不等待网络事件；两个 gate，无 sleep。
    func testCancellationBeforeHeadersAndDuringSilentBody() async throws {
        for mode in ["headers-wait", "body-wait"] {
            let (service, _, connection, suite) = try await fixture(mode)
            defer { cleanup(connection, suite: suite) }
            let stopped = expectation(description: "URLProtocol stopped: \(mode)")
            AITestURLProtocol.state.events(request: {}, stop: { stopped.fulfill() })
            let conversation = try await created(service)
            service.updateDraft(conversation.id, text: "等待测试")
            service.send(conversation.id)
            await wait { AITestURLProtocol.state.counts.0 == 1 }
            service.stop(conversation.id)
            await wait { !conversation.running }
            XCTAssertEqual(conversation.turns.last?.outcome, .stopped)
            XCTAssertNil(conversation.turns.last?.error)
            await fulfillment(of: [stopped], timeout: 3)
            XCTAssertGreaterThan(AITestURLProtocol.state.counts.1, 0)
        }
    }

    // S189: 切换模型只回放适用元数据且工具 call/result 配对不破坏；保留一次同协议和一次跨协议，删 ID 长度和 SDK delta 合并细节。
    func testProtocolFieldsReplayOnlyInOriginalModel() throws {
        let message = AIAgentEntry(
            sequence: 0, turn: "fixture", provider: "chatgpt", model: "model-A",
            message: try AIAgentEntry.json(
                ModelMessage.assistant(
                    .init(
                        content: .parts([
                            .reasoning(
                                .init(
                                    text: "推理摘要",
                                    providerOptions: [
                                        "openai": ["reasoningEncryptedContent": .string("fixture-opaque")]
                                    ])),
                            .text(.init(text: "回答")),
                        ])))))
        let replay = try message.project(provider: "chatgpt", model: "model-A", tools: true)
        if case .assistant(let assistant) = replay, case .parts(let parts) = assistant.content {
            XCTAssertEqual(parts.count, 2)
            if case .reasoning(let reasoning) = parts[0] {
                XCTAssertEqual(
                    reasoning.providerOptions?["openai"]?["reasoningEncryptedContent"],
                    .string("fixture-opaque"))
            } else {
                XCTFail("Expected scoped reasoning")
            }
        } else {
            XCTFail("Expected assistant parts")
        }
        let switched = try message.project(provider: "chatgpt", model: "model-B", tools: true)
        if case .assistant(let assistant) = switched, case .parts(let parts) = assistant.content {
            XCTAssertEqual(parts.count, 1)
        } else {
            XCTFail("Expected visible answer only")
        }
    }

    // S204: 连接必须显式保存 provider/auth/protocol 并映射到允许路由；一个内置和一个自定义配置，删全部 preset 常量比对。
    func testConnectionRequiresExplicitProviderAuthenticationAndProtocol() async throws {
        for preset in AIProviderPreset.all {
            let value = preset.connection()
            let data = try JSONEncoder().encode(value)
            let restored = try JSONDecoder().decode(AIConnection.self, from: data)
            XCTAssertEqual(restored.providerID, preset.id)
            XCTAssertEqual(restored.authMethod, preset.auth)
            XCTAssertEqual(restored.wireProtocol, preset.wire)
            for field in ["providerID", "providerName", "wireProtocol", "authMethod"] {
                var incomplete = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                incomplete.removeValue(forKey: field)
                XCTAssertThrowsError(
                    try JSONDecoder().decode(
                        AIConnection.self, from: JSONSerialization.data(withJSONObject: incomplete)))
            }
        }
    }
}
