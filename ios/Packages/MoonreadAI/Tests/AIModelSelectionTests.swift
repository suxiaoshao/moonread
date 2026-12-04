import AISDKProvider
import AISDKProviderUtils
import Litext
import MarkdownView
import SwiftData
import SwiftUI
import XCTest

@testable import MoonreadAI

final class AIModelSelectionAINativeToolsTests: AINativeToolsFixture {
    // S213: 搜索/图片用途默认值独立保存，不改变对话默认模型。
    func testPurposeDefaultsPersistWithoutChangingTextModel() async throws {
        let (providers, _, connection, defaults) = try await fixture("native-search")
        let restored = TestAI.connections(defaults: defaults, auth: providers.auth)
        XCTAssertEqual(restored.purposeSelection(.search)?.connectionID, connection.id)
        XCTAssertEqual(restored.purposeSelection(.image)?.modelID, "gpt-6-astra")
        XCTAssertEqual(restored.purposeDefaults, providers.purposeDefaults)
        // The defaults are retained even without a confirmed directory, but they
        // cannot resolve to public candidates after reopening the connection.
        var unverified = connection
        unverified.modelsOrigin = nil
        unverified.modelsIdentity = nil
        unverified.models[0].directoryOrigin = nil
        defaults.set(try JSONEncoder().encode([unverified]), forKey: "Moonread.ai.connections")
        let awaitingDirectory = TestAI.connections(defaults: defaults, auth: providers.auth)
        XCTAssertEqual(awaitingDirectory.purposeDefaults, restored.purposeDefaults)
        XCTAssertTrue(awaitingDirectory.connections[0].models.isEmpty)
        XCTAssertNil(awaitingDirectory.purposeSelection(.search))
        XCTAssertNil(awaitingDirectory.purposeSelection(.image))
        XCTAssertTrue(providers.setPurpose(.search, selection: nil))
        XCTAssertNil(providers.purposeSelection(.search))
        XCTAssertNotNil(providers.purposeSelection(.image))
        XCTAssertEqual(providers.defaultTextConnectionID, connection.id)
    }

    // S214: 未授权/未配置/无声明能力的工具不得启用或发送，不从 provider 名称猜能力。
    func testToolServiceEligibilityDoesNotRequireLoadedModelsOrDefaultToChatGPT() async throws {
        let defaults = UserDefaults(suiteName: "tool-services-\(UUID().uuidString)")!
        let providers = TestAI.connections(
            defaults: defaults,
            auth: TestAI.authentication(makeCallbackSource: { CallbackFixture.make() }))
        XCTAssertNil(providers.purposeSelection(.search))
        XCTAssertNil(providers.purposeSelection(.image))
        for preset in AIProviderPreset.all {
            var connection = preset.connection()
            connection.models = []
            let expected =
                connection.authMethod == .chatGPT
                || (connection.authMethod == .apiKey
                    && ["openai", "google", "xai"].contains(connection.catalogID))
            XCTAssertEqual(AINativeCapabilities.supportsConnection(connection), expected, preset.name)
            connection.baseURL = "https://example.com/v1"
            XCTAssertFalse(AINativeCapabilities.supportsConnection(connection))
        }
        let unknown = AIModelOption(id: "unknown", name: "Unknown", thinking: [])
        XCTAssertEqual(
            providers.catalog.resolve(unknown, providerID: "openai", authentication: .chatGPT)
                .capabilities.text, false)

        do {
            let (providers, tools, _, _) = try await fixture("native-search")
            providers.setPurpose(.search, selection: nil)
            XCTAssertFalse(tools.definitions()[0].enabled(), "Unconfigured search must be absent")
            do {
                _ = try await tools.search(.init(query: "novel"))
                XCTFail("Unconfigured search admitted")
            } catch {}
            XCTAssertEqual(AITestURLProtocol.state.counts.0, 0, "Rejected tools cannot send a request")
        }

    }
}
