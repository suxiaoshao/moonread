import MoonreadCoreBindings
import XCTest

@testable import Moonread
@testable import MoonreadAI

@MainActor final class AINoticeRecorder {
    var events: [AIActionNotice] = []
    var observer: NSObjectProtocol?
    init() {
        observer = NotificationCenter.default.addObserver(
            forName: .aiActionFailed, object: nil, queue: .main
        ) { [weak self] notification in
            guard let event = notification.object as? AIActionNotice else { return }
            MainActor.assumeIsolated { self?.events.append(event) }
        }
    }
    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}

@MainActor class AppConversationFixture: ConversationFixture {
    func fixture(
        _ mode: String = "complete", approveSharing: Bool = true,
        repository suppliedRepository: AIRepository? = nil, suite suppliedSuite: String? = nil,
        connection suppliedConnection: AIConnection? = nil
    ) async throws -> (AIService, AIRepository, AIConnection, String) {
        AITestURLProtocol.state.reset(mode)
        let suite = suppliedSuite ?? "AIStageOne-\(UUID().uuidString)"
        let repository: AIRepository
        if let suppliedRepository {
            repository = suppliedRepository
        } else {
            repository = try await AIRepository.open(inMemory: true)
        }
        let service = TestAI.service(
            repository: repository, defaults: UserDefaults(suiteName: suite)!,
            auth: TestAI.authentication(
                makeCallbackSource: { CallbackFixture.make() },
                credentialResolver: { _ in
                    AICredentialStorage(
                        accessToken: "test-only", refreshToken: "test-only", expires: .distantFuture,
                        accountID: "fixture")
                }),
            makeTransport: {
                let config = URLSessionConfiguration.ephemeral
                config.protocolClasses = [AITestURLProtocol.self]
                return AITransport(configuration: config)
            })
        var connection =
            suppliedConnection ?? AIProviderPreset.all.first { $0.auth == .chatGPT }!.connection()
        if mode == "native-image" { connection.authMethod = .apiKey }
        connection.modelID = "fixture-model"
        connection.models = [
            AIModelOption(
                id: "fixture-model", name: "Fixture", contextWindow: 32000, thinking: [],
                defaultThinking: nil)
        ]
        // Synthetic fixture credential, never read from another software or sent online.
        service.providers.connections = [connection]
        service.providers.defaultTextConnectionID = connection.id
        await service.load()
        if approveSharing {
            // These pre-existing wire fixtures represent an explicitly consenting user.
            let changed = service.sharing.waitingChanged
            service.sharing.waitingChanged = { owner, waiting in
                changed(owner, waiting)
                if waiting, let request = service.sharing.requests.first(where: { $0.owner == owner }) {
                    service.sharing.answer(request.id, approved: true)
                }
            }
        }
        return (service, repository, connection, suite)
    }
}
