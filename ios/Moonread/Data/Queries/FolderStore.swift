import Combine
import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadLibrary
import Observation

extension ScopedReads {
    func fixedFolderEntries(_ location: LibraryLocation, sort: LibrarySort) async throws -> [LibraryEntry] {
        try validateFolderRead(location)
        return try await run { try $0.folderEntries(location, sort: sort) }
    }

    func fixedFolderDestinations(_ location: LibraryLocation) async throws -> [LibraryEntry] {
        try validateFolderRead(location)
        return try await run { try $0.folderDestinations(location) }
    }

    func folderUpdates(_ location: LibraryLocation, sorts: [BookSearchSort]) async throws -> AsyncThrowingStream<[LibraryEntry], Error> {
        try Task.checkCancellation()
        try validateFolderRead(location)
        return try await run { try $0.folderUpdates(location, sorts: sorts) }
    }

    private func validateFolderRead(_ location: LibraryLocation) throws {
        #if DEBUG
            if let service = facade.service, service.testSession != nil, service.launchEnvironment.has(.introductionDirectoryFailure) {
                throw CocoaError(.fileReadNoPermission)
            }
        #endif
        do { try validateRelativePath(path: location.path, allowRoot: true) } catch { throw ReaderError.InvalidSettings }
    }
}

extension FolderStore {
    convenience init(service: AppDataService) {
        self.init(
            updates: { try await service.scopedReads.folderUpdates($0, sorts: $1) }, beforeRead: service.libraryTestLatency,
            observeAccount: { MainActorNotifications.observe(.readingContinuationInvalidated, object: service, using: $0) })
    }
}
