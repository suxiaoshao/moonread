import Foundation

@testable import MoonreadAI

final class CallbackFixture: AIChatGPTCallbackSource, @unchecked Sendable {
    static let lock = NSLock()
    private final class Registry: @unchecked Sendable {
        // Every access is protected by CallbackFixture.lock.
        var nextPort = 12345
        var sources: [String: CallbackFixture] = [:]
    }
    private static let registry = Registry()
    let router = AIChatGPTCallbackRouter()
    let redirect: URL
    init() {
        redirect = Self.lock.withLock {
            let port = Self.registry.nextPort
            Self.registry.nextPort += 1
            return URL(string: "http://127.0.0.1:\(port)/auth/callback")!
        }
    }
    var callbacks: AsyncThrowingStream<URL, Error> { router.callbacks }
    static func make() -> CallbackFixture {
        let source = CallbackFixture()
        lock.withLock { registry.sources[source.redirect.absoluteString] = source }
        return source
    }
    func start() async throws -> URL {
        guard !router.isStopped else { throw CancellationError() }
        return redirect
    }
    func validateCallbacks(_ value: @escaping @Sendable (URL) -> Bool) { router.validate(value) }
    func stop() {
        router.stop()
        Self.lock.withLock { Self.registry.sources[redirect.absoluteString] = nil }
    }
    static func deliver(_ url: URL) async throws -> (Data, URLResponse) {
        let source = lock.withLock { registry.sources.values.first { $0.redirect.port == url.port } }
        let accepted = source?.router.receive(url) == true
        return (
            Data(AIChatGPTCallbackRouter.message(for: url, accepted: accepted).utf8),
            HTTPURLResponse(
                url: url, statusCode: accepted ? 200 : 404, httpVersion: nil, headerFields: nil)!
        )
    }
}

/// Explicit test dependencies; no business fixture consults Storefront or Keychain.
enum TestCredentials {
    static let store = MemoryCredentialStore()
    static func load<T: Decodable>(_ key: String, as type: T.Type) throws -> T? {
        try store.load(key, as: type)
    }
    static func load(_ key: String) throws -> AICredentialStorage? { try store.load(key) }
    static func save<T: Encodable>(_ value: T, reference: String) throws {
        try store.save(value, reference: reference)
    }
    static func remove(_ key: String) throws { try store.remove(key) }
}
final class OfflineTestProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}
@MainActor enum TestAI {
    nonisolated static let now = Date(timeIntervalSince1970: 1_800_000_000)
    nonisolated static func configuration() -> URLSessionConfiguration {
        let value = URLSessionConfiguration.ephemeral
        value.protocolClasses = [OfflineTestProtocol.self]
        return value
    }
    nonisolated static func session() -> URLSession { URLSession(configuration: configuration()) }
    static func available(defaults: UserDefaults? = nil) -> AIAvailability {
        availability(defaults: defaults ?? UserDefaults(suiteName: "AI-Fixture-" + UUID().uuidString)!)
    }
    static func availability(
        defaults: UserDefaults, storefront: AIStorefrontSource = .fixed("USA"),
        initialTimeout: Duration = .seconds(2)
    ) -> AIAvailability {
        AIAvailability(defaults: defaults, storefront: storefront, initialTimeout: initialTimeout)
    }
    static func authentication(
        now: @escaping @Sendable () -> Date = { TestAI.now },
        makeCallbackSource: @escaping @Sendable () -> any AIChatGPTCallbackSource = {
            CallbackFixture.make()
        },
        session: URLSession = TestAI.session(),
        credentials: any CredentialStore = TestCredentials.store,
        chatGPTHostReference: String = "chatgpt/host",
        credentialSaver: (@Sendable (AICredentialStorage, String) throws -> Void)? = nil,
        credentialResolver: (@Sendable (AIConnection) async throws -> AICredentialStorage)? = nil,
        availability: AIAvailability? = nil
    ) -> AIAuthentication {
        AIAuthentication(
            now: now, makeCallbackSource: makeCallbackSource, session: session, credentials: credentials,
            chatGPTHostReference: chatGPTHostReference, credentialSaver: credentialSaver,
            credentialResolver: credentialResolver,
            availability: availability ?? available())
    }

    static func connections(
        defaults: UserDefaults, auth: AIAuthentication, catalog: AIModelCatalog? = nil,
        sharing: AIDataSharingConsent? = nil, availability: AIAvailability? = nil
    ) -> AIConnectionService {
        AIConnectionService(
            defaults: defaults, auth: auth, catalog: catalog ?? self.catalog(), sharing: sharing,
            availability: availability ?? available(defaults: defaults))
    }
    static func catalog(
        cacheURL: URL? = nil, session: URLSession = TestAI.session(), bundled: Data? = nil,
        availability: AIAvailability? = nil
    ) -> AIModelCatalog {
        AIModelCatalog(
            cacheURL: cacheURL
                ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            session: session, bundled: bundled, availability: availability ?? available())
    }

}
