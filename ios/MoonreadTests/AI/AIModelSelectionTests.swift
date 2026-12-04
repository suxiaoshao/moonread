import AISDKProvider
import AISDKProviderUtils
import Litext
import MarkdownView
import SwiftData
import SwiftUI
import XCTest

@testable import Moonread
@testable import MoonreadAI

final class AIModelSelectionConversationTests: AppConversationFixture {
    // S184: 已选配置从草稿到请求及持久会话一致，目录未就绪不串用其他连接；一个 effort 代表，不测 picker 画面。
    func testConversationBeforeModelDirectoryInheritsConnectionDefaults() async throws {
        let (service, _, oldConnection, suite) = try await fixture()
        defer { cleanup(oldConnection, suite: suite) }
        service.providers.connections = []
        service.providers.defaultTextConnectionID = nil
        let id = service.providers.addConnection(
            AIProviderPreset.all.first { $0.auth == .chatGPT }!.connection())
        let conversation = try await created(service)
        XCTAssertNil(conversation.modelID)
        service.providers.connections[0].models = [
            AIModelOption(
                id: "fixture-model", name: "Fixture", contextWindow: 32000, thinking: ["low", "high"],
                defaultThinking: "low")
        ]
        service.providers.connections[0].modelID = "fixture-model"
        service.providers.connections[0].thinking = "high"
        service.providers.saveConnections()
        service.updateDraft(conversation.id, text: "目录就绪后发送")
        service.send(conversation.id)
        await wait { conversation.turns.last?.outcome == .completed }
        XCTAssertEqual(conversation.connectionID, id)
        XCTAssertEqual(conversation.modelID, "fixture-model")
        XCTAssertEqual(conversation.turns.last?.thinking, "high")
        // Explicit selections survive a later connection-default change.
        let asyncValue3 = await service.applyModelSelection(
            .init(connectionID: id, modelID: "fixture-model", thinking: "low"),
            to: .conversation(conversation.id))
        XCTAssertTrue(asyncValue3)
        service.providers.connections[0].modelID = "different-default"
        service.updateDraft(conversation.id, text: "沿用已选模型")
        service.send(conversation.id)
        await wait { conversation.turns.last?.outcome == .completed && conversation.entries.count == 4 }
        XCTAssertEqual(conversation.modelID, "fixture-model")
        XCTAssertEqual(conversation.turns.last?.thinking, "low")
    }
}
