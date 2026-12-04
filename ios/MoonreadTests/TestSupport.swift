import Foundation
import GRDB
import MoonreadCoreBindings
import MoonreadDataTypes
import Observation
import SwiftData
import XCTest

@testable import Moonread
@testable import MoonreadAI
@testable import MoonreadData
@testable import MoonreadReader

extension XCTestCase {
    @MainActor func awaitState(
        timeout: TimeInterval = 3, _ condition: @escaping @MainActor () -> Bool
    ) async {
        await awaitObservedState(
            timeout: timeout,
            notifications: [TestFixtureEvents.notification, .libraryFilesChanged, .readingDataChanged, .bookMetadataChanged],
            condition)
    }
}

@MainActor extension TestAI {
    static func service(
        repository: AIRepository? = nil, defaults: UserDefaults? = nil,
        storefront: AIStorefrontSource = .fixed("USA"), auth: AIAuthentication? = nil,
        reader: AppDataService = .shared,
        makeTransport: @escaping @Sendable () -> AITransport = {
            AITransport(configuration: TestAI.configuration())
        }
    ) -> AIService {
        makeAppAIService(
            repository: repository, defaults: defaults, storefront: storefront,
            auth: auth ?? authentication(), reader: reader, makeTransport: makeTransport)
    }

    static func coverFetcher(
        configuration: URLSessionConfiguration = TestAI.configuration(),
        availability: AIAvailability? = nil, maximumCandidates: Int = 8
    ) -> AICoverImageFetcher {
        AICoverImageFetcher(
            configuration: configuration, availability: availability ?? available(),
            maximumCandidates: maximumCandidates, parsePage: AICoverPageParser.extract)
    }
}

func makeInMemoryUserStore() throws -> UserDataStore {
    let schema = UserDataStore.schema
    return UserDataStore(
        modelContainer: try ModelContainer(
            for: schema,
            configurations: [
                ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
            ]))
}

extension AIReadingTools {
    init(reader: AppDataService = .shared, lineLimit: Int = 2000, owner: String? = nil) {
        self.init(reader: reader.aiReadingAccess, lineLimit: lineLimit, owner: owner)
    }
}

extension AIReadingReferences {
    init(reader: AppDataService = .shared) {
        self.init(access: reader.aiReadingAccess)
    }
}

@MainActor
extension AIOrganizationPlan {
    convenience init(
        proposal: AIOrganizationProposal,
        scope: LibraryLocation,
        reader: AppDataService = .shared,
        historical: Bool = false,
        moveItem: (@MainActor (LibraryEntry, LibraryLocation, String, AIFileMoveCheck) async -> AIFileExecutionResult)? = nil
    ) {
        self.init(proposal: proposal, scope: scope, host: reader.aiProposalHost, historical: historical, moveItem: moveItem)
    }
}
