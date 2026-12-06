import Foundation
import MoonreadAI
import MoonreadDesign

@MainActor func makeAppAIService(
    repository: AIRepository? = nil, defaults: UserDefaults? = nil,
    storefront: AIStorefrontSource = .live, auth: AIAuthentication? = nil,
    reader: AppDataService = .shared,
    makeTransport: @escaping @Sendable () -> AITransport = { AITransport() },
    availability: AIAvailability? = nil
) -> AIService {
    let launchEnvironment = reader.launchEnvironment
    return AIService(
        repository: repository, defaults: defaults, storefront: storefront,
        auth: auth ?? AIAuthentication(launchEnvironment: launchEnvironment),
        proposals: AIProposalRegistry(reader: reader),
        readingAccess: reader.aiReadingAccess, privacyPolicy: { AppLinks.privacy() },
        makeTransport: makeTransport, availability: availability, launchEnvironment: launchEnvironment,
        didLoad: { service in
            #if DEBUG
                service.installTaskFixturesIfRequested(reader: reader)
            #endif
        }
    )
}

#if DEBUG
    private extension AIService {
        func installTaskFixturesIfRequested(reader: AppDataService) {
            let launchEnvironment = reader.launchEnvironment
            guard launchEnvironment.uiTesting,
                launchEnvironment.has(.aiTasks)
            else { return }
            fixtureObserver = MainActorNotifications.observe(.aiTaskFixtureReady) { [weak self] in
                Task { @MainActor in
                    do { try await self?.seedTaskFixturesIfReady(reader: reader) } catch { self?.error = AIRequestError.message(error) }
                }
            }
            Task { do { try await seedTaskFixturesIfReady(reader: reader) } catch { self.error = AIRequestError.message(error) } }
        }
    }
#endif
