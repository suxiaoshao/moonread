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

final class AIModelCatalogBookAITests: BookAIFixture {
    // S093: 隐藏模型只影响展示选择，不破坏已保存会话的执行配置；删连接名称搜索排列。
    func testDisabledModelsPersistAndRemainExecutableWhileSearchMatchesConnection() throws {
        let name = "AI-Models-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let providers = TestAI.connections(defaults: defaults, auth: TestAI.authentication())
        var connection = AIConnection(
            name: "Connection Alpha", billing: .usage, baseURL: "https://example.com",
            providerID: "openai", providerName: "OpenAI", wireProtocol: .chat, authMethod: .apiKey)
        connection.models = [.init(id: "text-one", name: "Text Model", thinking: [])]
        connection.modelID = "text-one"
        providers.connections = [connection]
        providers.setModels(["text-one", "later"], enabled: false, connectionID: connection.id)
        XCTAssertFalse(providers.isEnabled(modelID: "text-one", in: providers.connections[0]))
        XCTAssertNotNil(providers.model("text-one", in: providers.connections[0]))
        XCTAssertTrue(providers.matches(connection.models[0], in: connection, query: "ALPHA"))
        let reload = TestAI.connections(defaults: defaults, auth: TestAI.authentication())
        XCTAssertEqual(reload.connections[0].disabledModelIDs, ["text-one", "later"])
        XCTAssertTrue(
            providers.addManualModel(
                connectionID: connection.id, id: "text-one", context: "10000", output: ""))
        XCTAssertFalse(providers.connections[0].disabledModelIDs.contains("text-one"))
        XCTAssertTrue(providers.connections[0].disabledModelIDs.contains("later"))
    }
}

final class AIModelCatalogConversationTests: ConversationFixture {
    // S198: 手动模型必须有有效容量且刷新不覆盖用户设置；删真实模型窗口/能力常量快照。
    func testManualModelRequiresCapacityAndPreservesIt() throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let service = TestAI.connections(
            defaults: defaults,
            auth: TestAI.authentication(makeCallbackSource: { CallbackFixture.make() }))
        var connection = AIProviderPreset.all.first { $0.auth == .apiKey }!.connection()
        connection.providerID = "custom"
        connection.baseURL = "https://example.com/v1"
        connection.models = []
        let id = service.addConnection(connection)
        for values in [("", ""), ("0", ""), ("bad", ""), ("8192", "8193"), ("8192", "-1")] {
            XCTAssertFalse(
                service.addManualModel(connectionID: id, id: "manual", context: values.0, output: values.1))
        }
        XCTAssertTrue(
            service.addManualModel(connectionID: id, id: "manual", context: "8192", output: "1024"))
        XCTAssertTrue(
            service.addManualModel(connectionID: id, id: "manual", context: "8192", output: ""))
        let restored = TestAI.connections(
            defaults: defaults,
            auth: TestAI.authentication(makeCallbackSource: { CallbackFixture.make() }))
        let model = try XCTUnwrap(restored.connections.first?.models.first)
        let resolved = restored.catalog.resolve(model, providerID: "custom", authentication: .apiKey)
        XCTAssertEqual(resolved.context, 8192)
        XCTAssertEqual(resolved.output, 1024)
        XCTAssertTrue(
            service.addManualModel(connectionID: id, id: "optional-output", context: "8192", output: ""))
    }
}
