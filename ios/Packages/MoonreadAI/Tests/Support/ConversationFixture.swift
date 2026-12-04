import MoonreadCoreBindings
import XCTest

@testable import MoonreadAI

@MainActor class ConversationFixture: XCTestCase {
    // One case per HTTP entry, each using the same CHN/unknown/switch contract.
    func assertStorefrontAdmission(
        _ request:
            @escaping @MainActor @Sendable (AIAvailability, URLSessionConfiguration) async -> Void
    ) async throws {
        let suite = "ChinaStorefront-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("retained-connections", forKey: "Moonread.ai.connections")
        defaults.set("retained-consent", forKey: "Moonread.ai.sharing")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AITestURLProtocol.self]
        // Explicit CHN and never-known storefronts both deny all HTTP, even with AI enabled.
        for country in ["CHN", nil] as [String?] {
            defaults.removeObject(forKey: AIAvailability.storefrontKey)
            let gate = TestAI.availability(defaults: defaults, storefront: .fixed(country))
            AITestURLProtocol.state.reset("complete")
            await request(gate, config)
            XCTAssertFalse(gate.isAvailable)
            XCTAssertTrue(gate.isEnabled)
            XCTAssertEqual(AITestURLProtocol.state.counts.0, 0)
        }
        for cached in ["CHN", "USA"] {
            defaults.set(cached, forKey: AIAvailability.storefrontKey)
            let gate = TestAI.availability(defaults: defaults, storefront: .fixed(nil))
            AITestURLProtocol.state.reset("complete")
            await request(gate, config)
            XCTAssertEqual(AITestURLProtocol.state.counts.0, cached == "USA" ? 1 : 0)
            XCTAssertEqual(defaults.string(forKey: AIAvailability.storefrontKey), cached)
        }
        // Cached UI stays available while the first HTTP waits for this launch's result.
        defaults.set("USA", forKey: AIAvailability.storefrontKey)
        let lookup = ChinaStorefrontLookup()
        let checking = TestAI.availability(
            defaults: defaults,
            storefront: .init(
                current: { await lookup.current() }, updates: { AsyncStream { $0.finish() } }))
        AITestURLProtocol.state.reset("complete")
        let pending = Task { await request(checking, config) }
        await Task.yield()
        XCTAssertTrue(checking.isAvailable)
        XCTAssertEqual(AITestURLProtocol.state.counts.0, 0)
        await lookup.resolve("CHN")
        await pending.value
        XCTAssertFalse(checking.isAvailable)
        XCTAssertEqual(AITestURLProtocol.state.counts.0, 0)
        // A Storefront.updates event cancels the real HTTP and invalidates old leases.
        let updates = AsyncStream<String>.makeStream()
        let switching = TestAI.availability(
            defaults: defaults,
            storefront: .init(
                resolved: true, countryCode: "USA", current: { "USA" }, updates: { updates.stream }))
        let lease = try switching.register(cancel: {})
        AITestURLProtocol.state.reset("headers-wait")
        let running = Task { await request(switching, config) }
        await wait { AITestURLProtocol.state.counts.0 == 1 }
        updates.continuation.yield("CHN")
        await wait { !switching.isAvailable }
        await running.value
        await wait { AITestURLProtocol.state.counts.1 > 0 }
        XCTAssertGreaterThan(AITestURLProtocol.state.counts.1, 0)
        updates.continuation.yield("USA")
        await wait { switching.isAvailable }
        XCTAssertThrowsError(try switching.validate(lease))
        XCTAssertEqual(
            AITestURLProtocol.state.counts.0, 1,
            "Returning to another storefront must not restart cancelled work")
        XCTAssertEqual(defaults.string(forKey: "Moonread.ai.connections"), "retained-connections")
        XCTAssertEqual(defaults.string(forKey: "Moonread.ai.sharing"), "retained-consent")
        XCTAssertTrue(switching.isEnabled)
        updates.continuation.finish()
    }

    func assertQuickTaskReopensOnce(
        _ service: AIService, value: AIConversation, origin: AITaskOrigin, selection: AIModelSelection
    ) async throws {
        let first = Task {
            try await service.startTask(
                origin: origin, kind: .metadata, attachments: [], instruction: "不应追加输入",
                selection: selection)
        }
        let second = Task {
            try await service.startTask(
                origin: origin, kind: .metadata, attachments: [], instruction: "不应追加输入",
                selection: selection)
        }
        let firstValue = try await first.value
        let secondValue = try await second.value
        XCTAssertTrue(firstValue === value)
        XCTAssertTrue(secondValue === value)
        await wait { !value.running && value.head.status == .completed }
        XCTAssertTrue(value.head.queue.isEmpty)
        XCTAssertEqual(value.entries.filter { $0.userText != nil }.count, 1)
        XCTAssertEqual(AITestURLProtocol.state.counts.0, 1)
        let finished = try await service.startTask(
            origin: origin, kind: .metadata, attachments: [], instruction: "不重发", selection: selection)
        XCTAssertTrue(finished === value)
        XCTAssertFalse(value.running)
        XCTAssertEqual(AITestURLProtocol.state.counts.0, 1)
    }

    func created(_ service: AIService, context: AIContext = .general, draft: Bool = false)
        async throws -> AIConversation
    {
        let value: AIConversation?
        if draft {
            value = await service.openDraft(context: context)
        } else {
            value = await service.create(context: context)
        }
        return try XCTUnwrap(value)
    }
    func cleanup(_ connection: AIConnection, suite: String) {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }
    func wait(_ condition: @escaping @MainActor () -> Bool) async {
        await awaitState(condition)
    }

}
