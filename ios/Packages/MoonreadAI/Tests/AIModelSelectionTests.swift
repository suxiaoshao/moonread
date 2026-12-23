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
                    && ["openai", "google", "xai", "anthropic", "deepseek", "xiaomi", "moonshotai", "moonshotai-cn"].contains(
                        connection.catalogID))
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

extension AIModelSelectionAINativeToolsTests {
    private func selected(_ provider: String, _ id: String, mode: String) async throws -> (AIConnectionService, AINativeTools) {
        let (service, tools, _, _) = try await fixture(mode)
        var connection = try XCTUnwrap(AIProviderPreset.all.first { $0.id == provider && $0.auth == .apiKey }).connection()
        let record: [String: Any] = ["id": id, "capabilities": ["server_tools": ["web_search": ["supported": true]]]]
        connection.models = try AIModelDirectoryDecoder.page(
            JSONSerialization.data(withJSONObject: ["data": [record]]), policy: .policy(connection), provider: provider
        ).models
        connection.modelsOrigin = .account
        connection.modelsIdentity = connection.catalogIdentity
        connection.modelsChecked = TestAI.now
        connection.modelID = id
        _ = service.addConnection(connection)
        XCTAssertTrue(service.setPurpose(.search, selection: .init(connectionID: connection.id, modelID: id)))
        XCTAssertEqual(service.purposeSelection(.search)?.connectionID, connection.id)
        return (service, tools)
    }

    private func request() throws -> [String: JSONValue] {
        XCTAssertEqual(AITestURLProtocol.state.counts.0, 1)
        return try JSONDecoder().decode([String: JSONValue].self, from: XCTUnwrap(AITestURLProtocol.state.requestBody))
    }

    func testClaudeSearchUsesAccountCapabilityAndRejectsPartialResults() async throws {
        let (service, tools) = try await selected("anthropic", "claude-sonnet-4-6", mode: "claude-web")
        let result = try await tools.search(.init(query: "sample"))
        XCTAssertEqual(result.sources.first?.url, "https://example.org/check")
        XCTAssertEqual(result.data.citedSourceRefs, result.sources.map(\.id))
        let body = try request()
        XCTAssertEqual(body["messages"]?.array?.count, 1)
        XCTAssertEqual(body["tools"]?.array?.count, 1)
        XCTAssertEqual(body["tools"]?.array?.first?.object["type"]?.string, "web_search_20250305")
        XCTAssertEqual(body["tools"]?.array?.first?.object["max_uses"]?.int, 1)
        let connection = try XCTUnwrap(service.connections.last)
        var model = try XCTUnwrap(connection.models.first)
        for advertised: Bool? in [false, nil] {
            model.capabilities?.serverWebSearch = advertised
            model.capabilities?.tools = true
            XCTAssertFalse(AINativeCapabilities.supports(.search, connection: connection, model: model))
        }
        for (mode, code) in [
            ("claude-web-cut", "search_incomplete"), ("claude-web-pause", "search_incomplete"), ("claude-web-error", "search_failed"),
            ("claude-web-empty", "search_empty"),
        ] {
            AITestURLProtocol.state.reset(mode)
            do {
                _ = try await tools.search(.init(query: "sample"))
                XCTFail(mode)
            } catch let error as AIToolError { XCTAssertEqual(error.code, code, mode) }
            XCTAssertEqual(AITestURLProtocol.state.counts.0, 1)
        }
    }

    func testDeepSeekSearchRequiresCompletedSearchAndRestoresEvidence() async throws {
        let raw =
            #"{"choices":[{"finish_reason":"stop","message":{"content":"Sample","annotations":[{"type":"url_citation","url_citation":{"title":"A","url":"https://example.org/a"}}],"server_tool_calls":[{"calls":[{"type":"deepseek_web_search","action":{"type":"search"},"status":"completed","sources":[{"url":"https://example.org/a"},{"url":"https://example.org/b"},{"url":"file:///invalid"}]}]}]}}],"usage":{"prompt_tokens":8,"completion_tokens":2}}"#
        let (service, tools) = try await selected("deepseek", "deepseek-flash", mode: "search-json:" + raw)
        let result = try await tools.search(.init(query: "sample", language: "en"))
        let body = try request()
        XCTAssertEqual(body["tools"], .array([.object(["type": .string("deepseek_web_search")])]))
        XCTAssertEqual(body["thinking"]?.object["type"]?.string, "disabled")
        XCTAssertNil(body["tool_choice"])
        XCTAssertEqual(body["messages"]?.array?.count, 2)
        XCTAssertEqual(body["messages"]?.array?.last?.object["content"]?.string, "sample\nRespond in language: en")
        XCTAssertEqual(AITestURLProtocol.state.lastURL?.absoluteString, "https://api.deepseek.com/v1/chat/completions")
        XCTAssertEqual(result.data.inputTokens, 8)
        XCTAssertEqual(result.sources.map(\.title), ["A", "example.org"])
        XCTAssertEqual(result.data.citedSourceRefs, [result.sources[0].sourceRef])
        let restored = try AIWebSource.committed(in: AIAgentEntry.json(result), tool: "web_search")
        XCTAssertEqual(restored.map(\.url), result.sources.map(\.url))
        let connection = try XCTUnwrap(service.connections.last)
        var other = try XCTUnwrap(connection.models.first)
        other.id = "deepseek-v4-flash"
        XCTAssertFalse(AINativeCapabilities.supports(.search, connection: connection, model: other))
        for (a, b, code) in [
            ("completed", "failed", "search_failed"), ("stop", "length", "search_incomplete"),
            ("deepseek_web_search", "other", "search_not_run"),
        ] {
            AITestURLProtocol.state.reset("search-json:" + raw.replacingOccurrences(of: a, with: b))
            do {
                _ = try await tools.search(.init(query: "sample"))
                XCTFail(code)
            } catch let error as AIToolError { XCTAssertEqual(error.code, code) }
        }
    }
}

extension AIModelSelectionAINativeToolsTests {
    func testKimiSearchSeparatesRegionsAndConsentFromChat() async throws {
        let raw =
            #"{"status":"completed","output":[{"type":"web_search_call","status":"completed","action":{"type":"search","sources":[{"type":"url","url":"https://example.org/a","title":"A"}]}},{"type":"message","role":"assistant","content":[{"type":"output_text","text":"sample"}]}],"usage":{"input_tokens":3,"output_tokens":1}}"#
        for (provider, host) in [("moonshotai-cn", "api.moonshot.cn"), ("moonshotai", "api.moonshot.ai")] {
            let (service, tools) = try await selected(provider, "kimi-k3", mode: "search-json:" + raw)
            let connection = try XCTUnwrap(service.connections.last)
            XCTAssertEqual(connection.wireProtocol, .chat)
            var expected = connection
            expected.wireProtocol = .responses
            let sharing = service.sharing
            var requests = [AIDataSharingConsent.Request]()
            sharing.waitingChanged = { _, waiting in
                guard waiting, let request = sharing.requests.first else { return }
                requests.append(request)
                sharing.answer(request.id, approved: requests.count > 1)
            }
            defer { sharing.waitingChanged = { _, _ in } }
            do {
                _ = try await tools.search(.init(query: "other"), forCover: true)
                XCTFail("Search-only connection used for cover")
            } catch let error as AIToolError { XCTAssertEqual(error.code, "unsupported") }
            XCTAssertTrue(requests.isEmpty)
            do {
                _ = try await tools.search(.init(query: "sample"))
                XCTFail("Denied search sent")
            } catch { XCTAssertEqual(requests.count, 1) }
            XCTAssertEqual(AITestURLProtocol.state.counts.0, 0)
            let result = try await tools.search(.init(query: "sample"))
            XCTAssertEqual(requests.count, 2)
            XCTAssertEqual(requests.last?.searchQuery, "sample")
            XCTAssertEqual(requests.last?.destination.host, host)
            XCTAssertEqual(requests.last?.destination.protocolIdentity, expected.protocolIdentity)
            XCTAssertEqual(service.connections.last?.wireProtocol, .chat)
            XCTAssertEqual(AITestURLProtocol.state.lastURL?.absoluteString, "https://\(host)/v1/responses")
            let body = try request()
            XCTAssertNil(body["messages"])
            XCTAssertEqual(body["tools"], .array([.object(["type": .string("web_search")])]))
            XCTAssertEqual(body["include"], .array([.string("web_search_call.action.sources")]))
            XCTAssertEqual(result.sources.map(\.title), ["A"])
            XCTAssertNil(result.data.citedSourceRefs)
            AITestURLProtocol.state.reset("search-json:" + raw.replacingOccurrences(of: "web_search_call", with: "other"))
            do {
                _ = try await tools.search(.init(query: "again"))
                XCTFail("No web_search_call")
            } catch let error as AIToolError { XCTAssertEqual(error.code, "search_not_run") }
            XCTAssertEqual(requests.count, 2)
            XCTAssertEqual(AITestURLProtocol.state.counts.0, 1)
        }
    }

    func testMiMoUsesOneKeywordAndKeepsHitsSeparateFromCitations() async throws {
        let raw =
            #"{"choices":[{"finish_reason":"stop","message":{"content":"Result","annotations":[{"type":"url_citation","url":"https://example.org/hit","title":"hit"}]}}],"usage":{"web_search_usage":{"tool_usage":1}}}"#
        let (service, tools) = try await selected("xiaomi", "mimo-v2.6-pro", mode: "search-json:" + raw)
        let result = try await tools.search(.init(query: "sample"))
        let body = try request()
        XCTAssertEqual(
            body["tools"], .array([.object(["type": .string("web_search"), "max_keyword": .number(1), "force_search": .bool(true)])]))
        XCTAssertEqual(AITestURLProtocol.state.lastURL?.absoluteString, "https://api.xiaomimimo.com/v1/chat/completions")
        XCTAssertEqual(result.sources.map(\.title), ["hit"])
        XCTAssertNil(result.data.citedSourceRefs)
        var connection = try XCTUnwrap(service.connections.last)
        var model = try XCTUnwrap(connection.models.first)
        model.id = "mimo-v2-flash"
        XCTAssertFalse(AINativeCapabilities.supports(.search, connection: connection, model: model))
        model.id = "mimo-v2.6-pro"
        connection.baseURL = "https://example.org/v1"
        XCTAssertFalse(AINativeCapabilities.supports(.search, connection: connection, model: model))
        AITestURLProtocol.state.reset("search-json:" + raw.replacingOccurrences(of: "https://example.org/hit", with: "file:///invalid"))
        do {
            _ = try await tools.search(.init(query: "sample"))
            XCTFail("No usable sources")
        } catch let error as AIToolError { XCTAssertEqual(error.code, "search_empty") }
    }

    func testCancelHostedSearchStopsTransportWithoutRetry() async throws {
        let (_, tools) = try await selected("deepseek", "deepseek-flash", mode: "headers-wait")
        let task = Task { try await tools.search(.init(query: "sample")) }
        await awaitState { AITestURLProtocol.state.counts.0 == 1 }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled search completed")
        } catch is CancellationError {}
        await awaitState { AITestURLProtocol.state.counts.1 == 1 }
        XCTAssertEqual(AITestURLProtocol.state.counts.0, 1)
    }
}

extension AIModelSelectionAINativeToolsTests {
    func testHostedErrorsNeverRetryOrFallBackToChat() async throws {
        let (service, tools) = try await selected("deepseek", "deepseek-flash", mode: "headers-wait")
        let selection = service.purposeSelection(.search)
        for (mode, code) in [
            ("search-http:401", "access_denied"), ("search-http:403", "access_denied"),
            ("search-http:402", "insufficient_quota"), ("search-http:429", "rate_limited"),
            (#"search-json:{"error":{"type":"error"}}"#, "search_failed"),
        ] {
            AITestURLProtocol.state.reset(mode)
            do {
                _ = try await tools.search(.init(query: "sample"))
                XCTFail(mode)
            } catch let error as AIToolError { XCTAssertEqual(error.code, code, mode) }
            XCTAssertEqual(AITestURLProtocol.state.counts.0, 1)
            XCTAssertEqual(service.purposeSelection(.search), selection)
        }
    }

    func testRemovingSelectedSearchConnectionCancelsNetworkAndDropsPurpose() async throws {
        let (service, tools) = try await selected("moonshotai", "kimi-k3", mode: "headers-wait")
        let id = try XCTUnwrap(service.purposeSelection(.search)?.connectionID)
        let task = Task { try await tools.search(.init(query: "sample")) }
        defer { task.cancel() }
        await awaitState { AITestURLProtocol.state.counts.0 == 1 }
        let removed = await service.removeConnection(id)
        XCTAssertTrue(removed)
        guard removed else { return }
        await awaitState { AITestURLProtocol.state.counts.1 > 0 }
        if AITestURLProtocol.state.counts.1 == 0 { return }
        do {
            _ = try await task.value
            XCTFail("Removed connection returned results")
        } catch {}
        XCTAssertNil(service.purposeSelection(.search))
        XCTAssertFalse(tools.definitions()[0].enabled())
        XCTAssertEqual(AITestURLProtocol.state.counts.0, 1)
    }
}
