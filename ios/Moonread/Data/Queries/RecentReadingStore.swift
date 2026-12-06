import Combine
import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadLibrary
import Observation

extension ScopedReads {
    func recentReadingUpdates(limit: UInt32) async throws -> AsyncThrowingStream<RecentReadingRead.Output, Error> {
        try Task.checkCancellation()
        return try await run { try $0.recentReadingUpdates(limit: limit) }
    }
}

extension RecentReadingStore {
    convenience init(service: AppDataService) {
        self.init(
            updates: { try await service.scopedReads.recentReadingUpdates(limit: $0) },
            observeAccount: { MainActorNotifications.observe(.readingContinuationInvalidated, object: service, using: $0) },
            errorMessage: { ReaderMessages.error($0) })
    }
}
