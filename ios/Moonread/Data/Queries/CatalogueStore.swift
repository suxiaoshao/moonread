import Combine
import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadLibrary
import Observation

extension ScopedReads {
    func catalogueUpdates(_ shelfID: String, grouping: LibraryGrouping) async throws -> AsyncThrowingStream<CatalogueSnapshot, Error> {
        try Task.checkCancellation()
        return try await run { try $0.catalogueUpdates(shelfID, grouping: grouping) { CatalogueSnapshot($0, shelfID: shelfID) } }
    }
}

extension CatalogueStore {
    convenience init(service: AppDataService) {
        self.init(
            updates: { try await service.scopedReads.catalogueUpdates($0, grouping: $1) }, beforeRead: service.libraryTestLatency,
            observeAccount: { MainActorNotifications.observe(.readingContinuationInvalidated, object: service, using: $0) })
    }
}
